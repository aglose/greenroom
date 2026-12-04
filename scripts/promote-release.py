#!/usr/bin/env python3
"""A release from a candidate: built for its version before the tag, and promoted by the tag's run.

  scripts/promote-release.py build-number [REF]      the build number (CFBundleVersion) a release from REF is made with
  scripts/promote-release.py collect VERSION DIR     the release files in build/, with candidate.json, into DIR (checked)
  scripts/promote-release.py promote VERSION DIR     the candidate for the tag vVERSION: found, waited for while it
                                                     builds, downloaded into DIR and checked; exits 1 when there is none
  scripts/promote-release.py check VERSION DIR       a candidate's files, as promote checks them
  scripts/promote-release.py self-test               all of it on made-up commits, runs and files, with no network

A candidate is release.yml run by hand with a version (scripts/release.sh candidate VERSION [BRANCH]): the disk image
signed and notarized, its dSYM and the appcast with its delta updates, kept as the run's artifact "candidate"; the run
is named "candidate vVERSION". The tag's run promotes the newest candidate that passed when the tagged files are the
candidate's, or differ only in what no release is built from (INERT): the files go to the draft as they are, from a
Linux runner in a minute or two, instead of a Mac building them again. A candidate still building is waited for. With
none, the tag's run builds the release as before. docs/RELEASING.md, "Releases from candidates".

Needs git and, for promote, gh (GH_TOKEN in a workflow). Run from the repository; it changes nothing in the checkout.
"""
import datetime, hashlib, json, os, re, shutil, subprocess, sys, tempfile, time
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPO = os.environ.get("GITHUB_REPOSITORY") or "aglose/greenroom"
WORKFLOW = "release.yml"
ARTIFACT = "candidate"
TITLE = "candidate v{}"   # release.yml's run-name for a run by hand; the self-test holds the two together
# What no release is built from: the docs, the agents' own files and the Markdown at the top. scripts/bundle.sh puts
# one Markdown file in the app, plugin/skills/verify/SKILL.md, which is not at the top; the self-test fails if a script
# the release is built with names any of these.
INERT = re.compile(r"^(docs/|\.claude/|[^/]+\.md$)")
VERSION = re.compile(r"^\d+\.\d+\.\d+$")
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
WAIT_MINUTES = 50          # release.yml gives the promote job 60
POLL = 30                  # seconds between looks at a candidate still building
RESTART_GRACE = 300        # a cancelled candidate's seconds to be started again by rerun-lost.yml before it is passed over


class Failed(Exception):
    pass


def say(text):
    print(text, file=sys.stderr, flush=True)


class Git:
    def __init__(self, cwd=None, env=None):
        self.cwd, self.env = cwd, {**os.environ, **(env or {})}

    def run(self, *args):
        return subprocess.run(["git", *args], cwd=self.cwd, env=self.env, capture_output=True, text=True)

    def __call__(self, *args):
        p = self.run(*args)
        if p.returncode:
            raise Failed(f"git {' '.join(args)}: {p.stderr.strip()}")
        return p.stdout.strip()

    def ok(self, *args):
        return self.run(*args).returncode == 0

    def commit(self, ref):
        return self("rev-parse", "--verify", "-q", f"{ref}^{{commit}}")

    def tree(self, ref):
        return self("rev-parse", "--verify", "-q", f"{ref}^{{tree}}")

    def count(self, ref):
        return int(self("rev-list", "--count", ref))

    def have(self, sha):
        return self.ok("cat-file", "-e", f"{sha}^{{commit}}")

    def fetch(self, sha):
        # A candidate's commit can be a pull request's head whose branch was deleted when it was squashed: GitHub still
        # serves it by its id (refs/pull/N/head keeps it).
        self("fetch", "-q", "--no-tags", "origin", sha)


def build_number(git, ref="HEAD", main="origin/main"):
    """The build number (CFBundleVersion) of a release from REF. Sparkle offers an update whose build number is greater
    than the installed copy's, and scripts/bundle.sh numbers a release by its commits on main. A candidate on a branch
    gets the commits up to where it left main, and one: its squash's number, or less when docs land on main first, and
    above every release before it either way (promote checks that). Its own commits do not count: a branch of three
    would take a number the next release from main could have, and Sparkle would not offer that release over it."""
    sha = git.commit(ref)
    if not git.ok("rev-parse", "--verify", "-q", main):
        raise Failed(f"no {main} to number the build from (fetch it)")
    if git.ok("merge-base", "--is-ancestor", sha, main):
        return git.count(sha)
    return git.count(git("merge-base", sha, main)) + 1


def previous_build(git, sha, tag):
    """The build number of the newest release before TAG on its history: a release must have a greater one."""
    for t in git("tag", "--merged", sha, "--list", "v[0-9]*", "--sort=-v:refname").splitlines():
        if t != tag:
            return git.count(t)
    return 0


def same_files(git, candidate, tagged):
    """(whether a candidate from commit CANDIDATE is a release of commit TAGGED, and why)."""
    if not git.have(candidate):
        git.fetch(candidate)
    if git.tree(candidate) == git.tree(tagged):
        return True, "the same files"
    changed = git("diff", "--no-renames", "--name-only", candidate, tagged).splitlines()
    live = [f for f in changed if not INERT.match(f)]
    if live:
        more = f" and {len(live) - 3} more" if len(live) > 3 else ""
        return False, f"{len(live)} files a release is built from differ: {', '.join(live[:3])}{more}"
    more = f" and {len(changed) - 3} more" if len(changed) > 3 else ""
    return True, f"the same files but for {len(changed)} no release is built from: {', '.join(changed[:3])}{more}"


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def prefix(version):
    return f"https://github.com/{REPO}/releases/download/v{version}/"


def appcast_entry(path, version):
    """The appcast's item for VERSION: (build, enclosure, [delta enclosures])."""
    try:
        root = ET.parse(path).getroot()
    except (ET.ParseError, OSError) as e:
        raise Failed(f"appcast.xml does not parse: {e}")
    for item in root.iter("item"):
        if (item.findtext(f"{SPARKLE}shortVersionString") or "").strip() == version:
            enclosure = item.find("enclosure")
            if enclosure is None:
                raise Failed(f"appcast.xml's item for {version} has no enclosure")
            deltas = item.find(f"{SPARKLE}deltas")
            return ((item.findtext(f"{SPARKLE}version") or "").strip(), enclosure,
                    [] if deltas is None else deltas.findall("enclosure"))
    raise Failed(f"appcast.xml has no item for {version}")


def release_files(version, d):
    """The files a draft of VERSION gets from folder D, as release.yml's draft step names them."""
    d = Path(d)
    return [d / f"Greenroom-{version}.dmg", d / f"Greenroom-{version}.dmg.sha256", d / f"Greenroom-{version}.dSYM.zip",
            d / "appcast.xml"] + sorted(d.glob("*.delta"))


def check(version, d, commit=None):
    """What a draft needs (scripts/release.sh publish asks the same of it), and that the files are the ones the
    candidate's run made: the image's SHA-256 as that run wrote it, and the appcast's item for this version naming the
    image with its length (the appcast is restamped after Apple's ticket is stapled to the image, which changes its
    length) and the build number the candidate was made with. Returns candidate.json."""
    d = Path(d)
    try:
        m = json.loads((d / "candidate.json").read_text())
    except (OSError, ValueError) as e:
        raise Failed(f"no readable candidate.json: {e}")
    if m.get("version") != version:
        raise Failed(f"the candidate is of {m.get('version')}, not {version}")
    if commit and m.get("commit") != commit:
        raise Failed(f"candidate.json says commit {m.get('commit')}, its run was of {commit}")
    if not isinstance(m.get("build"), int) or m["build"] < 1:
        raise Failed(f"candidate.json has no build number: {m.get('build')!r}")
    dmg, sums, dsym, appcast = release_files(version, d)[:4]
    for f in (dmg, sums, dsym, appcast):
        if not f.is_file() or f.stat().st_size == 0:
            raise Failed(f"the candidate has no {f.name}")
    line = sums.read_text().split()
    if len(line) != 2 or line[1].lstrip("*") != dmg.name:
        raise Failed(f"{sums.name} does not name {dmg.name}: {' '.join(line)[:120]}")
    if sha256(dmg) != line[0]:
        raise Failed(f"{dmg.name} is not the image its run made: its SHA-256 is not the one in {sums.name}")
    build, enclosure, deltas = appcast_entry(appcast, version)
    if build != str(m["build"]):
        raise Failed(f"the appcast says build {build}, candidate.json {m['build']}")
    url = prefix(version)
    if enclosure.get("url") != url + dmg.name:
        raise Failed(f"the appcast's image is {enclosure.get('url')}, not {url + dmg.name}")
    if enclosure.get("length") != str(dmg.stat().st_size):
        raise Failed(f"the appcast's length for {dmg.name} is {enclosure.get('length')}, the image's {dmg.stat().st_size}")
    if not enclosure.get(f"{SPARKLE}edSignature"):
        raise Failed(f"the appcast has no signature for {dmg.name}")
    named = set()
    for delta in deltas:
        u = delta.get("url") or ""
        if not u.startswith(url) or "/" in u[len(url):]:
            raise Failed(f"the appcast's delta {u} is not of v{version}'s release")
        f = d / u[len(url):]
        if not f.is_file() or delta.get("length") != str(f.stat().st_size):
            raise Failed(f"the appcast names {f.name}, which the candidate does not have as named")
        if not delta.get(f"{SPARKLE}edSignature"):
            raise Failed(f"the appcast has no signature for {f.name}")
        named.add(f.name)
    extra = {f.name for f in d.glob("*.delta")} - named
    if extra:
        raise Failed(f"deltas the appcast does not name: {', '.join(sorted(extra))}")
    return m


def collect(git, version, out, src):
    """The release files of a candidate's run (build/ as release.yml leaves it) into OUT, with candidate.json."""
    src, out = Path(src), Path(out)
    files = [src / f"Greenroom-{version}.dmg", src / f"Greenroom-{version}.dmg.sha256",
             src / f"Greenroom-{version}.dSYM.zip", src / "appcast" / "appcast.xml"]
    _, _, deltas = appcast_entry(files[3], version)
    files += [src / "appcast" / Path(e.get("url") or "").name for e in deltas]
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    for f in files:
        if not f.is_file():
            raise Failed(f"no {f} to collect")
        try:
            os.link(f, out / f.name)   # the image is ~350 MB; the same disk
        except OSError:
            shutil.copy2(f, out / f.name)
    build = os.environ.get("GREENROOM_BUILD") or str(build_number(git))
    m = {"version": version, "commit": git.commit("HEAD"), "tree": git.tree("HEAD"), "build": int(build),
         "run": os.environ.get("GITHUB_RUN_ID", ""), "attempt": os.environ.get("GITHUB_RUN_ATTEMPT", "")}
    (out / "candidate.json").write_text(json.dumps(m, indent=2) + "\n")
    check(version, out, m["commit"])
    return m


class GitHub:
    """gh, asked again when it fails: a release must not fall back to a 20-minute build for one dropped request."""

    def gh(self, *args):
        for attempt in range(1, 4):
            p = subprocess.run(["gh", *args], capture_output=True, text=True)
            if p.returncode == 0:
                return p.stdout
            if attempt == 3:
                raise Failed(f"gh {' '.join(args[:2])}: {p.stderr.strip()[-300:]}")
            time.sleep(5 * attempt)

    def candidates(self, version):
        """Runs by hand of release.yml for VERSION, newest first (by id: GitHub does not document the list's order)."""
        runs = json.loads(self.gh("api", f"repos/{REPO}/actions/workflows/{WORKFLOW}/runs?event=workflow_dispatch&per_page=100"))
        return of_version(runs.get("workflow_runs", []), version)

    def download(self, run, out):
        out = Path(out)
        if out.exists():
            shutil.rmtree(out)
        out.mkdir(parents=True)
        self.gh("run", "download", str(run), "--repo", REPO, "--name", ARTIFACT, "--dir", str(out))


def of_version(runs, version):
    return sorted((r for r in runs if r.get("display_title") == TITLE.format(version)), key=lambda r: -r["id"])


def age(run, now):
    try:
        t = datetime.datetime.strptime(run.get("updated_at", ""), "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
    except ValueError:
        return float("inf")
    return (now() - t).total_seconds()


def promote(git, gh, version, out, wait_minutes=WAIT_MINUTES, clock=time.monotonic, sleep=time.sleep,
            now=lambda: datetime.datetime.now(datetime.timezone.utc)):
    """The candidate for the tag vVERSION, downloaded into OUT and checked: (run, why it is this tag's, candidate.json).
    Raises Failed when there is none, which release.yml turns into a build from the tag."""
    tag = f"v{version}"
    sha = git.commit(os.environ.get("GITHUB_SHA") or tag)
    count, floor = git.count(sha), previous_build(git, sha, tag)
    deadline, said = clock() + wait_minutes * 60, set()

    def once(key, text):
        if key not in said:
            said.add(key)
            say(text)

    refused = {}
    while True:
        going = False
        for run in gh.candidates(version):
            rid, status, conclusion = run["id"], run.get("status"), run.get("conclusion")
            if rid in refused:
                continue
            try:
                same, why = same_files(git, run["head_sha"], sha)
            except Failed as e:
                same, why = False, f"its commit could not be read ({str(e).splitlines()[0][:200]})"
            if not same:
                once((rid, "files"), f"run {rid} ({run['head_sha'][:7]}): {why}: not this tag's")
                continue
            # The newest run of the tag's files decides while it builds: it was started again for a reason (a push to
            # its branch, a new release to make a delta from, an artifact that expired), so an older one is not taken
            # instead of it.
            if status != "completed":
                once((rid, status), f"run {rid} ({run['head_sha'][:7]}) has {why} and is {status}: waiting for it")
                going = True
                break
            if conclusion == "cancelled" and age(run, now) < RESTART_GRACE:
                # rerun-lost.yml starts a run again that no Mac took in fifteen minutes, a minute or two after.
                once((rid, "cancelled"), f"run {rid} was cancelled: waiting a few minutes in case it is started again")
                going = True
                break
            if conclusion != "success":
                once((rid, conclusion), f"run {rid} ({run['head_sha'][:7]}) has {why} but ended {conclusion}")
                continue
            try:
                gh.download(rid, out)
                m = check(version, out, run["head_sha"])
                if not floor < m["build"] <= count:
                    raise Failed(f"run {rid}'s build number {m['build']} is not above the last release's ({floor}) and "
                                 f"at most the tag's ({count}): Sparkle would not offer it, or not the next release over it")
            except Failed as e:
                # An older run of the same files may still do (an artifact that expired, a download cut short).
                refused[rid] = str(e)
                say(f"run {rid} refused: {e}")
                continue
            return run, why, m
        if not going:
            raise Failed(f"no candidate run for {tag} with its files passed" +
                         "".join(f"; run {r}: {e}" for r, e in refused.items()))
        if clock() > deadline:
            raise Failed(f"the candidate for {tag} was still building after {wait_minutes} minutes")
        sleep(POLL)


# ---- self-test ----------------------------------------------------------------------------------------------------

def self_test():
    bad = 0

    def expect(ok, what):
        nonlocal bad
        bad += not ok
        print(f"[promote-release] {'ok' if ok else 'FAIL'} {what}", flush=True)

    def fails(f, *a, **k):
        try:
            f(*a, **k)
        except Failed as e:
            return str(e)
        return ""

    # A workflow's own commit is not the made-up tags', and a git hook's GIT_DIR or GIT_INDEX_FILE (a check run from
    # one, or from `git rebase -x`) would point the made-up repository's commands at the real one.
    for k in [k for k in os.environ if k.startswith("GIT_") or k in ("GITHUB_SHA", "GREENROOM_BUILD")]:
        del os.environ[k]
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        repo = tmp / "repo"
        repo.mkdir()
        # The person's own git settings (hooks, signing) stay out of it.
        git = Git(repo, {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t",
                         "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t",
                         "GIT_COMMITTER_EMAIL": "t@example.com"})
        git("init", "-q", "-b", "main")

        def commit(files, message, parent=None):
            """A commit of PARENT's files with FILES written (None removes one), made without moving a branch."""
            g = Git(repo, {**git.env, "GIT_INDEX_FILE": str(tmp / "index")})
            (tmp / "index").unlink(missing_ok=True)
            if parent:
                g("read-tree", parent)
            for name, text in files.items():
                if text is None:
                    g("rm", "-q", "--cached", name)
                else:
                    blob = subprocess.run(["git", "hash-object", "-w", "--stdin"], cwd=repo, env=g.env, input=text,
                                          capture_output=True, text=True).stdout.strip()
                    g("update-index", "--add", "--cacheinfo", f"100644,{blob},{name}")
            return git("commit-tree", g("write-tree"), *(["-p", parent] if parent else []), "-m", message)

        def tag(name, sha):
            git("tag", "-f", "-a", name, sha, "-m", name)

        def untag(*names):
            for name in names:
                git("tag", "-d", name)

        # main: two commits, released as 0.1.0 (build 2). A pull request moves engine.lock in one commit; another
        # branch has three. The engine one is squashed onto main (build 3), then docs (4), then code (5).
        c1 = commit({"Sources/A.swift": "1\n", "README.md": "r\n", "docs/D.md": "d\n", "engine.lock": "VERSION=1\n",
                     "plugin/skills/verify/SKILL.md": "s\n", ".claude/skills/x/SKILL.md": "x\n"}, "one")
        c2 = commit({"Sources/A.swift": "2\n"}, "two", c1)
        tag("v0.1.0", c2)
        engine = commit({"engine.lock": "VERSION=2\n"}, "engine", c2)
        three = commit({"Sources/B.swift": "c\n"}, "c", commit({"Sources/B.swift": "b\n"}, "b",
                       commit({"Sources/B.swift": "a\n"}, "a", c2)))
        git("update-ref", "refs/remotes/origin/main", c2)
        expect(build_number(git, engine) == 3, "a candidate on a branch is numbered as its squash onto main will be")
        expect(build_number(git, three) == 3, "however many commits the branch has")
        squash = git("commit-tree", git.tree(engine), "-p", c2, "-m", "squash")
        git("update-ref", "refs/remotes/origin/main", squash)
        expect(build_number(git, squash) == 3 == git.count(squash), "a release from main is numbered by its commits")
        expect("no refs/remotes/origin/none" in fails(build_number, git, squash, "refs/remotes/origin/none"),
               "with no main to number from it stops")
        docs = commit({"README.md": "r2\n", "docs/D.md": None, "docs/New.md": "n\n", "PRIVACY.md": "p\n",
                       ".claude/skills/x/SKILL.md": "y\n"}, "docs", squash)
        code = commit({"Sources/A.swift": "3\n"}, "code", docs)
        git("update-ref", "refs/remotes/origin/main", code)

        same, why = same_files(git, engine, squash)
        expect(same and why == "the same files", "a squash of the candidate's branch has its files")
        same, why = same_files(git, engine, docs)
        expect(same and "5 no release is built from" in why, "docs/, .claude/ and Markdown at the top are not built from")
        for name, text, what in [("Sources/A.swift", "4\n", "the app's code"), ("engine.lock", "VERSION=3\n", "the engine"),
                                 ("plugin/skills/verify/SKILL.md", "t\n", "the skill bundled in the app"),
                                 ("Resources/notes.md", "m\n", "Markdown below the top"),
                                 (".github/workflows/release.yml", "w\n", "the release workflow"),
                                 ("Sources/A.swift", None, "a removed source")]:
            same, why = same_files(git, engine, commit({name: text}, what, docs))
            expect(not same and name in why, f"a change to {what} makes another release")

        def made(version, build, length_off=0, url_version=None, sums=None, extra=()):
            """A candidate's files, as release.yml's run leaves them in build/."""
            d = tmp / f"build-{version}-{build}-{length_off}-{url_version}-{sums}-{len(extra)}"
            shutil.rmtree(d, ignore_errors=True)
            (d / "appcast").mkdir(parents=True)
            dmg = d / f"Greenroom-{version}.dmg"
            dmg.write_bytes(os.urandom(4096))
            (d / f"{dmg.name}.sha256").write_text(f"{sums or sha256(dmg)}  {dmg.name}\n")
            (d / f"Greenroom-{version}.dSYM.zip").write_bytes(b"PK\x05\x06" + bytes(18))
            u, items = prefix(url_version or version), ""
            for n in ("1", "2"):
                f = d / "appcast" / f"Greenroom{build}-{n}.delta"
                f.write_bytes(os.urandom(100))
                items += (f'<enclosure url="{u}{f.name}" sparkle:deltaFrom="{n}" length="{f.stat().st_size}" '
                          f'type="application/octet-stream" sparkle:edSignature="sig"/>')
            for n in extra:
                (d / "appcast" / n).write_bytes(b"x")
            (d / "appcast" / "appcast.xml").write_text(
                f'<?xml version="1.0" standalone="yes"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/'
                f'sparkle" version="2.0"><channel><item><title>{version}</title><sparkle:version>{build}</sparkle:version>'
                f'<sparkle:shortVersionString>{version}</sparkle:shortVersionString><enclosure url="{u}{dmg.name}" '
                f'length="{dmg.stat().st_size + length_off}" type="application/octet-stream" sparkle:edSignature="sig"/>'
                f'<sparkle:deltas>{items}</sparkle:deltas></item></channel></rss>')
            return d

        def candidate(version, build, out, at=engine, **k):
            """collect's folder for a candidate of VERSION built at commit AT."""
            git("update-ref", "HEAD", at)    # collect reads HEAD, as the candidate's run has it
            os.environ["GREENROOM_BUILD"] = str(build)
            try:
                return collect(git, version, tmp / out, made(version, build, **k))
            finally:
                os.environ.pop("GREENROOM_BUILD", None)

        m = candidate("0.2.0", 3, "c020")
        expect(m["commit"] == engine and m["build"] == 3 and m["tree"] == git.tree(engine),
               "collect writes the commit, its files and the build number the candidate was made with")
        expect(sorted(f.name for f in (tmp / "c020").iterdir()) ==
               sorted(["candidate.json", "Greenroom-0.2.0.dmg", "Greenroom-0.2.0.dmg.sha256", "Greenroom-0.2.0.dSYM.zip",
                       "appcast.xml", "Greenroom3-1.delta", "Greenroom3-2.delta"]),
               "and every file the draft gets, flat, as the draft step names them")
        expect(fails(candidate, "0.2.0", 3, "x1", extra=("Greenroom3-9.delta",)) == "" and
               not (tmp / "x1" / "Greenroom3-9.delta").exists(), "a delta the appcast does not name is left behind")
        expect("SHA-256" in fails(candidate, "0.2.0", 3, "x2", sums="0" * 64),
               "an image that is not the one its SHA-256 was taken of is refused")
        expect("length" in fails(candidate, "0.2.0", 3, "x3", length_off=1),
               "an appcast that gives the image another length (not restamped after stapling) is refused")
        expect("download/v0.1.9/" in fails(candidate, "0.2.0", 3, "x4", url_version="0.1.9"),
               "an appcast with another release's addresses is refused")
        gone = made("0.2.0", 3)
        (gone / "appcast" / "Greenroom3-2.delta").unlink()
        git("update-ref", "HEAD", engine)
        expect("Greenroom3-2.delta" in fails(collect, git, "0.2.0", tmp / "x5", gone), "a delta the appcast names is not left out")
        expect("not 0.2.1" in fails(check, "0.2.1", tmp / "c020"), "a candidate of another version is refused")

        def altered(name, change):
            """c020 with one thing changed."""
            d = tmp / f"alt-{name}"
            shutil.rmtree(d, ignore_errors=True)
            shutil.copytree(tmp / "c020", d)
            change(d)
            return fails(check, "0.2.0", d)
        sparkle = SPARKLE.strip("{}")

        def appcast_edit(old, new):
            return lambda d: (d / "appcast.xml").write_text((d / "appcast.xml").read_text().replace(old, new, 1))
        expect("Greenroom3-1.delta" in altered("resized", lambda d: (d / "Greenroom3-1.delta").write_bytes(b"x")),
               "a delta of another length than the appcast's is refused")
        expect("signature for Greenroom-0.2.0.dmg" in altered("unsigned", appcast_edit(' sparkle:edSignature="sig"', "")),
               "an image the appcast does not sign is refused")
        expect("Greenroom3-9.delta" in altered("extra", lambda d: (d / "Greenroom3-9.delta").write_bytes(b"x")),
               "a delta the appcast does not name is refused")
        expect("no Greenroom-0.2.0.dSYM.zip" in altered("nodsym", lambda d: (d / "Greenroom-0.2.0.dSYM.zip").unlink()),
               "a candidate without its dSYM is refused")
        expect(sparkle and "not of v0.2.0" in altered("away", appcast_edit("download/v0.2.0/Greenroom3-2", "download/v0.2.0/x/Greenroom3-2")),
               "a delta from another address is refused")
        expect("its run was of" in fails(check, "0.2.0", tmp / "c020", squash), "and one whose run was of another commit")
        os.environ["GREENROOM_BUILD"] = "3"
        try:
            json_bad = made("0.2.0", 4)
            git("update-ref", "HEAD", engine)
            expect("build 4" in fails(collect, git, "0.2.0", tmp / "x6", json_bad),
                   "an appcast whose build number is not the candidate's is refused")
        finally:
            os.environ.pop("GREENROOM_BUILD", None)

        class FakeGitHub:
            def __init__(self, polls, files):
                self.polls, self.files, self.asked, self.got = polls, files, 0, []

            def candidates(self, version):
                runs = self.polls[min(self.asked, len(self.polls) - 1)]
                self.asked += 1
                return of_version(runs, version)

            def download(self, rid, out):
                self.got.append(rid)
                shutil.rmtree(out, ignore_errors=True)
                shutil.copytree(self.files, out)
                if rid == 666:      # an artifact that is not what its run made
                    next(Path(out).glob("*.dmg")).write_bytes(b"other")

        def run(rid, head, status="completed", conclusion="success", version="0.2.0", updated="2026-12-03T20:00:00Z"):
            return {"id": rid, "head_sha": head, "status": status, "conclusion": conclusion,
                    "display_title": TITLE.format(version), "updated_at": updated}

        slept, ticks = [], iter(range(0, 10 ** 7, POLL))
        now = lambda: datetime.datetime(2026, 12, 3, 20, 2, tzinfo=datetime.timezone.utc)

        def attempt(version, files, *polls):
            gh = FakeGitHub(polls, tmp / files)
            slept.clear()
            try:
                r = promote(git, gh, version, tmp / "dl", clock=lambda: next(ticks), sleep=slept.append, now=now)
                return r[0]["id"], r[1], gh
            except Failed as e:
                return None, str(e), gh

        tag("v0.2.0", squash)
        rid, why, gh = attempt("0.2.0", "c020", [run(7, engine)])
        expect(rid == 7 and why == "the same files" and check("0.2.0", tmp / "dl")["build"] == 3,
               "the tag on the candidate's squash promotes it")
        rid, why, gh = attempt("0.2.0", "c020", [run(9, code, conclusion="failure"), run(8, three), run(7, engine)])
        expect(rid == 7 and gh.got == [7], "the newest one with the tag's files that passed, not one of other files")
        rid, why, gh = attempt("0.2.0", "c020", [run(9, engine, conclusion="failure"), run(7, engine)])
        expect(rid == 7 and gh.got == [7], "nor one that failed")
        rid, why, gh = attempt("0.2.0", "c020", [run(9, engine, version="0.2.1")])
        expect(rid is None and "no candidate" in why and not slept, "a candidate of another version is not the tag's")
        rid, why, gh = attempt("0.2.0", "c020", [run(7, engine, "queued", None)], [run(7, engine, "in_progress", None)],
                               [run(7, engine)])
        expect(rid == 7 and len(slept) == 2, "one still building is waited for")
        rid, why, gh = attempt("0.2.0", "c020", [run(7, engine, "in_progress", None)])
        expect(rid is None and "still building after" in why and len(slept) == WAIT_MINUTES * 60 // POLL,
               "for so long, and then the tag builds")
        rid, why, gh = attempt("0.2.0", "c020", [run(7, engine, conclusion="cancelled", updated="2026-12-03T20:01:00Z")],
                               [run(7, engine, "queued", None)], [run(7, engine)])
        expect(rid == 7 and len(slept) == 2, "one cancelled a minute ago is waited for: rerun-lost.yml may start it again")
        rid, why, gh = attempt("0.2.0", "c020", [run(7, engine, conclusion="cancelled", updated="2026-12-03T19:00:00Z")])
        expect(rid is None and not slept, "one cancelled long ago is passed over")
        rid, why, gh = attempt("0.2.0", "c020", [run(666, engine)])
        expect(rid is None and "SHA-256" in why, "an artifact that is not the run's files is refused")
        rid, why, gh = attempt("0.2.0", "c020", [run(7, engine), run(666, engine)])
        expect(rid == 7 and gh.got == [666, 7], "and an older run of the same files taken instead, whatever order GitHub lists them in")
        rid, why, gh = attempt("0.2.0", "c020", [run(7, engine), run(9, engine, "in_progress", None)], [run(7, engine), run(9, engine)])
        expect(rid == 9 and gh.got == [9] and len(slept) == 1,
               "a newer run of the same files still building is waited for, not passed over for an older one")
        rid, why, gh = attempt("0.2.0", "c020", [run(5, "f" * 40), run(7, engine)])
        expect(rid == 7, "a candidate whose commit cannot be had is passed over")
        untag("v0.2.0")

        tag("v0.2.0", docs)
        rid, why, gh = attempt("0.2.0", "c020", [run(7, engine)])
        expect(rid == 7 and "no release is built from" in why, "a tag with only docs since the candidate promotes it")
        untag("v0.2.0")
        tag("v0.2.0", code)
        rid, why, gh = attempt("0.2.0", "c020", [run(7, engine)])
        expect(rid is None and "no candidate" in why, "a tag with code since the candidate builds again")
        untag("v0.2.0")

        tag("v0.2.0", squash)     # released: build 3
        tag("v0.2.1", docs)
        rid, why, gh = attempt("0.2.1", "c020", [run(7, engine, version="0.2.1")])
        expect(rid is None and "not 0.2.1" in why, "the files must be of the tag's version")
        candidate("0.2.1", 3, "c021")
        rid, why, gh = attempt("0.2.1", "c021", [run(7, engine, version="0.2.1")])
        expect(rid is None and "Sparkle" in why, "a build number not above the last release's is refused")
        untag("v0.2.0", "v0.2.1")
        tag("v0.2.1", docs)
        candidate("0.2.1", 9, "c021")
        rid, why, gh = attempt("0.2.1", "c021", [run(7, engine, version="0.2.1")])
        expect(rid is None and "Sparkle" in why, "and so is one above the tag's own")

    # What this script and the files it works with must agree on.
    yml = (ROOT / ".github/workflows/release.yml").read_text()
    expect(f"format('{TITLE.replace('{}', '{0}')}', inputs.version)" in yml, "release.yml names a run by hand as promote looks for it")
    expect(re.search(rf"^\s+name: {ARTIFACT}\s*$", yml, re.M) is not None, f"release.yml keeps the candidate as the artifact {ARTIFACT}")
    tops = [p.name for p in ROOT.glob("*.md")]
    inert_named = re.compile(r"(?<![\w./-])(docs/|\.claude/|" + "|".join(re.escape(t) for t in tops) + r")")
    # The scripts name the repository's files from its root ("$ROOT/README.md", "$ROOT"/docs/...) or from scripts/.
    root = re.compile(r'"?\$\{?ROOT\}?"?/|\$\(dirname "\$0"\)/\.\./|(?<![\w.])\.\./')
    expect(all(inert_named.search(root.sub(" ", line)) for line in
               ['cp "$ROOT/README.md" x', 'cat "$ROOT"/docs/a', "ls ${ROOT}/.claude/x", 'cat ../docs/x']) and
           not inert_named.search(root.sub(" ", 'cp "$C/Resources/docs/x" "$ROOT/plugin/README.md"')),
           "the scan finds a file of the top named from the root, and not one below it")
    for script in ["scripts/bundle.sh", "scripts/dmg.sh", "scripts/appcast.sh", "scripts/smoke.sh", "scripts/fetch-engine.sh"]:
        lines = [root.sub(" ", re.sub(r"(^|\s)#.*", "", line)) for line in (ROOT / script).read_text().splitlines()]
        named = [line.strip() for line in lines if inert_named.search(line)]
        expect(not named, f"{script} reads nothing INERT says no release is built from{': ' + named[0] if named else ''}")
    expect(all(INERT.match(p) for p in ["docs/RELEASING.md", "README.md", ".claude/skills/release/SKILL.md"]) and
           not any(INERT.match(p) for p in ["plugin/skills/verify/SKILL.md", "Resources/Info.plist", "engine.lock"]),
           "INERT is what its comment says")
    sys.exit(1 if bad else 0)


def main():
    a = sys.argv[1:]
    try:
        if a == ["self-test"]:
            self_test()
        elif a[:1] == ["build-number"] and len(a) <= 2:
            print(build_number(Git(), a[1] if len(a) == 2 else "HEAD"))
        elif len(a) == 3 and a[0] == "collect" and VERSION.match(a[1]):
            m = collect(Git(), a[1], a[2], ROOT / "build")
            print(f"candidate {a[1]}: build {m['build']}, {m['commit'][:7]}'s files, in {a[2]}")
        elif len(a) == 3 and a[0] == "check" and VERSION.match(a[1]):
            m = check(a[1], a[2])
            print(f"candidate {a[1]}: build {m['build']}, {m['commit'][:7]}'s files: ok")
        elif len(a) == 3 and a[0] == "promote" and VERSION.match(a[1]):
            run, why, m = promote(Git(), GitHub(), a[1], a[2])
            print(f"promoting candidate run {run['id']} ({run.get('html_url', '')}): built from "
                  f"{run['head_sha'][:7]} ({run.get('head_branch', '')}), {why}; build {m['build']}")
            if os.environ.get("GITHUB_OUTPUT"):
                with open(os.environ["GITHUB_OUTPUT"], "a") as f:
                    f.write(f"candidate-run={run['id']}\n")
        else:
            sys.exit(__doc__.strip())
    except Failed as e:
        sys.exit(f"error: {e}")


main()
