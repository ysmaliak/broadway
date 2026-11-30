#!/usr/bin/env python3
import json
import os
import shutil
import subprocess
import sys
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tests"))
import split_view as sv  # noqa: E402
import raised_look_shots as rl  # noqa: E402

sv.use("space-title-" + uuid.uuid4().hex[:6])
TMP = Path("/tmp") / f"broadway-space-title-{os.getpid()}"
OUT = ROOT / ".context" / "space-title"
rl.SHOT = TMP / "shot"
WIDTH = 258
FIRST = "00000000-0000-0000-0000-000000000001"
pid = number = None


def shoot(name, tall=240):
    raw = TMP / f"{name}-raw.png"
    for attempt in range(4):
        try:
            rl.shoot(pid, number, raw)
            break
        except RuntimeError:
            if attempt == 3:
                raise
            sv.cmd({"do": "idle", "action": "unhide"})
            time.sleep(0.8)
    k = rl.scale_of(raw)
    out = OUT / f"{name}.png"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(raw), "-vf",
                    f"crop={int((WIDTH + 14) * k)}:{int(tall * k)}:0:0", str(out)], check=True, stdin=subprocess.DEVNULL)
    print("  pictured", out)
    return out


def top(window=None):
    request = {"do": "probe"}
    if window:
        request["window"] = window
    return sv.cmd(request)["sideTop"]


def turn(on):
    sv.cmd({"do": "settings", "find": "", "set": "sidebar.spaceTitle", "value": on})
    time.sleep(1.0)


def near(a, b, slack=0.5):
    return abs(a - b) <= slack


def world():
    spaces = [{"id": FIRST, "name": "Personal", "colour": 0},
              {"id": str(uuid.uuid4()).upper(), "name": "Work", "colour": 0}]
    os.makedirs(sv.SUPPORT, exist_ok=True)
    Path(sv.SUPPORT, "spaces.json").write_text(json.dumps(spaces))


def main():
    global pid, number
    t = sv.T()
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True, exist_ok=True)
    TMP.mkdir(parents=True, exist_ok=True)
    copy = TMP / "WindowShot.swift"
    shutil.copy(ROOT / "Tests/WindowShot.swift", copy)
    subprocess.run(["swiftc", "-parse-as-library", str(copy), "-o", str(rl.SHOT)], check=True, cwd=TMP, stdin=subprocess.DEVNULL)
    sv.setup(spaces=True, **{"start.fresh": False, "welcome.show": False})
    subprocess.run(["defaults", "write", sv.SUITE, "sidebar.width", "-float", str(WIDTH)], check=True)
    world()
    before = sv.running()
    subprocess.run(["open", "-n", "-g", "--env", f"SEARCH_PROBE={sv.W}", "--env", "SEARCH_SHOWN=1", sv.APP], check=True)
    for _ in range(200):
        if os.path.exists(sv.SOCK):
            break
        time.sleep(0.1)
    time.sleep(2)
    sv.started.update(sv.running() - before)
    pid = next(iter(sv.holding() & sv.running()))
    try:
        sv.cmd({"do": "resize", "width": 1000, "height": 640, "steps": 1})
        number = sv.cmd({"do": "idle", "action": "unhide"})["number"]
        for n in range(4):
            sv.page(f"row-{n:02d}")
        time.sleep(1)
        values = sv.cmd({"do": "settings", "find": ""})["values"]
        t.ok("the setting is on by default", values.get("sidebar.spaceTitle") is True, values.get("sidebar.spaceTitle"))

        print("on: the space's icon and name sit above the address field")
        on = top()
        t.ok("the title is shown", on["title"] is True and "titleBox" in on, on)
        t.ok("the address field is under the title", on["address"][1] >= on["titleBox"][1] + on["titleBox"][3] - 8, on)
        shoot("on")

        sv.cmd({"do": "windows", "action": "new"})
        time.sleep(1.5)
        second_on = top(2)
        t.ok("a second window shows its title too", second_on["title"] is True, second_on)

        print("off: the title goes and what was under it moves up")
        turn(False)
        off = top()
        room = on["room"]
        t.ok("the title is gone from the view tree", off["title"] is False and "titleBox" not in off, off)
        t.ok("the address field moved up by the title's room", near(on["address"][1] - off["address"][1], room), (on["address"], off["address"], room))
        t.ok("the tab list's top moved up by the same", near(on["list"][1] - off["list"][1], room), (on["list"], off["list"]))
        t.ok("the tab list grew by that room, so no gap is left", near(off["list"][3] - on["list"][3], room), (on["list"], off["list"]))
        second_off = top(2)
        t.ok("the second window dropped its title without a relaunch", second_off["title"] is False
             and near(second_on["address"][1] - second_off["address"][1], room), (second_on, second_off))
        shoot("off")

        print("the look editor opens from the space's icon at the foot")
        sv.cmd({"do": "ui", "editlook": True})
        time.sleep(1.2)
        looked = top()
        state = sv.cmd({"do": "probe"})
        t.ok("Edit Look is open", state["editingLook"] is True and looked["look"] is True, (state["editingLook"], looked))
        t.ok("it hangs from the space's foot icon", looked["lookFrom"] == "spot", looked["lookFrom"])
        shoot("off-look", 640)
        sv.cmd({"do": "ui", "editlook": False})
        time.sleep(0.8)
        t.ok("and it closes", top()["look"] is False and sv.cmd({"do": "probe"})["editingLook"] is False)

        print("the space's icon picker hangs from the foot too")
        sv.cmd({"do": "ui", "pickicon": True})
        time.sleep(1.2)
        picked = top()
        t.ok("the icon picker is open, from the space's foot icon", picked["picker"] is True and picked["pickerFrom"] == "SpaceSpotView", picked)
        sv.cmd({"do": "ui", "pickicon": False})
        time.sleep(0.8)
        t.ok("and it closes", top()["picker"] is False)

        print("going to another space keeps the title away")
        sv.cmd({"do": "space", "action": "go", "index": 2})
        time.sleep(1.5)
        work = top()
        t.ok("the other space is shown, with no title and the address field where it was",
             work["space"] == "Work" and work["title"] is False and work["address"] == off["address"], work)
        sv.cmd({"do": "space", "action": "go", "index": 1})
        time.sleep(1.5)
        t.ok("and back", top()["space"] == "Personal")

        print("a private window keeps its Private line")
        private = sv.sp("private")["window"]
        time.sleep(1.5)
        shy = top(private)
        t.ok("the private window shows its title with the setting off", shy["title"] is True, shy)

        print("on again: everything returns where it was")
        turn(True)
        back = top()
        t.ok("the title is back", back["title"] is True, back)
        t.ok("the title, the address field and the list are where they started",
             back["titleBox"] == on["titleBox"] and back["address"] == on["address"] and back["list"] == on["list"], (on, back))
        sv.cmd({"do": "ui", "editlook": True})
        time.sleep(1.2)
        again = top()
        t.ok("with the title shown, Edit Look hangs from it", again["look"] is True and again["lookFrom"] == "title", again)
        sv.cmd({"do": "ui", "editlook": False})
        time.sleep(0.6)
        t.ok("the second window has its title back", top(2)["title"] is True)
    finally:
        t.done()
        sv.finish()
        shutil.rmtree(TMP, ignore_errors=True)
    sys.exit(1 if t.failed else 0)


if __name__ == "__main__":
    main()
