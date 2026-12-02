#!/usr/bin/env python3
import json
import math
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tests"))
import split_view as sv

SHOTS = (Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / ".context" / "frames").resolve()
sys.argv = sys.argv[:1]
TOOLS = ROOT / ".context" / "live-groups-tools"
SHOT = TOOLS / "shot"
PULLS = "https://github.com/pulls?q=is%3Aopen+is%3Apr+involves%3A%40me+archived%3Afalse"
REVIEW, OPEN, DRAFT = [31, 34, 39], [32, 35, 36, 37, 38], [33, 40]
t = sv.T()


def live(*args):
    return sv.cmd({"do": "live", "args": list(args)})


def prs():
    return next(f for f in live("show")["folders"] if f["name"] == "PRs")


def number(tab):
    return int(tab["key"].rsplit("/", 1)[-1])


def shoot(name):
    if not SHOT.exists():
        TOOLS.mkdir(parents=True, exist_ok=True)
        subprocess.run(["swiftc", "-parse-as-library", str(ROOT / "Tests" / "WindowShot.swift"), "-o", str(SHOT)], check=True)
    windowed = sv.cmd({"do": "windowbehind"})["number"]
    time.sleep(0.8)
    pid = next(iter(sv.holding() & sv.running()))
    out = SHOTS / f"{name}.png"
    said = subprocess.run([str(SHOT), str(pid), str(windowed), str(out)], capture_output=True, text=True, stdin=subprocess.DEVNULL).stdout.strip()
    t.ok(f"pictured {name}", out.exists(), said)
    return out


def main():
    SHOTS.mkdir(parents=True, exist_ok=True)
    sv.use("live-groups-shots")
    sv.guarded = lambda: {sv.FIRST_SPACE, sv.PERSONAL.lower()}
    sv.setup(**{"live.on": True, "sidebar": True, "layout.cards": True, "start.fresh": False})
    subprocess.run(["defaults", "write", sv.SUITE, "integrations.api", "-string", "http://[::1]:9"], check=True)
    sv.launch()
    said = {}
    try:
        live("add", "PRs", PULLS)
        live("force", "PRs", "grouped")
        live("unfold", "PRs")
        sv.cmd({"do": "window"})
        time.sleep(1.5)
        folder = prs()
        groups = folder["groups"]
        order = [number(tab) for tab in folder["tabs"]]
        said["order"] = order
        said["heads"] = groups["heads"]
        t.ok("grouping is on for a new pull request folder", groups["on"] is True, groups)
        t.ok("the rows go To review, then Open, then Draft, a stack kept whole", order == REVIEW + OPEN + DRAFT, order)
        heads = [(h["state"], h["count"], h["folded"]) for h in groups["heads"]]
        t.ok("three subheadings with their counts, none folded", heads == [("review", 3, False), ("open", 5, False), ("draft", 2, False)], heads)
        t.ok("a subheading reads its name", [h["words"] for h in groups["heads"]] == ["To review", "Open", "Draft"], groups["heads"])
        t.ok("a subheading is a button that says its count", groups["heads"][0]["spoken"] == "To review, 3 pull requests", groups["heads"][0])
        t.ok("every subheading shows its chevron, turned down",
             all(h["chevron"] and abs(h["angle"] - math.pi / 2) < 0.01 for h in groups["heads"]), groups["heads"])
        t.ok("the chevron follows the name as a folder's does",
             all(h["chevronLead"] > h["lead"] and h["chevronLead"] < 120 for h in groups["heads"]), groups["heads"])
        t.ok("an open group shows no count", not any(h["chip"] for h in groups["heads"]), groups["heads"])
        t.ok("a subheading is as tall as a folder's heading and starts where a row does",
             all(h["height"] == 28 and h["lead"] == 9 for h in groups["heads"]), groups["heads"])
        bylines = live("bylines")["bylines"]
        said["bylines"] = bylines
        t.ok("To review and Draft are not repeated on the rows", not any("To review" in b or b.endswith("Draft") for b in bylines), bylines)
        t.ok("other words stay", any("Team review" in b for b in bylines) and any("Review again" in b for b in bylines)
             and any("Approved" in b for b in bylines), bylines)
        menu = live("foldermenu", "PRs")["items"]
        item = next((i for i in menu if i["title"] == "Group by Status"), None)
        t.ok("the folder's menu has Group by Status, checked", item is not None and item["on"], menu)
        for look in ("light", "dark"):
            sv.cmd({"do": "ui", "look": look})
            time.sleep(1.2)
            shoot(f"live-groups-{look}")
        live("statehover", "PRs", "open", "on")
        time.sleep(0.4)
        hovered = {h["state"]: (h["lit"], h["ground"]) for h in prs()["groups"]["heads"]}
        t.ok("hovered, a subheading lights its ground as a row does and the others stay plain",
             hovered == {"review": (False, False), "open": (True, True), "draft": (False, False)}, hovered)
        shoot("live-groups-hovered-dark")
        live("statehover", "PRs", "open", "off")
        time.sleep(0.4)
        t.ok("the pointer gone, the ground goes",
             not any(h["ground"] or h["lit"] for h in prs()["groups"]["heads"]), prs()["groups"]["heads"])

        def click(state):
            said = live("stateclick", "PRs", state)
            t.ok(f"a click lands on the {state} subheading", "error" not in said, said.get("error"))
            time.sleep(1.2)

        click("draft")
        folder = prs()
        groups = folder["groups"]
        ids = {number(tab): tab["id"] for tab in folder["tabs"]}
        drafts = {ids[n] for n in DRAFT}
        heads = [(h["state"], h["folded"], h["chevron"]) for h in groups["heads"]]
        said["folded"] = groups
        t.ok("Draft folds and keeps its subheading with a chevron", heads[-1] == ("draft", True, True) and groups["folded"] == ["draft"], heads)
        t.ok("folded, its chevron points right and its count shows at the right edge",
             abs(groups["heads"][-1]["angle"]) < 0.01 and groups["heads"][-1]["chip"] and groups["heads"][-1]["chipText"] == "2"
             and groups["heads"][-1]["chipTrail"] == 10, groups["heads"][-1])
        t.ok("the open groups still show no count", not any(h["chip"] for h in groups["heads"][:-1]), groups["heads"])
        t.ok("folded drafts leave the folder's rows", not drafts & set(groups["visible"]), groups)
        t.ok("and tab cycling and number shortcuts skip them", not drafts & set(groups["shown"]) and not drafts & set(groups["numbered"]), groups)
        t.ok("a folded subheading says it is collapsed", groups["heads"][-1]["expanded"] is False and groups["heads"][0]["expanded"] is True, groups["heads"])
        for look in ("light", "dark"):
            sv.cmd({"do": "ui", "look": look})
            time.sleep(1.2)
            shoot(f"live-groups-draft-folded-{look}")
        sv.cmd({"do": "ui", "look": "light"})
        time.sleep(0.6)
        click("draft")
        groups = prs()["groups"]
        t.ok("a second click on Draft unfolds it", not groups["folded"] and drafts <= set(groups["visible"]), groups)
        click("draft")
        live("groups", "PRs", "off")
        time.sleep(1.2)
        folder = prs()
        said["off"] = [number(tab) for tab in folder["tabs"]]
        t.ok("turned off, no subheadings and every row is back", not folder["groups"]["heads"] and len(folder["groups"]["visible"]) == 10,
             folder["groups"])
        t.ok("turned off, the rows keep the folder's own order", said["off"] == [int(i["url"].rsplit("/", 1)[-1]) for i in folder["items"]],
             (said["off"], [i["url"] for i in folder["items"]]))
        bylines = live("bylines")["bylines"]
        t.ok("turned off, the bylines say To review and Draft again", any("To review" in b for b in bylines) and any(b.endswith("Draft") for b in bylines),
             bylines)
        live("groups", "PRs", "on")
        time.sleep(1.2)
        folder = prs()
        t.ok("turned on again, Draft is still folded", [h["folded"] for h in folder["groups"]["heads"]] == [False, False, True], folder["groups"])
        sv.cmd({"do": "ui", "settings": True})
        time.sleep(1.2)
        sv.cmd({"do": "ui", "settingsPage": "livefolders"})
        time.sleep(1.2)
        sv.cmd({"do": "ui", "settingsDetail": "livefolder"})
        time.sleep(1.2)
        pointed = sv.cmd({"do": "ui", "settingsPoint": "live.groups"})
        t.ok("the folder's settings have a Group by status row", "error" not in pointed, pointed)
        shown = sv.cmd({"do": "settings", "shown": True}).get("shown", [])
        row = next((r for r in shown if r["id"] == "live.groups"), None)
        said["settings"] = row
        t.ok("it is titled Group by status, with its detail",
             row is not None and row["title"] == "Group by status" and row["detail"] == "Sorts this folder into To review, Open and Draft", row)
        pressed = sv.cmd({"do": "ui", "settingsPress": "settings.live.groups"})
        time.sleep(0.8)
        t.ok("its switch turns grouping off", "error" not in pressed and prs()["groups"]["on"] is False, (pressed, prs()["groups"]["on"]))
        sv.cmd({"do": "ui", "settingsPress": "settings.live.groups"})
        time.sleep(0.8)
        t.ok("and on again", prs()["groups"]["on"] is True, prs()["groups"]["on"])
    finally:
        sv.finish()
        (SHOTS / "live-groups-shots.json").write_text(json.dumps(said, indent=1))
        shutil.rmtree(TOOLS, ignore_errors=True)
    t.done()
    return 1 if t.failed else 0


if __name__ == "__main__":
    sys.exit(main())
