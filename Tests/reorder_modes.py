#!/usr/bin/env python3
"""Tabs dragged up and down the column, in every kind of window.

Build first (`./build.sh`), then `python3 Tests/reorder_modes.py` from a
worktree. Real mouse events go to the rows of a hidden probe: a private
window, and an ordinary one with spaces off, on and stacked, each with
Split View on and off.
"""
import os
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402

sv.use("reorder-modes")
t = sv.T()
WORLDS = [({"spaces": True}, [("private", True), ("spaces on", False)]), ({"spaces": False}, [("spaces off", False)]),
          ({"spaces": True, "spaces.stacked": True}, [("stacked", False)])]


def start(prefs):
    sv.setup(sidebar=True, **{"tabs.groups": True, "tabs.newAtBottom": True, "ai": False, "ai.groups": False,
                              "tabs.aiGroups": False, "live.on": False, "start.fresh": False, **prefs})
    before = sv.running()
    if os.path.exists(sv.SOCK):
        os.remove(sv.SOCK)
    subprocess.run(["open", "-n", "-g", "--env", f"SEARCH_PROBE={sv.W}", "--env", "SEARCH_SHOWN=1", sv.APP], check=True)
    for _ in range(200):
        if os.path.exists(sv.SOCK):
            break
        time.sleep(0.1)
    time.sleep(2)
    sv.started.update(sv.running() - before)


def short(id): return id[:8].lower()


def run(mode, private):
    where = {"window": 1}
    if private:
        found = sv.cmd({"do": "windows", "action": "private"})["windows"]
        where = {"window": next(w["n"] for w in found if w["private"])}
    names = {}
    for n in "ABCDE":
        names[short(sv.sp("open", url=f"{sv.BASE}/{n}", **where)["resultID"])] = n
        time.sleep(0.3)

    def grid(): return sv.cmd({"do": "foldergrid", **where})
    def order(): return "".join(names.get(short(x["id"]), "") for x in sv.sp("state", **where)["tabs"])
    def frame(g, n): return next(r["frame"] for r in g["rows"] if names.get(r["id"]) == n)
    def mouse(points, **more): sv.sp("mouse", points=points, to="view", **where, **more)

    def drag(source, target, at, hold=0.1):
        """Picked up, then aimed: the rows close up under a lifted one."""
        g = grid()
        a, b = frame(g, source), frame(g, target)
        x, y0 = a[0] + a[2] * 0.42, a[1] + a[3] / 2
        way = 1 if b[1] > a[1] else -1
        mouse([[x, y0], [x, y0 + 4 * way], [x, y0 + 7 * way]], hold=True)
        b = frame(grid(), target)
        y1 = b[1] + b[3] * at
        mouse([[x, y0 + (y1 - y0) * i / 8] for i in range(1, 9)], resume=True, hold=True)
        time.sleep(hold)
        shown = grid()["drop"].get("loose")
        mouse([[x, y1]], resume=True)
        time.sleep(0.2)
        return names.get(shown, "") if shown is not None else None

    def moved(was, source, before):
        row = was.replace(source, "")
        at = row.index(before) if before else len(row)
        return row[:at] + source + row[at:]

    def check(label, source, target, at, before, **more):
        want = moved(order(), source, before)
        was = order()
        line = drag(source, target, at, **more)
        t.ok(f"{label} ({was} to {want})", order() == want and (mode == "stacked" or line == (before or "")), (order(), "line before", line))

    sv.sp("select", id=next(k for k, v in names.items() if v == "A"), **where)
    time.sleep(0.4)
    t.ok(f"{mode}: starts in order", order() == "ABCDE", order())
    for split in (True, False):
        label = f"{mode}, split {'on' if split else 'off'}"
        sv.sp("enabled", on=split, **where)
        time.sleep(0.3)
        first, second, third, fourth, last = order()
        check(f"{label}: the last row goes up", last, second, 0.1, second)
        check(f"{label}: the first row goes down", first, third, 0.9, fourth)
        check(f"{label}: a row goes to the end", second, fourth, 0.95, None)
        if private:
            row = order()
            check(f"{label}: held on a row it still moves", row[4], row[1], 0.45, row[1], hold=1.0)
            t.ok(f"{label}: and no folder is made", not grid()["headings"])
    long_list(mode, where, grid, mouse)


def long_list(mode, where, grid, mouse):
    """A row held at the foot of a list longer than the window, then at its head."""
    for n in range(45):
        sv.sp("open", url=f"{sv.BASE}/long-{n}", foreground=False, **where)
    ids = [short(x["id"]) for x in sv.sp("state", **where)["tabs"]]
    sv.sp("select", id=ids[0], **where)
    time.sleep(1.2)
    carried = ids[1]

    def now(): return [short(x["id"]) for x in sv.sp("state", **where)["tabs"]]
    def place(id): return next((r["frame"] for r in grid()["rows"] if r["id"] == id), None)

    top, foot = grid()["room"]
    seen = [r["id"] for r in grid()["rows"] if top <= r["frame"][1] < foot]
    head = place(ids[0])[1] + 4
    for label, y, far in (("foot partway", foot - 20, lambda at: at >= len(seen)), ("head", head, lambda at: at <= 3),
                          ("foot", foot - 4, lambda at: at >= len(ids) - 3), ("head again", head, lambda at: at <= 3)):
        a = place(carried)
        x, y0 = a[0] + a[2] * 0.42, min(a[1] + a[3] / 2, foot - 4)
        way = 1 if y > y0 else -1
        mouse([[x, y0], [x, y0 + 4 * way], [x, y0 + 7 * way]], hold=True)
        mouse([[x, y0 + (y - y0) * i / 10] for i in range(1, 11)], resume=True, hold=True)
        began, last = time.time(), None
        while time.time() - began < (2.5 if label == "foot partway" else 10):
            time.sleep(0.4)
            now_at = grid()["scrolled"]
            if now_at == last:
                break
            last = now_at
        took = time.time() - began
        mouse([[x, y]], resume=True)
        time.sleep(0.4)
        row = now()
        at = row.index(carried)
        t.ok(f"{mode}: held at the {label} of a long list, it scrolls on to land out of what was in sight", far(at), (at, len(seen)))
        t.ok(f"{mode}: {label}: it gets there in good time ({took:.1f} s, {last:.0f} points)", took < 6, took)
        t.ok(f"{mode}: {label}: every other tab kept its place", [i for i in row if i != carried] == [i for i in ids if i != carried])
        shown = place(carried)
        t.ok(f"{mode}: {label}: and it is in sight where it landed", shown is not None and top - 1 <= shown[1] < foot, shown)


only = sys.argv[1] if len(sys.argv) > 1 else ""
try:
    for prefs, modes in WORLDS:
        wanted = [m for m in modes if only in ("", m[0])]
        if not wanted:
            continue
        start(prefs)
        for mode, private in wanted:
            try:
                run(mode, private)
            except (RuntimeError, StopIteration, ValueError) as error:
                t.ok(f"{mode}: runs", False, repr(error))
finally:
    sv.finish()
    t.done()
sys.exit(int(t.failed != 0))
