#!/usr/bin/env python3
"""A pull request list of 300 rows (COUNT) over pages of 25, read to its end and scrolled.

Build first (`./build.sh`), then `python3 Tests/live_long_list.py`. A hidden
test copy in a world of its own reads a fake signed-in list on 127.0.0.1:
twelve pages of 25 invented pull requests in acme/widgets, each page linking
the next with GitHub's numbered fragments or ordinary page links, the last
with none. Nothing reaches github.com.

The folder must hold all 300 rows with no row saying there is more, each page
must be asked for, and none past the last. Unfolded, the column scrolls to the
last row. The longest main thread turn while it scrolls, folds and unfolds is
printed, not judged: COUNT=30 is today's folder for comparison. WAIT=SECONDS
waits before scrolling, SAMPLE=1 samples the app into /tmp/live-long-*.txt.
"""
import os
import re
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402
import pr_rows as pr  # noqa: E402

sv.use("live-long-list")
t = sv.T()
COUNT = int(os.environ.get("COUNT", "300"))
PER = 25
PAGES = -(-COUNT // PER)
ASKED = []


def rows(number):
    first = (number - 1) * PER + 1
    return [(n, f"Widget change {n}", "someone", "open", "Review required", "passing") for n in range(first, min(first + PER, COUNT + 1))]


class Site(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        url = urlparse(self.path)
        query = parse_qs(url.query)
        if url.path == "/pulls/search" and query.get("q") == ["is:open author:@me"]:
            number = int(query.get("page", ["1"])[0])
            ASKED.append(number)
            body = pr.page(rows(number), BASE, late=False)
            if number < PAGES:
                href = f"#{number + 1}" if number < 3 else f"?q=is%3Aopen+author%3A%40me&page={number + 1}"
                body += f'<nav><a rel="next" aria-label="Next Page" href="{href}">Next</a></nav>'.encode()
        else:
            body = f"<!doctype html><title>{url.path.strip('/')}</title>".encode()
        self.send_response(200)
        self.send_header("content-type", "text/html")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


srv = ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{srv.server_port}"
pr.BASE = BASE


def live(*args):
    return sv.cmd({"do": "live", "args": list(args)})


def folder():
    return next((f for f in live("list")["folders"] if f["name"] == "Widgets"), None)


def col(**f):
    return sv.cmd({"do": "columnscroll", **f})


def frames():
    return sv.cmd({"do": "rowframes"})["rows"]


def wheel(dy):
    c = col()
    return col(wheel=dy, y=c["height"] / 2)


def numbers(labels):
    return [int(m.group(1)) for m in (re.search(r"Widget change (\d+)", l) for l in labels) if m]


def sampled(name, seconds):
    if not os.environ.get("SAMPLE"):
        return None
    pid = sv.pids()[0]
    return subprocess.Popen(["sample", str(pid), str(seconds), "-file", f"/tmp/live-long-{name}.txt"],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)


def main():
    try:
        sv.setup(**{"sidebar": True, "layout.cards": True, "live.on": True, "start.fresh": False})
        sv.launch()
        sv.cmd({"do": "window"})
        live("add-page", "Widgets", "pullRequests", f"{BASE}/pulls/search?q=is%3Aopen+author%3A%40me")
        live("update", "Widgets")
        got = None
        for _ in range(240):
            got = folder()
            if got and len(got["items"]) >= COUNT and got["state"] == "fine" and not got["reading"]:
                break
            time.sleep(0.5)
        items = got["items"] if got else []
        t.ok(f"all {COUNT} rows are read", len(items) == COUNT, len(items))
        t.ok("in the list's own order", [i["title"] for i in items[:2]] == ["Widget change 1", "Widget change 2"]
             and items[-1]["title"] == f"Widget change {COUNT}" if items else False, [i["title"] for i in items[-2:]])
        t.ok("and no row says there is more", got is not None and "more" not in got, sorted(got or {}))
        t.ok("every page is asked for, none past the last", set(ASKED) == set(range(1, PAGES + 1)), sorted(set(ASKED)))

        live("unfold", "Widgets")
        time.sleep(1.0)
        tabs = [tab["id"] for tab in folder()["tabs"]]
        t.ok("a tab for every row", len(tabs) == COUNT, len(tabs))
        walked = sv.cmd({"do": "sidewalk"})
        named = [label for label in walked.get("labels", []) if "Widget change" in label]
        t.ok("VoiceOver reaches every row, built or not", len(named) == COUNT, (len(named), walked.get("built")))
        t.ok("in the list's order", numbers(named) == list(range(1, COUNT + 1)), numbers(named)[:12])
        t.ok("and AppKit serves them to the accessibility server", walked.get("served", 0) >= COUNT, walked.get("served"))
        if COUNT > 110:
            t.ok("only the rows near the screen are built", walked.get("built", COUNT) <= 110, walked.get("built"))
        time.sleep(float(os.environ.get("WAIT", "0")))
        began = time.time()
        col()
        print(f"  ..   one column report {1000 * (time.time() - began):.0f} ms", flush=True)
        worst = {"scroll": 0, "fold": 0, "unfold": 0}
        sampling = sampled("scroll", 8)
        steps = 0
        while steps < 40:
            sv.cmd({"do": "idle", "action": "frames"})
            began = time.time()
            c = wheel(600)
            took = time.time() - began
            gaps = sv.cmd({"do": "idle", "action": "gaps"})
            worst["scroll"] = max(worst["scroll"], gaps["longestMs"])
            print(f"  ..   wheel 600: {took * 1000:.0f} ms, longest {gaps['longestMs']} ms, hitches {gaps['hitches']}, "
                  f"offset {c.get('offset')} of {c.get('content')}", flush=True)
            steps += 1
            if c.get("offset", 0) + c.get("visible", 0) >= c.get("content", 0) - 1:
                break
        time.sleep(0.6)
        c = col()
        seen = frames()
        last = seen.get(tabs[-1]) if tabs else None
        t.ok("scrolled to the end, the last row is drawn", last is not None and last[3] > 0, last)
        if last:
            t.ok("and whole inside the column", 0 <= last[1] and last[1] + last[3] <= c["height"], (last, c["height"]))
        if sampling:
            sampling.wait()
        far = sv.cmd({"do": "sidewalk"})
        t.ok("scrolled, VoiceOver still reads them in order",
             numbers([l for l in far.get("labels", []) if "Widget change" in l]) == list(range(1, COUNT + 1)))
        if COUNT > 110:
            t.ok("rows scrolled past are given back", far.get("built", COUNT) <= 110, far.get("built"))
        for name in ("fold", "unfold"):
            sampling = sampled(name, 2)
            sv.cmd({"do": "idle", "action": "frames"})
            live(name, "Widgets")
            time.sleep(1.0)
            gaps = sv.cmd({"do": "idle", "action": "gaps"})
            worst[name] = gaps["longestMs"]
            if sampling:
                sampling.wait()
            print(f"  ..   {name}: longest {gaps['longestMs']} ms, hitches {gaps['hitches']}, gaps {gaps['gapsMs']}, spans {gaps['spansAt'][:12]}", flush=True)
        print(f"  ..   worst main thread spans {worst}", flush=True)
        time.sleep(0.6)
        c = col()
        seen = frames()
        shown = [i for i, tab in enumerate(tabs) if tab in seen and seen[tab][3] > 0 and 0 <= seen[tab][1] < c["height"]]
        t.ok("unfolded again, the rows in view are drawn", len(shown) > 5, shown[:3])
        if len(tabs) > 60:
            label = next((l for l in sv.cmd({"do": "sidewalk"}).get("labels", [])
                          if re.search(rf"Widget change {COUNT - 3}(\D|$)", l)), None)
            pressed = sv.cmd({"do": "sidewalk", "press": label}) if label else {}
            t.ok("a row off screen answers an accessibility press", pressed.get("pressed") is True and pressed.get("standIn") is True, pressed)
            time.sleep(0.8)
            seen = frames()
            c = col()
            far = seen.get(tabs[COUNT - 4])
            t.ok("and comes into view, drawn", far is not None and far[3] > 0 and 0 <= far[1] and far[1] + far[3] <= c["height"], (far, c["height"]))
    finally:
        sv.finish()
    t.done()
    sys.exit(1 if t.failed else 0)


if __name__ == "__main__":
    main()
