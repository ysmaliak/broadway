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
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402

sv.use("extension-frames")
BUNDLE = f"com.ysmaliak.broadway.exttest.{sv.W}"
work = Path(tempfile.mkdtemp(prefix="broadway-frames-"))

TELL = "parent.postMessage({ frame: NAME, ran: true, cookie: document.cookie }, '*');"
SEEN = {}
PAGES = {
    "/plain": (None, "<script>{tell}</script>"),
    "/nonce": ("script-src 'nonce-c2hvcA' 'strict-dynamic'", "<script nonce=c2hvcA>{tell}</script>"),
    "/hosts": ("script-src 'self'", "<script src=/frame.js?name=hosts></script>"),
    "/inline": ("script-src 'self' 'unsafe-inline'", "<script>{tell}</script>"),
}


class Site(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        headers = {"Content-Type": "text/html"}
        if url.path in PAGES and q.get("from"):
            SEEN[f"{q['from']} {url.path.strip('/')}"] = {"tabless": self.headers.get("X-Board-Tabless"), "any": self.headers.get("X-Board-Any"),
                                                         "cookie": self.headers.get("Cookie")}
        if url.path == "/cookie":
            headers["Set-Cookie"] = "session=fake; Path=/"
        if url.path in PAGES:
            policy, body = PAGES[url.path]
            name = json.dumps(url.path.strip("/"))
            body = "<!doctype html><title>frame</title>" + body.format(tell=TELL.replace("NAME", name))
            if policy: headers["Content-Security-Policy"] = policy
        elif url.path == "/frame.js":
            headers["Content-Type"] = "text/javascript"
            body = TELL.replace("NAME", json.dumps(q.get("name", "")))
        elif url.path == "/remote.js":
            headers["Content-Type"] = "text/javascript"
            body = "window.__remote = true;"
        else:
            body = "<!doctype html><title>home</title>"
        data = body.encode()
        self.send_response(200)
        for k, v in headers.items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *a):
        pass


srv = ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{srv.server_port}"

BOARD = """
const where = (location.pathname.includes("options") ? "options" : "popup") + ":" + chrome.runtime.getManifest().name;
const seen = { frames: {}, violations: [] };
document.addEventListener("securitypolicyviolation", (e) => seen.violations.push(e.effectiveDirective + " " + String(e.blockedURI).slice(0, 60)));
seen.cookies = {};
addEventListener("message", (e) => { if (e.data && e.data.frame) { seen.frames[e.data.frame] = true; seen.cookies[e.data.frame] = e.data.cookie; } save(); });
const save = () => chrome.storage.local.set({ [where]: seen });
const s = document.createElement("script");
s.textContent = "window.__inline = true";
document.head.append(s);
seen.inline = !!window.__inline;
try { seen.eval = eval("1 + 1") === 2; } catch (e) { seen.eval = false; }
try { seen.wasm = new WebAssembly.Module(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0])) instanceof WebAssembly.Module; } catch (e) { seen.wasm = false; }
const r = document.createElement("script");
r.src = BASE + "/remote.js";
r.onload = () => { seen.remote = !!window.__remote; save(); };
r.onerror = () => { seen.remote = false; save(); };
document.head.append(r);
for (const path of ["plain", "nonce", "hosts", "inline"]) {
  const f = document.createElement("iframe");
  f.src = BASE + "/" + path + "?from=" + encodeURIComponent(where);
  document.body.append(f);
}
setTimeout(save, 3000);
"""

RULES = """
chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: [1, 2], addRules: [
  { id: 1, priority: 1, action: { type: "modifyHeaders", requestHeaders: [{ header: "X-Board-Tabless", operation: "set", value: "1" }] },
    condition: { requestDomains: ["127.0.0.1"], tabIds: [chrome.tabs.TAB_ID_NONE] } },
  { id: 2, priority: 1, action: { type: "modifyHeaders", requestHeaders: [{ header: "X-Board-Any", operation: "set", value: "1" }] },
    condition: { requestDomains: ["127.0.0.1"] } },
] }).then(() => chrome.declarativeNetRequest.getSessionRules()).then((r) => chrome.storage.local.set({ rules: { count: r.length } }), (e) => chrome.storage.local.set({ rules: { error: String(e && e.message || e) } }));
"""


def board(name, version=3, policy=None, rules=False):
    manifest = {"manifest_version": version, "name": name, "version": "1.0", "options_page": "options.html"}
    files = {}
    if version == 3:
        manifest.update({"permissions": ["storage"], "host_permissions": ["http://127.0.0.1/*"], "action": {"default_popup": "board.html"}})
        if policy: manifest["content_security_policy"] = {"extension_pages": policy}
        if rules:
            manifest["permissions"] += ["declarativeNetRequestWithHostAccess"]
            manifest["background"] = {"service_worker": "worker.js"}
            files["worker.js"] = RULES
    else:
        manifest.update({"permissions": ["storage", "http://127.0.0.1/*"], "browser_action": {"default_popup": "board.html"}})
    return files | {
        "manifest.json": json.dumps(manifest),
        "board.html": "<!doctype html><title>Frame Board</title><body style='width:300px;height:300px'><script src=board.js></script></body>",
        "options.html": "<!doctype html><title>Frame Board</title><body><script src=board.js></script></body>",
        "board.js": f"const BASE = {json.dumps(BASE)};" + BOARD,
    }


BOARDS = {
    "Frame Board": board("Frame Board", rules=True),
    "Wasm Board": board("Wasm Board", policy="script-src 'self' 'wasm-unsafe-eval'; object-src 'self'"),
    "Loose Board": board("Loose Board", policy="script-src 'self' 'unsafe-eval' 'unsafe-inline' http://127.0.0.1:*; object-src 'self'"),
    "Open Board": board("Open Board", policy="img-src *"),
    "Old Board": board("Old Board", version=2),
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
    for title, files in BOARDS.items():
        folder = work / title.replace(" ", "-")
        folder.mkdir()
        for name, body in files.items(): (folder / name).write_text(body)
        (folder / "icon.png").write_bytes(ICON)
    rows = {}
    sv.APP = probe_copy()
    try:
        sv.setup(sidebar=True)
        launch()
        loaded = {}
        for title in BOARDS:
            sv.cmd({"do": "ext-folder", "path": str(work / title.replace(" ", "-")), "yes": True})
            for _ in range(40):
                ext = next((x for x in sv.cmd({"do": "extensions"})["extensions"] if x["name"] == title and x["loaded"]), None)
                if ext: loaded[title] = ext["id"]; break
                time.sleep(0.25)
        t.ok("the extensions load", "Frame Board" in loaded and "Old Board" in loaded, loaded)
        if "Frame Board" not in loaded: return t
        sv.sp("open", url=f"{BASE}/cookie")
        home = sv.sp("open", url=f"{BASE}/home")["resultID"]
        time.sleep(1)
        pages = {title: sv.cmd({"do": "ext-page", "id": id, "path": "options.html"})["id"] for title, id in loaded.items()}
        time.sleep(4)
        for title in ("Frame Board", "Old Board"):
            if title not in loaded: continue
            sv.cmd({"do": "ext-pin", "id": loaded[title], "on": True})
            sv.cmd({"do": "select", "id": home})
            time.sleep(0.5)
            sv.cmd({"do": "ext-press", "id": loaded[title]})
            time.sleep(4)
            try: sv.cmd({"do": "ext-popup", "id": loaded[title], "js": "window.close()"})
            except RuntimeError: pass
        for title, page in pages.items(): rows.update(stored(page))
        loose = rows.get("options:Loose Board")
        t.ok("Loose Board: a page whose manifest loosens its script rules gets no eval or inline code", loose is None or (loose.get("eval") is False and loose.get("inline") is False), loose)
        print("note: Open Board, a policy with no script rule:", rows.get("options:Open Board"))
        for where in ("options:Frame Board", "popup:Frame Board"):
            t.ok(f"{where}: WebAssembly stays off, as in Chrome's default policy", (rows.get(where) or {}).get("wasm") is False, rows.get(where))
        t.ok("options:Wasm Board: WebAssembly compiles with 'wasm-unsafe-eval'", (rows.get("options:Wasm Board") or {}).get("wasm") is True, rows.get("options:Wasm Board"))
        sv.sp("open", url=f"{BASE}/plain?from=tab")
        time.sleep(2)
        rows["requests"] = SEEN
        print("note: declarativeNetRequest headers seen:", {k: v for k, v in SEEN.items() if v["tabless"] or v["any"]}, "rules:", rows.get("rules"))
        for where in ("options:Frame Board", "popup:Frame Board", "options:Wasm Board", "options:Old Board", "popup:Old Board"):
            got = rows.get(where) or {}
            for name in ("plain", "nonce", "hosts", "inline"):
                t.ok(f"{where}: a site framed with {name} scripts runs them", got.get("frames", {}).get(name) is True, got)
            t.ok(f"{where}: the extension's page runs no inline script", got.get("inline") is False, got)
            t.ok(f"{where}: the extension's page runs no eval", got.get("eval") is False, got)
            t.ok(f"{where}: the extension's page loads no remote script", got.get("remote") is False, got)
        out = Path(sv.CONTEXT, "extension-frames")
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
