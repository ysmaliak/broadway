#!/usr/bin/env python3
"""File choices through WebKit, in a unique hidden test world."""
import base64
import shutil
import subprocess
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv

sv.use("file-choice-" + uuid.uuid4().hex[:12])
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aL1sAAAAASUVORK5CYII=")
HTML = b"""<!doctype html><title>File choice probe</title>
<body style="font:18px system-ui;background:#f2f4f8;padding:70px;color:#253144">
<h1>Give this page a file</h1><p>Local fixture, no network account.</p>
<p><label>Image <input id=image type=file accept="image/*"></label></p>
<p><label>Several <input id=multi type=file accept=".png,text/plain" multiple></label></p>
<p><label>Any file <input id=any type=file></label></p>
<p><label>Folder <input id=folder type=file webkitdirectory multiple></label></p>
<script>window.changes=0;window.cancels=0;
document.addEventListener('change',()=>changes++);
document.addEventListener('cancel',()=>cancels++,true);</script>"""


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        image = self.path.endswith(".png")
        body = PNG if image else HTML
        if self.path == "/frame":
            body = b'<iframe src="/inside"></iframe>'
        self.send_response(200)
        self.send_header("Content-Type", "image/png" if image else "text/html")
        if image:
            self.send_header("Content-Disposition", f'attachment; filename="{self.path[1:]}"')
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


sv.srv.RequestHandlerClass = H


def box(action="state", *values, window=None):
    return sv.cmd({"do": "filebox", "action": action, "values": list(values), **({"window": window} if window else {})})


def until(check, within=10):
    end = time.monotonic() + within
    while time.monotonic() < end:
        result = check()
        if result:
            return result
        time.sleep(0.15)
    raise AssertionError("timed out")


def cleanup_world(support):
    sv.quit()
    for path in sv.stores():
        if Path(path).exists():
            shutil.rmtree(path)
    shutil.rmtree(support, ignore_errors=True)
    subprocess.run(["defaults", "delete", sv.SUITE], capture_output=True)


def main():
    t = sv.T()
    support = Path(sv.SUPPORT)
    support.mkdir(parents=True, exist_ok=False)
    (support / "seed.png").write_bytes(PNG)
    (support / "other.png").write_bytes(PNG)
    (support / "notes.txt").write_text("Local fixture")
    (support / "private.txt").write_text("Local fixture")
    subprocess.run(["defaults", "write", sv.SUITE, "bench", "-bool", "true"], check=True)
    try:
        sv.launch()
        sv.cmd({"do": "window"})
        box("enable")
        tab = sv.sp("open", url=sv.BASE + "/page")["resultID"]
        sv.cmd({"do": "select", "id": tab})
        until(lambda: sv.ev(tab, "!!document.querySelector('#image')") is True)

        def open_picker(selector, page=tab, window=None):
            sv.ev(page, f"document.querySelector('{selector}').focus();document.querySelector('{selector}').click();1")
            def ready():
                state = box(window=window)
                return state if state.get("pending") and state.get("ready") and state.get("tab", "").startswith(page.lower()) else None
            return until(ready)

        def chosen(selector, page=tab):
            return sv.ev(page, f"Array.from(document.querySelector('{selector}').files).map(f=>f.name)")

        def uploaded(name):
            return any(x["name"] == name and x["uploaded"] for x in sv.cmd({"do": "uploads"})["items"])

        state = open_picker("#image")
        t.ok("real delegate reads image accept and single mode", state["accept"] == "image/*" and not state["multiple"], state)
        t.ok("the panel names the page's host", bool(state["host"]), state)
        answer = box("submit", str(support / "notes.txt"))
        t.ok("completion revalidates accepted types", not answer["accepted"] and box()["pending"], answer)
        box("submit", str(support / "seed.png"))
        until(lambda: chosen("#image") == ["seed.png"])
        t.ok("a chosen file reaches WebKit", chosen("#image") == ["seed.png"] and not box()["pending"])
        t.ok("a chosen file is recorded as an upload", uploaded("seed.png"))

        state = open_picker("#multi")
        t.ok("multiple and extension plus MIME accept reach the panel", state["multiple"] and state["accept"] == ".png,text/plain", state)
        box("submit", str(support / "other.png"), str(support / "notes.txt"))
        until(lambda: len(chosen("#multi")) == 2)
        t.ok("multiple completion reaches input.files", set(chosen("#multi")) == {"other.png", "notes.txt"})

        state = open_picker("#any")
        t.ok("no accept leaves every file", state["accept"] == "", state)
        answer = box("submit", str(support / "notes.txt"), str(support / "seed.png"))
        t.ok("single input rejects multiple files without completing", not answer["accepted"] and box()["pending"], answer)
        box("cancel")
        until(lambda: not box()["pending"])
        t.ok("cancel ends the chooser", not box()["pending"])
        t.ok("cancel preserves the previous image selection", chosen("#image") == ["seed.png"])

        state = open_picker("#folder")
        t.ok("directory inputs ask for folders", state["directories"], state)
        box("cancel")

        open_picker("#any")
        sv.cmd({"do": "go", "id": tab, "url": sv.BASE + "/navigated"})
        until(lambda: not box()["pending"])
        t.ok("navigation cancels the outstanding completion", not box()["pending"])
        until(lambda: sv.ev(tab, "!!document.querySelector('#image')") is True)
        open_picker("#any")
        other = sv.sp("open", url=sv.BASE + "/other")["resultID"]
        sv.cmd({"do": "select", "id": other})
        until(lambda: not box()["pending"])
        t.ok("switching tabs cancels", not box()["pending"])

        framed = sv.sp("open", url=sv.BASE + "/frame")["resultID"]
        sv.cmd({"do": "select", "id": framed})
        until(lambda: sv.ev(framed, "!!document.querySelector('iframe')?.contentDocument?.querySelector('#image')") is True)
        sv.ev(framed, "document.querySelector('iframe').contentDocument.querySelector('#image').click();1")
        state = until(lambda: box() if box().get("ready") else None)
        t.ok("iframe accept is read from the initiating frame", state["accept"] == "image/*", state)
        box("submit", str(support / "seed.png"))
        until(lambda: sv.ev(framed, "document.querySelector('iframe').contentDocument.querySelector('#image').files.length") == 1)
        t.ok("iframe receives its file completion", sv.ev(framed, "document.querySelector('iframe').contentDocument.querySelector('#image').files.length") == 1)
        sv.sp("close", id=framed)
        sv.cmd({"do": "select", "id": tab})

        sv.cmd({"do": "peek", "url": sv.BASE + "/peek-file"})
        until(lambda: box("peek-eval", "!!document.querySelector('#image')").get("value") is True)
        box("peek-eval", "document.querySelector('#image').click();1")
        peek_state = until(lambda: box() if box().get("ready") else None)
        t.ok("peek page keeps its file chooser", peek_state["accept"] == "image/*", peek_state)
        box("submit", str(support / "seed.png"))
        until(lambda: box("peek-eval", "document.querySelector('#image').files.length").get("value") == 1)
        t.ok("peek page receives its file", box("peek-eval", "document.querySelector('#image').files.length").get("value") == 1)
        box("peek-eval", "document.querySelector('#image').click();1")
        until(lambda: box().get("ready"))
        sv.cmd({"do": "peek", "url": "close"})
        t.ok("closing peek cancels its file chooser", not box()["pending"])

        private = sv.cmd({"do": "open", "url": sv.BASE + "/private-page", "private": True})["id"]
        pn = next(w["n"] for w in sv.cmd({"do": "windows", "action": "list"})["windows"] if w["private"])
        sv.cmd({"do": "select", "id": private})
        until(lambda: sv.ev(private, "!!document.querySelector('#any')") is True)
        open_picker("#any", private, pn)
        box("submit", str(support / "private.txt"), window=pn)
        until(lambda: chosen("#any", private) == ["private.txt"])
        t.ok("a private page receives its file", chosen("#any", private) == ["private.txt"])
        t.ok("a private choice is absent from shared Files", not uploaded("private.txt"))
        open_picker("#any", private, pn)
        closed = sv.cmd({"do": "windows", "action": "close", "n": pn})
        t.ok("closing a private window with its chooser up closes the window", len(closed["windows"]) == 1, closed)
        t.ok("and the first window's chooser is untouched", not box()["pending"], box())

        sv.cmd({"do": "select", "id": tab})
        until(lambda: sv.ev(tab, "!!document.querySelector('#any')") is True)
        open_picker("#any")
        doomed = support / "doomed.png"
        doomed.write_bytes(PNG)
        doomed.unlink()
        answer = box("submit", str(doomed))
        t.ok("a file gone before completion is rejected", not answer["accepted"] and box()["pending"], answer)
        sv.sp("close", id=tab)
        until(lambda: not box()["pending"])
        t.ok("closing a tab cancels", not box()["pending"])
        last = sv.sp("open", url=sv.BASE + "/page")["resultID"]
        sv.cmd({"do": "select", "id": last})
        until(lambda: sv.ev(last, "!!document.querySelector('#any')") is True)
        open_picker("#any", last)
        sv.cmd({"do": "windows", "action": "close", "n": 1})
        t.ok("closing the last window cancels its chooser", not box()["pending"], box())
    finally:
        cleanup_world(support)
    t.done()
    if t.failed:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
