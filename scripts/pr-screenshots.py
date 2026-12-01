#!/usr/bin/env python3
"""The screenshots a pull request must have before it merges (AGENTS.md, .claude/skills/pr-screenshots).

  scripts/pr-screenshots.py check N                     whether pull request N has them; exit 1 and why when not
  scripts/pr-screenshots.py attach N FILE=CAPTION ...   put pictures (PNG, GIF) in N's "## Screenshots" section
         [--replace]                                    in place of what the section has, not after it
  scripts/pr-screenshots.py self-test                   the rules of `check` and `attach`, on made-up descriptions

`check` is what the `screenshots` workflow runs and what `scripts/release.sh merge` asks: a "Screenshots" heading in the
description with a picture under it, kept on GitHub, that can be fetched. It cannot tell whether the picture shows the
change; that is for whoever took it to have looked at.

`attach` is there because gh cannot upload a picture to a description. It commits them to refs/pr-screenshots/N of this
repository, which is no branch: a clone does not fetch it and it starts no CI. The description links them by commit, so
a later push does not change what an earlier link shows. The repository is public and so is every picture in it.

Needs gh (logged in) and, for attach, git with the right to push. Changes nothing in the checkout.
"""
import os, re, struct, subprocess, sys, tempfile, time

REPO = os.environ.get("GITHUB_REPOSITORY") or "aglose/greenroom"
EMAIL = "7216340+aglose@users.noreply.github.com"   # not git's own setting, which can be a personal address
LIMIT = 10 * 1024 * 1024
HEADING = re.compile(r"^(#{1,6})[ \t]+screenshots?[ \t]*#*[ \t]*$", re.I)
PICTURE = re.compile(r"!\[[^\]]*\]\(\s*<?([^)\s>]+)>?[^)]*\)|<img\b[^>]*?\bsrc\s*=\s*[\"']([^\"']+)[\"']", re.I)


def die(why):
    sys.exit(f"error: {why}")


def run(*cmd, stdin=None, env=None):
    p = subprocess.run(cmd, input=stdin, capture_output=True, env={**os.environ, **(env or {})})
    if p.returncode:
        die(f"{' '.join(cmd[:3])}: {p.stderr.decode(errors='replace').strip()}")
    return p.stdout.decode().strip()


def body_of(n):
    # Read from GitHub and not from the workflow's event: a re-run is given the event of the first run.
    return run("gh", "api", f"repos/{REPO}/pulls/{n}", "--jq", '.body // ""').replace("\r\n", "\n")


def visible(text):
    """The text with what GitHub does not render as a picture (comments, code) blanked, line for line."""
    blank = lambda m: re.sub(r"[^\n]", " ", m.group(0))
    text = re.sub(r"^[ ]{0,3}(```+|~~~+)[^\n]*\n.*?(?:^[ ]{0,3}\1[`~]*[ \t]*$|\Z)", blank, text, flags=re.S | re.M)
    text = re.sub(r"<!--.*?(?:-->|\Z)", blank, text, flags=re.S)
    return re.sub(r"`[^`\n]+`", blank, text)


def section(body):
    """(first line after the heading, line after the section), or None."""
    lines = visible(body).split("\n")
    for i, line in enumerate(lines):
        if h := HEADING.match(line):
            end = i + 1
            while end < len(lines):
                other = re.match(r"^(#{1,6})[ \t]", lines[end])
                if other and len(other.group(1)) <= len(h.group(1)):
                    break
                end += 1
            return i + 1, end
    return None


def on_github(url):
    # A picture on another host can change or go away, and so can one named by a branch.
    return bool(re.match(r"https://github\.com/user-attachments/assets/[0-9a-f-]+$", url)
                or re.match(rf"https://raw\.githubusercontent\.com/{re.escape(REPO)}/[0-9a-f]{{40}}/\S+$", url))


def pictures(body):
    """The pictures under the heading, or why there are none."""
    found = section(body)
    if not found:
        return [], 'the description has no "## Screenshots" section'
    text = "\n".join(visible(body).split("\n")[found[0]:found[1]])
    urls = [a or b for a, b in PICTURE.findall(text)]
    if not urls:
        return [], 'the "Screenshots" section has no picture'
    elsewhere = [u for u in urls if not on_github(u)]
    if elsewhere:
        return [], f"not a picture attached to the pull request or a raw link by commit: {elsewhere[0]}"
    return urls, None


def unfetchable(url):
    """None when the link answers with a picture, or what it answers with."""
    why = ""
    for attempt in range(4):
        if attempt:
            time.sleep(3)   # one just pushed is not on GitHub's raw host at once
        # curl and not urllib: a Python from python.org has no root certificates until it is given some. A GET of the
        # first bytes: what an attachment redirects to is signed for a GET and refuses a HEAD.
        p = subprocess.run(["curl", "-fsSL", "--proto-redir", "=https", "-m", "30", "-r", "0-15", "--", url],
                           capture_output=True)
        head = p.stdout
        if p.returncode == 0:
            if head.startswith((b"\x89PNG", b"GIF8", b"\xff\xd8\xff")) or head[8:12] == b"WEBP":
                return None
            return "it is not a picture"
        why = p.stderr.decode(errors="replace").strip()
    return why


def check(n):
    urls, why = pictures(body_of(n))
    if not why:
        for url in urls:
            if bad := unfetchable(url):
                why = f"{url}: {bad}"
                break
    if why:
        print(f"#{n} screenshots: FAIL {why}")
        print("Every pull request shows its change verified: see .claude/skills/pr-screenshots, or drop pictures")
        print('under a "## Screenshots" heading of the description.')
        sys.exit(1)
    print(f"#{n} screenshots: ok {len(urls)} picture{'s' if len(urls) != 1 else ''}")


def clean(data, name):
    """The picture without the text and Exif a PNG can carry (a path, a program, a person's name)."""
    if data.startswith(b"GIF8"):
        return data
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        die(f"{name} is neither a PNG nor a GIF")
    out, at = data[:8], 8
    while at + 12 <= len(data):
        size, kind = struct.unpack(">I4s", data[at:at + 8])
        if kind not in (b"tEXt", b"zTXt", b"iTXt", b"eXIf", b"tIME"):
            out += data[at:at + 12 + size]
        at += 12 + size
        if kind == b"IEND":
            return out
    die(f"{name} is cut short")


FOOT = re.compile(r"(?:^|\n)(🤖 Generated with [^\n]*)\s*$")


def foot_of(body):
    m = FOOT.search(body)
    return m.group(1) if m else ""


def before_foot(body):
    body = FOOT.sub("", body).rstrip()
    return body + "\n\n" if body else ""


def with_pictures(body, text, replace):
    lines, found = body.split("\n"), section(body)
    if not found:
        # An empty section at the end is filled as one that was there.
        return with_pictures(f"{before_foot(body)}## Screenshots\n\n{foot_of(body)}", text, replace)
    start, end = found
    kept = "" if replace else "\n".join(lines[start:end]).strip()
    # The attribution a description ends with belongs to the description and not to its last section.
    tail = "\n".join(lines[end:]).strip()
    if foot := foot_of("\n".join(lines[start:end])):
        kept = FOOT.sub("", kept).strip()
        tail = (tail + "\n\n" + foot).strip()
    parts = ["\n".join(lines[:start]).rstrip(), kept, text, tail]
    return "\n\n".join(p for p in parts if p) + "\n"


def attach(n, args):
    replace = "--replace" in args
    items = []
    for a in (a for a in args if a != "--replace"):
        path, eq, caption = a.partition("=")
        if not eq or not caption.strip():
            die(f"{a}: say what the picture shows, FILE=CAPTION")
        if re.search(r"[\[\]\n<>]", caption):
            die(f"a caption has no brackets and is one line: {caption}")
        if os.path.getsize(path) > LIMIT:
            die(f"{path} is over 10 MB")
        with open(path, "rb") as f:
            items.append((path, caption.strip(), clean(f.read(), path)))
    if not items:
        die("attach needs FILE=CAPTION")
    body = body_of(n)
    if section(body) and not replace and pictures(body)[1] not in (None, 'the "Screenshots" section has no picture'):
        print(f"note: {pictures(body)[1]}")
    head = run("gh", "api", f"repos/{REPO}/pulls/{n}", "--jq", ".head.sha")
    ref, remote = f"refs/pr-screenshots/{n}", f"https://github.com/{REPO}.git"
    old = run("git", "ls-remote", remote, ref).split("\t")[0]
    if old:
        run("git", "fetch", "-q", remote, old)
    entries = run("git", "ls-tree", old).split("\n") if old else []
    names = {e.split("\t")[1] for e in entries}
    text = ""
    with tempfile.TemporaryDirectory() as tmp:
        for path, caption, data in items:
            stem, ext = os.path.splitext(os.path.basename(path))
            stem = re.sub(r"[^A-Za-z0-9._-]+", "-", stem).strip("-.") or "picture"
            ext, i = ".gif" if data.startswith(b"GIF8") else ".png", 1
            name = stem + ext
            while name in names:
                i += 1
                name = f"{stem}-{i}{ext}"
            names.add(name)
            file = os.path.join(tmp, "blob")
            with open(file, "wb") as f:
                f.write(data)
            entries.append(f"100644 blob {run('git', 'hash-object', '-w', '--no-filters', file)}\t{name}")
            text += f"**{caption}**\n\n![{caption}](https://raw.githubusercontent.com/{REPO}/COMMIT/{name})\n\n"
    tree = run("git", "mktree", stdin=("\n".join(entries) + "\n").encode())
    who = {f"GIT_{r}_{k}": v for r in ("AUTHOR", "COMMITTER") for k, v in (("NAME", "aglose"), ("EMAIL", EMAIL))}
    commit = run("git", "-c", "commit.gpgsign=false", "commit-tree", tree, *(["-p", old] if old else []),
                 "-m", f"Screenshots of #{n}", env=who)
    # Without force: two attaching at once must not lose the first one's. The second is run again.
    run("git", "push", "-q", remote, f"{commit}:{ref}")
    text = text.replace("/COMMIT/", f"/{commit}/") + f"Taken at {head[:10]}."
    run("gh", "api", "-X", "PATCH", f"repos/{REPO}/pulls/{n}", "-F", "body=@-", "--silent",
        stdin=with_pictures(body, text, replace).encode())
    print(f"attached {len(items)} to https://github.com/{REPO}/pull/{n}")
    check(n)


def self_test():
    bad = 0

    def expect(ok, what):
        nonlocal bad
        bad += not ok
        print(f"[pr-screenshots] {'ok' if ok else 'FAIL'} {what}")

    raw = f"https://raw.githubusercontent.com/{REPO}/{'a' * 40}/x.png"
    own = "https://github.com/user-attachments/assets/0a1b2c3d-0000-4000-8000-000000000000"
    passes = lambda body: pictures(body)[1] is None
    expect(not passes(""), "an empty description fails")
    expect(not passes(f"![x]({raw})"), "a picture with no heading over it fails")
    expect(not passes("## Screenshots\n\nnone needed"), "a section with words only fails")
    expect(passes(f"What\n\n## Screenshots\n\n![x]({raw})\n"), "a raw link by commit passes")
    expect(passes(f'### screenshot\n<img width="10" alt="x" src="{own}" />'), "what dropping a picture writes passes")
    expect(passes(f"## Screenshots\n### Before\n![x]({own})"), "a picture under a smaller heading of the section passes")
    expect(not passes(f"## Screenshots\n\n## Verified\n![x]({raw})"), "a picture in the next section does not count")
    expect(not passes(f"## Screenshots\n<!-- ![x]({raw}) -->"), "one in a comment does not count")
    expect(not passes(f"## Screenshots\n```\n![x]({raw})\n```"), "one in a code block does not count")
    expect(not passes(f"## Screenshots\n`![x]({raw})`"), "one in code does not count")
    expect(not passes(f"```\n## Screenshots\n```\n![x]({raw})"), "a heading in a code block does not count")
    expect(not passes("## Screenshots\n![x](https://example.com/x.png)"), "one on another host fails")
    expect(not passes(f"## Screenshots\n![x](https://raw.githubusercontent.com/{REPO}/main/x.png)"), "one by branch fails")
    foot = "🤖 Generated with [Claude Code](https://claude.com/claude-code)"
    one = with_pictures(f"What\n\n{foot}\n", f"![x]({raw})", False)
    expect(passes(one) and one.startswith("What") and one.endswith(foot + "\n") and one.count("🤖") == 1,
           "a description without the section gets it, above the attribution")
    expect(with_pictures("", "x", False) == "## Screenshots\n\nx\n", "so does an empty one")
    two = with_pictures(f"What\n\n## Screenshots\n\n![x]({raw})\n\n{foot}", f"![y]({own})", False)
    expect(len(pictures(two)[0]) == 2 and two.count("🤖") == 1 and two.endswith(foot + "\n"), "more are added, and the attribution stays last")
    three = with_pictures(f"## Screenshots\n\n![x]({raw})\n\n## Verified\n\nyes", f"![y]({own})", True)
    expect(pictures(three)[0] == [own] and three.endswith("## Verified\n\nyes\n"), "--replace changes that section only")
    chunk = lambda k, d: struct.pack(">I", len(d)) + k + d + b"0000"
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", b"h") + chunk(b"tEXt", b"Author\0me") + chunk(b"IEND", b"")
    expect(b"Author" not in clean(png, "x") and clean(png, "x").endswith(b"IEND0000"), "a PNG's text is left out")
    sys.exit(1 if bad else 0)


def main():
    a = sys.argv[1:]
    if a == ["self-test"]:
        self_test()
    elif len(a) == 2 and a[0] == "check" and a[1].isdigit():
        check(a[1])
    elif len(a) >= 3 and a[0] == "attach" and a[1].isdigit():
        attach(a[1], a[2:])
    else:
        sys.exit(__doc__.strip())


main()
