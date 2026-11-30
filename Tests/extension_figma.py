#!/usr/bin/env python3
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402

sv.use("sec-figma")
BUNDLE = f"com.ysmaliak.broadway.figma.{sv.W}"
FIGMA = "fkmaohpngenfoccdgceedjkfhkdcohmg"
CAPTURE = "{origins: ['<all_urls>'], permissions: ['scripting', 'pageCapture', 'clipboardWrite']}"
work = Path(tempfile.mkdtemp(prefix="search-figma-"))


def probe_copy():
    app = work / "Broadway.app"
    shutil.copytree(Path(sv.ROOT, "build", "Broadway.app"), app, symlinks=True)
    subprocess.run(["/usr/libexec/PlistBuddy", "-c", f"Set :CFBundleIdentifier {BUNDLE}", str(app / "Contents/Info.plist")], check=True)
    (app / "Contents/embedded.provisionprofile").unlink(missing_ok=True)
    subprocess.run(["codesign", "-f", "-s", "-", "--entitlements", str(Path(sv.ROOT, "Search.entitlements")), "--deep", str(app)],
                   check=True, capture_output=True)
    return str(app)


def launch_shown():
    if os.path.exists(sv.SOCK):
        os.remove(sv.SOCK)
    before = sv.running()
    subprocess.run(["open", "-n", "-g", "--env", f"SEARCH_PROBE={sv.W}", sv.APP])
    for _ in range(150):
        if os.path.exists(sv.SOCK):
            break
        time.sleep(0.1)
    time.sleep(2)
    sv.started.update(sv.running() - before)
    if not os.path.exists(sv.SOCK):
        raise RuntimeError(f"{sv.W} did not open its bench socket")


def wait(check, within=20, every=0.25):
    end = time.time() + within
    got = None
    while time.time() < end:
        try:
            got = check()
        except RuntimeError:
            got = None
        if got:
            return got
        time.sleep(every)
    return got


def tabs():
    return sv.cmd({"do": "tabs"})["tabs"]


def options_tab(base):
    return next((x for x in tabs() if x["url"].startswith(base + "options.html")), None)


def text(tab):
    got = sv.ev(tab["id"], "document.body ? document.body.innerText : ''")
    return got if isinstance(got, str) else ""


def shows(base, words, within=20):
    return wait(lambda: (lambda tab: tab if tab and words in text(tab) else None)(options_tab(base)), within)


def sheet():
    return sv.cmd({"do": "probe"}).get("sheet") is True


def asked():
    return sv.cmd({"do": "ext-answer", "answer": "ask"}).get("asked", [])


def details():
    return sv.cmd({"do": "ext-answer", "answer": "ask"}).get("details", [])


def holds(page):
    sv.ev(page, f"window.__held = null; chrome.permissions.contains({CAPTURE}).then((v) => window.__held = String(v), (e) => window.__held = 'error ' + e.message); 1")
    return wait(lambda: sv.ev(page, "window.__held"), 5)


def sign_in(t, ext):
    base = ext["base"]
    welcome = wait(lambda: (lambda x: x if x and "reason=onboarding" in x["url"] else None)(options_tab(base)), 20)
    t.ok("installing it opens its options page, as in Chrome", welcome is not None, [(x["url"][:90], x["title"]) for x in tabs()])
    if not welcome:
        sv.cmd({"do": "ext-press", "id": FIGMA})
    tab = shows(base, "Log in with Figma", 30)
    t.ok("signed out, its options page offers Log in with Figma", tab is not None, options_tab(base) and text(options_tab(base))[:200])
    if not tab:
        return
    before = {x["id"] for x in tabs()}
    sv.cmd({"do": "tap", "id": tab["id"], "selector": "text=Log in with Figma"})
    figma = wait(lambda: next((x for x in tabs() if x["id"] not in before and "figma.com" in x["url"]), None), 15)
    t.ok("Log in with Figma opens Figma's sign-in in a tab", figma is not None and figma["url"].startswith(("https://www.figma.com/oauth", "https://www.figma.com/login")),
         figma and figma["url"][:120])
    if not figma:
        return
    loaded = wait(lambda: (lambda x: x if x and not x["loading"] and x["title"] else None)(next((x for x in tabs() if x["id"] == figma["id"]), None)), 30)
    print(f"       Figma's page: {loaded and (loaded['title'], loaded['url'][:80])}")
    t.ok("Figma's own sign-in page loads there", loaded is not None and "figma.com" in loaded["url"], loaded)
    sv.ev(figma["id"], f"location.href = 'https://{FIGMA}.chromiumapp.org/?error=access_denied&error_description=probe'; 1")
    gone = wait(lambda: all(x["id"] != figma["id"] for x in tabs()), 10)
    t.ok("Figma's answer reaches the extension: it closes the sign-in tab", gone is True)
    back = shows(base, "connect", 10)
    t.ok("… and says the sign-in didn't go through, as Figma's page sent it", back is not None and "Couldn’t connect" in text(back), options_tab(base) and text(options_tab(base))[:160])


def permissions(t, ext, allow):
    base = ext["base"]
    old = (options_tab(base) or {}).get("url")
    sv.cmd({"do": "ext-press", "id": FIGMA})
    wait(lambda: (lambda x: x and x["url"] != old and not x["loading"])(options_tab(base)), 15)
    tab = shows(base, "Allow additional permissions", 20)
    said = "Allow" if allow else "Don't Allow"
    t.ok(f"signed in, the toolbar button opens the permissions card ({said})", tab is not None,
         options_tab(base) and (options_tab(base)["url"], text(options_tab(base))[:200]))
    if not tab:
        return
    had = len(asked())
    sv.cmd({"do": "tap", "id": tab["id"], "selector": "text=Next"})
    up = wait(sheet, 8)
    questions = asked()[had:]
    print(f"       asked: {questions}")
    t.ok("Next asks once, as a sheet on the window", up is True and len(questions) == 1, questions)
    if not up:
        return
    detail = details()[-1] if details() else ""
    print(f"       {detail!r}")
    t.ok("… naming every website and the clipboard", "every website" in detail and "clipboard" in detail, detail)
    sv.cmd({"do": "ui", "sheetPress": "Allow" if allow else "Don't Allow"})
    if allow:
        on = wait(lambda: (lambda x: x if x and "Allow additional permissions" not in text(x) else None)(options_tab(base)) or
                  (None if options_tab(base) else "closed"), 10)
        t.ok("Allow: the page goes on", on is not None, options_tab(base) and text(options_tab(base))[:200])
        page = sv.cmd({"do": "ext-page", "id": FIGMA, "path": "file_picker.html"})["id"]
        wait(lambda: sv.ev(page, "typeof chrome.permissions === 'object' && document.readyState === 'complete'"), 15)
        t.ok("… and the extension holds every website, scripting and the clipboard", holds(page) == "true", holds(page))
        sv.cmd({"do": "close", "id": page})
    else:
        said = shows(base, "Access wasn't granted", 10)
        t.ok("Don't Allow: the page says access wasn't granted", said is not None, options_tab(base) and text(options_tab(base))[:200])
        t.ok("… and asks no more", not sheet() and len(asked()) == had + 1)


def main():
    t = sv.T()
    sv.APP = probe_copy()
    try:
        sv.setup()
        launch_shown()
        sv.cmd({"do": "ext-add", "id": FIGMA, "yes": True})
        ext = wait(lambda: next((x for x in sv.cmd({"do": "extensions"})["extensions"] if x["id"] == FIGMA and x["loaded"]), None), 90, 0.5)
        t.ok("Figma installs from the Chrome Web Store and loads", ext is not None)
        if not ext:
            return t
        print(f"       {ext.get('version', '')} {ext['errors'] or ''}")
        sign_in(t, ext)
        page = sv.cmd({"do": "ext-page", "id": FIGMA, "path": "file_picker.html"})["id"]
        wait(lambda: sv.ev(page, "typeof chrome.storage === 'object' && document.readyState === 'complete'"), 15)
        sv.ev(page, "chrome.storage.local.set({figma_auth_token: 'probe', figma_auth_refresh: 'probe', figma_auth_expires: Date.now() / 1000 + 9e6,"
                    " figma_user_info: {id: '1', handle: 'Someone', email: 'someone@example.com', img_url: ''}}); 1")
        time.sleep(1)
        sv.cmd({"do": "close", "id": page})
        permissions(t, ext, allow=False)
        permissions(t, ext, allow=True)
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
