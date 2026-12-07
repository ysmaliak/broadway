#!/usr/bin/env python3
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv

sv.use("folder-rename")
t = sv.T()
KEYS = {"T": 17, "r": 15, "i": 34, "p": 35}
SHAPES = ["open", "pinned", "shut", "ai", "live", "peek", "away"]
ROUTES = ["direct", "menu", "double"]


def cmd(**r): return sv.cmd(r)
def grid(): return sv.cmd({"do": "foldergrid"})
def names(): return sorted(g["name"] for g in sv.cmd({"do": "aigroups", "args": ["state"]})["groups"])
def peeking(): return cmd(do="probe").get("peeking")


def heading(name):
    return next((h for h in grid()["headings"] if h["name"] == name), None)


def press(code, chars):
    cmd(do="press", code=code, chars=chars, mods=[])
    time.sleep(0.15)


def begin(name, route):
    if route == "direct":
        cmd(do="group", name=name, look="edit")
        return
    head = heading(name)
    if route == "double":
        x, y, w, h = head.get("nameHost") or head["frame"]
        cmd(do="hit", x=x + 6, y=y + h / 2, double=True)
        return
    cmd(do="lights", front=True, key=True)
    time.sleep(0.4)
    x, y, w, h = head["frame"]
    cmd(do="ctxmenu", kind="row", at=[x + w * 0.5, y + h / 2])
    cmd(do="ctxmenu", action="pick", path=["Rename Folder"])


def rename(label, name, route, folded=False):
    time.sleep(0.6)
    begin(name, route)
    time.sleep(0.8)
    found = grid()
    fields = [h for h in found["headings"] if "field" in h]
    t.ok(f"{label}: one field is up, on {name}", len(fields) == 1 and fields[0]["name"] == name, [h["name"] for h in fields])
    for letter in "Trip":
        press(KEYS[letter], letter)
    press(36, "\r")
    time.sleep(1.0)
    t.ok(f"{label}: the folder takes the typed name", "Trip" in names(), names())
    t.ok(f"{label}: the field is gone", grid()["editing"] == "", grid()["editing"])
    if folded:
        t.ok(f"{label}: the peek goes back once the name is in", peeking() is False)
        cmd(do="ui", peek=True)
        time.sleep(1.2)
        begin("Trip", route)
        time.sleep(0.8)
        press(17, "T")
        press(53, "\x1b")
        time.sleep(1.0)
        t.ok(f"{label}: Escape keeps the name", "Trip" in names(), names())
        t.ok(f"{label}: the peek goes back after Escape", peeking() is False)


def world(**more):
    sv.setup(spaces=True, sidebar=True, **{"tabs.groups": True, "split": False, "tabs.cards": True, "layout.cards": True, **more})
    sv.launch()


def folder():
    a = sv.page("a"); b = sv.page("b"); sv.page("c")
    cmd(do="group", id=a, new=True, name="Start")
    cmd(do="group", id=b, name="Start")
    time.sleep(0.5)
    return "Start"


def ai_folder():
    sv.cmd({"do": "aigroups", "args": ["fake", "0.2", "0.5"]})
    sv.page("lisbon-flights"); sv.page("lisbon-hotels"); sv.page("other")
    for _ in range(60):
        made = [g for g in sv.cmd({"do": "aigroups", "args": ["state"]})["groups"] if g["ai"]]
        if made:
            return made[0]["name"]
        time.sleep(0.25)
    raise RuntimeError("the fake engine made no folder")


def live_folder():
    sv.page("a")
    cmd(do="live", args=["add-page", "Feed", "feed", "http://127.0.0.1:9/feed.xml"])
    time.sleep(1.5)
    return "Feed"


def case(shape, route):
    label = f"{shape}/{route}"
    world(**({"ai": True, "ai.groups": True} if shape == "ai" else {"live.on": True} if shape == "live" else {}))
    try:
        name = ai_folder() if shape == "ai" else live_folder() if shape == "live" else folder()
        if shape == "pinned":
            cmd(do="group", name=name, pinned=True)
        if shape == "shut":
            cmd(do="group", name=name, fold=True)
        if shape in ("peek", "away"):
            cmd(do="ui", folded=True)
            time.sleep(1.0)
        if shape == "peek":
            cmd(do="ui", peek=True)
            time.sleep(1.2)
        if shape == "away":
            if route != "direct":
                return
            cmd(do="group", name=name, look="edit")
            time.sleep(1.2)
            t.ok(f"{label}: the folded column comes out for the rename", peeking() is True)
            found = grid()
            fields = [h for h in found["headings"] if "field" in h]
            t.ok(f"{label}: one field is up, on {name}", len(fields) == 1, [h["name"] for h in fields])
            for letter in "Trip":
                press(KEYS[letter], letter)
            press(36, "\r")
            time.sleep(1.0)
            t.ok(f"{label}: the folder takes the typed name", "Trip" in names(), names())
            t.ok(f"{label}: the column folds away again", peeking() is False)
            return
        rename(label, name, route, folded=shape == "peek")
        if shape in ("ai", "live"):
            time.sleep(4)
            t.ok(f"{label}: the name stays", "Trip" in names(), names())
    finally:
        sv.finish()


def main():
    only = [a for a in sys.argv[1:] if not a.startswith("--")]
    for shape in SHAPES:
        for route in ROUTES:
            if only and f"{shape}/{route}" not in only and shape not in only:
                continue
            try:
                case(shape, route)
            except Exception as error:
                t.ok(f"{shape}/{route}: ran", False, error)
    t.done()
    sys.exit(1 if t.failed else 0)


main()
