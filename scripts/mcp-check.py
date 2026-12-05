#!/usr/bin/env python3
"""Checks the agent interface as an agent uses it: `Greenroom --mcp` on stdin/stdout, against the bundled test app.
Usage: scripts/mcp-check.py GREENROOM_EXECUTABLE APK [--sessions | --tools | --history | --restart]
--tools: the --sessions setup, then only the tools for the rest of Greenroom (more_tools), not the session tools.
--history: `changes` and `history` from stored maps, with no walk and no simulator (a temporary repository whose store is seeded
from MapFixtures' golden pair `mixed` by GREENROOM_CHECK_HISTORY_SEED; APK is not used).
--restart: one shim across the app's quitting, its files being replaced and its next start (also the end of --sessions).
--sessions: the agent tied to its worktree's session (a temporary git repository with two worktrees, a state folder
of its own), and the session tools: session, build (a stand-in recipe), changes (against the same build and against
a base that differs through crawl.py's --base-option), screenshot's screen, and the recording of the agent's session;
without it, the interface itself against the person's own state folder.
Starts Greenroom (its executable, in the background) if it is not running, and quits the copy it started."""
import fcntl, glob, hashlib, json, os, re, shutil, signal, subprocess, sys, tempfile, threading, time, urllib.parse, urllib.request, zipfile

exe, apk = sys.argv[1], sys.argv[2]
# The project of a Claude Code this is run from: every shim started here would be tied to it when its own folder is not (#234).
os.environ.pop("CLAUDE_PROJECT_DIR", None)


def remove(folder):
    """The engine's children can still be writing their cache for a moment after the app quit."""
    for _ in range(10):
        if subprocess.run(["rm", "-rf", folder], stderr=subprocess.DEVNULL).returncode == 0:
            return
        time.sleep(0.5)
    subprocess.run(["rm", "-rf", folder])

def sessions_mode():
    """Two worktrees of a temporary repository, each with the test app as its build; the repository is added to a
    fresh state folder (GREENROOM_STATE, GREENROOM_ADD_REPOSITORY); a shim is run from inside each worktree."""
    root = os.path.realpath(tempfile.mkdtemp(prefix="grmcp-", dir="/tmp"))   # short: the engine's sockets live under it
    repo, state_dir, other = root + "/repo", root + "/state", root + "/elsewhere"
    def git(*a, cwd=repo):
        subprocess.run(["/usr/bin/git", "-c", "user.name=Check", "-c", "user.email=check@example.invalid", "-c", "commit.gpgsign=false", *a],
                       cwd=cwd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    os.makedirs(repo); os.makedirs(other); os.makedirs(state_dir)
    open(repo + "/README.md", "w").write("hello\n")
    open(repo + "/.gitignore", "w").write("build/\n")
    git("init", "-q", "-b", "main"); git("add", "."); git("commit", "-q", "-m", "first")
    trees = {}
    for name in ("a", "b"):
        wt = f"{root}/wt-{name}"
        git("worktree", "add", "-q", "-b", "feat-" + name, wt)
        out = wt + "/app/build/outputs/apk/debug"
        os.makedirs(out)
        subprocess.run(["cp", apk, out + "/app-debug.apk"], check=True)
        os.makedirs(wt + "/app/src/deeper")
        trees[name] = wt
    # A second repository whose workspace has the recording switch off.
    repo2 = root + "/repo2"
    os.makedirs(repo2)
    open(repo2 + "/README.md", "w").write("hello\n")
    open(repo2 + "/.gitignore", "w").write("build/\n")
    git("init", "-q", "-b", "main", cwd=repo2); git("add", ".", cwd=repo2); git("commit", "-q", "-m", "first", cwd=repo2)
    os.makedirs(repo2 + "/app/build/outputs/apk/debug")
    subprocess.run(["cp", apk, repo2 + "/app/build/outputs/apk/debug/app-debug.apk"], check=True)
    # Two repositories nobody added: one with an app in it, one with none. An agent's call adds the first only.
    repo3, repo4 = root + "/repo3", root + "/repo4"
    for r in (repo3, repo4):
        os.makedirs(r)
        open(r + "/README.md", "w").write("hello\n")
        open(r + "/.gitignore", "w").write("build/\n")
        git("init", "-q", "-b", "main", cwd=r); git("add", ".", cwd=r); git("commit", "-q", "-m", "first", cwd=r)
    os.makedirs(repo3 + "/app/build/outputs/apk/debug")
    subprocess.run(["cp", apk, repo3 + "/app/build/outputs/apk/debug/app-debug.apk"], check=True)
    # Remotes whose default branch is not main, and what workspaces.json says of their clones from before that was looked for.
    origin, seed, fresh = root + "/origin.git", root + "/seed", root + "/fresh"
    git("init", "-q", "--bare", "-b", "master", origin, cwd=root)
    git("clone", "-q", origin, seed, cwd=root)
    open(seed + "/README.md", "w").write("hello\n")
    git("checkout", "-q", "-B", "master", cwd=seed); git("add", ".", cwd=seed); git("commit", "-q", "-m", "first", cwd=seed); git("push", "-q", "origin", "master", cwd=seed)
    bases = {"stored": ("origin/main", "origin/master"), "chosen": ("origin/release", "origin/release"), "noremote": ("origin/main", "origin/master"), "unset": ("origin/main", "origin/master")}
    for name in (*bases, "fresh"):
        git("clone", "-q", origin, f"{root}/{name}", cwd=root)
    git("remote", "remove", "origin", cwd=root + "/noremote")
    git("remote", "set-head", "origin", "-d", cwd=root + "/unset")
    # One whose origin/main is there stays on it, whatever the remote's default is.
    git("push", "-q", "origin", "master:main", cwd=seed)
    git("clone", "-q", origin, root + "/kept", cwd=root)
    bases["kept"] = ("origin/main", "origin/main")
    for r in (fresh, root + "/noremote"):
        os.makedirs(r + "/app/build/outputs/apk/debug")
        subprocess.run(["cp", apk, r + "/app/build/outputs/apk/debug/app-debug.apk"], check=True)
    # A repository whose every look at its changes takes seconds, first in the list: the sidebar's scan is slow, as with many worktrees.
    slow = root + "/slow"
    git("init", "-q", "-b", "main", slow, cwd=root)
    open(slow + "/.gitattributes", "w").write("slow.txt filter=slow\n")
    open(slow + "/slow.txt", "w").write("slow\n")
    git("config", "filter.slow.clean", "cat", cwd=slow); git("add", ".", cwd=slow); git("commit", "-q", "-m", "first", cwd=slow)
    git("config", "filter.slow.clean", "sleep 6; cat", cwd=slow)
    os.utime(slow + "/slow.txt", (1, 1))   # git has to read it again, through the filter
    os.makedirs(state_dir + "/sessions")
    json.dump([{"root": f"file://{slow}/", "baseRef": "main", "keepMain": False}]
              + [{"root": f"file://{root}/{name}/", "baseRef": was, "keepMain": False} for name, (was, _) in bases.items()], open(state_dir + "/sessions/workspaces.json", "w"))
    def variant(name):
        """The test APK with one more file in it: another build (another key) that runs the same."""
        dst = f"{root}/{name}.apk"
        shutil.copy(apk, dst)
        with zipfile.ZipFile(dst, "a") as z:
            z.writestr(f"assets/greenroom-check-{name}.txt", name)
        return dst
    built_apk, base_apk = variant("built"), variant("base")
    def key_of(path):
        return hashlib.sha256(open(path, "rb").read()).hexdigest()[:16]
    # The stand-in recipe, the workspace's `local` one: records its environment, copies a build, or fails on request.
    recipe = root + "/recipe.sh"
    open(recipe, "w").write(f"""#!/bin/sh
env | grep '^GREENROOM_' | sort > "{root}/recipe-env.txt"
if [ -f "{root}/recipe-fail" ]; then echo "> Task :app:compileDebugKotlin FAILED"; echo "e: Foo.kt: error: unresolved reference: boom"; exit 1; fi
if [ -f "{root}/recipe-sleep" ]; then sleep 8; fi
cp "{built_apk}" "$GREENROOM_OUT"
""")
    os.chmod(recipe, 0o755)
    env = dict(os.environ, GREENROOM_STATE=state_dir, GREENROOM_ADD_REPOSITORY=repo + "\n" + repo2, GREENROOM_CHECK_FEEDS="1",
               GREENROOM_CHECK_RECIPE=recipe, GREENROOM_CHECK_AUTO="off", GREENROOM_CHECK_ADOPT="1", GREENROOM_CHECK_AGENT_IDLE="3", GREENROOM_CHECK_RECORD_OFF=repo2,
               GREENROOM_CHECK_CRAWL_START="apksim://slot", GREENROOM_CHECK_CRAWL_DEPTH="1", GREENROOM_CHECK_CRAWL_SECONDS="40",
               GREENROOM_CHECK_BASE_OPTION="--setting global:apksim_slot_seed=base")
    app_log = open(root + "/app.log", "w")
    app = subprocess.Popen([exe, "--background", "--agent-check"], stdout=app_log, stderr=subprocess.STDOUT, env=env)
    failures, shims = [], []
    def expect(what, ok, got=""):
        verbose = os.environ.get("MCP_CHECK_VERBOSE") and got   # every answer, to read what an agent reads
        print(("ok   " if ok else "FAIL ") + what + ("" if ok and not verbose else "\n     got: " + str(got)[:1500 if verbose else 400].replace("\n", "\n          ")))
        if not ok:
            failures.append(what)
    class Shim:
        def __init__(self, cwd, more_env=None):
            self.p = subprocess.Popen([exe, "--mcp", "--agent-check"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1, cwd=cwd,
                                      env=dict(env, **(more_env or {})))
            self.n = 0
            shims.append(self)
            self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "mcp-check", "version": "1"}})
        def rpc(self, method, params=None):
            self.n += 1
            self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params or {}}) + "\n")
            self.p.stdin.flush()
            line = self.p.stdout.readline()
            if not line:
                raise SystemExit("mcp-check: the shim closed its output")
            return json.loads(line)
        def call(self, tool, **args):
            r = self.rpc("tools/call", {"name": tool, "arguments": args}).get("result", {})
            return "\n".join(c["text"] for c in r.get("content", []) if c["type"] == "text"), bool(r.get("isError"))
    def slot(path):
        path = path[len("/private"):] if path.startswith(("/private/tmp", "/private/var", "/private/etc")) else path   # as Foundation resolves it
        return "gr" + hashlib.sha256(path.encode()).hexdigest()[:8]
    def feeds():
        try:
            return json.load(open(state_dir + "/agent-feeds-check.json"))
        except Exception:
            return {}
    def wait(cond, seconds=30):
        end = time.time() + seconds
        while time.time() < end:
            v = cond()
            if v:
                return v
            time.sleep(0.2)
        return None
    try:
        agent = state_dir + "/agent.json"
        def up():
            try:
                os.kill(json.load(open(agent))["pid"], 0); return True
            except Exception:
                return False
        if not wait(up, 60):
            sys.exit("mcp-check: Greenroom did not start its agent endpoint within 60 s\n" + open(root + "/app.log", errors="replace").read()[-2000:])
        # Before the first scan is over: the base that is not there is put right, whatever the scan still waits for.
        began = time.time()
        t, err = Shim(other).call("workspace", repo="stored")
        expect("a stored base that is not there is put right while the repositories are still scanned", not err and "base_ref = origin/master\n" in t, f"after {time.time() - began:.1f} s: {t}")
        git("config", "filter.slow.clean", "cat", cwd=slow)
        a, b, sub, away = Shim(trees["a"]), Shim(trees["b"]), Shim(trees["a"] + "/app/src/deeper"), Shim(other)
        # The repository is added by the app at launch, and its rows are read from git a moment later.
        t, err = "", True
        end = time.time() + 60
        while time.time() < end:
            t, err = a.call("launch")
            if not err or "not a worktree" not in t:
                break
            time.sleep(0.5)
        expect("launch without apk in a worktree starts that worktree's simulator", not err and "launched app-debug.apk for feat-a" in t, t)
        sims, _ = a.call("simulators")
        expect("simulators lists it with its session's branch and data slot",
               "(session feat-a)" in sims and f"--data-slots {slot(trees['a'])}" in sims, sims)
        expect("... with what the person sees it as (its branch, the commit apart), and its worktree",
               re.search(r' \| shown as "feat-a" \| commit [0-9a-f]{7} \| worktree \S*' + re.escape(os.path.basename(trees["a"])) + "$", sims, re.M) is not None, sims)
        t, err = b.call("launch")
        expect("the other worktree gets a simulator of its own", not err and "for feat-b" in t, t)
        sims, _ = b.call("simulators")
        expect("with its own data slot", f"--data-slots {slot(trees['b'])}" in sims and slot(trees["a"]) != slot(trees["b"]), sims)
        t, err = a.call("tap", sim=next((l.split()[0] for l in sims.split("\n") if "feat-a" in l), "s1"), text="Add")
        expect("an action reaches the simulator that was named", not err and "FAB clicks" in t, t)
        t, err = sub.call("launch")
        expect("a subfolder of a worktree is tied to that worktree (its simulator is selected, not started twice)",
               not err and "for feat-a" in t or "the session's running simulator" in t, t)
        expect("... and says it was already running", "already running" in t, t)
        t, err = away.call("launch")
        expect("a folder outside every added worktree gets the clear failure",
               err and t == "this folder is not a worktree of a repository added to Greenroom: pass apk", t)
        t, err = away.call("launch", apk=apk, fresh=True)
        expect("... and still works with an apk", not err and "launched" in t and "for feat" not in t, t)
        sims, _ = away.call("simulators")
        expect("its simulator belongs to no session", any("(session" not in l and "s3" in l.split()[0:1] for l in sims.split("\n") if l.startswith("s")) , sims)
        # Data: a marker in a session's slot folder must survive a fresh launch and a replacement.
        marker = "mcp-check-marker"
        def slot_dirs(sl):
            return [d for d in glob.glob(state_dir + f"/engine/cache/data/*/{sl}-*") if not d.endswith(".device") and os.path.isdir(d)]
        def has_marker(sl):
            return any(os.path.exists(d + "/" + marker) for d in slot_dirs(sl))
        for who in "ab":
            wait(lambda: slot_dirs(slot(trees[who])), 30)
            for d in slot_dirs(slot(trees[who])):
                open(d + "/" + marker, "w").write("kept")
        expect("a marker is written in each session's data", has_marker(slot(trees["a"])) and has_marker(slot(trees["b"])), str(glob.glob(state_dir + "/engine/cache/data/*/*")))
        t, err = a.call("launch", fresh=True)
        expect("fresh inside a session runs beside it on a separate slot, and says so", not err and "separate slot" in t and "untouched" in t, t)
        sims, _ = a.call("simulators")
        expect("... marked as the session's, the session's own simulator still on its slot",
               sims.count("(session feat-a)") == 2 and sims.count(f"--data-slots {slot(trees['a'])} ") == 1 and "--fresh" in sims, sims)
        expect("... and the session's data is still there", has_marker(slot(trees["a"])))
        own = trees["b"] + "/app/build/outputs/apk/debug/app-debug.apk"
        before = len(slot_dirs(slot(trees["b"])))
        t, err = b.call("launch", apk=own)
        expect("the session's own build given as apk replaces its simulator", not err and "replaced the session's running simulator" in t, t)
        sims, _ = b.call("simulators")
        expect("... on the session's slot, once", sims.count(f"--data-slots {slot(trees['b'])} ") == 1 and sims.count("(session feat-b)") == 1, sims)
        expect("... with its data kept, in the same slot folder (no empty second slot)", has_marker(slot(trees["b"])) and len(slot_dirs(slot(trees["b"]))) == before,
               f"{before} folders before, {len(slot_dirs(slot(trees['b'])))} after")
        t, err = b.call("launch", apk=apk)
        sims, _ = b.call("simulators")
        expect("another APK from the worktree starts a separate simulator and leaves the session's alone",
               not err and "replaced" not in t and sims.count(f"--data-slots {slot(trees['b'])} ") == 1 and has_marker(slot(trees["b"])), t + "\n" + sims)
        # A request with no headers: what an older shim sends.
        info = json.load(open(agent))
        def raw(name, **args):
            req = urllib.request.Request(f"http://127.0.0.1:{info['port']}/mcp", method="POST",
                data=json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args}}).encode(),
                headers={"Authorization": "Bearer " + info["token"], "Content-Type": "application/json"})
            r = json.load(urllib.request.urlopen(req, timeout=200))["result"]
            return "\n".join(c["text"] for c in r["content"] if c["type"] == "text"), bool(r.get("isError"))
        t, err = raw("simulators")
        expect("a request with no headers works as before", not err and "app-debug.apk" in t, t)
        t, err = raw("launch")
        expect("... and has no session to launch for", err and "pass apk" in t, t)
        t, err = raw("launch", apk=apk, fresh=True)
        expect("... and launches an apk", not err and "launched" in t and "for feat" not in t, t)
        # The feeds, one per session.
        feeds_seen = wait(lambda: (lambda f: f if sum(len(v) for v in f.values()) >= 12 else None)(feeds()), 10) or feeds()
        by = {}
        for key, entries in feeds_seen.items():
            by[key] = entries
        feed_a = [e for k, v in by.items() for e in v if e["label"] == "feat-a"]
        feed_b = [e for k, v in by.items() for e in v if e["label"] == "feat-b"]
        none = by.get("", [])
        expect("each session has its own feed, and entries say which", len(by) == 3 and len(feed_a) >= 3 and len(feed_b) >= 3 and {e["label"] for e in feed_a} == {"feat-a"}, json.dumps(by)[:600])
        expect("feat-a's feed has its subfolder shim's call, feat-b's has none of a's",
               sum(e["tool"] == "launch" for e in feed_a) == 3 and sum(e["tool"] == "launch" for e in feed_b) == 3 and not any(e["tool"] == "tap" for e in feed_b), json.dumps(by)[:600])
        expect("calls from no session are a feed of their own", len(none) >= 4 and all(e["label"] == "" for e in none), json.dumps(none)[:400])
        if "--tools" not in sys.argv:
            session_tools(a, b, away, trees, repo2, state_dir, root, recipe, built_apk, base_apk, key_of, apk, slot, wait, expect, Shim, up)
        more_tools(a, away, trees, state_dir, apk, expect)
        checkpoints(a, away, trees, state_dir, root, apk, base_apk, slot, wait, expect)
        worktree_argument(repo, trees, root, key_of, built_apk, state_dir, apk, other, git, feeds, wait, expect, Shim)
        lost_folder(repo, root, other, git, wait, expect, Shim)
        command_line(exe, env, a, trees, other, root, state_dir, apk, expect, wait)
        review_loop(exe, env, a, b, trees, other, state_dir, expect, wait, Shim)
        adoption(repo3, repo4, state_dir, Shim, expect)
        default_base(fresh, bases, Shim, wait, expect)
        default_profile(repo, root, state_dir, apk, git, wait, expect, Shim)
        own_word(trees, apk, root, wait, expect, Shim)
        if "--tools" not in sys.argv:
            restarts(expect)
    finally:
        for s in shims:
            try:
                s.p.stdin.close(); s.p.wait(timeout=10)
            except Exception:
                s.p.kill()
        app.terminate()
        try:
            app.wait(timeout=20)
        except subprocess.TimeoutExpired:
            app.kill()
        if failures:
            print("the app's output:\n" + open(root + "/app.log", errors="replace").read()[-3000:])
        remove(root)
    print(f"mcp-check --sessions: {len(failures)} failed" if failures else "mcp-check --sessions: all passed")
    sys.exit(1 if failures else 0)

def own_word(trees, apk, root, wait, expect, Shim):
    """The agent's word on a criterion, given while the only simulator that runs is another session's, then one of no session
    (issue 171): it needs neither, and is not taken to be of the other's. Last, as it closes every simulator."""
    # (A folder no call has been made from: what the others named as worktree is not this connection's.)
    os.makedirs(trees["a"] + "/own-word", exist_ok=True)
    mine, theirs = Shim(trees["a"] + "/own-word"), Shim(trees["b"])
    def running():
        return [l.split()[0] for l in mine.call("simulators")[0].split("\n") if re.match(r"s\d+ ", l) and "ended" not in l]
    for s in running():
        mine.call("close", sim=s)
    expect("every simulator is closed", wait(lambda: not running(), 60), mine.call("simulators")[0])
    mine.call("spec", title="Mine", criteria=["One", "Two", "Three"])
    theirs.call("spec", title="Theirs", criteria=["Uno", "Dos", "Tres"])
    t, err = theirs.call("launch")
    expect("only another session's simulator runs", not err and len(running()) == 1 and "(session feat-b)" in mine.call("simulators")[0], t)
    t, err = mine.call("check", criterion="1", passed=True, note="read the code")
    expect("the agent's word with no sim is the calling session's", not err and t.startswith("PASS | no simulator | the agent's word: read the code\ncriterion 1 passed: One\nnot checked yet: 2, 3"), t)
    t, err = Shim(trees["b"] + "/app").call("check", criterion="2", passed=True, note="read it", worktree=trees["a"])
    expect("... or the named worktree's", not err and t.startswith("PASS | no simulator | the agent's word: read it\ncriterion 2 passed: Two\nnot checked yet: 3"), t)
    t, _ = theirs.call("spec")
    expect("... and ticks nothing of the one whose simulator runs", "1. [ ] Uno" in t and "2. [ ] Dos" in t, t)
    t, _ = mine.call("spec")
    expect("... and says nothing of what that runs", "1. [passed] One" in t and "2. [passed] Two" in t, t)
    t, err = theirs.call("check", criterion="3", passed=True)
    expect("... whose own agent's word is seen on it", not err and t.startswith("PASS | ") and "no simulator" not in t and "criterion 3 passed: Tres" in t, t)
    for s in running():
        mine.call("close", sim=s)
    wait(lambda: not running(), 60)
    other = root + "/word.apk"
    shutil.copy(apk, other)
    mine.call("launch", apk=other)
    t, err = mine.call("check", criterion="3", passed=True)
    expect("an APK of no session that alone runs is what it was seen on", not err and "criterion 3 passed: Three" in t and "on word.apk, beside the session" in t, t)
    for s in running():
        mine.call("close", sim=s)

def adoption(repo3, repo4, state_dir, Shim, expect):
    """A repository adds itself (docs/AGENT-FIRST-SPEC.md): the first call from a worktree with an Android app in it adds
    its repository, so the agent brings the work. Not while agents are paused, and not a repository with no app in it."""
    stranger, plain = Shim(repo3), Shim(repo4)
    open(state_dir + "/agent-paused-check", "w").write("1")
    try:
        t, err = stranger.call("session")
        expect("paused: a call from a repository nobody added does not add it, and says why",
               err and "agents are paused, so repo3 was not added" in t, t)
    finally:
        os.remove(state_dir + "/agent-paused-check")
    t, err = stranger.call("session")
    expect("a call from a repository with an app in it adds the repository: the agent brings the work", not err and "main" in t, t)
    t, _ = stranger.call("sessions")
    expect("... and its session is listed", "repo3" in t, t)
    t, _ = stranger.call("workspace")
    expect("... its base branch is not fetched and built by itself", "keep_main = off" in t, t)
    t, err = stranger.call("launch")
    expect("... and launch without apk starts the worktree's build", not err and "launched app-debug.apk" in t, t)
    stranger.call("close")
    t, err = plain.call("session")
    expect("a repository with no Android app in it is not added, and the answer says why",
           err and "no Android app was found in repo4" in t, t)
    t, err = plain.call("launch")
    expect("... launch says the same, and still takes an apk",
           err and "no Android app was found in repo4" in t and t.endswith(": pass apk"), t)
    t, _ = plain.call("sessions")
    expect("... and it is not among the repositories", "repo4" not in t, t)


def worktree_argument(repo, trees, root, key_of, built_apk, state_dir, apk, other, git, feeds, wait, expect, Shim):
    """`worktree` on the session tools: an agent started in one checkout works in another, made after it started. For that
    call alone (subagents share a shim), and only a worktree of the repository it was started in."""
    deep = repo + "/.claude/worktrees/deep"
    git("worktree", "add", "-q", "-b", "feat-deep", deep)
    shim = Shim(repo)
    props = {t["name"]: t["inputSchema"]["properties"] for t in shim.rpc("tools/list")["result"]["tools"]}
    missing = {"launch", "launch_settings", "session", "build", "link_apk", "changes", "history", "screenshot", "check", "spec", "review", "feedback",
               "evidence", "tests", "matrix", "agent_activity", "sequence"} - {n for n, p in props.items() if "worktree" in p}
    expect("the session tools take worktree", not missing, missing)
    t, err = shim.call("session")
    expect("a call that names none is the starting checkout's", not err and t.startswith("main "), t)
    t, err = shim.call("session", worktree=deep)
    expect("session with worktree is that worktree's, though it was made after the app last looked", not err and t.startswith("feat-deep "), t)
    t, err = shim.call("session")
    expect("... for that call alone", not err and t.startswith("main "), t)
    t, err = shim.call("session", worktree=".claude/worktrees/deep")
    expect("a relative path is from the agent's own folder", not err and t.startswith("feat-deep "), t)
    t, err = shim.call("spec", worktree=deep, title="Deep work", criteria=["It counts"])
    expect("spec declares that worktree's task", not err and "Deep work" in t, t)
    t, _ = shim.call("spec")
    expect("... and not the starting checkout's", "Deep work" not in t, t)
    t, _ = shim.call("spec", worktree=deep)
    expect("... where it is found again", "Deep work" in t, t)
    t, err = shim.call("build", worktree=deep)
    expect("build builds that worktree", not err and "built " + key_of(built_apk) in t, t)
    said = open(root + "/recipe-env.txt").read()
    expect("... in its folder", "/.claude/worktrees/deep" in said, said)
    t, err = shim.call("launch", worktree=deep)
    expect("launch starts its simulator", not err and "for feat-deep" in t, t)
    sim = (re.match(r"(s\d+)", t) or [None, "s0"])[1]
    t, err = shim.call("check", sim=sim, visible=["FAB clicks"], criterion="1")
    expect("a check on its simulator ticks its criterion", t.startswith("PASS") and "criterion 1 passed: It counts" in t, t)
    sims, _ = shim.call("simulators")
    sim_b = next((l.split()[0] for l in sims.split("\n") if "(session feat-b)" in l and "--fresh" not in l), None)
    if sim_b:
        t, err = shim.call("check", sim=sim_b, visible=["FAB clicks"], criterion="1", worktree=deep)
        expect("... a check on another session's simulator does not, and says so", "is feat-b's, not feat-deep's, so nothing was ticked" in t, t)
    else:
        expect("feat-b's simulator still runs", False, sims)
    # An APK launched beside the session (issue 162): texts tick as the agent's word does, and it is said what they were seen on.
    ci = root + "/ci.apk"
    shutil.copy(apk, ci)
    t, err = shim.call("launch", apk=ci, worktree=deep)
    sim_ci = (re.match(r"(s\d+)", t) or [None, "s0"])[1]
    expect("an APK from elsewhere runs beside the session", not err and "launched ci.apk" in t and "for feat-deep" not in t, t)
    t, err = shim.call("check", sim=sim_ci, visible=["FAB clicks"], criterion="1", worktree=deep)
    expect("check with worktree on it ticks, and says what on", t.startswith("PASS") and "criterion 1 passed" in t and "on ci.apk, beside the session" in t, t)
    t, _ = shim.call("spec", worktree=deep)
    expect("... as does spec", "1. [passed on ci.apk, beside the session] It counts" in t, t)
    t, err = shim.call("check", sim=sim_ci, criterion="1", passed=True, note="it looks right", worktree=deep)
    expect("... the agent's word there says it too", "criterion 1 passed" in t and "on ci.apk, beside the session" in t, t)
    shim.call("close", sim=sim_ci)
    t, err = shim.call("check", visible=["FAB clicks"], criterion="1", worktree=deep)
    expect("check with worktree and no sim looks at that worktree's simulator, of the several that run", t.startswith("PASS") and "criterion 1 passed" in t, t)
    t, err = shim.call("sequence", worktree=deep, steps=[{"tool": "check", "visible": ["FAB clicks"], "criterion": "1"}])
    expect("a sequence with worktree runs on it too", not err and t.startswith(sim + " sequence: all 1 step ran") and "criterion 1 passed" in t, t)
    t, err = shim.call("sequence", worktree=deep, steps=[{"tool": "check", "visible": ["FAB clicks"], "worktree": repo}])
    expect("... and its steps name none of their own", err and "a step takes no worktree" in t, t)
    t, err = shim.call("screenshot", worktree=repo)
    expect("... and with none running says so, rather than show another's", err and "main has no simulator running" in t, t)
    t, err = shim.call("check", worktree=repo, criterion="1", passed=True, note="read the code")
    expect("... while the agent's word needs none", not err and t.startswith("PASS | no simulator | the agent's word: read the code") and "this session has no spec yet" in t, t)
    t, err = shim.call("screenshot", worktree=deep, screen="nonesuch")
    expect("a stored picture is asked of the named worktree", err and "feat-deep" in t, t)
    t, err = shim.call("matrix", worktree=repo)
    expect("matrix does not take another worktree's app for one with no build", err and "needs apk" in t, t)
    t, err = shim.call("check", sim=sim, criterion="1", passed=False, note="look", worktree=trees["b"])
    expect("the agent's word is the named worktree's", "this session has no spec yet" in t, t)
    shim.call("tap", sim=sim, text="Add")
    key = wait(lambda: next((k for k, v in feeds().items() if any(e["label"] == "feat-deep" and e["tool"] == "tap" for e in v)), None), 10)
    expect("driving its simulator, with no worktree named, is that session's call", key is not None, json.dumps(feeds())[-600:])
    t, _ = shim.call("agent_activity", worktree=deep)
    expect("agent_activity has its calls", "tap" in t and "spec" in t, t)
    peer = Shim(trees["a"])
    peer.call("screen", sim=sim)
    expect("... an agent that never named it stays its own session's", not wait(lambda: any(e["label"] == "feat-deep" and e["tool"] == "screen" for v in feeds().values() for e in v), 2), json.dumps(feeds())[-600:])
    # What is not a worktree of the agent's repository is refused, whatever the tool.
    t, err = shim.call("session", worktree=deep.replace("/worktrees/", "/WORKTREES/"))
    expect("the path in another letter case is the same folder", not err and t.startswith("feat-deep ") or "there is no folder" in t, t)   # (a case-sensitive disk has no such folder)
    t, err = shim.call("session", worktree=root + "/repo2")
    expect("another repository is refused, plainly", err and "is not a worktree of repo, the repository the agent was started in" in t, t)
    t, err = shim.call("launch", worktree=other, apk=apk)
    expect("a folder outside every repository is refused", err and "is not a worktree of repo" in t, t)
    t, err = shim.call("session", worktree=root + "/nowhere")
    expect("a folder that is not there is refused", err and "there is no folder" in t, t)
    os.makedirs(repo + "/.claude/worktrees/left")
    t, err = shim.call("session", worktree=repo + "/.claude/worktrees/left")
    expect("what is left of a removed worktree is not the checkout around it", err and "is a folder inside the worktree" in t, t)
    t, err = Shim(other).call("session", worktree=deep)
    expect("an agent started in no repository cannot name one", err and "it was not started in one" in t, t)
    open(state_dir + "/agent-paused-check", "w").write("1")
    try:
        t, err = shim.call("build", worktree=deep)
        expect("paused: worktree is no way round it", err and "paused the agent" in t, t)
    finally:
        os.remove(state_dir + "/agent-paused-check")
    t, err = shim.call("review", worktree=deep, timeout_s=10)
    expect("review asks for that worktree's, and says how its answer is heard", "still waiting" in t and "feedback with worktree" in t, t)
    t, _ = shim.call("session")
    expect("... not the starting checkout's", "review:" not in t, t)
    t, _ = shim.call("session", worktree=deep)
    expect("... whose session says so", "review: waiting for the person" in t, t)
    shim.call("close", sim=sim)


def lost_folder(repo, root, other, git, wait, expect, Shim):
    """A shim that outlives its folder, or is started again elsewhere, keeps its agent's worktree (issue 234): every call
    of one that had worked for an hour said the agent was in no worktree, while the command from the same folder worked."""
    again, deep = repo + "/.claude/worktrees/again", repo + "/.claude/worktrees/deep"
    git("worktree", "add", "-q", "-b", "feat-again", again)
    shim = Shim(again)
    t = wait(lambda: (lambda t: t if t.startswith("feat-again ") else None)(shim.call("session")[0]), 30)
    expect("a shim in a new worktree is tied to it", t is not None, shim.call("session")[0])
    # Removed and made again at the same path: the process is left in a folder it can no longer read.
    git("worktree", "remove", "--force", again)
    git("worktree", "add", "-q", again, "feat-again")
    t = wait(lambda: (lambda t: t if t.startswith("feat-again ") else None)(shim.call("session")[0]), 30)
    expect("... still, when its folder was removed and made again under it", t is not None, shim.call("session")[0])
    t, err = shim.call("spec", worktree=deep)
    expect("... and may still name another worktree of its repository", not err and "Deep work" in t, t)
    # Started again in a folder of no repository, as Claude Code does in the folder its own process is in by then.
    moved = Shim(other, {"CLAUDE_PROJECT_DIR": again})
    t, err = moved.call("session")
    expect("a shim in no repository is tied to the project its harness names", not err and t.startswith("feat-again "), t)
    t, err = moved.call("session", worktree=deep)
    expect("... and may name another worktree of that project's repository", not err and t.startswith("feat-deep "), t)
    t, err = moved.call("session", worktree="../deep")
    expect("... a relative one from the project", not err and t.startswith("feat-deep "), t)
    plain = root + "/plain-lost"
    os.makedirs(plain)
    git("init", "-q", "-b", "main", cwd=plain); open(plain + "/README", "w").write("no app\n"); git("add", ".", cwd=plain); git("commit", "-q", "-m", "first", cwd=plain)
    t, err = Shim(plain, {"CLAUDE_PROJECT_DIR": again}).call("session")
    expect("... also from a repository that has no session", not err and t.startswith("feat-again "), t)
    t, err = Shim(other, {"CLAUDE_PROJECT_DIR": root + "/nowhere"}).call("session")
    expect("a project that is not there is no help", err and t.startswith("this folder is not a worktree of a repository added to Greenroom"), t)
    os.makedirs(again + "/sub", exist_ok=True)
    t, err = Shim(again + "/sub", {"CLAUDE_PROJECT_DIR": deep}).call("session")
    expect("the shim's own worktree comes before the project", not err and t.startswith("feat-again "), t)
    # Its folder gone for good: the answer says so, and how to reconnect.
    gone = root + "/gone"
    os.makedirs(gone)
    lost = Shim(gone)
    os.rmdir(gone)
    t, err = lost.call("session")
    expect("a shim whose folder is gone says so, and how to reconnect", err and f"{gone}, is not there any more" in t and "/mcp" in t, t)
    t, err = lost.call("session", worktree=deep)
    expect("... as does a call that names a worktree", err and "it was not started in one" in t and "/mcp" in t, t)
    git("worktree", "remove", "--force", again)


def default_base(fresh, bases, Shim, wait, expect):
    """The base of a repository whose default branch is not main: found when it is added, and put right in one stored
    before that was looked for. A base that is there, or that somebody chose, stays."""
    for name, (was, want) in bases.items():
        shim = Shim(os.path.dirname(fresh) + "/" + name)
        t = wait(lambda: (lambda r: r if f"base_ref = {want}" in r else None)(shim.call("workspace")[0]), 30) or shim.call("workspace")[0]
        expect(f"{name}: a stored base {was} is {want}", f"base_ref = {want}" in t, t)
    for name, note in (("kept", "the remote's default branch is origin/master"), ("chosen", "there is no such branch or commit here; the default branch is origin/master")):
        for tool, line in (("workspace", "base_ref = "), ("session", "base: ")):
            t, err = Shim(os.path.dirname(fresh) + "/" + name).call(tool)
            expect(f"{name}: {tool} says what is odd about its base", not err and f"\n{line}{bases[name][1]} ({note}" in t and "workspace base_ref changes it)" in t, t)
    t, err = Shim(os.path.dirname(fresh) + "/stored").call("workspace", setting="base_ref", value="origin/main")
    expect("stored: an origin/main that is not there cannot be chosen", err and "there is no origin/main here: the default branch is origin/master" in t, t)
    t, _ = Shim(os.path.dirname(fresh) + "/stored").call("workspace")
    expect("... and nothing of a base that is the remote's default branch", "base_ref = origin/master\n" in t, t)
    t, err = Shim(os.path.dirname(fresh) + "/noremote").call("session")
    expect("with no remote the local branch is the base", not err and "\nbase: master" in t, t)
    t, err = Shim(os.path.dirname(fresh) + "/noremote").call("changes")
    expect("... which changes compares with", "Could not find where" not in t and ("Nothing was started" in t or "against" in t), t)
    t, err = Shim(fresh).call("session")
    expect("a repository that is added takes the remote's default branch", not err and "\nbase: origin/master" in t, t)
    t, err = Shim(fresh).call("changes")
    expect("... which changes compares with", "Could not find where" not in t and ("Nothing was started" in t or "against" in t), t)


def default_profile(repo, root, state_dir, apk, git, wait, expect, Shim):
    """A repository's default launch profile: what its sessions' simulators start with, the one that starts by itself when
    the build it waited for lands included; under a call's own options; off when none is named, and no launch's failure."""
    wt = root + "/wt-profile"
    git("worktree", "add", "-q", "-b", "feat-profile", wt)
    shim = Shim(wt)
    t, err = shim.call("launch_settings")
    expect("a repository has no default profile", not err and "\ndefault profile: none" in t, t)
    for given, why in (("nonesuch", "no launch profile called nonesuch"), (7, "default_profile is a launch profile's name")):
        t, err = shim.call("launch_settings", default_profile=given, options="--timezone Europe/Berlin")
        expect(f"default_profile {given!r} is refused", err and why in t, t)
    t, _ = shim.call("launch_settings")
    expect("... and nothing is changed by the call", "options: none" in t, t)
    shim.call("launch_settings", profile="server", options="--locale de-DE --font-scale 1.3")
    t, err = shim.call("launch_settings", profile="server", default_profile="server")
    expect("... nor together with profile", err and "give it without profile" in t, t)
    open(state_dir + "/agent-paused-check", "w").write("1")
    try:
        t, err = shim.call("launch_settings", default_profile="server")
        expect("paused: the default is not changed", err and "paused" in t, t)
    finally:
        os.remove(state_dir + "/agent-paused-check")
    t, err = Shim(root + "/elsewhere").call("launch_settings", default_profile="server")
    expect("a folder of no repository has no default", err and "not a worktree" in t, t)
    shim.call("launch_settings", options="--appearance dark --locale fr-FR")
    t, err = shim.call("launch_settings", default_profile="server")
    expect("launch_settings names the default profile", not err and "\ndefault profile: server\n" in t and "options: --appearance dark --locale fr-FR" in t
           and "added to each launch: --appearance dark --locale de-DE --font-scale 1.3" in t, t)
    t, _ = shim.call("session")
    expect("... session says it", "options --appearance dark --locale fr-FR, default profile server (launch_settings" in t, t)
    t, _ = shim.call("workspace")
    expect("... and workspace", "default launch profile = server" in t, t)
    stored = json.load(open(state_dir + "/sessions/workspaces.json"))
    expect("... kept with the repository", [w["root"].rstrip("/").rsplit("/", 1)[-1] for w in stored if w.get("launchProfile") == "server"] == ["repo"], str(stored)[:600])
    def sim(branch="feat-profile"):
        sims, _ = shim.call("simulators")
        return next((l for l in sims.split("\n") if f"(session {branch})" in l), "")
    # Opened before it has a build: its simulator starts by itself when the build lands.
    open(root + "/recipe-sleep", "w").write("x")
    try:
        shim.call("session_action", action="open")
        mine = wait(lambda: (lambda l: l if "running" in l else None)(sim()), 60) or sim()
    finally:
        os.remove(root + "/recipe-sleep")
    expect("a session's simulator started by the build it waited for has the repository's options, then the profile's", "--appearance dark" in mine
           and "--locale de-DE" in mine and "fr-FR" not in mine and "--font-scale 1.3" in mine, mine)
    t, err = shim.call("launch", fresh=True, font_scale=1.1)
    sims, _ = shim.call("simulators")
    mine = next((l for l in sims.split("\n") if l.startswith(t.split(" ")[0] + " ")), "")
    expect("a call's own options come after the default's, and the answer names it", not err and "| default profile server" in t and "--locale de-DE" in mine
           and "--font-scale 1.1" in mine and "--font-scale 1.3" not in mine, t[:300] + "\n" + mine)
    shim.call("close", sim=t.split(" ")[0])
    shim.call("launch_settings", profile="other", options="--locale it-IT")
    t, err = shim.call("launch", fresh=True, profile="other")
    sims, _ = shim.call("simulators")
    mine = next((l for l in sims.split("\n") if l.startswith(t.split(" ")[0] + " ")), "")
    expect("... so does a call's own profile", not err and "| default profile server | profile other" in t and "--locale it-IT" in mine and "de-DE" not in mine and "--font-scale 1.3" in mine, t[:300] + "\n" + mine)
    shim.call("close", sim=t.split(" ")[0])
    t, err = shim.call("launch", apk=apk)
    sims, _ = shim.call("simulators")
    mine = next((l for l in sims.split("\n") if l.startswith(t.split(" ")[0] + " ")), "")
    expect("another app's APK does not start with it", not err and "default profile" not in t and "de-DE" not in mine, t[:300] + "\n" + mine)
    shim.call("close", sim=t.split(" ")[0])
    # A profile somebody wrote --fresh into: the session's data is not emptied by it.
    saved = json.load(open(state_dir + "/launch-profiles.json"))
    saved["server"] += ["--fresh"]
    json.dump(saved, open(state_dir + "/launch-profiles.json", "w"))
    shim.call("session_action", action="close")
    t, err = shim.call("launch")
    mine = sim()
    expect("a default profile never starts a session's simulator fresh", not err and "default profile server" in t and "--locale de-DE" in mine and "--fresh" not in mine, t[:300] + "\n" + mine)
    # Removed: the launch goes on without it, and says so.
    t, err = shim.call("launch_settings", profile="server", remove=True)
    expect("removing a default profile says whose it was", not err and "it was the default of repo" in t, t)
    t, _ = shim.call("session")
    expect("... session says it is gone", "default profile server (server is not saved any more: launches go without it)" in t, t)
    shim.call("session_action", action="close")
    t, err = shim.call("launch")
    mine = sim()
    expect("... and a launch goes without it, and says so", not err and "started without the repository's default launch profile: server is not saved any more" in t
           and "--locale fr-FR" in mine and "de-DE" not in mine, t[:400] + "\n" + mine)
    t, err = shim.call("launch_settings", default_profile="", options="")
    expect("the default is cleared", not err and "\ndefault profile: none" in t, t)
    shim.call("session_action", action="close")
    t, err = shim.call("launch")
    expect("... and launches are as they were", not err and "default" not in t.split("\n")[0], t[:300])
    shim.call("launch_settings", profile="other", remove=True)


def command_line(exe, env, a, trees, other, root, state_dir, apk, expect, wait):
    """The `greenroom` command (Greenroom --cli ..., what bin/greenroom runs): the same tools from a shell, with an exit
    status a script can branch on; `greenroom hook`, which tells the app four words and nothing else; `greenroom open`
    and the links, which only navigate."""
    def cli(*args, cwd=trees["a"], stdin=None, state=None, seconds=120):
        e = dict(env, GREENROOM_STATE=state) if state else env
        started = time.time()
        p = subprocess.run([exe, "--agent-check", "--cli", *args], cwd=cwd, env=e, input=stdin if stdin is not None else "",
                           capture_output=True, text=True, timeout=seconds)
        return p.returncode, p.stdout.strip(), p.stderr.strip(), time.time() - started
    listed = [t["name"] for t in a.rpc("tools/list")["result"]["tools"]]
    code, out, err, _ = cli("tools")
    expect("greenroom tools lists every tool the MCP server has, one a line", code == 0 and [l.split()[0] for l in out.split("\n")] == listed, out[:300])
    code, out, err, _ = cli("help")
    expect("greenroom help says how it is used", code == 0 and "greenroom TOOL [ARGUMENTS]" in out and "greenroom hook EVENT" in out and "Exit status" in out, out[:300])
    code, out, err, _ = cli()
    expect("... and so does greenroom alone", code == 0 and "greenroom TOOL [ARGUMENTS]" in out, out[:200])
    code, out, err, _ = cli("help", "tap")
    expect("greenroom help TOOL gives one tool's arguments as flags", code == 0 and out.startswith("usage: greenroom tap") and "--text" in out and "--ref" in out, out[:400])
    code, out, err, _ = cli("help", "check")
    expect("... a list is shown as one", code == 0 and "[VISIBLE...]" in out.split("\n")[0] and "--absent  list (repeat the flag)" in out, out[:300])
    code, out, err, _ = cli("version")
    expect("greenroom version names the copy", code == 0 and out.startswith("Greenroom"), out)
    scheme = "greenroom-debug" if out.startswith("Greenroom Debug") else "greenroom"
    # A tool, with the same answer an agent gets.
    want, _ = a.call("session")
    code, out, err, _ = cli("session")
    expect("greenroom session, run in a worktree, is that worktree's session with the tool's own answer", code == 0 and out == want.strip() and err == "", out + "\n" + err)
    code, out, err, _ = cli("session", "-C", trees["b"], cwd=other)
    expect("-C DIR is the folder it acts in", code == 0 and "feat-b" in out and "feat-a" not in out, out + "\n" + err)
    code, out, err, _ = cli("session", cwd=other)
    expect("a tool that fails exits 1 and says why on stderr", code == 1 and out == "" and "not a worktree" in err, f"{code} {out!r} {err!r}")
    code, out, err, _ = cli("launch")
    sim = re.match(r"(s\d+)", out).group(1) if code == 0 and re.match(r"s\d+", out) else None
    expect("greenroom launch selects the session's running simulator", sim is not None and "already running" in out, out + "\n" + err)
    sim = sim or "s1"
    code, out, err, _ = cli("tap", "--text", "Add", "--sim", sim)
    expect("greenroom tap --text Add drives it and prints what changed", code == 0 and "FAB clicks" in out, out + "\n" + err)
    code, out, err, _ = cli("tap", "Add", f"--sim={sim}")
    expect("... the text given bare, a flag with =", code == 0 and "FAB clicks" in out, out + "\n" + err)
    code, out, err, _ = cli("tap", "--json", json.dumps({"text": "Add", "sim": sim}))
    expect("... and as JSON", code == 0 and "FAB clicks" in out, out + "\n" + err)
    code, out, err, _ = cli("check", "FAB clicks", "--sim", sim)
    expect("greenroom check answers PASS and exits 0", code == 0 and out.startswith("PASS"), f"{code} {out} {err}")
    code, out, err, _ = cli("check", "--visible", "FAB clicks", "--visible", "No such text here", "--absent", "Add", "--sim", sim)
    expect("... FAIL exits 1 with the answer on stdout, a list repeating its flag",
           code == 1 and out.startswith("FAIL") and "No such text here" in out and "Add" in out, f"{code} {out} {err}")
    code, out, err, _ = cli("check", "--exact", "Add", "--absent", "ADD", "--absent", "FAB clicks", "--sim", sim)
    expect("... --exact, a flag beside the lists, takes whole texts as written", code == 0 and out.startswith("PASS"), f"{code} {out} {err}")
    code, out, err, _ = cli("check", "--properties", '{"text": "Add", "semantics": "Role", "equals": "Image"}', "--properties", '{"text": "Add", "description": true, "excludes": "calendar"}', "--sim", sim)
    expect("... --properties, a JSON object each, reads what a node is beyond its text", code == 0 and out.startswith("PASS") and '"Add" Role=Image' in out, f"{code} {out} {err}")
    code, out, err, _ = cli("check", "--properties", '{"text": "Add", "description": true, "contains": "calendar"}', "--sim", sim)
    expect("... and one that does not hold exits 1 with what was read", code == 1 and out.startswith("FAIL") and 'content description "Add", should contain "calendar"' in out, f"{code} {out} {err}")
    shot = root + "/cli shots/one.png"
    code, out, err, _ = cli("screenshot", "--sim", sim, "--out", shot, "--max-size", "400")
    png = os.path.exists(shot) and open(shot, "rb").read(8) == b"\x89PNG\r\n\x1a\n"
    expect("greenroom screenshot --out FILE writes the picture there and prints its path", code == 0 and png and f"picture: {shot}" in out, f"{code} {out} {err}")
    code, out, err, _ = cli("screenshot", "--sim", sim, "--max-size", "200")
    at = next((l[len("picture: "):] for l in out.split("\n") if l.startswith("picture: ")), "")
    expect("... without --out, in the temporary folder", code == 0 and "/greenroom/screenshot-" in at and os.path.exists(at), f"{code} {out} {err}")
    if at and os.path.exists(at) and "/greenroom/screenshot-" in at:
        os.remove(at)
    t, err = a.call("screenshot", sim=sim, out="shots/rel.png", x=0, y=0, w=30, h=20)
    expect("screenshot's out, relative, is in the agent's worktree", not err and re.search(r"picture: (/private)?" + re.escape(trees["a"].removeprefix("/private")) + "/shots/rel.png$", t) and os.path.exists(trees["a"] + "/shots/rel.png"), t)
    t, err = a.call("screenshot", sim=sim, out="rel.png", x=0, y=0, w=30, h=20, worktree=trees["b"])
    expect("... or in the worktree it names", not err and re.search(r"picture: (/private)?" + re.escape(trees["b"].removeprefix("/private")) + "/rel.png$", t) and os.path.exists(trees["b"] + "/rel.png"), t)
    shutil.rmtree(trees["a"] + "/shots", ignore_errors=True)
    if os.path.exists(trees["b"] + "/rel.png"):
        os.remove(trees["b"] + "/rel.png")
    # A wrong command line exits 2 and reaches nothing.
    for args, word in [(("nope",), "there is no nope"), (("tap", "--nope", "x"), "tap has no --nope"), (("wait_for",), "wait_for needs text"),
                       (("tap", "--x-pos",), "tap has no --x-pos"), (("perf", "--sample-ms", "soon"), "whole number"),
                       (("sequence", "tap Add"), "is a JSON object"), (("session", "extra"), "one argument too many"), (("session", "-C", root + "/nowhere"), "is not a folder"),
                       (("help", "nope"), "there is no tool nope")]:
        code, out, err, _ = cli(*args)
        expect(f"greenroom {' '.join(args)[:30]} exits 2 and says what is wrong", code == 2 and word in err and out == "", f"{code} {out!r} {err!r}")
    # Paused: the command is refused what an agent is.
    open(state_dir + "/agent-paused-check", "w").write("1")
    try:
        code, out, err, _ = cli("tap", "--text", "Add", "--sim", sim)
        expect("paused: the command is an agent like any other, refused with exit 1", code == 1 and "paused" in err, f"{code} {out} {err}")
        code, out, err, _ = cli("screen", "--sim", sim)
        expect("paused: reading still works", code == 0 and "FAB clicks" in out, f"{code} {out} {err}")
    finally:
        os.remove(state_dir + "/agent-paused-check")
    # No app: a tool call from an empty state folder would start one, so only what must not start one is tried.
    nobody = root + "/nobody-state"
    os.makedirs(nobody)
    code, out, err, took = cli("hook", "Stop", "--harness", "codex", state=nobody, stdin='{"session_id": "s", "cwd": "/"}')
    expect("greenroom hook with no app running does nothing: exit 0, no word, no app started",
           code == 0 and out == "" and err == "" and took < 3 and not os.path.exists(nobody + "/agent.json"), f"{code} {out!r} {err!r} {took:.1f} s {os.listdir(nobody)}")
    # A hook tells the app the harness, its session id, the folder and the event. Never what else the harness wrote.
    payload = json.dumps({"session_id": "sess-42", "cwd": trees["b"], "hook_event_name": "UserPromptSubmit", "prompt": "HOOKSECRET the prompt",
                          "transcript_path": "/tmp/HOOKSECRET.jsonl", "tool_input": {"command": "HOOKSECRET"}})
    code, out, err, took = cli("hook", "--harness", "claude-code", stdin=payload, cwd=other)
    expect("greenroom hook prints nothing and exits 0", code == 0 and out == "" and err == "" and took < 5, f"{code} {out!r} {err!r} {took:.1f} s")
    code, out, err, _ = cli("hook", "Stop", "--harness", "codex", "--session", "abc-1", "--cwd", trees["a"], cwd=other)
    cli("hook", "bad event; rm -rf", "--harness", "codex", "--cwd", trees["a"])
    cli("hook", "Stop", "--harness", "codex", "--cwd", root + "/nowhere")
    act = wait(lambda: (lambda t: t if "hook codex Stop" in t else None)(a.call("agent_activity", all=True)[0]), 10) or a.call("agent_activity", all=True)[0]
    b_name, a_name = os.path.basename(trees["b"]), os.path.basename(trees["a"])
    expect("the app heard both: harness, event and folder, the event and folder read from the hook's JSON or given as flags",
           f"hook claude-code UserPromptSubmit | {b_name}" in act and f"hook codex Stop | {a_name}" in act, "\n".join(l for l in act.split("\n") if " hook " in l) or act[-300:])
    expect("... and nothing else of what the harness wrote", "HOOKSECRET" not in act and "HOOKSECRET" not in open(root + "/app.log", errors="replace").read(), act[-600:])
    expect("... an event that is not a plain name, or a folder that is not there, is dropped", act.count("hook codex") == 1 and "rm -rf" not in act, act[-600:])
    own, _ = a.call("agent_activity")
    expect("... a worktree's agent sees its own worktree's hooks", f"hook codex Stop | {a_name}" in own and "hook claude-code" not in own, own[-300:])
    hits = subprocess.run(["grep", "-rl", "HOOKSECRET", state_dir], capture_output=True, text=True).stdout.strip()
    expect("... and nothing of it is written to the state folder", hits == "", hits)
    # One status model for every harness: what its hooks say is what the worktree's session says.
    def said():
        return next((l for l in a.call("session")[0].split("\n") if l.startswith("agent session: ")), "")
    def becomes(want):
        return wait(lambda: said() if said() == want else None, 10) or said()
    def codex(event):
        cli("hook", event, "--harness", "codex", "--session", "abc-1", "--cwd", trees["a"], cwd=other)
    expect("a turn that ended leaves the worktree's session idle, under the harness's name", becomes("agent session: Codex (idle)") == "agent session: Codex (idle)", said())
    codex("UserPromptSubmit")
    expect("a prompt's hook shows it working", becomes("agent session: Codex (working)") == "agent session: Codex (working)", said())
    codex("PermissionRequest")
    expect("a permission request shows it waiting for the person", becomes("agent session: Codex (waiting)") == "agent session: Codex (waiting)", said())
    codex("PostToolUse")
    expect("the tool finishing shows it working again", becomes("agent session: Codex (working)") == "agent session: Codex (working)", said())
    codex("Stop")
    expect("the turn's end shows it idle", becomes("agent session: Codex (idle)") == "agent session: Codex (idle)", said())
    # Where the sidebar files the session: the checks above looked at its simulator, on a build that is current.
    def filed():
        line = next((l for l in a.call("sessions")[0].split("\n") if l.strip().split(" | ")[0] == "feat-a"), "")
        return next((p for p in line.split(" | ") if p.split(":")[0] in ("ready for review", "needs you", "working")), "quiet")
    def files(want):
        return wait(lambda: filed() if filed() == want else None, 10) or filed()
    # How many checks count depends on whether the session's build changed since an earlier part of this script
    # checked its screen: the five above are on the build it has now, two of them failed (texts, and properties).
    def ready(line):
        m = re.fullmatch(r"ready for review: (\d+) of (\d+) passed · 2 failed", line)
        return bool(m) and int(m.group(2)) == int(m.group(1)) + 2 and int(m.group(2)) >= 5
    def files_ready():
        return wait(lambda: filed() if ready(filed()) else None, 10) or filed()
    expect("a session whose turn ended on a current build with checks on it is ready for review, a failed check said",
           ready(files_ready()), filed() + "\n" + a.call("sessions")[0])
    codex("UserPromptSubmit")
    expect("... a new turn takes it back to working", files("working: Codex is working") == "working: Codex is working", filed())
    codex("PermissionRequest")
    expect("... a permission asked for is the person's to answer", files("needs you: Codex is waiting for you") == "needs you: Codex is waiting for you", filed())
    codex("PostToolUse")
    codex("Stop")
    expect("... and its turn's end makes it ready again", ready(files_ready()), filed())
    # Cursor reads a hook's answer, and writes the account's address on stdin: answered, and the address never kept.
    def cursor(event, **more):
        body = json.dumps({"conversation_id": "conv-7", "workspace_roots": [trees["a"]], "hook_event_name": event, "cursor_version": "9.9",
                           "user_email": "HOOKSECRET@example.com", "prompt": "HOOKSECRET"})
        return cli("hook", event, "--harness", "cursor", stdin=body, cwd=other, **more)
    code, out, err, took = cursor("beforeSubmitPrompt")
    expect("Cursor's prompt hook is answered with continue, and nothing else", code == 0 and out == '{"continue":true}' and err == "" and took < 5, f"{code} {out!r} {err!r}")
    expect("... and its session is the worktree's, working", becomes("agent session: Cursor (working)") == "agent session: Cursor (working)", said())
    code, out, err, _ = cursor("stop")
    expect("Cursor's other hooks are answered with an empty object", code == 0 and out == "{}" and err == "", f"{code} {out!r} {err!r}")
    expect("... and its turn ended", becomes("agent session: Cursor (idle)") == "agent session: Cursor (idle)", said())
    code, out, err, _ = cursor("beforeSubmitPrompt", state=nobody)
    code2, out2, err2, _ = cursor("stop", state=nobody)
    expect("with no app running Cursor is answered the same, and no app is started",
           (code, out, err, code2, out2, err2) == (0, '{"continue":true}', "", 0, "{}", "") and not os.path.exists(nobody + "/agent.json"), f"{code} {out!r} {err!r} {code2} {out2!r} {err2!r}")
    # Cursor also runs the hooks in Claude Code's settings: heard as Cursor's session, answered as Claude Code is.
    body = json.dumps({"conversation_id": "conv-7", "workspace_roots": [trees["a"]], "cursor_version": "9.9", "user_email": "HOOKSECRET@example.com"})
    code, out, err, _ = cli("hook", "UserPromptSubmit", "--harness", "claude", stdin=body, cwd=other)
    expect("Claude Code's hook run by Cursor prints nothing, and is Cursor's session", code == 0 and out == "" and err == ""
           and becomes("agent session: Cursor (working)") == "agent session: Cursor (working)", f"{code} {out!r} {err!r} {said()}")
    act = a.call("agent_activity", all=True)[0]
    hits = subprocess.run(["grep", "-rl", "HOOKSECRET", state_dir], capture_output=True, text=True).stdout.strip()
    expect("the account Cursor names is never kept: not in the activity, the log or the state folder",
           "HOOKSECRET" not in act and "HOOKSECRET" not in open(root + "/app.log", errors="replace").read() and hits == "", act[-400:] + hits)
    # A session that ended is gone, and so is the line.
    cli("hook", "sessionEnd", "--harness", "cursor", "--session", "conv-7", "--cwd", trees["a"], cwd=other)
    codex("SessionEnd")
    cli("hook", "SessionEnd", "--harness", "claude-code", "--session", "sess-42", "--cwd", trees["b"], cwd=other)
    expect("a session that ended is no longer shown", becomes("") == "", said())
    code, out, err, _ = cli("sequence", "--sim", sim, '{"tool": "tap", "text": "Add"}', '{"tool": "check", "visible": ["FAB clicks"]}')
    expect("greenroom sequence takes its steps as JSON objects", code == 0 and "all 2 steps ran" in out, f"{code} {out} {err}")
    code, out, err, _ = cli("sequence", "--json", json.dumps({"sim": sim, "steps": [{"tool": "check", "visible": ["No such text here"]}, {"tool": "back"}]}))
    expect("... a check's FAIL in it exits 1 with the answer on stdout", code == 1 and out.startswith("FAIL | ") and "not run: 2 back" in out, f"{code} {out} {err}")
    code, out, err, _ = cli("sequence", "--sim", sim, '{"tool": "tap", "text": "No such node"}')
    expect("... a step that fails exits 1, on stderr", code == 1 and out == "" and "stopped at step 1 of 1" in err, f"{code} {out} {err}")
    code, out, err, _ = cli("help", "sequence")
    expect("... and its help says what a step is", code == 0 and out.startswith("usage: greenroom sequence STEPS... [options]") and "list of JSON objects" in out, out[:400])
    # open, and the links: they navigate, and that is all.
    def stage():
        t, _ = a.call("app")
        return next((l for l in t.split("\n") if l.startswith("stage: ")), t[:200])
    code, out, err, _ = cli("open")
    expect("greenroom open brings the window forward", code == 0 and out == "Greenroom's window", f"{code} {out} {err}")
    code, out, err, _ = cli("open", f"{scheme}://apk")
    expect("greenroom open LINK goes where the link says: the APK screen", code == 0 and out == "the APK screen" and stage() == "stage: the APK screen", f"{code} {out} {err} | {stage()}")
    code, out, err, _ = cli("open", f"{scheme}://connect")
    expect("... the Connect screen", code == 0 and out == "the Connect screen" and stage().startswith("stage: the Connect screen"), f"{code} {out} {err} | {stage()}")
    code, out, err, _ = cli("open", f"{scheme}://session?path=" + urllib.parse.quote(trees["a"]))
    expect("... a session Greenroom has, and its simulator", code == 0 and out.startswith("feat-a") and "its simulator" in out, f"{code} {out} {err}")
    # The answer says how old each build is, to the second: a second can pass between the two, and adds nothing.
    def without_ages(t):
        return re.sub(r"\b\d+ (s|min|h|days) ago\b", "AGE ago", t)
    sessions_before = without_ages(a.call("sessions")[0])
    code, out, err, _ = cli("open", f"{scheme}://session?path=" + urllib.parse.quote(root + "/nowhere"))
    sessions_after = without_ages(a.call("sessions")[0])
    expect("a link to a session Greenroom does not have says so, exits 1 and adds nothing",
           code == 1 and "has no session for nowhere" in err and sessions_before == sessions_after, f"{code} {out} {err}")
    code, out, err, _ = cli("open", f"{scheme}://launch?apk=" + urllib.parse.quote(apk))
    sims, _ = a.call("simulators")
    expect("a link never runs anything: a place Greenroom does not have is refused", code == 1 and "has no place called launch" in err, f"{code} {out} {err}")
    other_scheme = "greenroom" if scheme == "greenroom-debug" else "greenroom-debug"
    code, out, err, _ = cli("open", f"{other_scheme}://connect")
    expect("the other copy's link is not this copy's", code == 2 and "link, and this is Greenroom" in err, f"{code} {out} {err}")
    code, out, err, _ = cli("open", root + "/nowhere")
    expect("greenroom open with nothing there exits 2", code == 2 and "there is no" in err, f"{code} {out} {err}")
    code, out, err, _ = cli("open", trees["b"], cwd=other)
    expect("greenroom open DIR opens that worktree's session, and the devices take the stage back", code == 0 and "feat-b" in out and stage() == "stage: the devices", f"{code} {out} {err} | {stage()}")
    cli("open", f"{scheme}://apk")
    code, out, err, _ = cli("open", f"{scheme}://session?path=" + urllib.parse.quote(trees["a"]))
    expect("... as they do for a link to a session", code == 0 and stage() == "stage: the devices", f"{code} {out} {err} | {stage()}")
    count = sum(1 for l in sims.split("\n") if re.match(r"s\d+ ", l))
    code, out, err, _ = cli("open", os.path.relpath(apk, other), cwd=other)
    now, _ = a.call("simulators")
    started = re.match(r"(s\d+)", out)
    expect("greenroom open APK runs it, the path taken from the shell's folder",
           code == 0 and started is not None and "launched" in out and sum(1 for l in now.split("\n") if re.match(r"s\d+ ", l)) == count + 1, f"{code} {out} {err}\n{now}")
    if started:
        a.call("close", sim=started.group(1))


def review_loop(exe, env, a, b, trees, other, state_dir, expect, wait, Shim):
    """The loop's two ends (A6): spec says what a session is for, check ticks its criteria, review waits for the
    person's answer, and what the person says reaches the agent: with the review's answer, on the next tool's answer,
    by feedback, and when a turn ends (the hook's answer, in each harness's own form). The person is played through
    review-person-check.json, which the app reads only with --agent-check and acts on with the panel's own functions."""
    import threading, base64
    def cli(*args, cwd=trees["a"], stdin=None):
        p = subprocess.run([exe, "--agent-check", "--cli", *args], cwd=cwd, env=env, input=stdin if stdin is not None else "", capture_output=True, text=True, timeout=60)
        return p.returncode, p.stdout.strip(), p.stderr.strip()
    def person(**what):
        done = state_dir + "/review-person-check.json.done"
        if os.path.exists(done):
            os.remove(done)
        tmp = state_dir + "/review-person-check.tmp"
        json.dump(dict(what, worktree=trees["a"]), open(tmp, "w"))
        os.rename(tmp, state_dir + "/review-person-check.json")
        return wait(lambda: open(done).read() if os.path.exists(done) else None, 60)
    def blocks(shim, tool, **args):
        r = shim.rpc("tools/call", {"name": tool, "arguments": args}).get("result", {})
        return r.get("content", []), bool(r.get("isError"))
    def session_line(start):
        return next((l for l in a.call("session")[0].split("\n") if l.startswith(start)), "")
    def filed():
        line = next((l for l in a.call("sessions")[0].split("\n") if l.strip().split(" | ")[0] == "feat-a"), "")
        return next((p for p in line.split(" | ") if p.split(":")[0] in ("ready for review", "needs you", "working")), "quiet")
    m = re.search(r"simulator: (s\d+) running", a.call("session")[0])
    sim = m.group(1) if m else "s1"
    listed = {t["name"] for t in a.rpc("tools/list")["result"]["tools"]}
    expect("tools/list has spec, review and feedback", {"spec", "review", "feedback"} <= listed, sorted(listed))
    t, err = a.call("spec")
    expect("spec with nothing declared says so", not err and t.startswith("no spec yet"), t)
    away = Shim(other)
    t, err = away.call("spec", title="Nowhere")
    expect("spec outside a session is refused", err and "not a worktree" in t, t)
    t, err = a.call("spec", text="No title")
    expect("a first spec needs a title", err and "title" in t, t)
    t, err = a.call("spec", title="Count the taps", text="Each tap on Add is counted.", link="https://example.invalid/issues/7",
                    criteria=["The counter shows the taps", "No sign-in is asked for", "The header is green"])
    expect("spec declares the task and its criteria, numbered and unticked",
           not err and t.startswith("the person now sees: Count the taps") and "1. [ ] The counter shows the taps" in t and "3. [ ] The header is green" in t and "tick each with check" in t, t)
    expect("session says the spec", session_line("spec: ") == 'spec: "Count the taps", 0 of 3 criteria passed', a.call("session")[0])
    t, err = a.call("check", sim=sim, visible=["FAB clicks"], criterion="1")
    expect("check with a criterion ticks it", not err and t.startswith("PASS") and "criterion 1 passed: The counter shows the taps" in t and "not checked yet: 2, 3" in t, t)
    t, err = a.call("check", sim=sim, absent=["FAB clicks"], criterion="No sign-in is asked for")
    expect("... named by its words, a failed check marks it failed", t.startswith("FAIL") and "criterion 2 FAILED: No sign-in is asked for" in t and "not checked yet: 3; failed: 2" in t, t)
    t, err = a.call("spec")
    expect("spec answers how each stands, the failed one with why", "1. [passed] The counter" in t and "2. [FAILED] No sign-in is asked for (on screen but should not be" in t, t)
    t, err = a.call("check", sim=sim, absent=["Sign in to continue"], criterion="2")
    expect("... and passing it later ticks it", t.startswith("PASS") and "criterion 2 passed" in t, t)
    t, err = a.call("check", sim=sim, visible=["FAB clicks"], criterion="9")
    expect("a criterion the spec does not have is said, and the check still answers", t.startswith("PASS") and 'no criterion "9": the spec has 3' in t, t)
    # Before and after, for the pull request (issue 196): the repro's still and the passing check's, as PNG files.
    t, err = a.call("check", sim=sim, absent=["FAB clicks"], criterion="1", phase="repro")
    expect("a repro check records the bug", t.startswith("FAIL") and "reproduced bug for criterion 1" in t, t)
    # In the worktree, ignored as the default folder is (an untracked picture would make its build look stale).
    ev = trees["a"] + "/greenroom-evidence"
    os.makedirs(ev, exist_ok=True)
    open(ev + "/.gitignore", "w").write("*\n")
    elsewhere = tempfile.mkdtemp(prefix="grev-", dir=os.path.dirname(state_dir))   # removed with the rest
    t, err = a.call("evidence", folder=elsewhere, criterion="1")
    expect("evidence writes nowhere but in the worktree", err and "outside the worktree" in t and not os.listdir(elsewhere), t)
    def png_size(path):
        data = open(path, "rb").read() if os.path.exists(path) else b""
        return (int.from_bytes(data[16:20], "big"), int.from_bytes(data[20:24], "big")) if data[:8] == b"\x89PNG\r\n\x1a\n" else None
    t, err = a.call("evidence", folder=ev + "/whole", criterion="1")
    whole = [png_size(f"{ev}/whole/criterion-1-{side}.png") for side in ("before", "after")]
    expect("evidence writes a criterion's before and after as PNG files, and a table that shows them",
           not err and "wrote 2 pictures" in t and "| 1. The counter shows the taps | ![Criterion 1 before](criterion-1-before.png) | ![Criterion 1 after](criterion-1-after.png) |" in t
           and all(whole) and os.path.exists(f"{ev}/whole/before-after.md"), f"{t} {whole}")
    t, err = a.call("evidence", folder=ev + "/crop", criterion="1", crop=True)
    crop = [png_size(f"{ev}/crop/criterion-1-{side}.png") for side in ("before", "after")]
    expect("... and crop cuts both to the same part round the node the checks matched",
           not err and all(crop) and all(whole) and crop[0] == crop[1] and crop[1][1] < whole[1][1], f"{crop} of {whole}")
    t, err = a.call("check", sim=sim, passed=True)
    expect("the agent's own judgement needs a criterion", err and "criterion" in t, t)
    t, err = a.call("check", sim=sim)
    expect("check with nothing to verify is refused", err and "visible or absent" in t, t)
    t, err = a.call("check", sim=sim, criterion="3", passed=True, note="green in the screenshot")
    expect("a criterion texts cannot show is the agent's word, and said to be",
           t.startswith("PASS") and "the agent's word: green in the screenshot" in t and "criterion 3 passed" in t and "every criterion has passed: call review" in t, t)
    n = sum(1 for l in a.call("simulators")[0].split("\n") if re.match(r"s\d+ \S.* running ", l))
    t, err = a.call("check", criterion="3", passed=True, note="green still")
    expect(f"with no sim it is the session's own simulator's, of the {n} that run",
           not err and t.startswith("PASS | ") and not t.startswith("PASS | no simulator") and "criterion 3 passed" in t and "beside" not in t, t)
    # What a node is beyond its text (#195): read by Greenroom, so the tick is not the agent's word.
    t, err = a.call("check", sim=sim, criterion="3", passed=True, properties=[{"text": "Add", "description": True, "contains": "calendar"}])
    expect("a criterion checked with properties is decided by what was read, passed beside them is not taken",
           t.startswith("FAIL") and "criterion 3 FAILED (verified via properties)" in t and "agent's word" not in t, t)
    t, err = a.call("check", sim=sim, criterion="3", properties=[{"text": "Add", "semantics": "Role", "equals": "Image"}, {"text": "Add", "description": True, "equals": "Add"},
                                                                {"text": "Add", "semantics": "ContentDescription", "equals": "Add"}])
    expect("... and one that holds ticks it as verified via them, not as the agent's word",
           not err and t.startswith("PASS") and '"Add" Role=Image' in t and "criterion 3 passed (verified via properties)" in t and "agent's word" not in t, t)
    t, err = a.call("check", criterion="3", passed=True, sim="s999")
    expect("... and a sim that does not run is refused", err and "no running simulator s999" in t, t)
    t, err = away.call("check", criterion="3", passed=True)
    expect("... as is the word of a caller in no session", err and "nothing was ticked" in t and "worktree" in t, t)
    t, err = a.call("spec", title="Count the taps", criteria=["The counter shows the taps", "Nothing asks for a sign-in", "The header is green"])
    expect("a spec declared again keeps the ticks of criteria whose words did not change",
           "1. [passed] The counter" in t and "2. [ ] Nothing asks for a sign-in" in t and "3. [passed] The header is green" in t and "Each tap on Add is counted." in t, t)
    a.call("check", sim=sim, absent=["Sign in to continue"], criterion="2")
    # review waits for the person; their answer is the call's answer.
    a2 = Shim(trees["a"])
    got = {}
    def ask(key, **args):
        got[key] = blocks(a2, "review", **args)
    th = threading.Thread(target=ask, args=("first",), kwargs={"summary": "Counted the taps and checked all three.", "timeout_s": 90})
    th.start()
    expect("a session that asked for a review is ready for review while its call waits", wait(lambda: filed().startswith("ready for review"), 20), filed())
    expect("... and session says it waits", session_line("review: ") == "review: waiting for the person", a.call("session")[0])
    expect("the person approves", person(answer="approved") == "ok", "")
    th.join(30)
    text = "\n".join(c["text"] for c in got.get("first", ([], False))[0] if c["type"] == "text")
    expect("review answers approved", not th.is_alive() and text == "approved", text)
    expect("... session says so, for the commit it was given on", re.fullmatch(r"review: approved at [0-9a-f]{7}", session_line("review: ")), a.call("session")[0])
    expect("... and the session is no longer waiting for a review", wait(lambda: not filed().startswith("ready for review"), 10), filed())
    # A comment with nobody waiting rides on the next tool's answer, once.
    expect("the person writes a comment", person(comment="Make the counter bold") == "ok", "")
    t, err = a.call("screen", sim=sim)
    expect("the next tool's answer carries what the person said", t.rstrip().endswith("--- from the person at the Mac, in Greenroom\n1 comment from the person:\n- Make the counter bold"), t[-300:])
    t, err = a.call("screen", sim=sim)
    expect("... once", "from the person" not in t, t[-300:])
    t, err = a.call("feedback")
    expect("feedback with nothing new says so", not err and t == "nothing new from the person", t)
    t, err = a.call("feedback", all=True)
    expect("feedback all answers the review and every comment again", "review: approved" in t and "- Make the counter bold" in t, t)
    # Changes requested, with a comment pinned to a node: its name, where it is, and a picture.
    t, _ = a.call("screen", sim=sim, bounds=True, text="Add")
    box = re.search(r"\[(\d+),(\d+),(\d+),(\d+)\]", t)
    x, y = ((int(box.group(1)) + int(box.group(3))) // 2, (int(box.group(2)) + int(box.group(4))) // 2) if box else (100, 100)
    th = threading.Thread(target=ask, args=("second",), kwargs={"summary": "Again.", "timeout_s": 90})
    th.start()
    wait(lambda: filed().startswith("ready for review"), 20)
    said = person(comment="This says Add: it should say Add a tap", pin=[x, y], answer="changes")
    expect("the person pins a comment to a node of the screen and asks for changes", said == "ok", str(said) + " " + t[:200])
    th.join(30)
    content = got.get("second", ([], False))[0]
    text = "\n".join(c["text"] for c in content if c["type"] == "text")
    pictures = [c for c in content if c["type"] == "image"]
    expect("review answers changes requested, with the comment and the node it is pinned to",
           text.startswith("changes requested:\n- This says Add: it should say Add a tap\n  pinned to \"Add\" [") and "(picture 1)" in text, text)
    expect("... and a picture of it", len(pictures) == 1 and base64.b64decode(pictures[0]["data"])[:8] == b"\x89PNG\r\n\x1a\n" and pictures[0]["mimeType"] == "image/png",
           str([(c["type"], len(c.get("data", ""))) for c in content]))
    expect("... session says changes were asked for", session_line("review: ") == "review: changes requested", a.call("session")[0])
    # A comment written while a review waits, with no answer: handed over at once, and the request stays open.
    th = threading.Thread(target=ask, args=("third",), kwargs={"summary": "Third time.", "timeout_s": 90})
    th.start()
    wait(lambda: filed().startswith("ready for review"), 20)
    person(comment="Before I answer: what about tablets?")
    th.join(30)
    text = "\n".join(c["text"] for c in got.get("third", ([], False))[0] if c["type"] == "text")
    expect("a comment written while review waits ends the wait with it, the request still open",
           not th.is_alive() and text == "the person has not answered yet, but wrote:\n- Before I answer: what about tablets?\nYour request stays open: deal with this, then call review again.", text)
    expect("... and the session is still ready for review", filed().startswith("ready for review"), filed())
    # Nobody waiting when the answer comes: the turn's end carries it, in the harness's own form.
    t, err = a.call("review", timeout_s=10)
    expect("a review nobody answers in time says it is still waiting", not err and t.startswith("still waiting: the person has not answered after 10 s"), t)
    person(answer="approved")
    code, out, errs = cli("hook", "Stop", "--harness", "codex", "--session", "rev-1", "--cwd", trees["a"], cwd=other)
    try:
        said = json.loads(out)
    except Exception:
        said = {}
    expect("Codex's turn-end hook is answered with what the person said, as a reason to go on",
           code == 0 and said.get("decision") == "block" and said.get("reason", "").endswith("approved") and "in Greenroom" in said.get("reason", ""), f"{code} {out!r} {errs!r}")
    def agent_line():
        return session_line("agent session: ")
    expect("... and the session is still working: the turn goes on", wait(lambda: agent_line() == "agent session: Codex (working)", 10), agent_line())
    code, out, errs = cli("hook", "Stop", "--harness", "codex", "--session", "rev-1", "--cwd", trees["a"], cwd=other)
    expect("with nothing more to say the turn's end prints nothing, and the turn ends", code == 0 and out == "" and wait(lambda: agent_line() == "agent session: Codex (idle)", 10), f"{code} {out!r} {agent_line()}")
    cli("hook", "SessionEnd", "--harness", "codex", "--session", "rev-1", "--cwd", trees["a"], cwd=other)
    # Cursor: a turn the person stopped carries nothing; Claude Code's hook run by Cursor carries nothing; its own does.
    person(comment="And make it blue")
    def cursor(event, harness="cursor", status="completed"):
        body = json.dumps({"conversation_id": "rev-2", "workspace_roots": [trees["a"]], "hook_event_name": event, "cursor_version": "9.9", "status": status})
        return cli("hook", event, "--harness", harness, stdin=body, cwd=other)
    code, out, errs = cursor("stop", status="aborted")
    expect("a turn the person stopped in Cursor is not continued", code == 0 and out == "{}", f"{code} {out!r}")
    code, out, errs = cursor("Stop", harness="claude")
    expect("Claude Code's hook run by Cursor does not take the comment (Cursor's own hook does)", code == 0 and out == "", f"{code} {out!r}")
    code, out, errs = cursor("stop")
    try:
        said = json.loads(out)
    except Exception:
        said = {}
    expect("Cursor's turn-end hook is answered with a follow-up message", code == 0 and list(said) == ["followup_message"] and said["followup_message"].endswith("1 comment from the person:\n- And make it blue"), f"{code} {out!r}")
    code, out, errs = cursor("stop")
    expect("... once", code == 0 and out == "{}", f"{code} {out!r}")
    cli("hook", "sessionEnd", "--harness", "cursor", "--session", "rev-2", "--cwd", trees["a"], cwd=other)
    # A paused agent may still say what it is doing and hear the person.
    open(state_dir + "/agent-paused-check", "w").write("1")
    try:
        t, err = a.call("spec")
        t2, err2 = a.call("feedback")
        expect("paused: spec and feedback still answer", not err and not err2 and "Count the taps" in t, t + " | " + t2)
    finally:
        os.remove(state_dir + "/agent-paused-check")
    hits = subprocess.run(["grep", "-rl", "Make the counter bold", state_dir], capture_output=True, text=True).stdout.strip().split("\n")
    expect("what the person wrote is kept in the session's work file only", all("/work/" in h for h in hits) and hits != [""], str(hits))
    # Take Over (A7): one session's device is the person's, its agent waits, the other session's agent goes on.
    mb = re.search(r"simulator: (s\d+) running", b.call("session")[0])
    sim_b = mb.group(1) if mb else None
    if sim_b is None:
        t, _ = b.call("launch")
        mb = re.match(r"(s\d+)", t)
        sim_b = mb.group(1) if mb else "s2"
    expect("the person takes feat-a's device over", person(take=True) == "ok", "")
    t, err = a.call("tap", sim=sim, text="Add")
    expect("its agent's action is refused, and told why", err and "took over this session's device" in t and "Reading still works" in t, t)
    t, err = a.call("screen", sim=sim)
    expect("... reading still answers", not err and "FAB clicks" in t, t[:200])
    t, err = a.call("build", timeout_s=10)
    expect("... a build of that session waits too", err and "took over" in t, t)
    t, err = b.call("tap", sim=sim_b, text="Add")
    expect("the other session's agent goes on", not err and "FAB clicks" in t, t[:200])
    t, err = b.call("tap", sim=sim, text="Add")
    expect("... but not on the device that was taken over", err and "took over" in t, t)
    expect("session says who has the device", session_line("device: ").startswith("device: the person took it over"), a.call("session")[0])
    expect("... and the session needs the person, to hand it back", wait(lambda: filed() == "needs you: You have the device: hand it back", 10), filed())
    expect("the person hands it back", person(take=False) == "ok", "")
    t, err = a.call("tap", sim=sim, text="Add")
    expect("the agent acts again, and its answer says the device was handed back", not err and "FAB clicks" in t and t.rstrip().endswith("--- from Greenroom\nThe person handed the device back: you can act on it again."), t[-300:])
    t, err = a.call("screen", sim=sim)
    expect("... once", not err and "handed the device back" not in t and session_line("device: ") == "", t[-200:])
    # A sequence goes through all of this step by step: its checks tick, what the person said comes once, every step
    # is in the recording and the list of calls, and the person can stop it between two steps.
    expect("the person writes while nobody asks", person(comment="One more thing") == "ok", "")
    a.call("spec", title="Count in one go", criteria=["The counter shows the taps", "Nothing else is asked"])
    recorded = lambda: {f: open(f, errors="replace").read() for f in glob.glob(state_dir + "/evidence/*/video/steps.jsonl")}
    was = recorded()
    t, err = a.call("sequence", sim=sim, steps=[{"tool": "tap", "text": "Add"}, {"tool": "check", "visible": ["FAB clicks"], "criterion": 1},
                                                {"tool": "check", "absent": ["Sign in to continue"], "criterion": "2"}])
    expect("a sequence's checks tick the criteria they name", not err and "criterion 1 passed: The counter shows the taps" in t and "criterion 2 passed: Nothing else is asked" in t, t)
    expect("... what the person said comes once, at the end", t.count("--- from the person") == 1 and t.rstrip().endswith("- One more thing"), t[-300:])
    new = [json.loads(l) for f, body in recorded().items() for l in body[len(was.get(f, "")):].split("\n") if l]
    expect("... every step is recorded as a call of its own, in its shape only",
           [n["tool"] for n in new] == ["tap", "check", "check"] and "Add" not in json.dumps(new), json.dumps(new))
    act, _ = a.call("agent_activity", limit=6)
    expect("... and each is in the person's list of calls, then the sequence", re.search(r"tap \| (.*\n)+.* check \| PASS.*\n(.*\n)*.* sequence \| s\d+ sequence: all 3 steps ran", act) is not None, act)
    def stopped_by(begin, end):
        got = {}
        th = threading.Thread(target=lambda: got.update(zip("te", a2.call("sequence", sim=sim, steps=[
            {"tool": "tap", "text": "Add"}, {"tool": "wait_for", "text": "Never on this screen", "timeout_ms": 60000}, {"tool": "tap", "text": "Add"}]))))
        began = time.time()
        th.start()
        time.sleep(4)
        begin()
        th.join(30)
        took = time.time() - began
        end()
        return got.get("t", ""), got.get("e", False), took
    t, err, took = stopped_by(lambda: open(state_dir + "/agent-paused-check", "w").write("1"), lambda: os.remove(state_dir + "/agent-paused-check"))
    expect("pausing stops a sequence while it runs", err and "stopped at step 2 of 3 (wait_for): The person at the Mac has paused" in t and "not run: 3 tap" in t and took < 20, f"{took:.1f} s {t}")
    t, err, took = stopped_by(lambda: person(take=True), lambda: person(take=False))
    expect("taking the device over stops it too", err and "took over this session's device" in t and "not run: 3 tap" in t and took < 20, f"{took:.1f} s {t}")
    t, err = a.call("screen", sim=sim)
    expect("... and its agent hears when it is handed back", not err and t.rstrip().endswith("The person handed the device back: you can act on it again."), t[-300:])
    open(state_dir + "/agent-paused-check", "w").write("1")
    try:
        t, err = a.call("sequence", sim=sim, steps=[{"tool": "check", "visible": ["FAB clicks"]}])
        expect("paused: a sequence is an action, whatever its steps", err and "paused the agent" in t and "PASS" not in t, t)
    finally:
        os.remove(state_dir + "/agent-paused-check")
    # A lane a simulator: an agent waiting on its device does not hold up another's; two calls on one device still take turns.
    slow = {}
    def waits(shim, key, which):
        started = time.time()
        shim.call("wait_for", sim=which, text="Never on this screen", timeout_ms=6000)
        slow[key] = time.time() - started
    th = threading.Thread(target=waits, args=(b, "b", sim_b))
    th.start()
    time.sleep(0.5)
    started = time.time()
    t, err = a.call("screen", sim=sim)
    quick = time.time() - started
    th.join(30)
    expect("while one agent waits on its simulator, another's call on its own answers at once", not err and quick < 3 and slow.get("b", 0) > 5, f"{quick:.1f} s beside a wait of {slow.get('b', 0):.1f} s")
    th = threading.Thread(target=waits, args=(a2, "a", sim))
    th.start()
    time.sleep(0.5)
    started = time.time()
    t, err = a.call("screen", sim=sim)
    behind = time.time() - started
    th.join(30)
    expect("two calls on one simulator take turns", not err and behind > 3, f"{behind:.1f} s behind a wait of {slow.get('a', 0):.1f} s")
    # A sequence has its simulator's lane for as long as it runs: another agent's tap waits, it does not fall between two steps.
    got = {}
    th = threading.Thread(target=lambda: got.update(t=a2.call("sequence", sim=sim, steps=[{"tool": "tap", "text": "Add"}] * 4)[0]))
    th.start()
    time.sleep(0.5)
    b.call("tap", sim=sim, text="Trips")
    th.join(60)
    expect("another agent's call waits for a whole sequence", "all 4 steps ran" in got.get("t", ""), got.get("t", ""))
    a.call("tap", sim=sim, text="Home")

    # One agent's calls run side by side through its helper, can be cancelled, and say how far they are while they
    # wait (AgentCall). Before, a call held open held up the agent's next one, and nothing could stop it.
    import select
    def send(sh, msg):
        sh.p.stdin.write(json.dumps(msg) + "\n"); sh.p.stdin.flush()
    def lines_until(sh, done, seconds):
        got, end = [], time.time() + seconds
        while time.time() < end:
            r, _, _ = select.select([sh.p.stdout], [], [], max(0, end - time.time()))
            if not r:
                break
            line = sh.p.stdout.readline()
            if not line:
                break
            got.append(json.loads(line))
            if done(got):
                break
        return got
    never = {"sim": sim, "text": "Never on this screen at all", "timeout_ms": 8000}
    started = time.time()
    send(a, {"jsonrpc": "2.0", "id": 9001, "method": "tools/call", "params": {"name": "wait_for", "arguments": never}})
    send(a, {"jsonrpc": "2.0", "id": 9002, "method": "tools/call", "params": {"name": "simulators", "arguments": {}}})
    got = lines_until(a, lambda g: any(m.get("id") == 9002 for m in g), 6)
    quick = time.time() - started
    rest = lines_until(a, lambda g: any(m.get("id") == 9001 for m in g), 15)
    expect("an agent's second call is answered while its first waits", [m.get("id") for m in got] == [9002] and quick < 4 and any(m.get("id") == 9001 for m in rest),
           f"{quick:.1f} s, {[m.get('id') for m in got + rest]}")
    send(a, {"jsonrpc": "2.0", "id": 9003, "method": "tools/call", "params": {"name": "wait_for", "arguments": dict(never, timeout_ms=60000)}})
    time.sleep(1.5)
    started = time.time()
    send(a, {"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 9003, "reason": "the person pressed Esc"}})
    send(a, {"jsonrpc": "2.0", "id": 9004, "method": "tools/call", "params": {"name": "screen", "arguments": {"sim": sim}}})
    got = lines_until(a, lambda g: any(m.get("id") == 9004 for m in g), 10)
    behind = time.time() - started
    got += lines_until(a, lambda g: False, 2)
    expect("a cancelled call ends its wait, so the next on its simulator is not held, and it gets no answer",
           any(m.get("id") == 9004 for m in got) and behind < 5 and not any(m.get("id") == 9003 for m in got), f"{behind:.1f} s, {[m.get('id') for m in got]}")
    send(a, {"jsonrpc": "2.0", "id": 9005, "method": "tools/call", "params": {"name": "wait_for", "arguments": never, "_meta": {"progressToken": "p1"}}})
    got = lines_until(a, lambda g: any(m.get("id") == 9005 for m in g), 20)
    notes = [m["params"] for m in got if m.get("method") == "notifications/progress"]
    expect("a call shown progress says what it waits for while it waits, the progress going up",
           notes and all(n["progressToken"] == "p1" for n in notes) and "Never on this screen at all" in notes[0]["message"]
           and [n["progress"] for n in notes] == sorted(set(n["progress"] for n in notes)) and got[-1].get("id") == 9005, json.dumps(got)[:600])

    # What five tools found, as data beside their text (AgentStructured), each declared in the tool list.
    listed = {t["name"]: t for t in a.rpc("tools/list")["result"]["tools"]}
    expect("check, network, tests, changes and perf declare an output schema", all("outputSchema" in listed[n] for n in ("check", "network", "tests", "changes", "perf")),
           str([n for n in ("check", "network", "tests", "changes", "perf") if "outputSchema" not in listed[n]]))
    r = a.rpc("tools/call", {"name": "check", "arguments": {"sim": sim, "visible": ["FAB clicks"], "absent": ["Never on this screen at all"], "timeout_ms": 3000}})["result"]
    expect("check answers what it found as data: passed, and the texts missing or present", r.get("structuredContent", {}).get("passed") is True
           and r["structuredContent"].get("missing") == [] and r["structuredContent"].get("present") == [], json.dumps(r)[:400])
    r = a.rpc("tools/call", {"name": "check", "arguments": {"sim": sim, "visible": ["Never on this screen at all"], "timeout_ms": 1500}})["result"]
    expect("check with timeout_ms waits for its texts, then says what is missing", r.get("structuredContent", {}).get("missing") == ["Never on this screen at all"]
           and r["content"][0]["text"].startswith("FAIL"), json.dumps(r)[:400])
    r = a.rpc("tools/call", {"name": "network", "arguments": {"sim": sim}})["result"]
    expect("network answers its requests as data", isinstance(r.get("structuredContent", {}).get("requests"), list) and "total" in r["structuredContent"], json.dumps(r)[:300])
    r = a.rpc("tools/call", {"name": "help", "arguments": {"tool": "check"}})["result"]
    t, err = "\n".join(c["text"] for c in r.get("content", []) if c["type"] == "text"), bool(r.get("isError"))
    expect("help answers a tool in full: its whole description and its arguments' fields", not err and "criterion says which of the spec's criteria" in t and "    - modifier (string)" in t, t[:300])

    # A tool that proves a criterion decides from what it found, not from the words of its answer: every answer of
    # changes has a "crashes:" line, and "crashes: none" read as a crash failed every criterion.
    own = trees["a"] + "/app/build/outputs/apk/debug/app-debug.apk"
    t, err = a.call("changes", base=own, criterion="2", timeout_s=280)
    expect("changes with a criterion, against the same build, ticks it", not err and "crashes: none" in t and "criterion 2 passed (verified via changes)" in t, t)
    # A value launch cannot use is refused, as a device is: left out, the agent believed it tested it.
    for bad in ({"locale": "en_US.UTF-8"}, {"appearance": "sepia"}, {"font_scale": 4}):
        t, err = a.call("launch", **bad)
        expect(f"launch refuses {bad}", err and next(iter(bad)) in t, t)
    t, err = a.call("check", sim=sim, properties=[{"text": "Add", "modifier": ".", "equals": "x"}])
    expect("a modifier with no name is refused, and the app answers on", err and "modifier" in t and not a.call("simulators")[1], t)
    # Before the token is asked for: a length below zero was read as one (`prefix` traps), and ended the app.
    info = json.load(open(state_dir + "/agent.json"))
    import socket
    with socket.create_connection(("127.0.0.1", info["port"]), timeout=10) as c:
        c.sendall(b"POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: -1\r\n\r\n")
        head = c.recv(200).decode(errors="replace")
    t, err = a.call("simulators")
    expect("a request with a Content-Length below zero is refused, and the app answers on", head.startswith("HTTP/1.1 400") and not err, head[:80] + " | " + t[:80])


def tree_steps(a, apk, expect):
    """`tree` on the test app's first screen, in a simulator of its own: the session's is wherever the steps before left it
    (with the session tools run before, its list is scrolled and "Where to next?" is not composed), and these read a screen
    they know. Each state they assert is waited for first."""
    t, err = a.call("launch", apk=apk, fresh=True)
    sim = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else None
    expect("a simulator of its own runs for the tree steps", sim is not None, t)
    if sim is None:
        return
    t, err = a.call("wait_for", sim=sim, text="Where to next?", timeout_ms=60000)
    expect("... and shows the test app's first screen", not err, t)
    screen, _ = a.call("screen", sim=sim)
    ref = next((l.split()[0] for l in screen.split("\n")[1:] if l.startswith("e") and '"Where to next?"' in l), None)
    expect("... whose title screen has a ref for", ref is not None, screen)
    # The accessibility tree with the refs `screen` has, the View hierarchy, the windows.
    t, err = a.call("tree", sim=sim)
    expect("tree answers the accessibility tree, indented, with the refs screen has", not err and "accessibility tree" in t and re.search(rf"^ +{ref} ", t, re.M) is not None
           and re.search(r"^  +\S", t, re.M) is not None and "FrameLayout" in t, t[:600])
    t, err = a.call("tree", sim=sim, ref=ref or "e1", depth=0)
    expect("... one node by ref, with the path above it", not err and f"subtree of {ref}" in t and "\nin: " in t and t.split("\n")[-1].startswith(f"{ref} "), t)
    t, err = a.call("tree", sim=sim, text="Where to next?", up=1, depth=1)
    expect("... a node by text, and the container above it a level down", not err and "subtree of the node with text" in t and "Where to next?" in t and "[tap box" not in t, t)
    t, err = a.call("tree", sim=sim, kind="views")
    expect("... the Views of every window, with what is Compose's", not err and "view tree" in t and "window 0 DecorView" in t and "[compose]" in t and "#content" in t, t[:600])
    t, err = a.call("tree", sim=sim, kind="windows")
    expect("... the windows alone", not err and re.search(r"window 0 DecorView \d+x\d+ at 0,0 .*\{resumed\}", t) is not None, t)
    t, err = a.call("tree", sim=sim, kind="views", ref=ref or "e1")
    expect("... the view that holds a Compose node", not err and "has no view of its own" in t and "AndroidComposeView" in t, t[:400])
    t, err = a.call("tree", sim=sim, depth=2)
    expect("... a depth cuts the levels below and counts them", not err and re.search(r"\(\+\d+ below\)", t) is not None, t[:400])
    t, err = a.call("tree", sim=sim, ref="e99999")
    expect("... a ref that is not on screen is said so", err and "is not on screen" in t, t)
    t, err = a.call("tree", sim=sim, kind="windows", depth=1)
    expect("... a depth goes with the trees, not the windows", err and "go with kind accessibility or views" in t, t)
    # A menu is a window of its own: the default is the window on top, all is both.
    a.call("tap", sim=sim, text="More options")
    t, err = a.call("wait_for", sim=sim, text="Clear saved places", timeout_ms=30000)
    expect("tree: the menu is open", not err, t)
    top, _ = a.call("tree", sim=sim)
    both, _ = a.call("tree", sim=sim, all=True)
    wins, _ = a.call("tree", sim=sim, kind="windows")
    expect("tree: a menu's window is the one on top, and all adds the window under it, the menu first",
           "Clear saved places" in top and "Where to next?" not in top and "2 windows" in both and "Where to next?" in both and 0 < both.find("Clear saved places") < both.find("Where to next?"), both[:3000])
    expect("... windows lists both, the menu's last", wins.count("window ") == 2 and "window 1 PopupLayout" in wins, wins)
    a.call("back", sim=sim)
    compose_steps(a, sim, expect)
    a.call("close", sim=sim)


def compose_steps(a, sim, expect):
    """The Compose tree (`ui`, apksim 0.77.0 and later): views and layout nodes as one tree with their ids, names and
    call sites once on, recomposition counts read hottest first, one node's modifiers and calls. With an older engine,
    each says plainly that it has no `ui` commands."""
    t, err = a.call("tree", sim=sim, kind="compose")
    if err and "no ui commands" in t:
        expect("tree kind compose says plainly that this engine has no ui commands", "0.77.0" in t, t)
        t, err = a.call("recompositions", sim=sim)
        expect("... and so does recompositions", err and "no ui commands" in t, t)
        return
    expect("tree kind compose answers views and Compose layout nodes, with their ids", not err and "ui tree rev " in t
           and re.search(r"^ *v\d+ AndroidComposeView .*\[compose host\]", t, re.M) is not None and re.search(r"^ +c\d+ ", t, re.M) is not None, t[:800])
    t, err = a.call("tree", sim=sim, kind="compose", ref="e1")
    expect("... takes an id, not a ref", err and "takes id" in t, t)
    t, err = a.call("recompositions", sim=sim, action="on")
    expect("recompositions on counts, and names composables", not err and "recompositions on" in t and "names on" in t and "recreate" in t, t)
    # The test app's inspect screen recomposes its counter every frame with tick=1: composed after counting began.
    a.call("open_url", sim=sim, url="apksim://inspect?tick=1")
    a.call("wait_for", sim=sim, text="Inspect header", timeout_ms=30000)
    time.sleep(2)
    t, err = a.call("tree", sim=sim, kind="compose", text="Inspect header", up=3, depth=4)
    expect("... its nodes are named with their call sites, and an AndroidView's views say their layout XML", not err
           and re.search(r"c\d+ \w+ InspectActivity\.kt:\d+", t) is not None and "layout=inspect_header" in t, t[:1200])
    # check's properties (#195): from ui node, the nodes inside and the pixels. The counter's background is Color(0.18, 0.49, 0.19).
    t, err = a.call("check", sim=sim, properties=[{"text": "Count", "semantics": "TestTag", "equals": "inspect_count"}, {"text": "Count", "color": "#2E7D32"},
                                                  {"text": "Inspect header", "resource": True, "contains": "inspect_title"}])
    expect("check's properties read a node's semantics from ui node, its fill from the screen and a view's resource id", not err and t.startswith("PASS")
           and "TestTag=inspect_count" in t and '"Count" fill #2' in t and "inspect_title" in t, t)
    t, err = a.call("check", sim=sim, properties=[{"text": "Count", "color": "#1E88E5"}, {"text": "Count", "modifier": "border", "contains": "red"}])
    expect("... one that does not hold fails, with what was read", not err and t.startswith("FAIL") and "should be #1E88E5" in t and "has no modifier border" in t, t)
    t, err = a.call("check", sim=sim, properties=[{"text": "Count", "param": "style"}])
    expect("... and one that says nothing of what it should be is refused before anything is read", err and t.startswith("property 1: say what the value should be"), t)
    t, err = a.call("recompositions", sim=sim)
    first = re.search(r"^(\w+) \S+\.kt:\d+: (\d+) compositions, (\d+) skips \(nodes (c\d+)", t, re.M)
    expect("recompositions answers the composables that ran, the most first, with their nodes", not err and first is not None and int(first.group(2)) > 0, t[:800])
    if first:
        node = first.group(4)
        t, err = a.call("inspect", sim=sim, id=node)
        expect("inspect with an id answers ui node: its composable, modifiers and calls with their counts", not err and f"ui: {node} Compose layout node" in t
               and "modifiers: " in t and "calls: " in t and "compositions" in t, t[:800])
        t, err = a.call("tree", sim=sim, kind="compose", id=node, depth=0)
        expect("... and tree takes the id too, with the path above it", not err and f"subtree of {node}" in t and "\nin: " in t and "×" in t, t[:600])
    a.call("recompositions", sim=sim, action="reset")
    t, err = a.call("recompositions", sim=sim)
    again = re.search(r": (\d+) compositions", t)
    expect("... reset zeroes the counts, which go up again from there", not err and (again is None or first is None or int(again.group(1)) < int(first.group(2))), t[:400])
    t, err = a.call("recompositions", sim=sim, action="off")
    expect("... off stops counting", not err and "recompositions off" in t, t)
    t, err = a.call("recompositions", sim=sim, action="sideways")
    expect("... and an unknown action is refused", err and "action is counts" in t, t)


def more_tools(a, away, trees, state_dir, apk, expect):
    """The tools for the rest of Greenroom: the panes (network, perf, accessibility, background, clipboard, inspect, the
    Device pane's settings), the developer hooks, the recorder, tests and snapshots, and the app, its repositories,
    sessions, jobs, pull requests and agent activity; and which of them answer while the agent is paused."""
    listed = {t["name"] for t in a.rpc("tools/list")["result"]["tools"]}
    want = {"network", "network_rule", "perf", "accessibility", "background", "clipboard", "inspect", "devtools", "recorder", "replay",
            "tests", "snapshots", "app", "workspace", "sessions", "session_action", "jobs", "pull_requests", "matrix", "agent_activity", "launch_settings", "checkpoint", "highlight", "tree", "recompositions", "apps"}
    expect("tools/list has the tools for the rest of Greenroom", want <= listed, sorted(want - listed))
    t, err = a.call("launch")
    sim = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else None
    expect("the session's simulator runs for the pane tools", sim is not None, t)
    if sim is None:
        return
    # The panes
    t, err = a.call("network", sim=sim)
    expect("network answers the requests, or that there are none", not err and (" requests" in t or "no requests yet" in t), t)
    t, err = a.call("network", sim=sim, grep="token")
    expect("network's path and grep go with an id", err and "go with id" in t, t)
    t, err = a.call("network", sim=sim, id=999999)
    expect("network refuses an unknown request id", err and "no request #999999" in t, t)
    t, err = a.call("network_rule", sim=sim, action="add", method="GET", pattern="https://example.invalid/items*", status=503, body='{"error":"x"}')
    expect("network_rule adds a mock and lists it", not err and "rule added" in t and "example.invalid/items*" in t and "answers 503" in t, t)
    t, err = a.call("network_rule", sim=sim, action="add", method="GET", pattern="has space", status=200)
    expect("... refuses a pattern with a space", err and "no spaces" in t, t)
    t, err = a.call("network_rule", sim=sim, action="clear")
    t2, _ = a.call("network_rule", sim=sim)
    expect("... clears them", not err and t2 == "no rules", t + "\n" + t2)
    t, err = a.call("perf", sim=sim, sample_ms=300)
    expect("perf answers frames, memory and cpu", not err and ("frames:" in t or "footprint" in t or "cpu:" in t), t)
    t, err = a.call("accessibility", sim=sim)
    expect("accessibility audits the screen", not err and ("issue" in t.lower() or "no issues" in t.lower()), t)
    t, err = a.call("background", sim=sim)
    expect("background lists jobs, services and alarms", not err and "jobs:" in t and "services:" in t and "alarms:" in t, t)
    t, err = a.call("clipboard", sim=sim, text="greenroom clip")
    t2, err2 = a.call("clipboard", sim=sim)
    expect("clipboard sets and reads the device's clipboard", not err and not err2 and "greenroom clip" in t2, t + "\n" + t2)
    screen, _ = a.call("screen", sim=sim)
    ref = next((l.split()[0] for l in screen.split("\n")[1:] if l.startswith("e")), None)
    t, err = a.call("inspect", sim=sim, ref=ref or "e1")
    expect("inspect describes a node: bounds, tap point, accessibility", not err and "bounds: [" in t and "a tap lands at" in t and "accessibility:" in t, t)
    expect("... and what the trees add: its class, state, the path above it", not err and "class: " in t and "state: " in t and "\nin: " in t, t)
    tree_steps(away, apk, expect)
    # Pointing things out to the person at the Mac: drawn over the picture, nothing sent to the app.
    t, err = a.call("highlight", sim=sim)
    expect("highlight without arguments says nothing is highlighted", not err and "nothing is highlighted" in t, t)
    t, err = a.call("highlight", sim=sim, ref=ref or "e1", note="look here", gesture="tap", seconds=30)
    expect("highlight points at a node for the person", not err and t.startswith(f"{sim} highlighted tap ") and "for 30 s" in t, t)
    t2, _ = a.call("highlight", sim=sim)
    expect("... and answers what shows", "highlighting " in t2 and "s left" in t2, t2)
    after, _ = a.call("screen", sim=sim)
    expect("... without touching the app", after.split("\n")[0] == screen.split("\n")[0], after)
    t, err = a.call("highlight", sim=sim, marks=[{"ref": ref or "e1", "note": "one"}, {"x": 40, "y": 300, "w": 200, "h": 120, "note": "two"}], hold=True)
    expect("highlight takes several marks, held until cleared", not err and "40,300 200x120" in t and "until you clear it" in t, t)
    t, err = a.call("highlight", sim=sim, text="no such text anywhere")
    expect("highlight refuses a node that is not on screen", err and "no node with text" in t, t)
    t, err = a.call("highlight", sim=sim, gesture="tap")
    expect("... and a tap with no place", err and "needs a place" in t, t)
    t, err = a.call("highlight", sim=sim, ref=ref or "e1", steps=[{"gesture": "swipe_up"}])
    expect("... and a mark with steps beside it", err and "not several of them" in t, t)
    t2, _ = a.call("highlight", sim=sim)
    expect("a refused highlight leaves the one that shows", "highlighting " in t2 and "until it is cleared" in t2, t2)
    t, err = a.call("highlight", sim=sim, steps=[{"ref": ref or "e1", "gesture": "tap", "note": "first"}, {"gesture": "swipe_up"}, {"text": "not there yet", "note": "then this"}])
    expect("highlight lays out steps for the person", not err and "3 steps" in t and "(not on screen yet)" in t and "2 swipe up" in t, t)
    t2, _ = a.call("highlight", sim=sim)
    expect("... and says how far they are", "step 1 of 3 is showing" in t2, t2)
    t, err = a.call("highlight", sim=sim, clear=True)
    t2, _ = a.call("highlight", sim=sim)
    expect("highlight clear takes it away", not err and "cleared" in t and "nothing is highlighted" in t2, t + "\n" + t2)
    t, err = a.call("set", sim=sim, setting="statusbar", value="off")
    expect("set takes the Device pane's controls (statusbar off)", not err and t.startswith(f"{sim} statusbar off"), t)
    t, err = a.call("set", sim=sim, setting="thermal", value="melting")
    expect("... and checks their values", err and "not a value it takes" in t, t)
    a.call("set", sim=sim, setting="statusbar", value="on")
    line = lambda s: next((l for l in a.call("simulators")[0].split("\n") if l.startswith(s + " ")), "")
    t, err = a.call("set", sim=sim, setting="audio", value="mute")
    expect("set audio mute mutes a running simulator", not err and t.startswith(f"{sim} audio mute") and "| muted" in line(sim), t + "\n" + line(sim))
    t, err = a.call("set", sim=sim, setting="audio", value="unmute")
    expect("... and unmute plays it again", not err and "| muted" not in line(sim), t + "\n" + line(sim))
    t, err = a.call("set", sim=sim, setting="audio", value="off")
    expect("... off is a launch option, not a value it takes", err and "not a value it takes" in t, t)
    t, err = a.call("devtools", sim=sim)
    expect("devtools status says adb, debugger and traffic", not err and "adb: off" in t and "debugger: off" in t and "traffic: live" in t, t)
    t, err = a.call("devtools", action="har_list")
    expect("devtools har_list answers without a simulator", not err, t)
    t, err = a.call("recorder", sim=sim)
    expect("recorder status: off", not err and "flight recorder is off" in t, t)
    t, err = a.call("recorder", sim=sim, action="on")
    t2, _ = a.call("recorder", sim=sim)
    expect("recorder on turns it on", not err and "recording input" in t and "is on" in t2, t + "\n" + t2)
    t, err = a.call("recorder", sim=sim, action="off")
    expect("... and off", not err and "is off" in t, t)
    # The flight recorder's recording, saved and replayed headless on its own build.
    a.call("recorder", sim=sim, action="on")
    a.call("tap", sim=sim, text="Add")
    a.call("tap", sim=sim, text="Add")
    t, err = a.call("recorder", sim=sim, action="save")
    name = re.match(r"saved (\S+):", t).group(1) if not err and re.match(r"saved \S+:", t) else None
    a.call("recorder", sim=sim, action="off")
    t2, _ = a.call("recorder", action="list")
    expect("recorder save writes a recording that list shows", name is not None and name in t2, t + "\n" + t2)
    if name:
        t, err = a.call("replay", recording=name, timeout_s=200)
        expect("replay replays it headless and says how it went", not err and t.startswith(name + " on its own build: ") and any(w in t for w in ("same", "diverged", "crashed", "cannot replay", "failed")) or "still running" in t, t)
    # Developer hooks: each restarts the app with the same data, in the same place.
    t, err = a.call("devtools", sim=sim, action="debugger_on")
    sim2 = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else sim
    t2, _ = a.call("devtools", sim=sim2)
    expect("devtools debugger_on restarts the app with a JDWP port", not err and "JDWP on localhost:" in t and "debugger: JDWP on localhost:" in t2, t + "\n" + t2)
    t, err = a.call("devtools", sim=sim2, action="debugger_off")
    sim2 = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else sim2
    expect("... and debugger_off detaches it", not err and "debugger detached" in t, t)
    t, err = a.call("devtools", sim=sim2, action="adb_on")
    sim2 = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else sim2
    expect("devtools adb_on answers the adb connect command", not err and ("adb connect localhost:" in t or "adb is starting" in t), t)
    t, err = a.call("devtools", sim=sim2, action="adb_off")
    sim2 = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else sim2
    expect("... and adb_off turns it off", not err and "adb is off" in t, t)
    # A simulator launched fresh restarts on the data it has by now: the restart must not empty it again.
    t, err = away.call("launch", apk=apk, fresh=True)
    fresh = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else None
    def line_of(s):
        return next((l for l in away.call("simulators")[0].split("\n") if l.split()[:1] == [s]), "")
    before = line_of(fresh) if fresh else ""
    slot = re.search(r"--data-slots (\S+)", before)
    t, err = away.call("devtools", sim=fresh, action="debugger_on") if fresh else ("no fresh simulator: " + t, True)
    fresh2 = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else None
    after = line_of(fresh2) if fresh2 else ""
    expect("a fresh launch restarted by devtools keeps its data slot and is not emptied again",
           slot is not None and "--fresh" in before and f"--data-slots {slot.group(1)} " in after + " " and "--fresh" not in after, before + "\n" + t + "\n" + after)
    hook_restarts(away, fresh2 or fresh, state_dir, expect)
    t, err = a.call("devtools", sim=sim2, action="har_record")
    sim2 = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else sim2
    har = re.search(r"to (agent-\S+):", t).group(1) if not err and re.search(r"to (agent-\S+):", t) else None
    t2, err2 = a.call("devtools", sim=sim2, action="har_stop")
    sim2 = re.match(r"(s\d+)", t2).group(1) if not err2 and re.match(r"s\d+", t2) else sim2
    t3, _ = a.call("devtools", action="har_list")
    expect("devtools har_record records traffic to a HAR, har_stop writes it, har_list shows it", har is not None and not err2 and "traffic is live again" in t2 and har in t3, t + "\n" + t2 + "\n" + t3)
    if har:
        t, err = a.call("devtools", sim=sim2, action="har_replay", name=har)
        sim2 = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else sim2
        expect("devtools har_replay answers every request from it", not err and f"answered from {har}" in t, t)
        t, err = a.call("devtools", sim=sim2, action="har_stop")
        sim2 = re.match(r"(s\d+)", t).group(1) if not err and re.match(r"s\d+", t) else sim2
    sim = sim2   # the session's simulator, restarted
    t, err = a.call("replay", recording="nonesuch")
    expect("replay refuses an unknown recording", err and "no recording called nonesuch" in t, t)
    t, err = a.call("tests")
    expect("tests without test_apk answers that there is no run", not err and "no test run yet" in t, t)
    t, err = a.call("tests", test_apk="/etc/hosts")
    expect("tests refuses a file that is not an APK", err and "not an .apk" in t, t)
    t, err = a.call("snapshots")
    expect("snapshots status says what is set up", not err and ("spec" in t), t)
    # The app and its repositories
    t, err = a.call("app")
    expect("app answers the versions and every setting", not err and "engine: apksim" in t and "sessions_warm =" in t and "crash_reports =" in t, t)
    t, err = a.call("app", setting="crash_reports", value="on")
    expect("... refuses the owner's settings", err and "owner's to change" in t, t)
    t, err = a.call("app", setting="sessions_warm", value="4")
    expect("... changes one of the others", not err and t == "sessions_warm: 4", t)
    a.call("app", setting="sessions_warm", value="3")
    t, err = a.call("app", setting="start_muted", value="on")
    t2, _ = a.call("app", setting="start_muted", value="off")
    expect("... whether simulators start muted too", not err and t == "start_muted: on" and t2 == "start_muted: off", t + "\n" + t2)
    t, err = a.call("workspace")
    expect("workspace answers this worktree's repository and its settings", not err and "base_ref = " in t and "default_recipe = " in t, t)
    t, err = a.call("workspace", setting="variant", value="release")
    expect("... changes a setting", not err and "variant = release" in t, t)
    a.call("workspace", setting="variant", value="debug")
    t, err = a.call("workspace", setting="share_maps", value="on")
    expect("... refuses the owner's", err and "owner's to change" in t, t)
    t, err = a.call("workspace", setting="ci_url", value="https://example.invalid/{run_number}/app.apk")
    t2, _ = a.call("workspace")
    expect("... and where CI's APK is fetched from, which it is told all the same", err and "owner's to change" in t and "ci_url = none" in t2 and "ci_fetch = none" in t2, t + "\n" + t2)
    t, err = away.call("workspace")
    expect("workspace from no worktree asks which repository", err and "say which repository" in t, t)
    t, err = away.call("workspace", repo="repo")
    expect("... and takes repo", not err and t.startswith("repo ("), t)
    t, err = a.call("sessions")
    expect("sessions lists the repositories and their sessions", not err and "feat-a" in t and "feat-b" in t and "repo2" in t, t)
    t, err = a.call("session_action", action="close", session="feat-b")
    expect("session_action closes another session's simulator by its branch", not err and ("closed" in t or "no simulator running" in t), t)
    t, err = a.call("session_action", action="open", session="feat-b")
    expect("... and opens it", not err and ("runs feat-b" in t or "is starting" in t), t)
    t, err = a.call("jobs")
    expect("jobs lists the queue", not err and ("running" in t or "no jobs" in t), t)
    t, err = a.call("pull_requests")
    expect("pull_requests lists them", not err and ("pull request" in t.lower() or t.startswith("#")), t)
    t, err = a.call("agent_activity")
    expect("agent_activity has this worktree's calls", not err and "client: mcp-check" in t and "workspace" in t, t)
    # Paused: what only reads still answers, what changes is refused.
    open(state_dir + "/agent-paused-check", "w").write("1")
    try:
        t, err = a.call("app")
        expect("paused: app still answers", not err and "settings:" in t, t)
        t, err = a.call("app", setting="sessions_warm", value="4")
        expect("paused: app setting is refused", err and "paused" in t, t)
        t, err = a.call("network_rule", sim=sim)
        expect("paused: network_rule list answers", not err, t)
        t, err = a.call("network_rule", sim=sim, action="clear")
        expect("paused: network_rule clear is refused", err and "paused" in t, t)
        t, err = a.call("clipboard", sim=sim, text="x")
        expect("paused: clipboard set is refused", err and "paused" in t, t)
        t, err = a.call("highlight", sim=sim, x=10, y=10, note="here")
        t2, err2 = a.call("highlight", sim=sim)
        expect("paused: highlight is refused, and still answers what shows", err and "paused" in t and not err2 and "nothing is highlighted" in t2, t + "\n" + t2)
    finally:
        os.remove(state_dir + "/agent-paused-check")
    t, err = a.call("matrix", apk=apk, devices=["phone"], appearances=["light", "dark"])
    expect("matrix runs one APK on several combinations and answers their ids", not err and "on 2 simulators" in t and t.count(" running") >= 2, t)
    t, err = a.call("matrix", action="close")
    expect("... and closes them", not err and "closed" in t, t)

def hook_restarts(a, sim, state_dir, expect):
    """Every restart by a developer hook starts on the folder of data the app had, with the Settings values it wrote (issue 154)."""
    def held():
        # The folder and the process of the newest simulator, as its engine logs them.
        log = max(glob.glob(state_dir + "/**/simulator-*.log", recursive=True), key=os.path.basename)
        found = re.findall(r"(?m)^\[apksim\] data slot (.+) pid (\d+)$", open(log, errors="replace").read())
        return (found[-1][0], int(found[-1][1])) if found else (None, None)
    def seen(sim):
        a.call("open_url", sim=sim, url="apksim://slot")
        return a.call("wait_for", sim=sim, text="at app start:")[0] + a.call("screen", sim=sim)[0]
    def restart(sim, action):
        t, err = a.call("devtools", sim=sim, action=action)
        m = re.match(r"(s\d+) ", t)
        return (m.group(1) if m and not err else None), t
    if sim is None:
        return
    seen(sim)
    a.call("tap", sim=sim, text="Write")
    folder, _ = held()
    # Run in turn, after a while on its screen, some restarts (2 of 10) came before the old engine had let go.
    for action in ("debugger_off", "adb_on", "adb_off", "debugger_on", "debugger_off", "adb_on"):
        time.sleep(2)
        sim, t = restart(sim, action)
        if sim is None:
            return expect(f"devtools {action} restarts the app", False, t)
        s, (now, _) = seen(sim), held()
        expect(f"{action} restarts on the same folder, with the Settings values and the /sdcard the app wrote",
               now == folder is not None and "at app start: setting=written" in s and "sdcard=written" in s and "OTHER data" not in t, f"{folder} {now}\n{t}\n{s}")
    # The same whenever it lets go: its engine, stopped, outlives its launcher (which is ended 3 s after it was told to
    # quit). A standby that took the launch can; a cold launch's engine is the launcher's own process, so one is waited for.
    def send(pid, which):
        try:
            os.kill(pid, which)
        except ProcessLookupError:
            pass
    def toggle(sim):
        return "adb_on" if "adb: off" in a.call("devtools", sim=sim)[0] else "adb_off"
    def on_standby(sim):
        for _ in range(6):
            _, pid = held()
            if pid and subprocess.run(["ps", "-o", "ppid=", "-p", str(pid)], capture_output=True, text=True).stdout.strip() == "1":
                return sim, pid
            time.sleep(5)   # the next standby gets ready
            new, _ = restart(sim, toggle(sim))
            if new is None:
                return sim, None
            sim = new
        return sim, None
    def stopped(sim, seconds):
        """A restart whose old engine is stopped, and goes on `seconds` later (None: once the answer is there)."""
        sim, pid = on_standby(sim)
        if pid is None:
            return sim, None, ""
        action = toggle(sim)
        send(pid, signal.SIGSTOP)
        go = threading.Timer(seconds or 100, send, (pid, signal.SIGCONT))
        go.start()
        began = time.time()
        try:
            new, t = restart(sim, action)
            return new, time.time() - began, t
        finally:
            go.cancel()
            send(pid, signal.SIGCONT)
    last = sim
    sim, took, t = stopped(sim, 8)
    if took is None:
        print("skip a restart waits for an engine that outlives its launcher: no standby took a launch")
    else:
        s, (now, _) = seen(sim) if sim else "", held()
        expect("a restart waits for an engine that holds the data after its launcher has exited",
               sim is not None and took > 7 and now == folder and "at app start: setting=written" in s and "OTHER data" not in t, f"{took:.1f} s {folder} {now}\n{t}\n{s}")
        # ... for 20 s: then the app is started all the same, and the answer says on what.
        if sim:
            last = sim
            sim, took, t = stopped(sim, None)
            if took is None:
                print("skip ... but not for ever: no standby took a launch")
            else:
                expect("... but not for ever, and says that the app runs on other data", sim is not None and took > 20 and "on OTHER data of its slot" in t, f"{took:.1f} s {t}")
    sim = sim or last
    if sim:
        process_restarts(a, sim, held, seen, expect)
        a.call("close", sim=sim)

def process_restarts(a, sim, held, seen, expect):
    """An app that restarts its own process (the test app's apksim://exit?kind=restart) comes back in the same simulator (issue 177)."""
    def line_of():
        return next((l for l in a.call("simulators")[0].split("\n") if l.split()[:1] == [sim]), "")
    def adb_port():
        m = re.search(r"adb: on, adb connect localhost:(\d+)", a.call("devtools", sim=sim)[0])
        return m.group(1) if m else None
    restarted = "--- the app restarted its own process"
    if "adb: on" not in a.call("devtools", sim=sim)[0]:
        t, err = a.call("devtools", sim=sim, action="adb_on")
        sim = re.match(r"(s\d+) ", t).group(1) if not err and re.match(r"s\d+ ", t) else sim
    seen(sim)
    a.call("network_rule", sim=sim, action="add", method="GET", pattern="https://example.invalid/*", status=204)
    a.call("label", sim=sim, name="the one that restarts")
    a.call("set", sim=sim, setting="audio", value="mute")
    old_ref = next((w for w in a.call("screen", sim=sim)[0].split() if re.fullmatch(r"e\d+", w)), None)
    (folder, _), adb = held(), adb_port()
    # The answer of the call that brought it about may come before the app is gone, or after it is back: the next ones wait.
    t, err = a.call("open_url", sim=sim, url="apksim://exit?kind=restart")
    t2, err2 = a.call("tap", sim=sim, ref=old_ref)
    expect("a reference from before an app's restart of its own process is refused, and the answer says it restarted",
           err2 and "is not on screen" in t2 and (restarted in t) != (restarted in t2), f"{old_ref}\n{t}\n{t2}")
    screen, err = a.call("screen", sim=sim)
    expect("... which is said once, and the same simulator answers the app's first screen",
           not err and restarted not in screen and "MainActivity" in screen and len(re.findall(r"(?m)^e\d+ ", screen)) > 2, screen)
    expect("... runs, with the name it was given", " running " in line_of() and "the one that restarts" in line_of(), line_of())
    expect("... and muted, as it was", "| muted" in line_of(), line_of())
    t, err = a.call("tap", sim=sim, text="Add")
    expect("... and takes a tap", not err and "~ e" in t, t)
    t, _ = a.call("network_rule", sim=sim)
    expect("... its network rules are gone", t == "no rules", t)
    now = adb_port()
    expect("... adb has the port its new engine took", adb is not None and now is not None and now != adb, f"{adb} {now}")
    t, err = a.call("screenshot", sim=sim)
    expect("... and it has a picture", not err, t)
    s, (f, _) = seen(sim), held()
    expect("... on the same data", f == folder and folder is not None and "at app start: setting=written" in s and "sdcard=written" in s, f"{folder} {f}\n{s}")
    # Text that is waited for across a restart is looked for on the app that came back.
    a.call("open_url", sim=sim, url="apksim://exit?kind=restart")
    t, err = a.call("wait_for", sim=sim, text="Add")
    expect("wait_for goes on over a restart", not err and " running " in line_of(), t)
    # A call that comes while it is away waits for it; closed then, it ends.
    a.call("open_url", sim=sim, url="apksim://exit?kind=restart")
    t, err = a.call("screen", sim=sim)
    expect("... a third restart too", not err and " running " in line_of(), t)
    # The fourth within a minute is a loop to the engine: the simulator ends, and says why.
    a.call("open_url", sim=sim, url="apksim://exit?kind=restart")
    line, end = line_of(), time.time() + 30
    while " running " in line and time.time() < end:
        time.sleep(0.5)
        line = line_of()
    expect("the fourth restart within a minute ends the simulator, which says why", "ended (exit" in line and "it restarted 4 times within 60 s" in line, line)
    t, err = a.call("screen", sim=sim)
    expect("... as a call on it does", err and "it restarted 4 times within 60 s" in t, t)

def checkpoints(a, away, trees, state_dir, root, apk, other_signer, slot, wait, expect):
    """App data saved under a name and launched again: on a copy each time, for that app alone, and never over other data."""
    store, data = state_dir + "/checkpoints", state_dir + "/engine/cache/data"
    def folders(sl):
        return [d for d in glob.glob(f"{data}/*/{sl}-*") if not d.endswith(".device")]
    def put(folder, name):
        open(f"{folder}/{name}", "w").write("kept")
    def has(folder, name):
        return os.path.exists(f"{folder}/{name}")
    def sim_in(t):
        m = re.match(r"(s\d+) ", t)
        return m.group(1) if m else None
    def line_of(sim):
        return next((l for l in a.call("simulators")[0].split("\n") if l.startswith(sim + " ")), "") if sim else ""
    def folder_of(sim):
        m = re.search(r"--data-slots (\S+?)[ \]]", line_of(sim))
        found = folders(m.group(1)) if m else []
        return found[0] if len(found) == 1 else None
    def serial(sim):
        # What the app itself was told (the test app logs Build.getSerial() in Application.onCreate): never the algorithm.
        m = re.search(r"identity: serial=(\S+)", a.call("logs", sim=sim, filter="identity:")[0]) if sim else None
        return m.group(1) if m else None
    def at_start(sim):
        # The test app's screen for it: the Settings value and the file in /sdcard that Application.onCreate saw, and the typed values.
        a.call("open_url", sim=sim, url="apksim://slot")
        return a.call("wait_for", sim=sim, text="at app start:")[0] + a.call("screen", sim=sim)[0]
    def android_id(folder):
        m = re.search(r"(?m)^secure/android_id=(\S+)", open(folder + "/settings.properties").read()) if os.path.exists(folder + "/settings.properties") else None
        return m.group(1) if m else None
    expect("checkpoint list: none yet", a.call("checkpoint")[0].startswith("no checkpoints"))
    t, err = a.call("launch")
    sim = sim_in(t)
    own = folders(slot(trees["a"]))
    expect("the session's simulator runs, on one data folder", not err and sim is not None and len(own) == 1, f"{t} {own}")
    if sim is None or len(own) != 1:
        return
    own = own[0]
    package = os.path.basename(os.path.dirname(own))
    put(own, "signed-in-marker")
    told = serial(sim)
    at_start(sim)
    for bad in ("", ".", "../x", "a/b", "a.b", "Signed", "a b", "-a", "a\n", "x" * 33):
        t, err = a.call("checkpoint", action="save", name=bad, sim=sim)
        t2, err2 = a.call("launch", data=bad)
        t3, err3 = a.call("checkpoint", action="delete", name=bad)
        expect(f"a checkpoint cannot be named {bad!r}", err and err2 and err3 and all("checkpoint's name is" in x for x in (t, t2, t3)), t + "\n" + t2 + "\n" + t3)
    expect("... and nothing was written, the simulator not restarted", not os.path.exists(store) and line_of(sim) != "")
    w, werr = a.call("tap", sim=sim, text="Write")   # in Settings and /sdcard, and saved at once
    t, err = a.call("checkpoint", action="save", name="signed-in", sim=sim)
    new = sim_in(t)
    expect("checkpoint save says it stopped the app, and the simulator's new id", not err and "saved checkpoint signed-in" in t and "stopped" in t and new not in (None, sim), t)
    keys = ["global/apksim_slot_check", "global/apksim_slot_int", "secure/apksim_slot_long", "system/apksim_slot_float"]
    expect("... and which Settings values it keeps: their keys, never a value", not werr and all(k in t for k in keys) and "android_id" not in t and not any(v in t for v in ("=", "1234567890123", "1.25")), w + "\n" + t)
    kept = f"{store}/{package}/signed-in"
    expect("... it is in the state folder, whole", has(kept + "/data", "signed-in-marker") and has(kept, "checkpoint.json") and os.listdir(f"{store}/{package}") == ["signed-in"], str(glob.glob(store + "/**", recursive=True))[:400])
    expect("... readable by the user alone", all(oct(os.stat(p).st_mode & 0o777) == m for p, m in ((store, "0o700"), (f"{store}/{package}", "0o700"), (kept, "0o700"), (kept + "/checkpoint.json", "0o600"))))
    expect("... and the session's simulator is on its own data again", has(own, "signed-in-marker") and folders(slot(trees["a"])) == [own] and "(session feat-a)" in line_of(new), line_of(new))
    put(own, "later-marker")
    t, err = a.call("checkpoint", action="save", name="signed-in", sim=new)
    expect("a name that is taken is refused, the simulator not stopped", err and "overwrite" in t and line_of(new) != "", t)
    t, err = a.call("checkpoint", action="save", name="signed-in", sim=new, overwrite=True)
    sim = sim_in(t)
    expect("... and replaced with overwrite", not err and has(kept + "/data", "later-marker") and os.listdir(f"{store}/{package}") == ["signed-in"], t)
    t, err = a.call("checkpoint", action="list")
    expect("checkpoint list says whose it is", not err and t.startswith(f"signed-in | {package} | ") and "saved" in t, t)
    # Launched: beside the session's simulator, on a copy.
    t, err = a.call("launch", data="signed-in")
    beside = sim_in(t)
    copy = folder_of(beside)
    expect("launch with data runs beside the session's simulator", not err and "throwaway copy" in t and "(session feat-a)" in line_of(beside) and line_of(sim) != "" and beside != sim, t + "\n" + line_of(beside))
    expect("... on a copy of the checkpoint, in a throwaway slot", copy is not None and os.path.basename(copy).startswith("gc") and has(copy, "signed-in-marker"), str(copy))
    if copy is None:
        return
    # The same device to the app: the Settings values it wrote, /sdcard, its ANDROID_ID and its serial number.
    seen = at_start(beside)
    expect("... with the Settings values and the /sdcard the app wrote, from its first line", "at app start: setting=written" in seen and "sdcard=written" in seen and "int=42 long=1234567890123 float=1.25" in seen, seen)
    expect("... the ANDROID_ID", wait(lambda: android_id(copy + ".device"), 10) == android_id(own + ".device") is not None, f"{android_id(copy + '.device')} {android_id(own + '.device')}")
    got = serial(beside)
    expect("... and the serial number (as another one the app, or its server, would not know the device)", told is not None and got == told, f"{told} {got}")
    put(copy, "changed-in-copy")
    t, err = a.call("devtools", sim=beside, action="debugger_on")
    again = sim_in(t)
    expect("... which a restart keeps, the session's still", not err and folder_of(again) == copy and has(copy, "changed-in-copy") and has(copy, "signed-in-marker") and "(session feat-a)" in line_of(again), t + "\n" + line_of(again))
    expect("... and neither the checkpoint nor the session's data has what it wrote", not has(kept + "/data", "changed-in-copy") and not has(own, "changed-in-copy"))
    got = serial(again)
    expect("... the serial still", told is not None and got == told, f"{told} {got}")
    t, err = a.call("checkpoint", action="save", name="saved-again", sim=again)
    again = sim_in(t)
    t2, err2 = a.call("launch", data="saved-again")
    got = serial(sim_in(t2))
    expect("one saved from a launch of another has the first one's serial", not err and not err2 and got == told, f"{told} {got}\n{t}\n{t2}")
    a.call("close", sim=sim_in(t2) or "none")
    # One from before the serial was kept is launched as it was then.
    record = f"{store}/{package}/saved-again/checkpoint.json"
    old = json.load(open(record))
    expect("the record has the serial", old.pop("serial", None) == told, str(old))
    json.dump(old, open(record, "w"))
    t, err = a.call("launch", data="saved-again", options="--setting global:apksim_slot_check=seeded --setting global:apksim_slot_int=42")
    got = serial(sim_in(t))
    expect("a checkpoint with no serial in its record is launched, on the copy's own", not err and got not in (None, told), f"{told} {got}\n{t}")
    expect("a launch's --setting wins, and the answer names the one it replaced", "replaces what the checkpoint keeps of: global/apksim_slot_check)" in t and "setting=seeded" in at_start(sim_in(t)), t)
    a.call("close", sim=sim_in(t) or "none")
    t, err = a.call("launch", data="signed-in", options="--serial CHECK12345")
    got = serial(sim_in(t))
    expect("... and so does its --serial", not err and got == "CHECK12345", f"{got}\n{t}")
    a.call("close", sim=sim_in(t) or "none")
    a.call("checkpoint", action="delete", name="saved-again")
    second = f"{root}/second copy [1].apk"   # a name some tools read as a pattern, with a file it would match
    shutil.copy(apk, second)
    open(f"{root}/second copy 1.apk", "w").write("not an APK")
    t, err = away.call("launch", apk=second, data="signed-in")
    other = sim_in(t)
    copy2 = folder_of(other)
    expect("another copy of the APK, from no worktree, starts on it too", not err and copy2 not in (None, copy) and has(copy2, "signed-in-marker") and "(session" not in line_of(other), t + "\n" + line_of(other))
    t, err = away.call("launch", apk=other_signer, data="signed-in")
    expect("an APK of the same package with another signature does not get the data", err and "signature" in t, t)
    for extra in ({"fresh": True}, {"options": "--fresh"}):
        t, err = a.call("launch", data="signed-in", **extra)
        expect(f"data with {extra} is refused", err and "do not go together" in t, t)
    t, err = a.call("launch", data="nonesuch")
    expect("an unknown name is refused, with the ones there are", err and package in t and "signed-in" in t, t)
    t, err = a.call("launch", fresh=True)
    empty = folder_of(sim_in(t))
    expect("a fresh launch afterwards is empty", not err and empty is not None and not has(empty, "signed-in-marker"), t)
    a.call("close", sim=sim_in(t))
    # One whose record cannot be read is not replaced unasked, goes to no APK, and can be deleted.
    os.makedirs(f"{store}/{package}/broken/data")
    t, err = a.call("checkpoint", action="save", name="broken", sim=sim)
    t2, err2 = a.call("launch", data="broken")
    t3, err3 = a.call("checkpoint", action="delete", name="broken")
    expect("a checkpoint with no readable record is kept, not launched, and can be deleted", err and "overwrite" in t and err2 and "signature" in t2 and not err3 and not os.path.exists(f"{store}/{package}/broken"), t + "\n" + t2 + "\n" + t3)
    os.utime(second)
    t, err = away.call("checkpoint", action="save", name="replaced", sim=other)
    expect("a simulator whose APK file was replaced since is not saved", err and "has changed since" in t and line_of(other) != "", t)
    # Saved from a simulator launched fresh: its data is saved, and still there when it has started again.
    t, err = away.call("launch", apk=apk, fresh=True)
    fresh = sim_in(t)
    put(folder_of(fresh), "fresh-marker")
    # The settings file is the app's to write: a link is not followed out, and only plain keys are named.
    open(f"{root}/outside.properties", "w").write("global/from_outside=x\n")
    file = folder_of(fresh) + ".device/settings.properties"
    wait(lambda: android_id(os.path.dirname(file)), 10)
    os.remove(file)
    os.symlink(f"{root}/outside.properties", file)
    t, err = away.call("checkpoint", action="save", name="from-fresh", sim=fresh)
    again_fresh = sim_in(t)
    expect("a simulator launched fresh can be saved, and keeps its data", not err and has(f"{store}/{package}/from-fresh/data", "fresh-marker") and has(folder_of(again_fresh) or "/nowhere", "fresh-marker"), t + "\n" + line_of(again_fresh))
    expect("a link in place of its settings is not read", "which Settings values it keeps could not be read" in t and "from_outside" not in t, t)
    wait(lambda: not os.path.islink(file), 10)
    open(file, "w").write("# a comment=1\nsecure/android_id=0123456789abcdef\nglobal/one=a \\\n  global/two=b\n\\!system/gone=\nglobal/do\\ as\\ I\\ say=c\n")
    t, err = away.call("checkpoint", action="save", name="from-fresh", sim=again_fresh, overwrite=True)
    again_fresh = sim_in(t)
    expect("... nor a value or a key of words answered", not err and "it keeps 3 Settings values: global/one, system/gone (deleted), 1 more." in t, t)
    open(state_dir + "/agent-paused-check", "w").write("1")
    try:
        expect("paused: checkpoint list answers", not a.call("checkpoint", action="list")[1])
        refused = [a.call("checkpoint", action="delete", name="signed-in"), a.call("checkpoint", action="save", name="p", sim=sim), a.call("launch", data="signed-in")]
        expect("paused: save, delete and a launch are refused", all(err and "paused" in t for t, err in refused), str(refused))
    finally:
        os.remove(state_dir + "/agent-paused-check")
    t, err = a.call("checkpoint", action="delete", name="signed-in", package="com.example.other")
    expect("delete of another app's checkpoint finds none", err and os.path.isdir(kept), t)
    t, err = a.call("checkpoint", action="delete", name="signed-in")
    expect("checkpoint delete removes it, and not the copy that runs", not err and not os.path.exists(kept) and has(copy, "signed-in-marker") and line_of(again) != "", t)
    t, err = a.call("launch", data="signed-in")
    expect("... which can then not be launched", err and "from-fresh" in t, t)
    t, err = a.call("checkpoint", action="delete", name="from-fresh")
    t2, err2 = a.call("launch", data="from-fresh")
    expect("the last one deleted, the app has none", not err and err2 and "it has none" in t2 and os.listdir(store) == [], t + "\n" + t2)
    for s in (again, other, again_fresh):
        a.call("close", sim=s or "none")
    # The app looks ten seconds after an engine has exited, and again while the copy is held. How long an engine takes
    # to exit is the Mac's to say (a busy one took more than the 40 s this step once gave the two together), so the
    # two are told apart: first no engine holds a copy's lock, then the copies go.
    def let_go(p):
        try:
            with open(p + "/.lock", "r+") as f:
                fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except FileNotFoundError:
            return True
        except OSError:
            return False
    began = time.time()
    exited = wait(lambda: all(let_go(p) for p in (copy, copy2) if p), 120)
    exit_took = time.time() - began
    gone = wait(lambda: not any(p and os.path.exists(p) for p in (copy, copy2)), 45)
    expect("a copy goes when its simulator is closed", exited and gone,
           f"engines let go: {exited} after {exit_took:.0f} s; gone {time.time() - began:.0f} s after the close: {gone}; left: {glob.glob(data + '/*/gc*')}")
    expect("... the session's data does not", has(own, "signed-in-marker"))
    # Something still holds the copy's lock when the app looks, ten seconds after its simulator ended (the engine's
    # own programs can, on a busy Mac). One look then left the copy until the app was opened again: it looks again.
    t, err = away.call("launch", apk=apk, fresh=True)   # from no session: a copy of its own, which goes when it closes
    held_sim = sim_in(t)
    held = folder_of(held_sim)
    lock = None
    if held and os.path.basename(held).startswith("gf") and os.path.exists(held + "/.lock"):
        lock = open(held + "/.lock", "r+")
        away.call("close", sim=held_sim)
        def taken():
            try:
                fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return True
            except OSError:
                return False
        got = wait(taken, 120)   # the engine lets go of it as it exits
        time.sleep(14)          # past the app's first look
        still = os.path.exists(held)
        lock.close()
        expect("a copy that is still held when the app first looks is left then, and goes at a later look",
               got and still and wait(lambda: not os.path.exists(held), 40), f"lock taken {got}, there after the first look {still}, there now {os.path.exists(held)}")
    else:
        expect("a fresh launch from no session has a copy of its own, with a lock to hold", False, f"{held}\n{t}")

def mp4_has_video(path):
    """A video track: a `hdlr` box whose handler type is `vide`, inside a file with a `moov`."""
    data = open(path, "rb").read()
    if b"moov" not in data:
        return False
    return any(data[i + 12:i + 16] == b"vide" for i in (m.start() for m in re.finditer(b"hdlr", data)))

def session_tools(a, b, away, trees, repo2, state_dir, root, recipe, built_apk, base_apk, key_of, apk, slot, wait, expect, Shim, up):
    """session, build, changes, screenshot's screen and the recording of the agent's session (W5b)."""
    def sim_of(shim, branch):
        sims, _ = shim.call("simulators")
        return next((l.split()[0] for l in sims.split("\n") if f"(session {branch})" in l and "--fresh" not in l), None), sims
    nowhere = "not a worktree of a repository added to Greenroom"
    # session
    t, err = a.call("session")
    expect("session answers the branch, commit and that it is clean", not err and re.match(r"feat-a [0-9a-f]{7} \(clean", t), t)
    expect("... its build, the default recipe, the base and the simulator",
           "build: " in t and "default recipe: local" in t and "base: main" in t and re.search(r"simulator: s\d+ running", t), t)
    for tool in ("session", "build", "changes"):
        t, err = away.call(tool)
        expect(f"{tool} from a folder with no session fails clearly", err and nowhere in t, t)
    t, err = away.call("screenshot", screen="s1")
    expect("screenshot with a screen from no session fails clearly", err and nowhere in t, t)

    # The recording of an agent's session: a few actions, then 3 s of nothing (the check's idle time; 60 s by default).
    videos = lambda: set(glob.glob(state_dir + "/evidence/*/video/agent-*.mp4"))
    sid, _ = sim_of(a, "feat-a")
    # Earlier steps of this check were recorded too: let those recordings end (3 s idle), then count from here.
    wait(lambda: not glob.glob(state_dir + "/evidence/*/video/*.part"), 30)
    before = videos()
    for call in (lambda: a.call("screen", sim=sid), lambda: a.call("check", sim=sid, visible=["FAB clicks"]), lambda: a.call("tap", sim=sid, text="Add"),
                 lambda: a.call("tap", sim=sid, text="Add")):
        call()
    t, _ = a.call("session")
    expect("session says it is being recorded while it is", "recording: " in t and ".mp4" in t, t)
    new = wait(lambda: (videos() - before) and not glob.glob(state_dir + "/evidence/*/video/*.part"), 30)
    files = sorted(videos() - before)
    steps_rows = lambda f: [json.loads(l) for l in open(os.path.dirname(f) + "/steps.jsonl")] if os.path.exists(os.path.dirname(f) + "/steps.jsonl") else []
    files = [f for f in files if [r["tool"] for r in steps_rows(f) if r["video"] == os.path.basename(f)][:4] == ["screen", "check", "tap", "tap"]] or files
    expect("a few actions leave an agent-*.mp4 under the build's evidence", bool(new) and bool(files), str(glob.glob(state_dir + "/evidence/*/*")))
    if files:
        expect("... with a video track", mp4_has_video(files[0]) and os.path.getsize(files[0]) > 2000, files[0])
        steps = os.path.dirname(files[0]) + "/steps.jsonl"
        rows = [json.loads(l) for l in open(steps)] if os.path.exists(steps) else []
        mine = [r for r in rows if r["video"] == os.path.basename(files[0])]
        expect("... and steps.jsonl beside it lists the calls", [r["tool"] for r in mine][:4] == ["screen", "check", "tap", "tap"] and all("time" in r and "summary" in r for r in mine), json.dumps(mine)[:400])
        expect("... and a chapters file with a chapter per call", os.path.exists(files[0][:-4] + ".chapters.json") and len(json.load(open(files[0][:-4] + ".chapters.json"))) >= 4,
               str(glob.glob(os.path.dirname(files[0]) + "/*")))
    # What is stored of the calls: never typed text, a link's query, a setting's value or the text of a tap or wait.
    wait(lambda: not glob.glob(state_dir + "/evidence/*/video/*.part"), 30)
    secret, query = "hunter2-SECRET-text", "SECRETQUERY"
    a.call("tap", sim=sid, text="Trips")
    a.call("type", sim=sid, text=secret, tap_text="Trip note")
    a.call("open_url", sim=sid, url=f"apksim://composeapp/trips?token={query}#fragbit")
    a.call("broadcast", sim=sid, action="dev.apksim.testapp.SET_FLAG", extras=[f"es:name={secret}"])
    a.call("set", sim=sid, setting="appearance", value="dark")
    a.call("set", sim=sid, setting="appearance", value="light")
    a.call("wait_for", sim=sid, text="Italian vacation", timeout_ms=3000)
    wait(lambda: not glob.glob(state_dir + "/evidence/*/video/*.part") and glob.glob(state_dir + "/evidence/*/video/steps.jsonl"), 30)
    stored = ""
    for f in glob.glob(state_dir + "/evidence/*/video/steps.jsonl") + glob.glob(state_dir + "/evidence/*/video/*.chapters.json"):
        stored += open(f).read().replace("\\/", "/")   # JSON may escape slashes
    mp4s = "".join(open(f, "rb").read().decode("latin-1") for f in glob.glob(state_dir + "/evidence/*/video/agent-*.mp4"))
    expect("steps.jsonl and the chapters say how much was typed, not what", f"typed {len(secret)} characters" in stored and secret not in stored and secret not in mp4s and "SECRET" not in stored, stored[-600:])
    expect("... an app's own link as its scheme alone", "open_url: apksim" in stored and "composeapp" not in stored and query not in stored and "fragbit" not in stored, "open lines: " + " | ".join(l for l in stored.replace("}", "\n").split("\n") if "open" in l or query in l or "fragbit" in l)[:600])
    expect("... a broadcast as its action, without its extras", "broadcast: dev.apksim.testapp.SET_FLAG" in stored and "es:name" not in stored, stored[-600:])
    expect("... a setting without its value, a tapped or awaited text by its length",
           '"set: appearance"' in stored and "dark" not in stored and "wait_for: text of 16 characters" in stored and "Italian vacation" not in stored and "Trip note" not in stored, stored[-600:])
    # The per-repository switch, off for the second repository.
    c = Shim(repo2)
    t, err = c.call("launch")
    expect("a repository with its recording off still launches", not err and "launched" in t, t)
    before = videos()
    sid2, _ = sim_of(c, "main")
    for _ in range(3):
        c.call("tap", sim=sid2, text="Add")
    time.sleep(6)
    expect("... and its agent's actions are not recorded", videos() == before, str(videos() - before))

    # build, with a stand-in recipe as the workspace's local one.
    sidb, _ = sim_of(b, "feat-b")
    key = key_of(built_apk)
    open(root + "/recipe-sleep", "w").write("x")
    answer = []
    th = threading.Thread(target=lambda: answer.append(b.call("build", timeout_s=240)))
    th.start()
    time.sleep(2.5)
    t0 = time.time()
    t, err = a.call("session")
    expect("another agent call answers while a build runs", th.is_alive() and not err and "feat-a" in t and time.time() - t0 < 5, f"{time.time() - t0:.1f} s, build alive {th.is_alive()}")
    th.join(120)
    os.remove(root + "/recipe-sleep")
    t, err = answer[0] if answer else ("no answer", True)
    expect("build runs the recipe and answers the new build's key", not err and t.startswith(f"built {key} with the local recipe"), t)
    env_seen = open(root + "/recipe-env.txt").read() if os.path.exists(root + "/recipe-env.txt") else ""
    expect("... told never to dispatch a CI workflow", "GREENROOM_CI_DISPATCH=0" in env_seen and "GREENROOM_REF=feat-b" in env_seen, env_seen)
    reloaded = wait(lambda: (lambda sims: f"/builds/{key}/app.apk" in "".join(l for l in sims.split("\n") if "(session feat-b)" in l and "--fresh" not in l))(b.call("simulators")[0]), 60)
    expect("... and the session's simulator reloads on it", bool(reloaded), b.call("simulators")[0])
    t, _ = b.call("session")
    expect("session then shows that build, current", f"[{key}]" in t and "current" in t, t)
    t, err = b.call("build", launch=True, timeout_s=120)
    expect("build with launch answers the build, then the launch of what it built, in one call",
           not err and t.startswith("built ") and len(t.split("\n")) > 2 and re.search(r"\bs\d+\b", t.split("\n", 1)[1]), t[:400])
    open(root + "/recipe-fail", "w").write("x")
    t, err = b.call("build", timeout_s=120)
    expect("a failing recipe answers the log's error lines", err and "build failed" in t and "unresolved reference: boom" in t, t)
    os.remove(root + "/recipe-fail")
    t, err = b.call("build", recipe="remote")
    expect("the remote recipe without the person's yes is refused, saying who can give it",
           err and "allow it in Greenroom" in t and "cannot give that yes" in t, t)
    t, err = b.call("build", recipe="nonesuch")
    expect("an unknown recipe is refused", err and "no recipe called nonesuch" in t, t)
    open(state_dir + "/agent-paused-check", "w").write("1")
    t, err = b.call("build")
    expect("with the pause switch on, build is refused", err and "paused" in t, t)
    t, err = a.call("changes", base=base_apk)
    expect("... and so is changes", err and "paused" in t, t)
    t, err = b.call("session")
    expect("... while session still answers", not err and "feat-b" in t, t)
    os.remove(state_dir + "/agent-paused-check")

    # changes. First what needs no walk.
    # A commit nothing built (no stored build, no CI, no worktree on it): a branch one commit ahead of main.
    tree_sha = subprocess.run(["/usr/bin/git", "rev-parse", "HEAD^{tree}"], cwd=root + "/repo", capture_output=True, text=True).stdout.strip()
    head_sha = subprocess.run(["/usr/bin/git", "rev-parse", "HEAD"], cwd=root + "/repo", capture_output=True, text=True).stdout.strip()
    ghost = subprocess.run(["/usr/bin/git", "-c", "user.name=Check", "-c", "user.email=check@example.invalid", "commit-tree", tree_sha, "-p", head_sha, "-m", "unbuilt"],
                           cwd=root + "/repo", capture_output=True, text=True).stdout.strip()
    subprocess.run(["/usr/bin/git", "branch", "ghost", ghost], cwd=root + "/repo", check=True)
    t, err = a.call("changes", base="ghost")
    expect("a base nothing built is answered as text saying what would build it, and starts nothing",
           not err and "no build of" in t.lower() and "Nothing was started" in t and not glob.glob(state_dir + "/changes/*"), t)
    for bad in ("/etc/hosts", "/no/such/dir/x.apk", "relative.apk"):
        t, err = a.call("changes", base=bad)
        expect(f"a base path that is not a readable .apk file is refused ({bad})", err and (".apk" in t), t)
    t, err = a.call("changes", base="no-such-branch")
    expect("a base that does not exist is an error", err and "No branch or commit called" in t, t)
    # Against the same build: a walk of both, no differences.
    own = trees["a"] + "/app/build/outputs/apk/debug/app-debug.apk"
    t, err = a.call("changes", base=own, timeout_s=280)
    expect("changes against the same build answers no differences",
           not err and "the same build" in t and not re.search(r"^[+~-] ", t, re.M) and "0 new, 0 changed, 0 gone" in t, t)
    expect("... and counts crashes", "crashes: none" in t, t)
    # Against another build whose launches differ (the base is launched with a different Settings value).
    t, err = a.call("changes", base=base_apk, timeout_s=280)
    lines = [l for l in t.split("\n") if l.startswith("~ ")]
    expect("changes against a base that looks different answers a ~ line with its pixels", not err and len(lines) == 1 and re.search(r": [0-9,]+ px differ.* \[[^\]]+\]$", lines[0]), t)
    sid_screen = re.search(r"\[([^\]]+)\]$", lines[0]).group(1) if lines else ""
    for side in ("head", "base", "diff"):
        r = a.rpc("tools/call", {"name": "screenshot", "arguments": {"screen": sid_screen, "side": side, "max_size": 400}}).get("result", {})
        images = [x for x in r.get("content", []) if x["type"] == "image"]
        expect(f"screenshot with that screen id returns the {side} capture", not r.get("isError") and len(images) == 1 and len(images[0]["data"]) > 1000, json.dumps(r)[:300])
    t, err = a.call("screenshot", screen="nonesuch")
    expect("an unknown screen id is an error", err and "no head capture" in t, t)
    # The repository's skin and launch options (LaunchSettings): read, changed, shown by session, used by the next launch.
    t, err = a.call("launch_settings")
    expect("launch_settings answers no skin and no options, and the stored skins", not err and "skin: none" in t and "options: none" in t and "galaxy-s25" in t, t)
    t, err = a.call("launch_settings", skin="nonesuch")
    expect("... refuses a skin that is not stored", err and "no stored skin called nonesuch" in t, t)
    t, err = a.call("launch_settings", skin="galaxy-s25", options="--timezone Europe/Berlin --headless --data-slots x")
    expect("... saves a skin and options, leaving out Greenroom's own", not err and "skin: galaxy-s25" in t and "options: --timezone Europe/Berlin --headless --data-slots x" in t
           and "left out" in t and "--data-slots x" in t.split("left out")[1] and "--skin galaxy-s25" in t, t)
    t, err = a.call("session")
    expect("session shows them", not err and "launch: skin galaxy-s25, options --timezone Europe/Berlin" in t, t)
    t, err = b.call("launch_settings")
    expect("the other worktree of the repository has them too", not err and "skin: galaxy-s25" in t, t)
    t, err = a.call("launch", fresh=True)
    sims, _ = a.call("simulators")
    expect("a launch for the session takes the skin and the options, without the left-out ones",
           not err and "skin galaxy-s25" in t and "--skin galaxy-s25" in sims and "--timezone Europe/Berlin" in sims and "--headless --data-slots x" not in sims, t + "\n" + sims)
    t, err = away.call("launch", apk=apk, fresh=True, skin="galaxy-a56", options="--font-scale 1.3 --window front")
    sims, _ = away.call("simulators")
    expect("launch takes skin and options of its own, leaving out Greenroom's", not err and "skin galaxy-a56" in t and "left out" in t and "--font-scale 1.3" in sims, t + "\n" + sims)
    t, err = a.call("launch_settings", skin="", options="")
    expect("... and clears them", not err and "skin: none" in t and "options: none" in t, t)

    # Launch profiles: named options for any APK, from any folder.
    t, err = away.call("launch_settings")
    expect("launch_settings outside a worktree answers the skins and no profiles", not err and "galaxy-s25" in t and "launch profiles: none" in t and "repository: none" in t, t)
    t, err = away.call("launch_settings", options="--locale de-DE")
    expect("... and refuses the repository's options there", err and nowhere in t, t)
    t, err = away.call("launch", apk=apk, profile="nonesuch")
    expect("launch refuses a profile there is none of", err and "no launch profile called nonesuch" in t and "none is saved" in t, t)
    for bad in ("", "Big Screen", "../x", "-x", "a" * 65):
        t, err = away.call("launch_settings", profile=bad, options="--locale de-DE")
        expect(f"a profile cannot be called {bad[:12]!r}", err and "a profile's name" in t, t)
    for line in ("", "--fresh --headless", "phone --locale de-DE"):
        t, err = away.call("launch_settings", profile="small", options=line)
        expect(f"a profile cannot be {line!r}", err and "option" in t, t)
    t, err = away.call("launch_settings", profile="small", options="--device tablet --font-scale 1.3 --setting 'global some name=a b' --fresh --data-slots x")
    expect("launch_settings saves a profile, leaving out Greenroom's own options and --fresh", not err and "saved profile small:" in t
           and "options: --device tablet --font-scale 1.3 --setting 'global some name=a b'\n" in t and "--fresh" in t.split("left out")[1] and "--data-slots x" in t, t)
    t, err = away.call("launch_settings", profile="small", options="--device tablet --font-scale 1.3 --timezone Europe/Berlin")
    expect("... and says so when it replaces one", not err and "saved profile small (replaced" in t, t)
    t, err = a.call("launch_settings")
    expect("the profile is listed in a worktree, whose own settings stay", not err and "  small: --device tablet --font-scale 1.3 --timezone Europe/Berlin" in t and "options: none" in t, t)
    t, err = a.call("launch_settings", profile="small")
    expect("... and answered by name", not err and t.startswith("profile small: --device tablet"), t)
    t, err = away.call("launch", apk=apk, profile="other")
    expect("an unknown profile's error lists the known ones", err and "the profiles are small" in t, t)
    t, err = away.call("launch", apk=apk, fresh=True, profile="small", font_scale=1.1)
    sims, _ = away.call("simulators")
    mine = next((l for l in sims.split("\n") if t.split(" ")[0] in l.split()), "")
    expect("launch takes a profile with any APK, and its own arguments win", not err and "| profile small" in t and "--device tablet" in mine
           and "--timezone Europe/Berlin" in mine and "--font-scale 1.1" in mine and "--font-scale 1.3" not in mine, t + "\n" + sims)
    away.call("close", sim=t.split(" ")[0])
    away.call("launch_settings", profile="other", options="--locale de-DE")
    a.call("launch_settings", options="--locale fr-FR --appearance dark")
    t, err = a.call("launch", fresh=True, profile="other")
    sims, _ = a.call("simulators")
    mine = next((l for l in sims.split("\n") if t.split(" ")[0] in l.split()), "")
    expect("a worktree's launch has the repository's options, then the profile's over them", not err and "--appearance dark" in mine
           and "--locale de-DE" in mine and "fr-FR" not in mine, t + "\n" + sims)
    a.call("close", sim=t.split(" ")[0])
    a.call("launch_settings", skin="galaxy-s25", options="")
    t, err = a.call("launch", fresh=True, skin="galaxy-a56")
    sims, _ = a.call("simulators")
    mine = next((l for l in sims.split("\n") if t.split(" ")[0] in l.split()), "")
    expect("a call's skin replaces the repository's, its device with it", not err and "skin galaxy-a56" in t and "galaxy-s25" not in mine, t + "\n" + sims)
    a.call("close", sim=t.split(" ")[0])
    a.call("launch_settings", skin="", options="")
    if not sim_of(a, "feat-a")[0]: a.call("launch")
    t, err = a.call("launch", profile="other")
    expect("the session's running simulator does not take a profile, and says so", not err and "already running; profile other, device" in t and "| profile" not in t, t)
    open(state_dir + "/agent-paused-check", "w").write("1")
    try:
        answers = {}
        for what, args in (("list", {}), ("one", {"profile": "other"}), ("save", {"profile": "paused", "options": "--locale de-DE"}), ("remove", {"profile": "other", "remove": True})):
            answers[what] = away.call("launch_settings", **args)
        expect("paused: profiles are listed and answered, not saved or removed", not answers["list"][1] and "  other: " in answers["list"][0] and not answers["one"][1]
               and all(answers[w][1] and "paused" in answers[w][0] for w in ("save", "remove")), str(answers))
    finally:
        os.remove(state_dir + "/agent-paused-check")
    t, err = a.call("launch_settings", remove=True)
    expect("remove needs a profile", err and "remove needs profile" in t, t)
    t, err = a.call("launch_settings", profile="small", remove=True)
    expect("a profile is removed", not err and "removed profile small" in t, t)
    t, err = a.call("launch_settings", profile="small", remove=True)
    expect("... once", err and "the profiles are other" in t, t)
    away.call("launch_settings", profile="other", remove=True)

def restarts(expect):
    """One shim, while the app quits, is moved aside, put back and started again, in a state folder of its own."""
    import http.server, select
    root = os.path.realpath(tempfile.mkdtemp(prefix="grrestart-", dir="/tmp"))
    state_dir, started = root + "/state", root + "/started.txt"
    os.makedirs(state_dir)
    program, bundled = exe, "/Contents/MacOS/" in exe
    if bundled:   # a copy of the bundle, to take away (a clone where the disk can: the engine is large)
        old = root + "/Greenroom.app"
        if subprocess.run(["cp", "-Rc", exe.split("/Contents/MacOS/")[0], old], stderr=subprocess.DEVNULL).returncode:
            subprocess.run(["ditto", exe.split("/Contents/MacOS/")[0], old], check=True)
        program = old + "/Contents/MacOS/" + os.path.basename(exe)
    starter = root + "/start.sh"   # what the shim runs in place of opening the app
    open(starter, "w").write(f"#!/bin/sh\necho started >> '{started}'\nexec '{program}' --background --agent-check\n")
    os.chmod(starter, 0o755)
    env = dict(os.environ, GREENROOM_STATE=state_dir, GREENROOM_CHECK_START=starter)
    agent, gone = state_dir + "/agent.json", state_dir + "/agent-quit.json"
    def app_pid():
        try:
            pid = json.load(open(agent))["pid"]; os.kill(pid, 0); return pid
        except Exception:
            return None
    def starts():
        return open(started).read().count("started") if os.path.exists(started) else 0
    class Shim:
        def __init__(self, of=program, env=env):
            self.p = subprocess.Popen([of, "--mcp", "--agent-check"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, cwd=root, env=env)
            self.n, self.notes, self.buffer = 0, [], b""
        def line(self, seconds):
            end = time.time() + seconds
            while b"\n" not in self.buffer:
                left = end - time.time()
                if left <= 0 or not select.select([self.p.stdout], [], [], left)[0]:
                    return None
                got = os.read(self.p.stdout.fileno(), 1 << 20)
                if not got:
                    return None
                self.buffer += got
            one, self.buffer = self.buffer.split(b"\n", 1)
            return json.loads(one)
        def rpc(self, method, params=None, seconds=90):
            self.n += 1
            try:
                self.p.stdin.write((json.dumps({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params or {}}) + "\n").encode()); self.p.stdin.flush()
            except OSError:
                return {}
            while True:
                m = self.line(seconds)
                if m is None or "id" in m:
                    return m or {}
                self.notes.append(m.get("method"))
        def hello(self):
            return self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "mcp-check", "version": "1"}})
        def call(self, tool, **args):
            r = self.rpc("tools/call", {"name": tool, "arguments": args}).get("result", {})
            return "\n".join(c["text"] for c in r.get("content", []) if c["type"] == "text"), bool(r.get("isError"))
    def until_up(shim):
        """The call as an agent would make it: again when told to."""
        end = time.time() + 90
        while True:
            t, err = shim.call("simulators")
            if not (err and "try again" in t) or time.time() > end:
                return t, err
            time.sleep(1)
    def quit_app(pid):
        os.kill(pid, signal.SIGTERM)
        for _ in range(300):
            try:
                app.poll()   # a child that ended is still there until it is asked after
                os.kill(pid, 0)
            except OSError:
                return
            time.sleep(0.1)
    shims, app = [], None
    try:
        # A harness connecting while Greenroom is closed gets its handshake and tools at once without starting the app.
        cold = Shim(); shims.append(cold)
        began = time.time()
        cold_hi = cold.hello()
        cold_disc = cold.rpc("server/discover")
        cold_tools = cold.rpc("tools/list").get("result", {}).get("tools", [])
        cold_ping = cold.rpc("ping")
        cold_took = time.time() - began
        expect("handshake while the app is closed answers at once and does not start it",
               "instructions" in cold_hi.get("result", {}) and "supportedVersions" in cold_disc.get("result", {})
               and len(cold_tools) > 10 and cold_ping.get("result") == {} and cold_took < 2 and starts() == 0,
               f"{cold_took:.2f} s, starts={starts()}: {cold_hi}")
        app = subprocess.Popen([program, "--background", "--agent-check"], stdout=open(root + "/app.log", "w"), stderr=subprocess.STDOUT, env=env)
        for _ in range(600):
            if app_pid():
                break
            time.sleep(0.1)
        else:
            sys.exit("mcp-check: Greenroom did not start its agent endpoint within 60 s")
        a = Shim(); shims.append(a)
        hi = a.hello()
        tools = len(a.rpc("tools/list").get("result", {}).get("tools", []))
        t, err = a.call("simulators")
        expect("restart: a shim with the app open", not err and tools > 10 and hi.get("result", {}).get("capabilities") == {"tools": {"listChanged": True}} and not a.notes, f"{hi} {tools} {t} {a.notes}")
        quit_app(app_pid())
        expect("the app leaves word that it quit", os.path.exists(gone) and not os.path.exists(agent) and json.load(open(gone)).get("update") is False, os.listdir(state_dir))
        if bundled:
            os.rename(old, root + "/aside.app")
            began = time.time()
            t, err = a.call("simulators")
            took = time.time() - began
            expect("a call while the app is gone is answered that it is restarting", err and "is restarting, try again in 10 s" in t and took < 30, f"{took:.1f} s: {t}")
            began = time.time()
            t, err = a.call("simulators")
            expect("... one made with it does not wait as long again", err and "try again in 10 s" in t and time.time() - began < 4, f"{time.time() - began:.1f} s: {t}")
            expect("... and nothing is started where the app is not", starts() == 0, str(starts()))
            aside = root + "/aside.app/Contents/MacOS/" + os.path.basename(exe)
            b = Shim(aside, dict(env, GREENROOM_CHECK_START="/usr/bin/true")); shims.append(b)   # (its own copy is whole: it would start it)
            began = time.time()
            hi = b.hello()
            names = [x["name"] for x in b.rpc("tools/list").get("result", {}).get("tools", [])]
            took = time.time() - began
            expect("a harness connecting meanwhile gets its handshake and the tools, well inside its patience",
                   "instructions" in hi.get("result", {}) and len(names) == tools and b.rpc("ping").get("result") == {} and took < 15, f"{took:.1f} s: {hi} {len(names)} of {tools}")
            bad = b.rpc("tools/list", {"_meta": {"io.modelcontextprotocol/protocolVersion": "1999-01-01"}})
            expect("... and a protocol version nobody speaks is refused as the app does", bad.get("error", {}).get("code") == -32022, str(bad))
            os.rename(root + "/aside.app", root + "/old.app")
            if subprocess.run(["cp", "-Rc", root + "/old.app", old], stderr=subprocess.DEVNULL).returncode:
                subprocess.run(["ditto", root + "/old.app", old], check=True)
        t, err = until_up(a)
        first = app_pid()
        expect("with the app's files back, the same shim starts it, once, and its call is answered", not err and a.p.poll() is None and first and starts() == 1, f"{err} {t} {a.p.poll()} {first} {starts()}")
        a.rpc("ping")
        expect("... and the agent is told once that the tools may have changed", a.notes == ["notifications/tools/list_changed"], str(a.notes))
        expect("... the note of the quitting is gone", not os.path.exists(gone))
        # Quit for an update: the old copy must not be started under the installer.
        quit_app(first)
        os.path.exists(gone) and os.remove(gone)
        nobody = subprocess.Popen(["/usr/bin/true"]); nobody.wait()
        def left(ago):
            json.dump({"pid": nobody.pid, "at": time.time() - ago, "update": True}, open(gone, "w"))
        left(0)
        t, err = a.call("simulators")
        expect("an app that quit for an update is not started while it is installed", err and "is restarting" in t and starts() == 1, f"{starts()} {t}")
        left(61)
        t, err = until_up(a)
        expect("... but is when no new one has come of it", not err and starts() == 2 and a.p.poll() is None, f"{starts()} {t}")
        quit_app(app_pid())
        # What a killed copy leaves, its process id by now another program's, and a note from before the clock was set back.
        left(-3600)
        json.dump({"port": 1, "token": "x", "pid": os.getpid()}, open(agent, "w"))
        t, err = until_up(a)
        expect("an endpoint nothing listens at, or a note from the future, keeps no app from starting", not err and starts() == 3, f"{starts()} {t}")
        quit_app(app_pid())
        # An app that quits under a call: what it had is not given to the next one, unless it only reads.
        seen = []
        class Server(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if body["method"] != "tools/call":   # the shim saying to a new app who the agent is
                    out = json.dumps({"jsonrpc": "2.0", "id": body.get("id"), "result": {}}).encode()
                    self.send_response(200); self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out)
                    return
                seen.append(body["params"]["name"])
                os.path.exists(agent) and os.remove(agent)
                self.close_connection = True
            def log_message(self, *a):
                pass
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        json.dump({"pid": os.getpid(), "at": time.time(), "update": True}, open(gone, "w"))   # no other is started meanwhile
        def stand_in():
            json.dump({"port": server.server_port, "token": "x", "pid": os.getpid()}, open(agent, "w"))
        stand_in()
        t, err = a.call("tap", text="Pay")
        expect("a call that acts and was cut off is not made again, and says it may have been done", err and "may or may not have been done" in t and seen == ["tap"], f"{seen} {t}")
        stand_in()
        threading.Timer(3, stand_in).start()
        seen.clear()
        t, err = a.call("simulators")
        expect("... one that only reads is", seen == ["simulators", "simulators"], f"{seen} {t}")
        server.shutdown()
        expect("the shim is there to the end", a.p.poll() is None, str(a.p.poll()))
        a.p.stdin.close()
        expect("... which its agent's closing it is", a.p.wait(timeout=10) == 0, str(a.p.poll()))
    finally:
        for s in shims:
            s.p.kill()
        pid = app_pid()
        if pid and pid != os.getpid():
            quit_app(pid)
        if app is not None and app.poll() is None:
            app.kill()
        remove(root)


def restart_mode():
    failures = []
    def expect(what, ok, got=""):
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "\n     got: " + str(got)[:600].replace("\n", "\n          ")))
        if not ok:
            failures.append(what)
    restarts(expect)
    print(f"mcp-check --restart: {len(failures)} failed" if failures else "mcp-check --restart: all passed")
    sys.exit(1 if failures else 0)


def history_mode():
    """One worktree of a temporary repository with two commits; the store holds the fixtures' `mixed` base at the first and its
    head at the second (the session's). `changes` base snapshot:FIRST and `history` answer from it; nothing is walked."""
    root = os.path.realpath(tempfile.mkdtemp(prefix="grmcp-", dir="/tmp"))
    repo, state_dir = root + "/repo", root + "/state"
    def git(*a, cwd=repo, out=False):
        r = subprocess.run(["/usr/bin/git", "-c", "user.name=Check", "-c", "user.email=check@example.invalid", "-c", "commit.gpgsign=false", *a],
                           cwd=cwd, check=True, capture_output=True, text=True)
        return r.stdout.strip()
    os.makedirs(repo); os.makedirs(state_dir)
    open(repo + "/README.md", "w").write("hello\n")
    git("init", "-q", "-b", "main"); git("add", "."); git("commit", "-q", "-m", "first")
    first = git("rev-parse", "HEAD")
    git("commit", "-q", "--allow-empty", "-m", "second")
    second = git("rev-parse", "HEAD")
    wt = root + "/wt"
    git("worktree", "add", "-q", "-b", "feat", wt)
    env = dict(os.environ, GREENROOM_STATE=state_dir, GREENROOM_ADD_REPOSITORY=repo, GREENROOM_CHECK_AUTO="off",
               GREENROOM_CHECK_HISTORY_SEED=f"mixed:{first}:{second}")
    app_log = open(root + "/app.log", "w")
    app = subprocess.Popen([exe, "--background", "--agent-check"], stdout=app_log, stderr=subprocess.STDOUT, env=env)
    failures = []
    def expect(what, ok, got=""):
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "\n     got: " + str(got)[:600].replace("\n", "\n          ")))
        if not ok:
            failures.append(what)
    shim = None
    try:
        agent = state_dir + "/agent.json"
        def up():
            try:
                os.kill(json.load(open(agent))["pid"], 0); return True
            except Exception:
                return False
        end = time.time() + 60
        while time.time() < end and not up():
            time.sleep(0.2)
        if not up():
            sys.exit("mcp-check: Greenroom did not start its agent endpoint within 60 s\n" + open(root + "/app.log", errors="replace").read()[-2000:])
        shim = subprocess.Popen([exe, "--mcp", "--agent-check"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1, cwd=wt, env=env)
        n = [0]
        def rpc(method, params=None):
            n[0] += 1
            shim.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n[0], "method": method, "params": params or {}}) + "\n"); shim.stdin.flush()
            return json.loads(shim.stdout.readline())
        rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "mcp-check", "version": "1"}})
        def call(name, **args):
            r = rpc("tools/call", {"name": name, "arguments": args}).get("result", {})
            return r, "\n".join(c["text"] for c in r.get("content", []) if c["type"] == "text"), bool(r.get("isError"))
        # The repository is added by the app at launch, and its rows are read from git a moment later.
        t, err = "", True
        end = time.time() + 60
        while time.time() < end:
            _, t, err = call("history")
            if "not a worktree" not in t:
                break
            time.sleep(0.5)
        print("---- history\n" + t + "\n----")
        lines = t.split("\n")
        expect("history lists the two stored snapshots, newest first, the session's commit marked",
               not err and lines[0].startswith("history: 2 snapshots") and lines[1].startswith(second[:7]) and "(this session)" in lines[1] and lines[2].startswith(first[:7]) and "the first" in lines[2], t)
        expect("... and says what changed against the one before",
               re.search(r"\+\d+ new, ~\d+ changed, -\d+ gone against " + first[:7], lines[1]) is not None, lines[1])
        _, c, err = call("changes", base="snapshot:" + first[:7])
        print("---- changes\n" + c + "\n----")
        cl = c.split("\n")
        expect("changes from stored maps says so in its first line and started no walk",
               not err and cl[0].startswith("changes from history, no walk started:") and not glob.glob(state_dir + "/changes/*/crawl.json"), c)
        expect("... with the baseline", any(l.startswith("baseline: ") and first[:7] in l for l in cl), c)
        changed = [l for l in cl if l.startswith("~ ")]
        expect("... each ~ line keeps its [id] and carries reasons after the colon",
               changed and all(re.search(r": .+ \[[^\]]+\]$", l) for l in changed) and any(re.search(r"route|text|visual|structure", l) for l in changed), c)
        expect("... counts, and no crashes", any(re.match(r"\d+ new, \d+ changed, \d+ gone, \d+ the same", l) for l in cl) and "crashes: none" in cl, c)
        redirected = [l for l in cl if l.startswith("> ")]
        print("redirected lines:", redirected)
        shown = [l for l in changed if re.search(r": [1-9][0-9,]* px differ", l)]
        m = re.search(r"\[([^\]]+)\]$", (shown or changed or [""])[0])
        for side in ("head", "base", "diff"):
            r, t2, err = call("screenshot", screen=m.group(1) if m else "x", side=side)
            images = [x for x in r.get("content", []) if x["type"] == "image"]
            expect(f"screenshot with a screen id from a history comparison returns the {side} picture", not err and len(images) == 1 and len(images[0]["data"]) > 100, t2)
        # Lineage of one screen.
        title = None
        for l in cl:
            mt = re.match(r"~ (.+?): ", l)
            if mt: title = mt.group(1); break
        _, h, err = call("history", screen=title or "x")
        print("---- history screen\n" + h + "\n----")
        expect("history with screen gives that screen's lineage, one line per changing commit",
               not err and h.startswith(f"history of {title}") and any(l.startswith(second[:7]) for l in h.split("\n")[1:]), h)
        r, t3, err = call("screenshot", screen=title or "x", commit=first[:7])
        images = [x for x in r.get("content", []) if x["type"] == "image"]
        expect("screenshot with screen and commit gives the stored picture", not err and len(images) == 1 and (first[:7] in t3), t3)
        _, t4, err = call("screenshot", screen="no such screen", commit=first[:7])
        expect("... and an unknown screen is an error", err and "no stored capture" in t4, t4)
        _, t5, err = call("history", screen="no such screen")
        expect("history of an unknown screen is an error", err and "no screen" in t5, t5)
        _, t6, err = call("changes", base="snapshot:" + "0" * 40)
        expect("a base commit with no stored map is an error, not a walk", err and ("not a commit" in t6 or "no stored map" in t6), t6)
    finally:
        if shim:
            try: shim.stdin.close(); shim.wait(timeout=10)
            except Exception: shim.kill()
        app.terminate()
        try: app.wait(timeout=20)
        except subprocess.TimeoutExpired: app.kill()
        if failures:
            print("the app's output:\n" + open(root + "/app.log", errors="replace").read()[-3000:])
        remove(root)
    print(f"mcp-check --history: {len(failures)} failed" if failures else "mcp-check --history: all passed")
    sys.exit(1 if failures else 0)

# Stopped from outside: scripts/bundle.sh runs --sessions beside its other checks and stops it when one of them fails.
# End as an interruption does, through the mode's finally, which quits the app it started and removes its folder.
signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))

if "--restart" in sys.argv:
    restart_mode()
if "--history" in sys.argv:
    history_mode()
if "--sessions" in sys.argv or "--tools" in sys.argv:
    sessions_mode()
state = (os.environ.get("GREENROOM_STATE") or os.path.expanduser("~/Library/Application Support/Greenroom")) + "/agent.json"   # GREENROOM_STATE: a state folder of its own
def running_pid():
    try:
        pid = json.load(open(state))["pid"]
        os.kill(pid, 0)
        return pid
    except Exception:
        return None
was_running = running_pid()
# A state folder of the check's own with nothing in it yet: the app this starts is on its first run.
first_run = bool(os.environ.get("GREENROOM_STATE")) and not was_running and not os.path.exists(os.path.dirname(state) + "/connect-seen") \
    and not os.path.exists(os.path.dirname(state) + "/sessions/workspaces.json")
started = None
if not was_running:
    # Started here rather than by the shim (which uses LaunchServices: on CI's runners the app it opened never served
    # its endpoint within the shim's 15 s), and given a minute: a cold first launch on a runner is slow.
    import tempfile
    app_log = tempfile.NamedTemporaryFile(prefix="greenroom-mcp-check-", suffix=".log", delete=False)
    started = subprocess.Popen([exe, "--background", "--agent-check"], stdout=app_log, stderr=subprocess.STDOUT)
    for _ in range(600):
        if running_pid():
            break
        time.sleep(0.1)
    else:
        sys.exit("mcp-check: Greenroom did not start its agent endpoint within 60 s")
p = subprocess.Popen([exe, "--mcp", "--agent-check"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
n, failures = [0], []

def rpc(method, params=None):
    n[0] += 1
    p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n[0], "method": method, "params": params or {}}) + "\n")
    p.stdin.flush()
    line = p.stdout.readline()
    if not line:
        sys.exit("mcp-check: the shim closed its output")
    return json.loads(line)

def call(tool, /, **args):   # the tool's name by position alone: `label` has an argument called name
    answer = rpc("tools/call", {"name": tool, "arguments": args})
    if "result" not in answer:
        return "no result: " + json.dumps(answer)[:300], True, []
    r = answer["result"]
    text = "\n".join(c["text"] for c in r.get("content", []) if c["type"] == "text")
    return text, bool(r.get("isError")), [c for c in r.get("content", []) if c["type"] == "image"]

def expect(what, ok, got=""):
    print(("ok   " if ok else "FAIL ") + what + ("" if ok else "\n     got: " + got[:300].replace("\n", "\n          ")))
    if not ok:
        failures.append(what)

try:
    r = rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "mcp-check", "version": "1"}})
    expect("initialize answers with the asked version", r["result"]["protocolVersion"] == "2025-06-18", json.dumps(r))
    # What the server says about itself. The release copy's words are as they were; the Debug copy (Info.plist's
    # GreenroomVariant) says what it is first, so an agent that has both does not pick it to test an app.
    words, title = r["result"].get("instructions", ""), r["result"].get("serverInfo", {}).get("title")
    release_words = ("Drives Android apps in Greenroom on this Mac; the person there sees the same simulators. launch an APK, then tap/type/key/swipe: "
                     "each action answers with the nodes that changed (+ added, - removed, ~ changed; refs like e3 stay the same while a node is on screen), "
                     "or on another screen its main nodes (changes none, summary or full answers less or more), "
                     "so call screen or screenshot only when you need all of it. check verifies texts in one call; sequence runs steps that must follow each other at once; highlight points a node out to the person, or lays out steps for them to repeat what you verified. In a worktree: spec says what you set out to do, "
                     "check with criterion ticks it for the person, review asks them to look and waits for approved or their comments; a block that begins "
                     "\"--- from the person\" at the end of an answer is theirs. APKs and their data stay on this Mac. "
                     "Sign-ins are the owner's: never ask for or type passwords. To sign in, run_script a script the owner allowed (scripts lists them; propose_script offers them a new one): "
                     "it types their stored credentials, which you never see. "
                     "Working in another worktree than you were started in: pass its path as worktree to each tool that has it. "
                     "sim is a simulator's id (s1) when several run. The tool list is short: help answers a tool in full.")
    # In an app, where its own greenroom command is: nothing has to be on the PATH for a script.
    contents = os.path.dirname(os.path.dirname(os.path.realpath(exe)))
    script = re.search(r' In scripts, the same tools are the command "(/[^"]*)" \(its help says how\): run it from your worktree\. They work there too if this connection is lost\.$', words)
    if os.path.isfile(contents + "/Resources/bin/greenroom"):
        expect("the instructions say where the app's greenroom command is", script is not None and os.path.realpath(script.group(1)) == contents + "/Resources/bin/greenroom", words[-300:])
    words = words[:script.start()] if script else words
    try:
        import plistlib
        variant = plistlib.load(open(os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(exe))), "Info.plist"), "rb")).get("GreenroomVariant", "release")
    except Exception:
        variant = "release"
    if variant == "debug":
        expect("the Debug copy's instructions open by saying what it is, then say the same",
               words.startswith("This is Greenroom Debug, the development build of Greenroom itself. Use it only when asked to test the debug build")
               and words.endswith(release_words) and len(words) < 4096 and title == "Greenroom Debug", str((title, words)))
    else:
        expect("the release copy's instructions are as they were", words == release_words and title == "Greenroom", str((title, words)))
    p.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n"); p.stdin.flush()
    listed = rpc("tools/list")
    if "result" not in listed:
        print("FAIL tools/list: " + json.dumps(listed)[:500])
        if started:
            print("the app " + ("is running" if started.poll() is None else f"ended with status {started.returncode}"))
            print(open(app_log.name, errors="replace").read()[-3000:])
        sys.exit(1)
    tools = listed["result"]["tools"]
    expect("tools are listed", {"launch", "tap", "type", "screen", "check", "screenshot", "logs"} <= {t["name"] for t in tools}, str([t["name"] for t in tools]))
    # The published endpoint is lost while the app runs (removed, or put aside for one that names no process): the
    # token is only in the app, so it writes the file again. Only on a state folder of the check's own, and only
    # the file of the copy this check started: never one that was already running.
    if os.environ.get("GREENROOM_STATE") and started is not None and running_pid() == started.pid:
        def published(by, seconds=8):
            end = time.time() + seconds
            while time.time() < end:
                if running_pid() == by:
                    return True
                time.sleep(0.1)
            return False
        app_pid = running_pid()
        os.remove(state)
        again = published(app_pid)
        with open(state + ".check", "w") as f:
            f.write('{"pid": 0, "port": -5, "token": "none"}')
        os.rename(state + ".check", state)
        once_more = published(app_pid)
        mode = oct(os.stat(state).st_mode & 0o777) if os.path.exists(state) else "none"
        t, err, _ = call("app")
        expect("the endpoint's file, removed and then replaced by one that names no process, is written again each time, for the user alone, and calls go on",
               app_pid is not None and again and once_more and mode == "0o600" and not err, f"app {app_pid}, after removal {again}, after replacement {once_more}, mode {mode}, {t[:200]}")
    r = rpc("tools/list", {"_meta": {"io.modelcontextprotocol/protocolVersion": "1999-01-01"}})
    expect("an unknown protocol version is refused", r.get("error", {}).get("code") == -32022, json.dumps(r))

    # First run (a state folder with nothing in it): the window shows the Connect screen until an agent's app opens.
    stage = lambda: next((l for l in call("app")[0].split("\n") if l.startswith("stage: ")), "")
    if first_run:
        expect("on first run the window shows the Connect screen", stage().startswith("stage: the Connect screen"), stage())
    t, err, _ = call("launch", apk=apk, fresh=True)
    expect("launch answers with the screen", not err and "launched" in t and '"FAB clicks: 0"' in t, t)
    expect("the agent's app takes the stage", stage() == "stage: the devices", stage())
    t, err, _ = call("tap", text="Add")
    expect("a tap answers with what changed", not err and '"FAB clicks: 0" -> "FAB clicks: 1"' in t, t)
    ref = next((l.split()[1] for l in t.split("\n") if l.startswith("~ ") and "FAB clicks" in l), "")
    t, err, _ = call("tap", text="Add")
    expect("a node keeps its reference while it is on screen", f"~ {ref} " in t and '"FAB clicks: 2"' in t, t)
    t, err, _ = call("tap", text="Trips")
    expect("navigation shows the new screen's nodes", not err and '"Italian vacation"' in t, t)
    # How much of it is answered: by the call's word, and the references stay right whatever it is.
    t, err, _ = call("tap", text="Home", changes="none")
    expect("changes none lists nothing but how much changed", not err and "\nchanges not listed: " in t and len(t.split("\n")) == 2, t)
    t, err, _ = call("tap", text="Trips", changes="full")
    expect("changes full lists every change", not err and re.search(r"^\+ e\d+ \"Italian vacation\"", t, re.M) and re.search(r"^- ", t, re.M) and "more changes" not in t, t)
    screen, _, _ = call("screen")
    ref = re.search(r'^\+ (e\d+) "Italian vacation"', t, re.M).group(1) if re.search(r'^\+ (e\d+) "Italian vacation"', t, re.M) else "?"
    expect("... with the references screen has", f'\n{ref} "Italian vacation"' in screen, screen)
    call("tap", text="Home")
    t, err, _ = call("tap", text="Trips", changes="summary")
    expect("changes summary is short", not err and len(t.split("\n")) <= 13, t)
    t, err, _ = call("tap", text="Trips", changes="some")
    expect("a word that is no size is refused", err and "none, summary or full" in t, t)
    t, err, _ = call("type", text="packed twice", tap_text="Trip note")
    expect("typing reaches the tapped field", not err and "packed twice" in t, t)
    t, err, _ = call("check", visible=["Italian vacation", "packed twice"], absent=["FAB clicks"])
    expect("check passes on what is there", t.startswith("PASS"), t)
    t, err, _ = call("check", visible=["Not on this screen"])
    expect("check fails on what is not, and says what", t.startswith("FAIL") and "Not on this screen" in t, t)
    # A name and a status for the person: label and simulators answer them, reading leaves the status, acting takes it away.
    t, err, _ = call("label", name="Trips flow", status="ready for review\non the Trips screen")
    expect("label names a simulator and says where it stands, in one line",
           not err and t.startswith('s1 | name "Trips flow" | status "ready for review on the Trips screen"\n'), t)
    t, err, _ = call("check", visible=["Italian vacation"])
    sims, _, _ = call("simulators")
    expect("simulators answers both, and reading the screen leaves the status",
           t.startswith("PASS") and ' | name "Trips flow" | status "ready for review on the Trips screen"' in sims, sims)
    t, err, _ = call("label", status="x" * 121)
    expect("a status too long for its line is refused", err and "status is at most 120 characters" in t, t)
    call("tap", text="Home", changes="none")
    call("tap", text="Trips", changes="none")
    t, err, _ = call("label")
    expect("acting on the simulator takes the status away and leaves the name", not err and t == 's1 | name "Trips flow"', t)
    t, err, _ = call("label", name="")
    expect("an empty name clears it", not err and t == "s1 has no name and no status" and " | name " not in call("simulators")[0], t)
    # A sequence: several steps, one answer.
    t, err, _ = call("sequence", steps=[{"tool": "tap", "text": "Home"}, {"tool": "wait_for", "text": "FAB clicks", "timeout_ms": 5000},
                                        {"tool": "tap", "text": "Add"}, {"tool": "check", "visible": ["FAB clicks: 3"]}])
    expect("a sequence runs its steps and answers a line for each", not err and t.startswith("s1 sequence: all 4 steps ran | ") and '\n1 tap: s1 tapped "Home"' in t
           and "\n2 wait_for: " in t and "\n4 check: PASS" in t, t)
    expect("... and what changed on screen over all of them", re.search(r'--- what changed on screen since the last answer\n(.*\n)*(\+ )?e\d+ "FAB clicks: 3"', t) is not None, t)
    ref = next((m.group(1) for m in re.finditer(r'^(?:\+ )?(e\d+) "FAB clicks', t, re.M)), "")
    t, err, _ = call("sequence", steps=[{"tool": "tap", "text": "Add"}, {"tool": "check", "visible": ["Not on this screen"]}, {"tool": "tap", "text": "Add"}])
    expect("a check's FAIL stops it, and says what did not run", not err and t.startswith("FAIL | s1 sequence stopped at step 2 of 3 (check)") and "\n1 tap: " in t
           and "2 check: FAIL" in t and "\nnot run: 3 tap" in t and f'~ {ref} "FAB clicks: 3" -> "FAB clicks: 4"' in t, t)
    t, err, _ = call("sequence", steps=[{"tool": "tap", "text": "No such node"}, {"tool": "tap", "text": "Add"}])
    expect("a step that fails stops it, as an error", err and "stopped at step 1 of 2 (tap): no node with text" in t and "\nnot run: 2 tap" in t, t)
    add = re.search(r'(e\d+) "Add"', call("screen")[0])
    add = add.group(1) if add else "e1"
    t, err, _ = call("sequence", steps=[{"tool": "tap", "ref": ref}, {"tool": "tap", "ref": add}, {"tool": "tap", "ref": ref}])
    expect("a reference that has passed to other text stops it", err and "stopped at step 3 of 3 (tap)" in t and f'{ref} was "FAB clicks: 4" when the sequence began and is "FAB clicks: 5" now' in t, t)
    t, err, _ = call("sequence", steps=[{"tool": "back"}, {"tool": "tap", "ref": "e9999"}])
    expect("a reference nobody was given is refused before any step", err and t.startswith("nothing was run. Step 2 of 2: e9999 is not on screen"), t)
    t, err, _ = call("sequence", steps=[{"tool": "wait_for", "text": "Never here", "timeout_ms": 60000}, {"tool": "tap", "text": "Add"}], timeout_s=10)
    expect("a sequence ends at its own time", err and "stopped at step 1 of 2 (wait_for)" in t and "the sequence's 10 s were up" in t, t)
    # A broadcast to the running app: the test app's SET_FLAG receiver logs what it was given and sets result 7.
    flag = "dev.apksim.testapp.SET_FLAG"
    call("logs")
    odd = """two words; it's "q" && x > y | z = é '""" + "\u0301 -p w"   # the last quote has a combining mark after it
    t, err, _ = call("broadcast", action=flag, extras=["es:name=" + odd, "ez:value=true", "ei:n=3"])
    expect("broadcast reaches the app's receiver and answers its result", not err and t.startswith(f"s1 sent {flag} (result=7)"), t)
    t, err, _ = call("logs", filter="flag ")
    expect("... with each extra as it was typed, whatever is in it", f"flag {odd}=true n=3" in t, t)
    t, err, _ = call("check", visible=["FAB clicks: 5"])
    expect("... and the app was not restarted", t.startswith("PASS"), t)
    t, err, _ = call("broadcast", action="dev.apksim.testapp.NOBODY")
    expect("a broadcast nobody hears says so", not err and "result=0: no receiver set a result, or none heard it" in t, t)
    t, err, _ = call("broadcast", action=flag, component="com.other.app/.Receiver")
    expect("another package's component is refused", err and "a component of another package (this app is " in t, t)
    package = re.search(r"this app is ([A-Za-z0-9_.]+)", t)
    t, err, _ = call("broadcast", action="any.ACTION", component=f"{package.group(1) if package else '?'}/dev.apksim.composeapp.ReminderReceiver")
    expect("one of the app's own is taken", not err and "sent any.ACTION" in t, t)
    for bad, word in [({"action": flag + "; ls"}, "intent action"), ({"action": flag, "extras": ["ez:value=SECRET"]}, "does not fit ez"),
                      ({"action": flag, "extras": ["name=x"]}, "TYPE:KEY=VALUE"), ({"action": flag, "extras": "es:a=b"}, "a list of strings")]:
        t, err, _ = call("broadcast", **bad)
        expect(f"a broadcast with {json.dumps(bad)[:60]} is refused, its values not repeated", err and word in t and "SECRET" not in t, t)
    t, err, _ = call("sequence", steps=[{"tool": "broadcast", "action": flag, "extras": ["es:name=stepped"]}, {"tool": "check", "visible": ["FAB clicks: 5"]}])
    expect("broadcast is a step of a sequence", not err and f"1 broadcast: s1 sent {flag} (result=7)" in t, t)
    t, err, _ = call("logs", match="flag (")
    expect("logs refuses a pattern that is not one", err and "not a regular expression" in t, t)
    t, err, _ = call("logs", match=r"flag (stepped)\b", group=1, last=True)
    expect("... and leaves the lines for the next call, where match with group answers only the text found", not err and t == "stepped", t)
    for what, steps, word in [
            ("a broadcast's extra of no type", [{"tool": "tap", "text": "Add"}, {"tool": "broadcast", "action": flag, "extras": ["name=x"]}], "TYPE:KEY=VALUE"),
            ("a tool that is no step", [{"tool": "tap", "text": "Add"}, {"tool": "launch", "apk": apk}], "Step 2 of 2: tool is one of"),
            ("a shell command", [{"tool": "tap", "text": "Add"}, {"tool": "shell", "command": "true"}], "tool is one of"),
            ("a sequence in a sequence", [{"tool": "sequence", "steps": []}], "tool is one of"),
            ("a simulator of its own", [{"tool": "tap", "text": "Add", "sim": "s1"}], "a step takes no sim"),
            ("a size of its own", [{"tool": "tap", "text": "Add", "changes": "none"}], "a step takes no changes"),
            ("an argument the tool does not have", [{"tool": "tap", "text": "Add"}, {"tool": "tap", "label": "Add"}], 'tap has no "label"'),
            ("an argument of another type", [{"tool": "tap", "x": "1", "y": 2}], "tap's x is a value of type integer"),
            ("a missing argument", [{"tool": "type"}], "type needs text"),
            ("nothing to tap", [{"tool": "tap", "x": 4}], "tap needs ref, text, or x and y"),
            ("a key that is not a key name", [{"tool": "key", "key": "ENTER; quit"}], "key is a name"),
            ("a setting's wrong value", [{"tool": "set", "setting": "rotate", "value": "over"}], "is not a value it takes"),
            ("a judgement of what was not looked at", [{"tool": "check", "criterion": "1", "passed": True}], "passed"),
            ("a script that is not there", [{"tool": "run_script", "name": "nope.sh"}], "no script nope.sh"),
            ("no steps", [], "sequence needs steps"), ("too many steps", [{"tool": "back"}] * 21, "at most 20 steps")]:
        t, err, _ = call("sequence", steps=steps)
        expect(f"a sequence with {what} is refused", err and word in t and not t.startswith("s1"), t)
    t, err, _ = call("check", visible=["FAB clicks: 5"])
    expect("... and none of its steps ran", t.startswith("PASS"), t)
    # The app's notifications: the test app's apksim://notify?kind=... (NotifyActivity) posts one of that kind and
    # finishes. urgent is a heads-up, progress has a bar and two actions, ongoing cannot be dismissed; each opens Trips.
    call("open_url", url="apksim://notify?kind=plain", changes="none")
    t, err, _ = call("notifications")
    expect("an app that targets 33 lists none without POST_NOTIFICATIONS, and the answer says so", not err and t.startswith("s1 no notifications") and "POST_NOTIFICATIONS" in t, t)
    call("set", setting="permission", value="grant android.permission.POST_NOTIFICATIONS", changes="none")
    call("notifications", clear=True, changes="none")
    for kind in ("plain", "ongoing", "progress", "urgent"):
        call("open_url", url=f"apksim://notify?kind={kind}", changes="none")
    t, err, _ = call("notifications")
    lines = t.split("\n")
    expect("notifications lists what the app posted, newest first, without their icons",
           not err and lines[0] == "s1 4 notifications, newest first" and len(lines) == 5
           and lines[1].startswith('1 "Gate change" — "Your flight now leaves from gate B12" | heads-up | key "')
           and lines[2].startswith('2 "Downloading maps" — "Lisbon, 40%" | progress 40% | actions 1 "Pause", 2 "Cancel" | key "')
           and lines[3].startswith('3 "Trip in progress" — "Day 3 of 14" | ongoing (cannot be dismissed) | key "')
           and lines[4].startswith('4 "Trip reminder" — "Italian vacation starts tomorrow" | key "') and "iVBOR" not in t, t)
    keys = [m.group(1) for m in (re.search(r'\| key "([^"]+)"$', l) for l in lines[1:]) if m]
    t, err, _ = call("notifications", action=1, key="2")
    expect("an action button is tapped by its number, and the answer says what changed on screen",
           not err and t.startswith('s1 tapped "Pause" on "Downloading maps"') and '"Italian vacation"' in t, t)
    call("back", changes="none")
    t, err, _ = call("notifications", action=3, key="2")
    expect("... one it does not have is refused, with the ones it has", err and '"Downloading maps" has 2 action buttons: 1 "Pause", 2 "Cancel"' in t, t)
    t, err, _ = call("notifications", dismiss=keys[2] if len(keys) > 2 else "3")
    expect("an ongoing one cannot be dismissed, and the answer says so", err and '"Trip in progress" is ongoing and cannot be dismissed' in t, t)
    t, err, _ = call("notifications", dismiss="1")
    listed, _, _ = call("notifications")
    expect("dismiss removes one", not err and t.startswith('s1 dismissed "Gate change"') and listed.startswith("s1 3 notifications") and "Gate change" not in listed, t + "\n" + listed)
    t, err, _ = call("notifications", open=keys[3] if len(keys) > 3 else "?")
    listed, _, _ = call("notifications")
    expect("open taps one by its key and answers the screen it opened; one that cancels itself then goes",
           not err and t.startswith('s1 opened "Trip reminder"') and '"Italian vacation"' in t and listed.startswith("s1 2 notifications") and "Trip reminder" not in listed, t + "\n" + listed)
    call("back", changes="none")
    t, err, _ = call("notifications", open="9")
    expect("a number that is not in the list is refused", err and 'no notification "9": there are 2, 1 to 2' in t, t)
    t, err, _ = call("sequence", steps=[{"tool": "notifications", "clear": True}, {"tool": "check", "visible": ["FAB clicks: 5"]}])
    listed, _, _ = call("notifications")
    expect("clear is a step of a sequence, and removes them all, ongoing ones too",
           not err and "\n1 notifications: s1 cleared 2 notifications" in t and "\n2 check: PASS" in t and listed.startswith("s1 no notifications"), t + "\n" + listed)
    t, err, _ = call("sequence", steps=[{"tool": "notifications"}])
    expect("... where listing them is not a step", err and "notifications in a sequence needs open, action, dismiss or clear" in t, t)
    t, err, _ = call("set", setting="navbar", value="buttons")
    expect("set navbar takes buttons, three-button navigation", not err and t.startswith("s1 navbar buttons"), t)
    call("set", setting="navbar", value="gesture", changes="none")
    call("tap", text="Trips")
    t, err, _ = call("tap", ref="e9999")
    expect("a reference that is not on screen is an error", err and "not on screen" in t, t)
    t, err, _ = call("key", key="ENTER; quit")
    expect("a key that is not a key name is refused", err, t)
    t, err, _ = call("set", setting="rotate", value="landscape")
    expect("set rotates the device", not err and "rotate landscape" in t, t)
    t, err, _ = call("screen")
    expect("screen reports the turned device", "1782x822" in t.split("\n")[0], t)
    t, err, images = call("screenshot", annotate=True, max_size=600)
    expect("screenshot answers with a picture and its legend", not err and len(images) == 1 and len(images[0]["data"]) > 2000 and "click" in t, t)
    # A crop (#194): one node, or an area, at device size; with out, a file and its path in place of the picture.
    import base64, struct
    def size(data):
        png = base64.b64decode(data) if isinstance(data, str) else data
        return struct.unpack(">II", png[16:24]) if png[:8] == b"\x89PNG\r\n\x1a\n" else None
    ref = next((l.split(" ")[0] for l in t.split("\n")[1:] if l.endswith(" click")), "e1")
    t, err, images = call("screenshot", ref=ref)
    m = re.search(r"area (\d+),(\d+) (\d+)x(\d+)\)", t)
    expect("screenshot with ref answers only that node and its padding, at device size",
           not err and m and len(images) == 1 and size(images[0]["data"]) == (int(m.group(3)), int(m.group(4))) and int(m.group(3)) < 1782, t)
    t, err, images = call("screenshot", x=10, y=20, w=100, h=50, annotate=True)
    expect("... with x,y,w,h that area", not err and len(images) == 1 and size(images[0]["data"]) == (100, 50) and "area 10,20 100x50" in t, t)
    t, err, images = call("screenshot", x=1700, y=800, w=500, h=500)
    expect("... clamped to the screen", not err and len(images) == 1 and size(images[0]["data"]) == (82, 22), t)
    t, err, images = call("screenshot", x=1700, y=800, w=500, h=500, max_size=40)
    expect("... and smaller with max_size", not err and len(images) == 1 and size(images[0]["data"]) == (40, 10), t)
    for args, word in [({"x": 5000, "y": 0, "w": 10, "h": 10}, "not on the screen"), ({"x": 1, "y": 1}, "all four"), ({"ref": ref, "x": 1}, "one of"),
                       ({"x": 0, "y": 0, "w": 0, "h": 5}, "more than 0"), ({"padding": 4}, "for ref or text"), ({"text": "No such text anywhere"}, "no node")]:
        t, err, images = call("screenshot", **args)
        expect(f"screenshot with {args} is refused: {word}", err and word in t and not images, t)
    t, err, images = call("screenshot", screen="s1", ref=ref)
    expect("a stored capture is not cropped, and says so", err and "ref is for the live screen" in t and not images, t)
    # out is relative to the folder the shim runs in (this one, here) and stays inside it.
    kept = f".grmcp-shots-{os.getpid()}"
    t, err, images = call("screenshot", x=0, y=0, w=40, h=30, out=kept + "/new/crop.png")
    expect("screenshot with out writes the picture there and answers its path instead of the picture",
           not err and not images and t.endswith(f"/{kept}/new/crop.png") and "\npicture: /" in t and os.path.exists(kept + "/new/crop.png")
           and size(open(kept + "/new/crop.png", "rb").read()) == (40, 30), t)
    t, err, images = call("screenshot", out=os.path.abspath(kept) + "/whole.png")
    expect("... the whole screen at device size, by a path inside the folder too", not err and not images and os.path.exists(kept + "/whole.png")
           and size(open(kept + "/whole.png", "rb").read()) == (1782, 822), t)
    open(kept + "/notes.png", "w").write("not a picture")
    os.symlink("/tmp", kept + "/away")
    for out, word in [("../outside.png", "is inside"), ("/tmp/outside.png", "is inside"), (kept + "/shot.txt", "is a .png"),
                      (kept + "/notes.png", "not a PNG"), (kept + "/away/outside.png", "is inside")]:
        t, err, images = call("screenshot", x=0, y=0, w=10, h=10, out=out)
        expect(f"... and is refused, with no picture answered, for {out}: {word}", err and word in t and not images, t)
    expect("... nothing was written outside", not os.path.exists("../outside.png") and not os.path.exists("/tmp/outside.png") and open(kept + "/notes.png").read() == "not a picture")
    shutil.rmtree(kept, ignore_errors=True)
    t, err, _ = call("logs", lines=20)
    expect("logs has the app's lines", not err and len(t) > 20, t)
    t, err, _ = call("wait_for", text="No such text anywhere", timeout_ms=600)
    expect("wait_for gives up at its timeout", err and "not on screen after" in t, t)
    call("set", setting="rotate", value="portrait")
    call("tap", text="Home")
    # The app that comes with Greenroom, by name, with two broadcasts before its first screen.
    t, err, _ = call("launch", apk="sample", fresh=True, options=f"--broadcast '{flag};es:name=two words;ez:value=true' --broadcast {flag};ei:n=4")
    second = t.split()[0]
    heard, _, _ = call("logs", sim="s2", filter="flag ", lines=500)
    expect("launch's options send broadcasts, each of them", "flag two words=true n=-1" in heard and "flag null=false n=4" in heard, heard)
    expect("a second launch, of the sample app by name, runs beside the first", not err and second == "s2" and '"FAB clicks: 0"' in t, t)
    call("tap", sim="s2", text="Add")
    call("tap", sim="s2", text="Add")
    call("sequence", sim="s2", steps=[{"tool": "tap", "text": "Add"}] * 3)
    # s1 was tapped five times: both now show "FAB clicks: 5".
    t, err, _ = call("compare")
    expect("compare finds two copies in the same state the same", not err and "SAME" in t.split("\n")[0] and "identical pixels" in t, t)
    call("tap", sim="s2", text="Add")
    t, err, images = call("compare", map=True)
    expect("compare lists what differs and how many pixels", not err and "DIFFERENT" in t and '- "FAB clicks: 5"' in t
           and '+ "FAB clicks: 6"' in t and "of pixels differ" in t, t)
    expect("compare's map is a picture", len(images) == 1 and len(images[0]["data"]) > 2000, str(len(images)))
    t, err, _ = call("tap", text="Add")
    expect("with two simulators, an action must say which", err and "say which" in t, t)
    t, err, _ = call("sequence", steps=[{"tool": "tap", "text": "Add"}])
    expect("... a sequence too", err and "say which" in t, t)
    # A long press (#233): the touch held still for ms where a tap lands, then lifted. The FAB counts it as the lift comes.
    began = time.time()
    t, err, _ = call("tap", sim="s2", text="Add", ms=800)
    expect("tap with ms holds the touch down that long, then lifts it", not err and t.startswith('s2 held "Add" for 800 ms') and '"FAB clicks: 7"' in t
           and time.time() - began >= 0.8, t)
    t, err, _ = call("sequence", sim="s2", steps=[{"tool": "tap", "text": "Add", "ms": 5}, {"tool": "check", "visible": ["FAB clicks: 8"]}])
    expect("... in a sequence too, for at least 100 ms", not err and '\n1 tap: s2 held "Add" for 100 ms' in t and "\n2 check: PASS" in t, t)
    # The engine answers a drag at once and plays it frame by frame: one longer than settle's 2.5 s was answered mid-gesture.
    began = time.time()
    t, err, _ = call("swipe", sim="s2", x1=150, y1=244, x2=150, y2=244, ms=3000)
    expect("a swipe answers once its finger is up, also one longer than settling waits", not err and time.time() - began >= 3, t)
    call("close", sim="s2")
    t, err, _ = call("close")
    expect("close stops the simulator", not err and "closed" in t, t)
    t, err, _ = call("tap", text="Add")
    expect("with no simulator, an action says to launch one", err and "launch" in t, t)
finally:
    p.stdin.close()
    try:
        p.wait(timeout=10)
    except subprocess.TimeoutExpired:
        p.kill()
    pid = running_pid()
    if pid and pid != was_running:
        os.kill(pid, signal.SIGTERM)
        time.sleep(1)
    if started:
        try:
            started.wait(timeout=20)
        except subprocess.TimeoutExpired:
            started.kill()

if failures and started:
    print("the app it started " + ("is running" if started.poll() is None else f"ended with status {started.returncode}") + "; its output:")
    print(open(app_log.name, errors="replace").read()[-4000:])
    reports = sorted(glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/Greenroom*")), key=os.path.getmtime)
    if reports:
        print("its newest crash report, " + reports[-1] + ":")
        print(open(reports[-1], errors="replace").read()[:4000])
print(f"mcp-check: {len(failures)} failed" if failures else "mcp-check: all passed")
sys.exit(1 if failures else 0)
