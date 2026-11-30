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

sv.use("sec-installed")
BUNDLE = f"com.ysmaliak.broadway.installed.{sv.W}"
work = Path(tempfile.mkdtemp(prefix="search-installed-"))
SOURCE = work / "welcome"

WORKER = """
chrome.runtime.onInstalled.addListener(async (details) => {
  const { events = [] } = await chrome.storage.local.get('events');
  events.push(details);
  await chrome.storage.local.set({ events });
  if (details.reason === 'install') chrome.tabs.create({ url: chrome.runtime.getURL('welcome.html') });
});
chrome.runtime.onMessage.addListener((message, sender, reply) => { if (message === 'ping') reply('pong'); });
chrome.storage.local.set({ same: typeof browser === 'undefined' || browser.runtime.onInstalled === chrome.runtime.onInstalled });
"""

LATE = """
chrome.runtime.onInstalled.addListener((details) => chrome.storage.local.get('events').then(({ events = [] }) => {
  events.push(details);
  return chrome.storage.local.set({ events });
}));
"""


def write_other(name, manifest, files):
    folder = work / name
    folder.mkdir(exist_ok=True)
    (folder / "manifest.json").write_text(json.dumps({"name": name, "version": "1", "description": "Hears onInstalled", **manifest}))
    (folder / "probe.html").write_text("<!doctype html><title>Probe</title><p>probe")
    for file, body in files.items():
        (folder / file).write_text(body)
    return folder


def write_extension(version):
    SOURCE.mkdir(exist_ok=True)
    (SOURCE / "manifest.json").write_text(json.dumps({
        "manifest_version": 3, "name": "Welcome", "version": version, "description": "Opens a page when added",
        "permissions": ["storage", "tabs"], "background": {"service_worker": "sw.js"},
    }))
    (SOURCE / "sw.js").write_text(WORKER)
    (SOURCE / "welcome.html").write_text("<!doctype html><title>Welcome</title><p>welcome")
    (SOURCE / "probe.html").write_text("<!doctype html><title>Probe</title><p>probe")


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
    time.sleep(1)
    sv.started.update(sv.running() - before)
    if not os.path.exists(sv.SOCK):
        raise RuntimeError(f"{sv.W} did not open its bench socket")


def relaunch():
    sv.quit()
    time.sleep(1)
    launch_shown()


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


def loaded(name="Welcome"):
    return wait(lambda: next((x for x in sv.cmd({"do": "extensions"})["extensions"] if x["name"] == name and x["loaded"]), None), 30, 0.5)


def welcome_tabs(ext):
    return [x for x in sv.cmd({"do": "titles"})["tabs"] if x["url"].startswith(ext["base"] + "welcome.html")]


def stored(ext, key):
    page = sv.cmd({"do": "ext-page", "id": ext["id"], "path": "probe.html"})["id"]
    try:
        wait(lambda: sv.ev(page, "document.readyState === 'complete' && typeof chrome === 'object'"), 10)
        sv.ev(page, f"window.__v = null; chrome.storage.local.get('{key}').then((v) => window.__v = JSON.stringify(v['{key}'] ?? null)); 1")
        got = wait(lambda: sv.ev(page, "window.__v"), 5)
        return json.loads(got) if isinstance(got, str) else None
    finally:
        sv.cmd({"do": "close", "id": page})


def events(ext):
    page = sv.cmd({"do": "ext-page", "id": ext["id"], "path": "probe.html"})["id"]
    try:
        wait(lambda: sv.ev(page, "document.readyState === 'complete' && typeof chrome.storage === 'object'"), 10)
        script = ("window.__e = null; try { chrome.storage.local.get('events').then((v) => window.__e = JSON.stringify(v.events || []),"
                  " (e) => window.__e = 'error ' + e.message); } catch (e) { window.__e = 'error ' + e.message; } 1")
        got = None
        for _ in range(20):
            try:
                sv.ev(page, script)
                got = wait(lambda: sv.ev(page, "window.__e"), 5)
            except RuntimeError as e:
                got = "error " + str(e)
            if isinstance(got, str) and not got.startswith("error"):
                return json.loads(got)
            time.sleep(0.5)
        print(f"       events unread: {got}")
        return None
    finally:
        sv.cmd({"do": "close", "id": page})


def ping(ext):
    page = sv.cmd({"do": "ext-page", "id": ext["id"], "path": "probe.html"})["id"]
    try:
        wait(lambda: sv.ev(page, "document.readyState === 'complete' && typeof chrome.runtime === 'object'"), 10)
        sv.ev(page, "window.__p = null; chrome.runtime.sendMessage('ping').then((v) => window.__p = String(v), (e) => window.__p = 'error ' + e.message); 1")
        return wait(lambda: sv.ev(page, "window.__p"), 10)
    finally:
        sv.cmd({"do": "close", "id": page})


def installed_manifest(ext):
    return Path(sv.SUPPORT, "Extensions", ext["id"], "manifest.json")


def set_version(path, version):
    manifest = json.loads(path.read_text())
    manifest["version"] = version
    path.write_text(json.dumps(manifest))


def main():
    t = sv.T()
    sv.APP = probe_copy()
    write_extension("1")
    try:
        sv.setup()
        launch_shown()
        sv.cmd({"do": "ext-folder", "path": str(SOURCE), "yes": True})
        ext = loaded()
        t.ok("the extension installs and loads within WebKit's first seconds", ext is not None)
        if not ext:
            return t
        tab = wait(lambda: welcome_tabs(ext), 15)
        t.ok("installing it opens its welcome page", bool(tab), sv.cmd({"do": "titles"})["tabs"])
        said = events(ext)
        t.ok("… told install, once", said == [{"reason": "install"}], said)
        t.ok("browser.runtime.onInstalled is the same event as chrome's", stored(ext, "same") is True, stored(ext, "same"))

        others = {
            "Module": write_other("Module", {"manifest_version": 3, "permissions": ["storage"],
                                             "background": {"service_worker": "sw.js", "type": "module"}},
                                  {"sw.js": "import './late.js';\n", "late.js": LATE}),
            "Pages": write_other("Pages", {"manifest_version": 2, "permissions": ["storage"],
                                           "background": {"scripts": ["first.js", "late.js"], "persistent": False}},
                                 {"first.js": "self.first = true;\n", "late.js": LATE}),
        }
        for name, folder in others.items():
            sv.cmd({"do": "ext-folder", "path": str(folder), "yes": True})
            other = loaded(name)
            if not other:
                t.ok(f"{name}: loads", False, [(x["name"], x["loaded"], x["errors"]) for x in sv.cmd({"do": "extensions"})["extensions"]])
                continue
            got = wait(lambda: stored(other, "events"), 15, 1)
            t.ok(f"{name}: a listener its later code adds hears install", got == [{"reason": "install"}], got)

        relaunch()
        ext = loaded()
        time.sleep(8)
        t.ok("a relaunch opens nothing", ext is not None and not welcome_tabs(ext), ext and welcome_tabs(ext))
        t.ok("… and its worker is told nothing", events(ext) == [{"reason": "install"}], events(ext))
        t.ok("a wake of its worker", ping(ext) == "pong")
        time.sleep(2)
        t.ok("… is told nothing either", events(ext) == [{"reason": "install"}], events(ext))

        write_extension("2")
        sv.cmd({"do": "ext-reload", "id": ext["id"]})
        got = wait(lambda: (lambda e: e if e and len(e) > 1 else None)(events(ext)), 20, 1)
        t.ok("a reload at a new version says update with the old one", got == [{"reason": "install"}, {"reason": "update", "previousVersion": "1"}], got)
        t.ok("… and opens nothing", not welcome_tabs(ext), welcome_tabs(ext))

        sv.quit()
        time.sleep(1)
        set_version(installed_manifest(ext), "3")
        launch_shown()
        ext = loaded()
        got = wait(lambda: (lambda e: e if e and len(e) > 2 else None)(events(ext)), 20, 1)
        t.ok("a new version found at launch says update with the old one", got and got[2:] == [{"reason": "update", "previousVersion": "2"}], got)

        sv.quit()
        time.sleep(1)
        subprocess.run(["defaults", "write", sv.SUITE, f"extensions.seen.{ext['id']}", "-dict", "version", "3", "browser", "0.0.1"], check=True)
        launch_shown()
        ext = loaded()
        got = wait(lambda: (lambda e: e if e and len(e) > 3 else None)(events(ext)), 20, 1)
        t.ok("a new Broadway says chrome_update", got and got[3:] == [{"reason": "chrome_update"}], got)

        relaunch()
        ext = loaded()
        time.sleep(8)
        got = events(ext)
        t.ok("the launch after says nothing", got and len(got) == 4, got)
        t.ok("… and no welcome page came back", not welcome_tabs(ext), welcome_tabs(ext))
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
