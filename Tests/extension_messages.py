#!/usr/bin/env python3
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402

sv.use("extension-messages")
BUNDLE = f"com.ysmaliak.broadway.exttest.{sv.W}"
work = Path(tempfile.mkdtemp(prefix="broadway-messages-"))


class Site(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlparse(self.path)
        data = f"<!doctype html><title>{url.path.strip('/') or 'home'}</title><p>{url.path}".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *a):
        pass


srv = ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{srv.server_port}"

RUN = """
const settle = (p) => Promise.race([p, new Promise((ok) => setTimeout(() => ok({ hang: true }), 8000))]);
const cb = (send) => settle(new Promise((ok) => send((r) => {
  const le = chrome.runtime.lastError;
  ok({ value: r === undefined ? "undefined" : r, lastError: le ? le.message : null });
})));
const pr = (p) => settle(p.then((r) => ({ value: r === undefined ? "undefined" : r }), (e) => ({ rejected: String(e && e.message || e) })));
const run = async (listened, bare) => ({
  "silent-callback": await cb((k) => chrome.tabs.sendMessage(listened, { kind: "silent" }, k)),
  "answer-callback": await cb((k) => chrome.tabs.sendMessage(listened, { kind: "answer" }, k)),
  "none-callback": await cb((k) => chrome.tabs.sendMessage(bare, { kind: "answer" }, k)),
  "silent-promise": await pr(chrome.tabs.sendMessage(listened, { kind: "silent" })),
  "answer-promise": await pr(chrome.tabs.sendMessage(listened, { kind: "answer" })),
  "none-promise": await pr(chrome.tabs.sendMessage(bare, { kind: "answer" })),
  "runtime-callback": await cb((k) => chrome.runtime.sendMessage({ kind: "nobody" }, k)),
});
"""

FILES = {
    "manifest.json": json.dumps({
        "manifest_version": 3,
        "name": "Ping Board",
        "version": "1.0",
        "permissions": ["tabs", "storage"],
        "host_permissions": ["http://127.0.0.1/*"],
        "background": {"service_worker": "worker.js"},
        "options_page": "options.html",
        "content_scripts": [{"matches": ["http://127.0.0.1/*"], "js": ["listen.js"], "run_at": "document_end"}],
        "web_accessible_resources": [{"resources": ["framed.html", "framed.js"], "matches": ["http://127.0.0.1/*"]}],
    }),
    "listen.js": """
chrome.runtime.onMessage.addListener((m, sender, reply) => {
  if (m.kind === "answer") reply("pong");
});
if (location.pathname === "/listened") {
  chrome.runtime.sendMessage({ kind: "nobody" }, (r) => {
    const le = chrome.runtime.lastError;
    chrome.storage.local.set({ content: { value: r === undefined ? "undefined" : r, lastError: le ? le.message : null, channel: typeof chrome.runtime.sendNativeMessage } });
  });
}
if (location.pathname === "/host") {
  const f = document.createElement("iframe");
  f.src = chrome.runtime.getURL("framed.html");
  document.body.append(f);
}
""",
    "framed.html": "<!doctype html><title>framed</title><script src=framed.js></script>",
    "framed.js": """
chrome.storage.local.get("framedLoads").then((all) => chrome.storage.local.set({ framedLoads: (all.framedLoads || 0) + 1 }));
chrome.runtime.sendMessage({ kind: "nobody" }, (r) => {
  const le = chrome.runtime.lastError;
  chrome.storage.local.set({ framed: { value: r === undefined ? "undefined" : r, lastError: le ? le.message : null } });
});
""",
    "worker.js": RUN + """
chrome.runtime.onMessage.addListener((m) => {
  if (m.kind === "run") run(m.listened, m.bare).then((out) => chrome.storage.local.set({ worker: out }));
});
""",
    "options.html": "<!doctype html><title>Ping Board</title><script src=options.js></script>",
    "options.js": RUN + """
window.go = async () => {
  const all = await chrome.tabs.query({});
  const listened = all.find((t) => (t.url || "").includes("/listened")).id;
  const bare = all.find((t) => (t.url || "").startsWith("https://example.com")).id;
  chrome.runtime.sendMessage({ kind: "run", listened, bare });
  await chrome.storage.local.set({ page: await run(listened, bare) });
};
""",
}

LASTERROR_SILENT = "The message port closed before a response was received."
LASTERROR_NONE = "Could not establish connection. Receiving end does not exist."

EXPECT = {
    "silent-callback": lambda o: o.get("value") == "undefined" and o.get("lastError") in (LASTERROR_SILENT, LASTERROR_NONE),
    "answer-callback": lambda o: o.get("value") == "pong" and o.get("lastError") is None,
    "none-callback": lambda o: o.get("value") == "undefined" and o.get("lastError") == LASTERROR_NONE,
    "silent-promise": lambda o: not o.get("hang"),
    "answer-promise": lambda o: o.get("value") == "pong",
    "none-promise": lambda o: not o.get("hang"),
    "runtime-callback": lambda o: o.get("value") == "undefined" and o.get("lastError") in (LASTERROR_SILENT, LASTERROR_NONE),
}

ICON = bytes.fromhex("89504e470d0a1a0a0000000d4948445200000001000000010806000000"
                     "1f15c4890000000d49444154789c6360f8cfc0000003010100c9fe92ef0000000049454e44ae426082")


def probe_copy():
    app = work / "Broadway.app"
    shutil.copytree(Path(sv.ROOT, "build", "Broadway.app"), app, symlinks=True)
    subprocess.run(["/usr/libexec/PlistBuddy", "-c", f"Set :CFBundleIdentifier {BUNDLE}", str(app / "Contents/Info.plist")], check=True)
    (app / "Contents/embedded.provisionprofile").unlink(missing_ok=True)
    subprocess.run(["codesign", "-f", "-s", "-", "--entitlements", str(Path(sv.ROOT, "Search.entitlements")), "--deep", str(app)],
                   check=True, capture_output=True)
    return str(app)


def launch():
    if os.path.exists(sv.SOCK): os.remove(sv.SOCK)
    before = sv.running()
    subprocess.run(["open", "-n", "-g", "--env", f"SEARCH_PROBE={sv.W}", "--env", "SEARCH_SHOWN=1", sv.APP], check=True)
    for _ in range(200):
        if os.path.exists(sv.SOCK): break
        time.sleep(0.1)
    time.sleep(2)
    sv.started.update(sv.running() - before)


def ev(id, js): return sv.cmd({"do": "eval", "id": id, "js": js}).get("value")


def stored(page):
    ev(page, "chrome.storage.local.get(null).then((all) => { window.__all = JSON.stringify(all); }); 1")
    time.sleep(0.4)
    return json.loads(ev(page, "window.__all || '{}'"))


def main():
    t = sv.T()
    folder = work / "ext"
    folder.mkdir()
    for name, body in FILES.items(): (folder / name).write_text(body)
    (folder / "icon.png").write_bytes(ICON)
    rows = {}
    sv.APP = probe_copy()
    try:
        sv.setup(sidebar=True)
        launch()
        sv.cmd({"do": "ext-answer", "answer": "yes"})
        sv.cmd({"do": "ext-folder", "path": str(folder), "yes": True})
        ext = None
        for _ in range(60):
            ext = next((x for x in sv.cmd({"do": "extensions"})["extensions"] if x["name"] == "Ping Board" and x["loaded"]), None)
            if ext: break
            time.sleep(0.25)
        t.ok("the extension loads", ext is not None)
        if not ext: return t
        sv.sp("open", url="https://example.com/")
        sv.sp("open", url=f"{BASE}/listened")
        sv.sp("open", url=f"{BASE}/host")
        time.sleep(3)
        page = sv.cmd({"do": "ext-page", "id": ext["id"], "path": "options.html"})["id"]
        time.sleep(1.5)
        ev(page, "window.go(); 1")
        until = time.time() + 90
        while time.time() < until:
            rows = stored(page)
            if "page" in rows and "worker" in rows: break
            time.sleep(1)
        for where in ("worker", "page"):
            got = rows.get(where) or {}
            t.ok(f"{where}: every call settles", bool(got), rows)
            for name, good in EXPECT.items():
                o = got.get(name) or {}
                t.ok(f"{where} {name}: as in Chrome", good(o), o)
        time.sleep(6)
        rows = stored(page)
        t.ok("content script: its callback runs", "content" in rows, rows.get("content"))
        t.ok("framed page: its callback runs", "framed" in rows, rows.get("framed"))
        t.ok("framed page: loads once, its process never ended for the call", rows.get("framedLoads") == 1, rows.get("framedLoads"))
        out = Path(sv.CONTEXT, "extension-messages")
        out.mkdir(parents=True, exist_ok=True)
        (out / "rows.json").write_text(json.dumps(rows, indent=1))
    finally:
        sv.finish()
        shutil.rmtree(work, ignore_errors=True)
    return t


if __name__ == "__main__":
    t = main()
    t.done()
    sys.exit(1 if t.failed else 0)
