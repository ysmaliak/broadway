#!/usr/bin/env python3
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402

sv.use("extension-signins")
BUNDLE = f"com.ysmaliak.broadway.exttest.{sv.W}"
work = Path(tempfile.mkdtemp(prefix="broadway-signins-"))
OUT = Path(sv.CONTEXT, "extension-signins")

STORE = {
    "Grammarly": "kbfnbcaeplbcioakkpcpgfkobkghlhen",
    "Notion Web Clipper": "knheggckgoiihginacbkhaalnibhilkk",
    "Loom": "liecbddmkiiihnedobmlmillhodjkdmb",
    "Todoist": "jldhpllghnbhlbpcmnajkpdmadaolakh",
    "Raindrop.io": "ldgfbffkinooeloadekpmfoklnobpien",
    "Google Translate": "aapbdbdomjkkjkaonfhkkikfgjllcleb",
}

AT = {"Todoist": (208, 203)}
PICK = {"Google Translate": "LEARN MORE"}
WAIT = {"Todoist": 25}
PAGE = []
WANTED = re.compile(r"^(sign ?in|log ?in|sign ?up|get started|continue|create (an )?account|login|connect|translate|open|start)", re.I)

LOOK = """(() => {
  const seen = (e) => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0; };
  const words = (e) => (e.innerText || e.value || e.getAttribute('aria-label') || '').trim().replace(/\\s+/g, ' ').slice(0, 60);
  return JSON.stringify({
    url: location.href, title: document.title,
    controls: [...document.querySelectorAll('button, a, [role=button], input[type=submit]')].filter(seen).map(words).filter(Boolean).slice(0, 40),
    frames: [...document.querySelectorAll('iframe')].map((f) => f.src).slice(0, 8),
    text: (document.body ? document.body.innerText : '').trim().replace(/\\s+/g, ' ').slice(0, 300),
  });
})()"""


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


FRAME_TEXT = """
setInterval(() => {
  if (window.top === window || !document.body) return;
  window.webkit.messageHandlers.benchFrames.postMessage((document.body.innerText || "").trim().replace(/\\s+/g, " ").slice(0, 200));
}, 1000);
"""


def landed(urls):
    out = []
    for w in sv.cmd({"do": "windows"})["windows"]:
        for tab in sv.cmd({"do": "tabs", "window": w["n"]})["tabs"]:
            if tab["url"] in urls: out.append({"url": tab["url"], "title": tab["title"], "window": w["n"]})
    return out


def everywhere():
    return [u for w in sv.cmd({"do": "windows"})["windows"] for u in w["tabs"]]


def windows():
    return [(w["n"], w["tabs"]) for w in sv.cmd({"do": "windows"})["windows"]]


def popup(id, js):
    try: return sv.cmd({"do": "ext-popup", "id": id, "js": js}).get("value")
    except RuntimeError: return None


MARK = """((want) => {
  const words = (e) => (e.innerText || e.value || e.getAttribute('aria-label') || '').trim().replace(/\\s+/g, ' ').slice(0, 60);
  const found = [...document.querySelectorAll('button, a, [role=button], input[type=submit]')].find((e) => words(e) === want);
  if (!found) return false;
  found.setAttribute('data-probe', '1');
  window.__input = { down: 0 };
  addEventListener('mousedown', () => { window.__input.down++; }, true);
  return true;
})(%s)"""


def tap_popup(store_id, row, choice=None, at=None):
    if choice:
        row["marked"] = popup(store_id, MARK % json.dumps(choice))
        where = {"selector": '[data-probe="1"]'}
    else:
        popup(store_id, "window.__input = { down: 0 }; addEventListener('mousedown', () => { window.__input.down++; }, true); 1")
        where = {"x": at[0], "y": at[1]}
    taps = [sv.cmd({"do": "ext-tap", **where})]
    time.sleep(0.8)
    heard = popup(store_id, "window.__input ? window.__input.down : -1")
    if heard == 0:
        taps.append(sv.cmd({"do": "ext-tap", "how": "direct", **where}))
    row["tap"] = taps
    row["heard"] = heard


def one(name, store_id, record):
    row = {"name": name, "id": store_id}
    record.append(row)
    before = everywhere()
    sv.cmd({"do": "ext-add", "id": store_id, "yes": True})
    ext = None
    for _ in range(240):
        ext = next((x for x in sv.cmd({"do": "extensions"})["extensions"] if x["id"] == store_id and x["loaded"]), None)
        if ext: break
        time.sleep(0.5)
    row["loaded"] = bool(ext)
    if not ext:
        row["extensions"] = sv.cmd({"do": "extensions"})
        return
    time.sleep(6)
    row["errors"] = ext.get("errors")
    row["installTabs"] = [u for u in everywhere() if u not in before]
    installed = everywhere()
    sv.cmd({"do": "ext-pin", "id": store_id, "on": True})
    time.sleep(0.5)
    row["press"] = sv.cmd({"do": "ext-press", "id": store_id, "activate": True})
    time.sleep(WAIT.get(name, 7))
    look = popup(store_id, LOOK)
    row["popup"] = json.loads(look) if look else None
    if look:
        try: sv.cmd({"do": "ext-shot", "id": store_id, "path": str(OUT / f"{store_id}-popup.png")})
        except RuntimeError as e: row["shotError"] = str(e)
    row["afterPress"] = [u for u in everywhere() if u not in installed]
    row["pressLanded"] = landed(row["afterPress"])
    controls = (row["popup"] or {}).get("controls", [])
    choice = PICK.get(name) if PICK.get(name) in controls else next((c for c in controls if WANTED.match(c)), None)
    at = AT.get(name)
    row["choice"] = choice or (f"point {at}" if at else None)
    if not look:
        try: sv.cmd({"do": "shot", "id": PAGE[0], "path": str(OUT / f"{store_id}-page.png")})
        except RuntimeError as e: row["shotError"] = str(e)
    if look and name in WAIT:
        try: sv.cmd({"do": "ext-shot", "id": store_id, "path": str(OUT / f"{store_id}-popup-later.png")})
        except RuntimeError as e: row["shotError"] = str(e)
    if look and (choice or at):
        seen = everywhere()
        tap_popup(store_id, row, choice, at)
        time.sleep(6)
        row["afterTap"] = [u for u in everywhere() if u not in seen]
        later = popup(store_id, LOOK)
        row["popupAfterTap"] = json.loads(later) if later else None
        row["landed"] = landed(row["afterTap"])
    else:
        row["exercised"] = False
    if name == "Todoist":
        sv.cmd({"do": "frame-read", "clear": True})
        page = sv.cmd({"do": "ext-page", "id": store_id, "path": "popup.html"})["id"]
        sv.cmd({"do": "frame-watch", "tab": page, "js": FRAME_TEXT})
        sv.cmd({"do": "eval", "id": page, "js": "location.reload(); 1"})
        time.sleep(20)
        said = [l for l in sv.cmd({"do": "frame-read", "clear": True})["lines"] if "todoist.com" in l["frame"] and not l["main"]]
        row["frameText"] = said[-1]["body"] if said else None
        try: sv.cmd({"do": "shot", "id": page, "path": str(OUT / f"{store_id}-popup-page.png")})
        except RuntimeError as e: row["pageShotError"] = str(e)
    row["windows"] = windows()
    popup(store_id, "window.close()")
    time.sleep(0.5)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    record = []
    sv.APP = probe_copy()
    asked = [a for a in sys.argv[1:] if a in STORE]
    names = asked or list(STORE)
    try:
        sv.setup(sidebar=True, **({"sites.keep": True} if "keep" in sys.argv[1:] else {}))
        launch()
        sv.cmd({"do": "resize", "width": 1200, "height": 820, "steps": 1})
        sv.cmd({"do": "ext-answer", "answer": "yes"})
        PAGE.append(sv.sp("open", url="https://example.com/")["resultID"])
        time.sleep(3)
        for name in names:
            sv.cmd({"do": "select", "id": PAGE[0]})
            time.sleep(0.5)
            try:
                one(name, STORE[name], record)
            except Exception as e:
                record.append({"name": name, "failed": repr(e)})
            print(json.dumps(record[-1], indent=1), flush=True)
            (OUT / "rows.json").write_text(json.dumps(record, indent=1))
    finally:
        sv.finish()
        subprocess.run(["defaults", "delete", BUNDLE], capture_output=True)
        (Path.home() / f"Library/Preferences/{BUNDLE}.plist").unlink(missing_ok=True)
        for kind in ("WebKit", "Caches", "HTTPStorages"):
            shutil.rmtree(Path.home() / "Library" / kind / BUNDLE, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
