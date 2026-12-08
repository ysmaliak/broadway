#!/usr/bin/env python3
import json
import os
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
APP = Path(os.environ.get("BROADWAY_APP", ROOT / "build/Broadway.app"))
BROADWAY = str(APP / "Contents/Helpers/broadway")
LABEL = sys.argv[1] if len(sys.argv) > 1 else "now"
WORLD = f"agentpreviews-{os.getpid()}"
FOLDER = Path.home() / f"Library/Application Support/Broadway ({WORLD})"
SUITE = f"com.ysmaliak.broadway.test.{WORLD}"
OUT = ROOT / ".context/agent-previews" / LABEL
SIZE = (1280, 800)

CLAUDE = {"BROADWAY_AGENT": "claude-previews", "BROADWAY_AGENT_NAME": "Claude Code"}
CODEX = {"BROADWAY_AGENT": "codex-previews", "BROADWAY_AGENT_NAME": "Codex"}

PAGES = {
    "order": ("Order a lamp", "#fbf6ee", """<h1>Order a lamp</h1><p>Pick a shade and a size, then send the order.</p>
<label>Name <input id="name" placeholder="Your name"></label><br><br>
<label>Shade <select><option>Linen</option><option>Brass</option></select></label><br><br>
<button onclick="document.body.style.background='#e9f6ea'">Show sizes</button>"""),
    "notes": ("Release notes", "#eef3fb", """<h1>Release notes</h1><input placeholder="Search notes" style="font-size:18px;width:320px">
<ul>""" + "".join(f"<li><a href='#v{n}'>Version 1.{n}</a> fixes a small thing in the list</li>" for n in range(14, 0, -1)) + "</ul>"),
    "docs": ("Getting started", "#f6f0fb", """<h1>Getting started</h1><p>Three steps to the first page.</p>
<ol><li>Open the folder</li><li>Run the build</li><li>Read the page</li></ol><button onclick="document.body.style.background='#fbeef4'">Next step</button>"""),
}


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        name = self.path.strip("/").split("?")[0] or "order"
        title, ground, body = PAGES.get(name, PAGES["order"])
        data = (f"<!doctype html><title>{title}</title><body style='margin:0;padding:32px 48px;background:{ground};"
                f"font:17px system-ui'>{body}<div style='height:1600px'></div>").encode()
        self.send_response(200)
        self.send_header("content-type", "text/html")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_):
        pass


class T:
    def __init__(self):
        self.passed, self.failed, self.lines = 0, 0, []

    def ok(self, point, name, cond, extra=""):
        line = f"{'ok  ' if cond else 'FAIL'} [{point}] {name}" + ("" if cond else f"  {str(extra)[:600]}")
        print(" ", line, flush=True)
        self.lines.append(line)
        if cond:
            self.passed += 1
        else:
            self.failed += 1


t = T()


def broadway(*words, env=None, timeout=60):
    environment = {k: v for k, v in os.environ.items() if not k.startswith("BROADWAY_")}
    environment.update(env or {})
    try:
        result = subprocess.run([BROADWAY, "--world", WORLD, *words, "--json"], capture_output=True, text=True,
                                stdin=subprocess.DEVNULL, env=environment, timeout=timeout)
    except subprocess.TimeoutExpired:
        print(f"  {words[0]} timed out", flush=True)
        return {"ok": False, "timeout": True}
    try:
        said = json.loads(result.stdout)
    except ValueError:
        said = {"ok": False, "raw": result.stdout + result.stderr}
    if not said.get("ok", True) or said.get("error"):
        print(f"  {' '.join(words[:2])}: {json.dumps(said)[:300]}", flush=True)
    return said


def bench(request):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(30)
        s.connect(str(FOLDER / "bench.sock"))
        s.sendall((json.dumps(request) + "\n").encode())
        chunks = []
        while True:
            chunk = s.recv(1 << 16)
            if not chunk:
                break
            chunks.append(chunk)
    return json.loads(b"".join(chunks).split(b"\n", 1)[0] or b"{}")


def card(action=None, **more):
    return bench(dict({"do": "agentcard"}, **({"action": action} if action else {}), **more))


def watch():
    return card().get("watch") or {}


def wait_for(condition, seconds=10):
    until = time.time() + seconds
    while time.time() < until:
        found = condition()
        if found:
            return found
        time.sleep(0.2)
    return None


def held():
    return subprocess.run(["lsof", "-t", "--", str(FOLDER / "bench.sock")], capture_output=True, text=True).stdout.split()


def shoot(window, name):
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / f"{name}.png"
    path.unlink(missing_ok=True)
    for _ in range(6):
        subprocess.run(["screencapture", "-x", "-o", "-l", str(window), str(path)], capture_output=True)
        if path.exists():
            return path
        time.sleep(0.5)
    print(f"  no picture of window {window} for {name}", flush=True)
    return None


def short(id):
    return (id or "")[:8].lower()


def main():
    if not os.access(BROADWAY, os.X_OK):
        sys.exit("build first: ./build.sh")
    OUT.mkdir(parents=True, exist_ok=True)
    server = ThreadingHTTPServer(("127.0.0.1", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_port}/"
    shutil.rmtree(FOLDER, ignore_errors=True)
    subprocess.run(["defaults", "delete", SUITE], capture_output=True)
    pid = None
    try:
        for key in ("bench", "agents.on"):
            subprocess.run(["defaults", "write", SUITE, key, "-bool", "true"], check=True)
        subprocess.run(["open", "-n", "-g", "--env", f"SEARCH_PROBE={WORLD}", "--env", "SEARCH_SHOWN=1", str(APP)], check=True)
        wait_for(lambda: (FOLDER / "bench.sock").exists(), 30)
        time.sleep(2)
        bench({"do": "window"})
        stage = bench({"do": "agents", "action": "stage", "dark": False, "size": list(SIZE), "shown": False})
        main_window = stage.get("window")
        pid = (held() or [None])[0]
        bench({"do": "split", "action": "open", "url": base + "notes?mine", "foreground": True})

        order = broadway("open", base + "order", env=CLAUDE)["data"]["id"]
        notes = broadway("open", base + "notes", env=CLAUDE)["data"]["id"]
        docs = broadway("open", base + "docs", env=CODEX)["data"]["id"]
        for tab, env in ((order, CLAUDE), (notes, CLAUDE), (docs, CODEX)):
            broadway("wait", "--tab", tab, env=env)
        broadway("type", "Name", "Ada", "--tab", order, "--no-person", env=CLAUDE, timeout=30)
        broadway("click", "Show sizes", "--tab", order, "--no-person", env=CLAUDE, timeout=30)
        broadway("type", "Search notes", "shade", "--tab", notes, "--no-person", env=CLAUDE, timeout=30)
        broadway("click", "Next step", "--tab", docs, "--no-person", env=CODEX, timeout=30)
        time.sleep(0.5)

        agents = card().get("agents", [])
        claude = next((a for a in agents if a["title"] == "Claude Code"), {})
        codex = next((a for a in agents if a["title"] == "Codex"), {})
        t.ok("list", "two agents are in the Agents area", bool(claude) and bool(codex), agents)

        bench({"do": "agents", "action": "stage", "dark": False, "size": list(SIZE), "shown": True})
        time.sleep(0.8)
        card("watch")
        said = wait_for(lambda: (lambda w: w if w.get("open") and len(w.get("tiles", [])) == 3 else None)(watch()), 5) or watch()
        whole = card()
        said = whole.get("watch") or said
        tiles = said.get("tiles", [])
        t.ok("list", "Watch Agents opens previews of every agent tab", {x["tab"] for x in tiles} == {short(order), short(notes), short(docs)}, said)
        listed = [short(x) for a in whole.get("agents", []) for x in a.get("tabs", [])]
        t.ok("list", "tiles keep the card's order", [x["tab"] for x in tiles] == listed, (listed, tiles))
        t.ok("list", "the person's own tab is not in the previews", len(tiles) == 3, tiles)
        t.ok("list", "each tile names its page and its agent",
             all(x["title"] and x["line"].split(" · ")[0] in ("Claude Code", "Codex") for x in tiles), tiles)
        if said.get("runs"):
            t.ok("pace", "pictures are taken while the previews show on screen", True)
        else:
            print("  skip [pace] on screen: macOS reports the window covered on this Mac, so the bench stands in for it", flush=True)
            bench({"do": "ui", "covered": True})
            time.sleep(0.5)
            t.ok("pace", "pictures are taken while the previews show", watch().get("runs") is True, watch())

        pictured = wait_for(lambda: (lambda w: w if all(x["picture"] for x in w.get("tiles", [])) and w.get("tiles") else None)(watch()), 10) or watch()
        t.ok("pictures", "every tile gets a picture of its page", all(x["picture"] for x in pictured.get("tiles", [])), pictured)
        tile = next((x for x in pictured.get("tiles", []) if x["tab"] == short(order)), {})
        cursor = tile.get("cursor")
        t.ok("cursor", "the agent's last click shows as a cursor on its tile", cursor is not None and tile.get("shade", 0) > 0, tile)
        if cursor:
            box = tile.get("box", [0, 0])
            t.ok("cursor", "the cursor sits inside the picture", 0 <= cursor[0] <= box[0] and 0 <= cursor[1] <= box[1], tile)
        window = pictured.get("window")
        time.sleep(0.6)
        shoot(window, "previews-three")
        shoot(main_window, "window-with-previews")

        time.sleep(3.5)
        before = watch().get("captures", 0)
        time.sleep(5)
        after = watch().get("captures", 0)
        t.ok("pace", "pages that don't change are not pictured again within the slow refresh", after - before <= 1, (before, after))

        before = watch().get("captures", 0)
        broadway("click", "Show sizes", "--tab", order, "--no-person", env=CLAUDE, timeout=30)
        grew = wait_for(lambda: watch().get("captures", 0) > before, 4)
        t.ok("pace", "a page the agent acts on is pictured again within a few seconds", bool(grew), (before, watch().get("captures")))

        bench({"do": "ui", "covered": False})
        bench({"do": "idle", "action": "mini"})
        time.sleep(1.5)
        before = watch().get("captures", 0)
        t.ok("hidden", "with the window in the Dock the pictures stop", not watch().get("runs"), watch())
        broadway("click", "Next step", "--tab", docs, "--no-person", env=CODEX, timeout=30)
        time.sleep(3)
        t.ok("hidden", "and no pictures are taken while it is there", watch().get("captures", 0) == before, (before, watch()))
        bench({"do": "idle", "action": "unmini"})
        time.sleep(1.5)
        bench({"do": "ui", "covered": True})

        card("unwatch")
        t.ok("close", "closing the previews stops the pictures", not watch().get("open") and not watch().get("runs"), watch())

        card("watch", link=codex.get("id", "")[:8])
        one = wait_for(lambda: (lambda w: w if w.get("open") else None)(watch()), 5) or watch()
        t.ok("list", "Watch Tabs on one agent shows only its tabs", [x["tab"] for x in one.get("tiles", [])] == [short(docs)], one)
        wait_for(lambda: all(x["picture"] for x in watch().get("tiles", [])) and watch().get("tiles"), 8)
        time.sleep(0.4)
        shoot(watch().get("window"), "previews-one")

        card("watchpress", index=0)
        time.sleep(0.6)
        after = card()
        t.ok("press", "a tile brings its tab forward", short(after.get("active")) == short(docs), after.get("active"))
        t.ok("press", "and closes the previews", not (after.get("watch") or {}).get("open"), after.get("watch"))
    finally:
        subprocess.run([BROADWAY, "--world", WORLD, "quit", "--force"], capture_output=True)
        time.sleep(1)
        if pid:
            try:
                os.kill(int(pid), signal.SIGKILL)
            except (ProcessLookupError, ValueError):
                pass
        shutil.rmtree(FOLDER, ignore_errors=True)
        subprocess.run(["defaults", "delete", SUITE], capture_output=True)
        (Path.home() / f"Library/Preferences/{SUITE}.plist").unlink(missing_ok=True)
        server.shutdown()
    (OUT / "result.txt").write_text("\n".join(t.lines) + f"\n{t.passed} passed, {t.failed} failed\n")
    print(f"{t.passed} passed, {t.failed} failed")
    return 1 if t.failed else 0


if __name__ == "__main__":
    sys.exit(main())
