#!/usr/bin/env python3
import json
import os
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = Path(os.environ.get("BROADWAY_PROBE_APP") or ROOT / "build/Broadway.app")
BROADWAY = str(APP / "Contents/Helpers/broadway")
WORLD = f"agentfolder-{os.getpid()}-{secrets.token_hex(3)}"
FOLDER = Path.home() / f"Library/Application Support/Broadway ({WORLD})"
SUITE = f"com.ysmaliak.broadway.test.{WORLD}"

failures = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name, "" if ok else str(detail)[:900], flush=True)
    if not ok:
        failures.append(name)


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/slow"):
            time.sleep(12)
        body = f"<!doctype html><title>{self.path.strip('/')}</title><h1>{self.path}</h1>".encode()
        self.send_response(200)
        self.send_header("content-type", "text/html")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def environment(agent=None):
    found = {k: v for k, v in os.environ.items() if k not in ("CLAUDE_CODE_SESSION_ID", "CODEX_THREAD_ID", "BROADWAY_AGENT", "BROADWAY_AGENT_NAME", "BROADWAY_TAB")}
    if agent:
        found["BROADWAY_AGENT"] = agent
    return found


def run(*words, agent=None):
    result = subprocess.run([BROADWAY, "--world", WORLD, *words, "--json"], capture_output=True, text=True,
                            stdin=subprocess.DEVNULL, env=environment(agent), timeout=120)
    try:
        return json.loads(result.stdout)
    except ValueError:
        return {"raw": result.stdout + result.stderr}


def data(reply):
    return reply.get("data") or {}


def code(reply):
    return (reply.get("error") or {}).get("code")


def bench(request):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(20)
        s.connect(str(FOLDER / "bench.sock"))
        s.sendall((json.dumps(request) + "\n").encode())
        chunks = []
        while True:
            chunk = s.recv(1 << 16)
            if not chunk:
                break
            chunks.append(chunk)
    return json.loads(b"".join(chunks).split(b"\n", 1)[0] or b"{}")


def held():
    return subprocess.run(["lsof", "-t", "--", str(FOLDER / "broadway.sock")], capture_output=True, text=True).stdout.split()


def wait_for(condition, seconds=10):
    until = time.time() + seconds
    while time.time() < until:
        found = condition()
        if found:
            return found
        time.sleep(0.2)
    return None


def launch():
    subprocess.run(["open", "-n", "-g", "-j", "--env", f"SEARCH_PROBE={WORLD}", str(APP)], check=True)
    return wait_for(lambda: subprocess.run([BROADWAY, "--world", WORLD, "status"], capture_output=True, stdin=subprocess.DEVNULL).returncode == 0, 40) is not None


def quit():
    subprocess.run([BROADWAY, "--world", WORLD, "quit", "--force"], capture_output=True, stdin=subprocess.DEVNULL)
    return wait_for(lambda: not held(), 15) is not None


def folders(agent):
    return {row["name"]: row for row in data(run("folders", "list", agent=agent)).get("folders", [])}


def own_tabs(agent):
    return [row.get("id") for row in data(run("tabs", agent=agent)).get("tabs", [])]


def saved(space=None):
    path = FOLDER / (f"session-{space}.json" if space else "session.json")
    found = {"groups": [], "tabs": []}

    def walk(node):
        if isinstance(node, dict):
            if isinstance(node.get("groups"), list):
                found["groups"] += [g for g in node["groups"] if isinstance(g, dict) and "name" in g]
            if isinstance(node.get("url"), str):
                found["tabs"].append(node)
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for value in node:
                walk(value)

    try:
        walk(json.load(open(path)))
    except (OSError, ValueError):
        pass
    return found


def in_folder(session, name, base):
    ids = {g.get("id") for g in session["groups"] if g.get("name") == name}
    return sorted(t["url"].replace(base, "") for t in session["tabs"] if t.get("groupID") in ids and t["url"].startswith(base))


def handover(base):
    # Given
    ids = [data(run("open", base + page, agent="TestBot")).get("id") for page in ("one", "two", "three")]
    check("TestBot opens three tabs", all(ids), ids)

    # When
    made = run("folders", "new", "Creators", "--tabs", f"{ids[0]}, {ids[1]},{ids[2]}", agent="TestBot")
    hidden = "Creators" not in folders("TestPeek")
    given = run("folders", "give", "Creators", agent="TestBot")
    done = run("agents", "done", "--summary", "Left Creators", agent="TestBot")

    # Then
    check("folders new takes the agent's own tabs", made.get("ok") is True and data(made).get("tabs") == 3, made)
    check("the agent's folder is not the person's before it is given", hidden)
    check("folders give answers with the folder and its tabs", given.get("ok") is True and data(given).get("folder") == "Creators" and sorted(data(given).get("tabs", [])) == sorted(ids), given)
    check("agents done closes none of the given tabs", done.get("ok") is True and not set(data(done).get("closed", [])) & set(ids), done)
    listed = folders("TestPeek")
    check("the person has the folder with its three tabs", listed.get("Creators", {}).get("tabs") == 3, listed)
    check("TestBot has no tabs left", own_tabs("TestBot") == [], own_tabs("TestBot"))
    session = wait_for(lambda: in_folder(saved(), "Creators", base) == ["one", "three", "two"] and saved(), 10) or saved()
    check("the session file keeps the folder and its tabs", in_folder(session, "Creators", base) == ["one", "three", "two"], session["groups"])
    return ids


def twenty(base):
    # Given
    pages = [f"creator{number}" for number in range(19)] + ["slow"]
    ids = [data(run("open", base + page, agent="TestTwenty")).get("id") for page in pages]

    # When
    made = run("folders", "new", "Creator picks", "--tabs", ",".join(ids), agent="TestTwenty")
    given = run("folders", "give", "Creator picks", agent="TestTwenty")
    done = run("agents", "done", "--summary", "Left Creator picks", agent="TestTwenty")

    # Then
    check("twenty tabs open", all(ids) and len(set(ids)) == 20, ids)
    check("a folder of twenty is made", data(made).get("tabs") == 20, made)
    check("all twenty are given", sorted(data(given).get("tabs", [])) == sorted(ids), given)
    check("agents done closes none of them", not data(done).get("closed"), done)
    check("the person has all twenty in the folder", wait_for(lambda: folders("TestPeek").get("Creator picks", {}).get("tabs") == 20, 10), folders("TestPeek"))


def clash(base):
    # Given
    theirs = run("folders", "new", "Reading")
    tab = data(run("open", base + "four", agent="TestBot")).get("id")

    # When
    merged = run("folders", "add", "Reading", tab, agent="TestBot")
    run("folders", "new", "Reading", "--tabs", tab, agent="TestBot")
    given = run("folders", "give", "Reading", agent="TestBot")

    # Then
    check("the person's own terminal makes a folder", theirs.get("ok") is True, theirs)
    check("an agent's tab never goes into the person's folder", code(merged) == "refused", merged)
    check("a clashing name gets a number", data(given).get("folder") == "Reading 2" and data(given).get("renamed") is True, given)
    listed = folders("TestPeek")
    check("the person's Reading is untouched", listed.get("Reading", {}).get("tabs") == 0 and listed.get("Reading 2", {}).get("tabs") == 1, listed)
    run("agents", "done", agent="TestBot")


def elsewhere(base):
    # Given
    made = run("spaces", "new", "Elsewhere")
    space = next((s.get("id") for s in data(run("spaces", "list", agent="TestPeek")).get("spaces", []) if s.get("name") == "Elsewhere"), None)
    ids = [data(run("open", base + page, "--space", "Elsewhere", agent="TestTrip")).get("id") for page in ("five", "six")]

    # When
    run("folders", "new", "Trip", "--tabs", ",".join(ids), agent="TestTrip")
    given = run("folders", "give", "Trip", agent="TestTrip")
    run("agents", "done", agent="TestTrip")

    # Then
    check("a second space is made", made.get("ok") is True and space, made)
    check("the folder is given in the agent's space", given.get("ok") is True and data(given).get("space") == "Elsewhere", given)
    check("the space on screen gets no folder", "Trip" not in folders("TestPeek"), folders("TestPeek"))
    full = next((p.name[len("session-"):-len(".json")] for p in FOLDER.glob("session-*.json") if space and p.name.lower().startswith(f"session-{str(space).lower()[:8]}")), space)
    check("the other space's session file keeps the folder and its tabs", wait_for(lambda: in_folder(saved(full), "Trip", base) == ["five", "six"], 10), saved(full))
    return full


def walls(ids):
    # Given
    other = ids[0]

    # When
    every = run("tabs", "--all", agent="TestBot")
    show = run("tabs", "show", other, agent="TestBot")

    # Then
    check("tabs --all stays refused for a named agent", code(every) == "refused", every)
    check("a given tab is the person's, out of the agent's reach", code(show) in ("not_yours", "session_ended"), show)


def logged():
    # Given
    found = data(run("agents", "log", "--agent", "TestBot", "--limit", "200")).get("actions", [])

    # When
    gives = [line for line in found if line.get("action") == "folders give"]

    # Then
    check("the action log keeps each give", len(gives) == 2 and all(line.get("result") == "ok" for line in gives), gives)
    check("the log says who let it happen", all(line.get("approval") == "auto" for line in gives), gives)


def keep(base, space):
    # Given
    tab = data(run("open", base + "seven", agent="TestKeep")).get("id")
    run("folders", "new", "Kept", "--tabs", tab, agent="TestKeep")

    # When
    done = run("agents", "done", "--keep", "--no-person", agent="TestKeep")
    asked = wait_for(lambda: (bench({"do": "agents", "action": "questions"}).get("questions") or [None])[0], 15)
    waiting = "Kept" not in folders("TestPeek")
    bench({"do": "agents", "action": "answer", "with": "yes"})

    # Then
    check("an unanswered keep holds the tabs", data(done).get("keep") == "waiting" and data(done).get("waiting") == [tab] and not data(done).get("closed"), done)
    check("the question stays up after the agent ends", asked is not None, asked)
    check("nothing is the person's before their yes", waiting)
    check("a later yes keeps the tab in its folder, in the space the folder learned", wait_for(lambda: in_folder(saved(space), "Kept", base) == ["seven"], 10), saved(space))
    check("the space on screen gets no Kept folder", "Kept" not in folders("TestPeek"), folders("TestPeek"))


def relaunch(base):
    # Given
    check("the world quits", quit())

    # When
    up = launch()

    # Then
    check("the world comes back", up)
    listed = folders("TestPeek")
    check("Creators and its three tabs come back as the person's", listed.get("Creators", {}).get("tabs") == 3, listed)
    check("all twenty come back in Creator picks, the slow page too", listed.get("Creator picks", {}).get("tabs") == 20 and "slow" in in_folder(saved(), "Creator picks", base), (listed, in_folder(saved(), "Creator picks", base)))
    switched = run("spaces", "switch", "Elsewhere")
    there = folders("TestPeek")
    check("the person switches to Elsewhere", switched.get("ok") is True, switched)
    check("Trip comes back there with its two tabs", there.get("Trip", {}).get("tabs") == 2, there)
    check("Kept comes back there with its tab", there.get("Kept", {}).get("tabs") == 1, there)


def main():
    if not os.access(BROADWAY, os.X_OK):
        sys.exit("build first: ./build.sh")
    server = ThreadingHTTPServer(("127.0.0.1", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_port}/"
    shutil.rmtree(FOLDER, ignore_errors=True)
    subprocess.run(["defaults", "delete", SUITE], capture_output=True)
    try:
        for key in ("bench", "agents.on", "spaces"):
            subprocess.run(["defaults", "write", SUITE, key, "-bool", "true"], check=True)
        subprocess.run(["defaults", "write", SUITE, "agents.mode", "-string", "auto"], check=True)
        check("the app is up", launch())
        ids = handover(base)
        twenty(base)
        clash(base)
        space = elsewhere(base)
        walls(ids)
        logged()
        keep(base, space)
        relaunch(base)
    finally:
        quit()
        for pid in held():
            os.kill(int(pid), signal.SIGKILL)
        shutil.rmtree(FOLDER, ignore_errors=True)
        subprocess.run(["defaults", "delete", SUITE], capture_output=True)
        (Path.home() / f"Library/Preferences/{SUITE}.plist").unlink(missing_ok=True)
        server.shutdown()
    print("FAILED: " + ", ".join(failures) if failures else "all good")
    sys.exit(1 if failures else 0)


main()
