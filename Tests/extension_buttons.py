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

sv.use("extension-buttons")
BUNDLE = f"com.ysmaliak.broadway.exttest.{sv.W}"
work = Path(tempfile.mkdtemp(prefix="broadway-buttons-"))
ASK = "ask" in sys.argv[1:]
SETTLE = 12


class Site(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        headers = {"Content-Type": "text/html"}
        status = 200
        if url.path == "/signin":
            body = "<!doctype html><title>Sign in</title><h1>Sign in to Shop</h1>"
        elif url.path == "/auth" and q.get("quick"):
            status, body = 302, ""
            headers["Location"] = q["redirect_uri"] + "?code=fake"
        elif url.path == "/auth":
            target = json.dumps(q.get("redirect_uri", "") + "?code=fake")
            body = f"<!doctype html><title>Authorize</title><p>Authorize<script>setTimeout(() => location.href = {target}, 600)</script>"
        elif url.path == "/opener":
            body = ("<!doctype html><title>Sign in</title><script>"
                    "setTimeout(() => { if (window.opener) window.opener.postMessage({ signedIn: true }, '*'); window.close(); }, 500);"
                    "</script>")
        elif url.path == "/talk":
            body = ("<!doctype html><title>talk</title><script>"
                    f"chrome.runtime.sendMessage({json.dumps(q.get('id', ''))}, {{ type: 'hello' }}, (r) => {{ document.title = 'talked'; }});"
                    "</script>")
        elif url.path == "/cookie":
            body = "<!doctype html><title>cookie</title>"
            headers["Set-Cookie"] = "session=fake; Path=/"
        elif url.path == "/file.txt":
            body = "a file"
            headers["Content-Type"] = "text/plain"
            headers["Content-Disposition"] = "attachment; filename=board.txt"
        else:
            body = f"<!doctype html><title>{url.path.strip('/')}</title>"
        data = body.encode()
        self.send_response(status)
        for k, v in headers.items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *a):
        pass


srv = ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{srv.server_port}"

CALLS = """
const BASE = %s;
const ID = chrome.runtime.id;
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const heard = async (key, ms = 9000) => {
  const until = Date.now() + ms;
  while (Date.now() < until) {
    const got = (await chrome.storage.local.get(key))[key];
    if (got) return got;
    await wait(200);
  }
  throw new Error("nothing heard: " + key);
};
const auth = (quick) => BASE + "/auth?" + (quick ? "quick=1&" : "") + "redirect_uri=" + encodeURIComponent(chrome.identity.getRedirectURL("cb"));
const calls = (where) => ({
  "perm-optional": () => chrome.permissions.request({ permissions: ["bookmarks"] }),
  "perm-webkit": () => chrome.permissions.request({ permissions: ["webNavigation"] }),
  "perm-host": () => chrome.permissions.request({ origins: ["https://shop.example/*"] }),
  "perm-unlisted": () => chrome.permissions.request({ permissions: ["history"] }),
  "perm-optional-2": () => chrome.permissions.request({ permissions: ["topSites"] }),
  "perm-host-2": () => chrome.permissions.request({ origins: ["https://news.example/*"] }),
  "perm-optional-3": () => chrome.permissions.request({ permissions: ["sessions"] }),
  "own-window": async () => (await chrome.windows.create({ url: chrome.runtime.getURL("board.html?window"), type: "popup", width: 360, height: 760 })).id,
  "perm-check": async () => [
    await chrome.permissions.contains({ permissions: ["bookmarks"] }),
    await chrome.permissions.contains({ permissions: ["webNavigation"] }),
    await chrome.permissions.contains({ origins: ["https://shop.example/*"] }),
    await chrome.permissions.contains({ permissions: ["topSites"] }),
    await chrome.permissions.contains({ origins: ["https://news.example/*"] }),
    await chrome.permissions.contains({ permissions: ["sessions"] }),
  ],
  "auth-flow": () => chrome.identity.launchWebAuthFlow({ url: auth(false), interactive: true }),
  "auth-quiet": () => chrome.identity.launchWebAuthFlow({ url: auth(true), interactive: false }),
  "auth-token": () => chrome.identity.getAuthToken({ interactive: true }),
  "tabs-create": async () => (await chrome.tabs.create({ url: BASE + "/signin?from=tabs-" + where })).id,
  "windows-create": async () => (await chrome.windows.create({ url: BASE + "/signin?from=window-" + where, type: "popup", width: 480, height: 640 })).id,
  "window-open": async () => { const w = window.open(BASE + "/signin?from=open-" + where); return w ? "window" : null; },
  "window-sized": () => new Promise((resolve, reject) => {
    const w = window.open(BASE + "/opener?from=sized-" + where, "signin", "width=480,height=640");
    if (!w) return reject(new Error("window.open gave no window"));
    addEventListener("message", (e) => { if (e.data && e.data.signedIn) resolve({ origin: e.origin, signedIn: true }); });
    setTimeout(() => reject(new Error("no message from the sign-in window")), 9000);
  }),
  "nav-self": () => { setTimeout(() => { location.href = BASE + "/signin?from=self-" + where; }, 100); return "going"; },
  "options": async () => { await chrome.runtime.openOptionsPage(); return "opened"; },
  "external": async () => {
    await chrome.storage.local.remove("heard");
    await chrome.tabs.create({ url: BASE + "/talk?id=" + ID, active: false });
    return heard("heard");
  },
  "cookies": async () => (await chrome.cookies.getAll({ domain: "127.0.0.1" })).map((c) => c.name + "=" + c.value),
  "clipboard": async () => { await navigator.clipboard.writeText("board " + where); return "written"; },
  "copy-command": () => {
    const t = document.createElement("textarea");
    t.value = "board";
    document.body.append(t);
    t.select();
    const done = document.execCommand("copy");
    t.remove();
    return done;
  },
  "download": () => chrome.downloads.download({ url: BASE + "/file.txt" }),
  "notify": () => chrome.notifications.create({ type: "basic", iconUrl: "icon.png", title: "Board", message: "Hello" }),
  "bg-auth": async () => { await chrome.storage.local.remove("bg:auth-flow"); chrome.runtime.sendMessage({ run: "auth-flow" }); return heard("bg:auth-flow", 15000); },
});
"""

BOARD = """
const where = location.pathname.includes("options") ? "options" : location.search.includes("window") ? "window" : location.search.includes("panel") ? "panel" : "popup";
const table = calls(where);
window.results = {};
window.__input = { down: 0, click: 0, trusted: 0 };
addEventListener("mousedown", (e) => { window.__input.down++; if (e.isTrusted) window.__input.trusted++; }, true);
addEventListener("click", () => { window.__input.click++; }, true);
const keep = async (name, outcome) => {
  window.results[name] = outcome;
  try { await chrome.storage.local.set({ ["r:" + where + ":" + name]: outcome }); } catch (e) {}
};
const link = document.createElement("a");
link.id = "link-blank";
link.textContent = "link-blank";
link.href = BASE + "/signin?from=link-" + where;
link.target = "_blank";
link.style.display = "block";
document.body.append(link);
for (const name of Object.keys(table)) {
  const b = document.createElement("button");
  b.id = name;
  b.textContent = name;
  b.addEventListener("click", () => {
    const active = navigator.userActivation.isActive;
    keep(name, { state: "pending", active });
    Promise.resolve().then(() => table[name]()).then(
      (value) => keep(name, { state: "ok", active, value: value === undefined ? null : value }),
      (e) => keep(name, { state: "error", active, error: String((e && e.message) || e) }));
  });
  document.body.append(b);
}
"""

BACKGROUND = """
importScripts("calls.js");
chrome.runtime.onMessageExternal.addListener((message, sender, sendResponse) => {
  chrome.storage.local.set({ heard: { type: message && message.type, origin: sender.origin } });
  sendResponse({ ok: true });
});
chrome.runtime.onMessage.addListener((message) => {
  if (!message || !message.run) return;
  const name = message.run;
  Promise.resolve().then(() => calls("worker")[name]()).then(
    (value) => chrome.storage.local.set({ ["bg:" + name]: { state: "ok", value: value === undefined ? null : value } }),
    (e) => chrome.storage.local.set({ ["bg:" + name]: { state: "error", error: String((e && e.message) || e) } }));
});
"""

PAGE = "<!doctype html><meta charset=utf-8><style>body{width:320px;margin:8px;font:13px system-ui}button{display:block;width:100%;margin:2px 0;padding:3px}</style><body><script src=calls.js></script><script src=board.js></script>"

ICON = bytes.fromhex("89504e470d0a1a0a0000000d4948445200000001000000010806000000"
                     "1f15c4890000000d49444154789c6360f8cfc0000003010100c9fe92ef0000000049454e44ae426082")

FILES = {
    "manifest.json": json.dumps({
        "manifest_version": 3, "name": "Button Board", "version": "1.0",
        "permissions": ["identity", "tabs", "cookies", "notifications", "downloads", "clipboardWrite", "storage", "sidePanel"],
        "optional_permissions": ["bookmarks", "webNavigation", "topSites", "sessions"],
        "host_permissions": ["http://127.0.0.1/*"],
        "optional_host_permissions": ["https://shop.example/*", "https://news.example/*"],
        "background": {"service_worker": "background.js"},
        "action": {"default_popup": "board.html", "default_title": "Button Board"},
        "options_page": "options.html",
        "side_panel": {"default_path": "board.html?panel"},
        "externally_connectable": {"matches": ["http://127.0.0.1/*"]},
        "icons": {"16": "icon.png", "48": "icon.png", "128": "icon.png"},
    }),
    "calls.js": CALLS % json.dumps(BASE),
    "board.js": BOARD,
    "background.js": BACKGROUND,
    "board.html": PAGE,
    "options.html": PAGE,
}

TAB_EXPECT = {
    "perm-optional": lambda o: o["state"] == "ok" and o["value"] is True,
    "perm-webkit": lambda o: o["state"] == "ok" and o["value"] is True,
    "perm-host": lambda o: o["state"] == "ok" and o["value"] is True,
    "perm-unlisted": lambda o: o["state"] == "error" and "manifest" in o["error"],
    "auth-flow": lambda o: o["state"] == "ok" and ".chromiumapp.org/cb?code=fake" in (o["value"] or ""),
    "auth-quiet": lambda o: o["state"] == "ok" and ".chromiumapp.org/cb?code=fake" in (o["value"] or ""),
    "auth-token": lambda o: o["state"] in ("ok", "error"),
    "tabs-create": lambda o: o["state"] == "ok" and isinstance(o["value"], int),
    "windows-create": lambda o: o["state"] == "ok" and isinstance(o["value"], int),
    "window-open": lambda o: o["state"] == "ok" and o["value"] == "window",
    "window-sized": lambda o: o["state"] == "ok" and o["value"].get("signedIn") is True and o["value"].get("origin") == BASE,
    "options": lambda o: o["state"] == "ok",
    "external": lambda o: o["state"] == "ok" and o["value"].get("type") == "hello" and o["value"].get("origin") == BASE,
    "cookies": lambda o: o["state"] == "ok" and "session=fake" in o["value"],
    "clipboard": lambda o: o["state"] == "ok",
    "copy-command": lambda o: o["state"] == "ok" and o["value"] is True,
    "download": lambda o: o["state"] == "ok" and isinstance(o["value"], int),
    "notify": lambda o: o["state"] == "ok" or (o["state"] == "error" and bool(o["error"])),
}

POPUP_EXPECT = {
    "perm-optional-2": lambda o: o is not None and o["state"] == "ok" and o["value"] is True,
    "perm-host-2": lambda o: o is not None and o["state"] == "ok" and o["value"] is True,
    "window-open": None,
    "link-blank": None,
    "tabs-create": None,
    "options": None,
    "clipboard": lambda o: o is not None and o["state"] == "ok",
    "bg-auth": lambda o: o is not None and o["state"] == "ok" and ".chromiumapp.org/cb?code=fake" in (o["value"]["value"] or ""),
}

WINDOW_EXPECT = {
    "perm-optional-3": TAB_EXPECT["perm-optional"],
    "tabs-create": TAB_EXPECT["tabs-create"],
    "auth-flow": TAB_EXPECT["auth-flow"],
    "window-sized": TAB_EXPECT["window-sized"],
    "window-open": TAB_EXPECT["window-open"],
    "options": TAB_EXPECT["options"],
    "link-blank": None,
}

BARE = {
    "manifest.json": json.dumps({
        "manifest_version": 3, "name": "Bare Board", "version": "1.0",
        "permissions": ["storage"],
        "background": {"service_worker": "background.js"},
        "icons": {"128": "icon.png"},
    }),
    "background.js": "",
    "board.html": "<!doctype html><body><button id=options>options</button><script src=bare.js></script>",
    "bare.js": """
window.results = {};
document.getElementById("options").addEventListener("click", () => {
  chrome.runtime.openOptionsPage().then(() => { window.results.options = { state: "ok", value: null }; },
    (e) => { window.results.options = { state: "error", error: String((e && e.message) || e) }; });
});
""",
}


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
    behind = [] if "front" in sys.argv[1:] else ["-g"]
    subprocess.run(["open", "-n", *behind, "--env", f"SEARCH_PROBE={sv.W}", "--env", "SEARCH_SHOWN=1", sv.APP], check=True)
    for _ in range(200):
        if os.path.exists(sv.SOCK): break
        time.sleep(0.1)
    time.sleep(2)
    sv.started.update(sv.running() - before)


def ev(id, js): return sv.cmd({"do": "eval", "id": id, "js": js}).get("value")


def tabs_like(board, part, title=None):
    named = f" && t.title === {json.dumps(title)}" if title else ""
    js = f"chrome.tabs.query({{}}).then((all) => {{ window.__found = all.filter((t) => (t.url || t.pendingUrl || '').includes({json.dumps(part)}){named}).length; }}); 1"
    ev(board, js)
    time.sleep(0.4)
    return ev(board, "window.__found")


def stored(board):
    ev(board, "chrome.storage.local.get(null).then((all) => { window.__all = JSON.stringify(all); }); 1")
    time.sleep(0.4)
    return json.loads(ev(board, "window.__all || '{}'"))


def answer_sheet(t, name):
    if not ASK: return
    for _ in range(20):
        s = sv.cmd({"do": "ext-sheet"})
        if s["sheets"]: break
        time.sleep(0.25)
    t.ok(f"{name}: the question appears as a sheet on a window", bool(s["sheets"]), s)
    if s["sheets"]:
        s = sv.cmd({"do": "ext-sheet", "press": "Allow"})
        t.ok(f"{name}: Allow is pressed", s["pressed"], s)


def outcome(board, name, within=SETTLE):
    until = time.time() + within
    o = None
    while time.time() < until:
        got = ev(board, f"JSON.stringify((window.results || {{}})[{json.dumps(name)}] || null)")
        o = json.loads(got) if got else None
        if o and o["state"] != "pending": return o
        time.sleep(0.25)
    return o


def load(folder, name):
    sv.cmd({"do": "ext-folder", "path": str(folder), "yes": True})
    for _ in range(60):
        ext = next((x for x in sv.cmd({"do": "extensions"})["extensions"] if x["name"] == name and x["loaded"]), None)
        if ext: return ext
        time.sleep(0.25)
    return None


def popup_input(ID):
    try: return json.loads(sv.cmd({"do": "ext-popup", "id": ID, "js": "JSON.stringify(window.__input || null)"}).get("value") or "null")
    except RuntimeError: return None


def open_popup(t, ID, board, name):
    sv.cmd({"do": "select", "id": board})
    time.sleep(0.5)
    sv.cmd({"do": "ext-press", "id": ID, "activate": True})
    up = False
    for _ in range(40):
        try: up = sv.cmd({"do": "ext-popup", "id": ID, "js": "!!document.getElementById('clipboard')"}).get("value")
        except RuntimeError: up = False
        if up: break
        time.sleep(0.25)
    time.sleep(5.5)
    t.ok(f"popup {name}: the popup is up", up)
    return up


def window_tab(part):
    for w in sv.cmd({"do": "windows"})["windows"]:
        if any(part in u for u in w["tabs"]):
            for tab in sv.cmd({"do": "tabs", "window": w["n"]})["tabs"]:
                if part in tab["url"]: return w["n"], tab["id"]
    return None, None


def run_tab(t, rows, board, expect, where):
    for name, good in expect.items():
        sv.cmd({"do": "select", "id": board})
        time.sleep(0.6)
        tap = sv.cmd({"do": "ext-tap", "tab": board, "selector": "#" + name})
        if good is None:
            time.sleep(3)
            continue
        if name.startswith("perm-") and name != "perm-unlisted": answer_sheet(t, f"{where} {name}")
        o = outcome(board, name)
        fine = bool(o) and o["state"] != "pending" and good(o)
        t.ok(f"{where} {name}: settles as Chrome would", fine, (o, tap))
        rows.append({"where": where, "call": name, "outcome": o, "gesture": (o or {}).get("active"), "tap": tap})


def main():
    t = sv.T()
    rows = []
    folder = work / "ext"
    folder.mkdir()
    for name, body in FILES.items(): (folder / name).write_text(body)
    (folder / "icon.png").write_bytes(ICON)
    bare = work / "bare"
    bare.mkdir()
    for name, body in BARE.items(): (bare / name).write_text(body)
    (bare / "icon.png").write_bytes(ICON)
    sv.APP = probe_copy()
    try:
        sv.setup(sidebar=True)
        launch()
        sv.cmd({"do": "resize", "width": 1200, "height": 820, "steps": 1})
        sv.cmd({"do": "ext-answer", "answer": "ask" if ASK else "yes"})
        ext = load(folder, "Button Board")
        t.ok("the extension loads", ext is not None)
        if not ext: return t
        ID = ext["id"]
        sv.cmd({"do": "ext-pin", "id": ID, "on": True})
        sv.sp("open", url=f"{BASE}/cookie")
        time.sleep(1)

        board = sv.cmd({"do": "ext-page", "id": ID, "path": "options.html"})["id"]
        time.sleep(1.5)
        run_tab(t, rows, board, TAB_EXPECT, "tab")
        sv.cmd({"do": "select", "id": board})
        time.sleep(0.6)
        sv.cmd({"do": "ext-tap", "tab": board, "selector": "#perm-check"})
        o = outcome(board, "perm-check")
        t.ok("tab: what was granted is held", o and o["state"] == "ok" and o["value"][:3] == [True, True, True], o)
        t.ok("tab: the sign-in page from tabs.create loads", tabs_like(board, "from=tabs-options", "Sign in") == 1)
        t.ok("tab: the sign-in page from window.open loads", tabs_like(board, "from=open-options", "Sign in") == 1)
        t.ok("tab: the sign-in page from windows.create loads", tabs_like(board, "from=window-options", "Sign in") == 1)
        sv.cmd({"do": "select", "id": board})
        time.sleep(0.6)
        sv.cmd({"do": "ext-tap", "tab": board, "selector": "#link-blank"})
        time.sleep(3)
        stays = any(board == x["id"] for x in sv.cmd({"do": "tabs"})["tabs"])
        t.ok("tab link-blank: the extension's page stays", stays)
        if not stays:
            board = sv.cmd({"do": "ext-page", "id": ID, "path": "options.html"})["id"]
            time.sleep(1.5)
        t.ok("tab link-blank: the link opens its page in a new tab", stays and tabs_like(board, "from=link-options", "Sign in") == 1)

        sv.cmd({"do": "select", "id": board})
        time.sleep(0.5)
        sv.cmd({"do": "eval", "id": board, "js": "chrome.windows.getCurrent().then(w => chrome.sidePanel.open({windowId: w.id})); 1"})
        until = time.time() + 8
        while time.time() < until and "board.html?panel" not in sv.cmd({"do": "sidepanel"}).get("page", ""):
            time.sleep(0.3)
        side = sv.cmd({"do": "sidepanel"})
        t.ok("panel: the side panel shows the extension's page", "board.html?panel" in side.get("page", ""), side)
        if "board.html?panel" in side.get("page", ""):
            time.sleep(1)
            for name, part in [("link-blank", "from=link-panel"), ("window-open", "from=open-panel"), ("tabs-create", "from=tabs-panel")]:
                sv.cmd({"do": "select", "id": board})
                time.sleep(0.5)
                sv.cmd({"do": "sidepanel", "action": "eval", "js": "window.__input = { down: 0, click: 0, trusted: 0 }; 1"})
                tap = sv.cmd({"do": "ext-tap", "panel": True, "selector": "#" + name})
                time.sleep(0.8)
                seen = json.loads(sv.cmd({"do": "sidepanel", "action": "eval", "js": "JSON.stringify(window.__input || null)"}).get("value") or "null")
                if seen is not None and not seen.get("down"):
                    sv.cmd({"do": "sidepanel", "action": "touch"})
                    tap = {"routed": tap, "touch": "by hand", "direct": sv.cmd({"do": "ext-tap", "panel": True, "selector": "#" + name, "how": "direct"})}
                time.sleep(3)
                t.ok(f"panel {name}: the sign-in page opens in a tab and loads", tabs_like(board, part, "Sign in") == 1, (tap, seen))
                rows.append({"where": "panel", "call": name, "tap": tap, "input": seen, "opened": tabs_like(board, part, "Sign in")})
            sv.cmd({"do": "sidepanel", "action": "close"})

        for name, good in POPUP_EXPECT.items():
            before = tabs_like(board, "options.html")
            if not open_popup(t, ID, board, name): continue
            tap = sv.cmd({"do": "ext-tap", "selector": "#" + name})
            time.sleep(0.8)
            seen = popup_input(ID)
            if seen is not None and not seen.get("down"):
                tap = {"routed": tap, "direct": sv.cmd({"do": "ext-tap", "selector": "#" + name, "how": "direct"})}
                time.sleep(0.8)
                seen = popup_input(ID) or seen
            if name.startswith("perm-"): answer_sheet(t, f"popup {name}")
            time.sleep(3 if good is None else 1)
            o = None
            key = "bg:auth-flow" if name == "bg-auth" else f"r:popup:{name}"
            until = time.time() + (20 if name == "bg-auth" else SETTLE)
            while time.time() < until:
                all = stored(board)
                o = all.get(key)
                if name == "bg-auth" and o: o = {"state": "ok", "value": o}
                if o and o.get("state") != "pending": break
                time.sleep(0.5)
            if name == "window-open":
                t.ok("popup window-open: the sign-in page opens and loads", tabs_like(board, "from=open-popup", "Sign in") == 1, (o, tap, seen))
                t.ok("popup window-open: the popup closes", popup_input(ID) is None)
            elif name == "link-blank":
                t.ok("popup link-blank: the link opens its page in a tab", tabs_like(board, "from=link-popup", "Sign in") == 1, (o, tap, seen))
                t.ok("popup link-blank: the popup closes", popup_input(ID) is None)
            elif name == "tabs-create":
                t.ok("popup tabs-create: the sign-in page opens and loads", tabs_like(board, "from=tabs-popup", "Sign in") == 1, (o, tap, seen))
            elif name == "options":
                t.ok("popup options: the options page opens", tabs_like(board, "options.html") == before + 1, (o, tap, seen))
            else:
                t.ok(f"popup {name}: settles as Chrome would", good(o), (o, tap, seen))
            rows.append({"where": "popup", "call": name, "outcome": o, "tap": tap, "input": seen})
            try: sv.cmd({"do": "ext-popup", "id": ID, "js": "window.close()"})
            except RuntimeError: pass
            time.sleep(0.5)
        sv.cmd({"do": "select", "id": board})
        time.sleep(0.5)
        sv.cmd({"do": "ext-tap", "tab": board, "selector": "#own-window"})
        o = outcome(board, "own-window")
        t.ok("own-window: windows.create of its own page settles", o and o["state"] == "ok" and isinstance(o["value"], int), o)
        time.sleep(2)
        n, own = window_tab("board.html?window")
        t.ok("own-window: the extension's page is in a window of its own", own is not None, sv.cmd({"do": "windows"}))
        if own:
            run_tab(t, rows, own, WINDOW_EXPECT, "window")
            spread = sv.cmd({"do": "windows"})["windows"]
            for part, what in (("from=tabs-window", "tabs.create"), ("from=open-window", "window.open"), ("from=link-window", "a link")):
                home = [w["n"] for w in spread if any(part in u for u in w["tabs"])]
                t.ok(f"own-window: {what} lands in a browser window, not the extension's small window", home and home[0] != n, spread)
                t.ok(f"own-window: the sign-in page from {what} loads", tabs_like(board, part, "Sign in") == 1)
            rows.append({"where": "window", "call": "placement", "windows": spread})

        sv.cmd({"do": "select", "id": board})
        time.sleep(0.5)
        sv.cmd({"do": "ext-tap", "tab": board, "selector": "#perm-check"})
        o = outcome(board, "perm-check")
        t.ok("popup and window: what was granted there is held", o and o["state"] == "ok" and o["value"][3:] == [True, True, True], o)

        leaving = sv.cmd({"do": "ext-page", "id": ID, "path": "options.html"})["id"]
        time.sleep(1.5)
        sv.cmd({"do": "select", "id": leaving})
        time.sleep(0.6)
        sv.cmd({"do": "ext-tap", "tab": leaving, "selector": "#nav-self"})
        time.sleep(3)
        t.ok("nav-self: an extension tab sent to a site's sign-in page shows it", tabs_like(board, "from=self-options", "Sign in") == 1,
             sv.cmd({"do": "tabs"})["tabs"])

        plain = load(bare, "Bare Board")
        t.ok("the extension with no options page loads", plain is not None)
        if plain:
            page = sv.cmd({"do": "ext-page", "id": plain["id"], "path": "board.html"})["id"]
            time.sleep(1.5)
            sv.cmd({"do": "select", "id": page})
            time.sleep(0.5)
            sv.cmd({"do": "ext-tap", "tab": page, "selector": "#options"})
            o = outcome(page, "options")
            t.ok("no options page: openOptionsPage rejects, as Chrome's does", o and o["state"] == "error" and o["error"], o)
            rows.append({"where": "bare", "call": "options", "outcome": o})

        out = Path(sv.CONTEXT, "extension-buttons")
        out.mkdir(parents=True, exist_ok=True)
        (out / ("ask.json" if ASK else "rows.json")).write_text(json.dumps(rows, indent=1))
    finally:
        sv.finish()
        subprocess.run(["defaults", "delete", BUNDLE], capture_output=True)
        (Path.home() / f"Library/Preferences/{BUNDLE}.plist").unlink(missing_ok=True)
        for kind in ("WebKit", "Caches", "HTTPStorages"):
            shutil.rmtree(Path.home() / "Library" / kind / BUNDLE, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)
    return t


if __name__ == "__main__":
    t = main()
    t.done()
    sys.exit(1 if t.failed else 0)
