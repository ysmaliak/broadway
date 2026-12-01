#!/usr/bin/env python3
"""A pull request folder grouped by status: To review, Open and Draft.

Build first (`./build.sh`), then `python3 Tests/live_groups_shots.py [SHOTS_DIR]`.

A test copy in a world of its own. The bench fills the PRs folder with
invented rows (`live force PRs grouped`), so nothing is read from GitHub.
Ten rows arrive mixed: three ask for a review, five are open (three of them
one stack), two are drafts. The folder lists them under three subheadings in
that order, each with its count, a stack stays whole, and the bylines drop
"To review" and "Draft". Folding Draft hides its rows from the folder, from
tab cycling and from number shortcuts. Turned off, the folder lists the rows
as before, with no subheadings.

With SHOTS_DIR (default .context/frames) the test copy's own window is
pictured by its window number (WindowShot.swift), light and dark, with all
groups open and with Draft folded.
"""
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tests"))
import split_view as sv  # noqa: E402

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
        t.ok("a subheading reads its name and count", [h["words"] for h in groups["heads"]] == ["To review 3", "Open 5", "Draft 2"], groups["heads"])
        t.ok("a subheading is a button that says its count", groups["heads"][0]["spoken"] == "To review, 3 pull requests", groups["heads"][0])
        t.ok("no chevron shows until hovered or folded", not any(h["chevron"] for h in groups["heads"]), groups["heads"])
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
        live("state", "PRs", "draft")
        time.sleep(1.2)
        folder = prs()
        groups = folder["groups"]
        ids = {number(tab): tab["id"] for tab in folder["tabs"]}
        drafts = {ids[n] for n in DRAFT}
        heads = [(h["state"], h["folded"], h["chevron"]) for h in groups["heads"]]
        said["folded"] = groups
        t.ok("Draft folds and keeps its subheading with a chevron", heads[-1] == ("draft", True, True) and groups["folded"] == ["draft"], heads)
        t.ok("folded drafts leave the folder's rows", not drafts & set(groups["visible"]), groups)
        t.ok("and tab cycling and number shortcuts skip them", not drafts & set(groups["shown"]) and not drafts & set(groups["numbered"]), groups)
        for look in ("light", "dark"):
            sv.cmd({"do": "ui", "look": look})
            time.sleep(1.2)
            shoot(f"live-groups-draft-folded-{look}")
        live("groups", "PRs", "off")
        time.sleep(1.2)
        folder = prs()
        said["off"] = [number(tab) for tab in folder["tabs"]]
        t.ok("turned off, no subheadings and every row is back", not folder["groups"]["heads"] and len(folder["groups"]["visible"]) == 10,
             folder["groups"])
        t.ok("turned off, the rows keep the folder's own order", said["off"] == [int(i["url"].rsplit("/", 1)[-1]) for i in folder["items"]],
             (said["off"], [i["url"] for i in folder["items"]]))
        live("groups", "PRs", "on")
        time.sleep(1.2)
        folder = prs()
        t.ok("turned on again, Draft is still folded", [h["folded"] for h in folder["groups"]["heads"]] == [False, False, True], folder["groups"])
        sv.cmd({"do": "ui", "look": "light"})
    finally:
        sv.finish()
        (SHOTS / "live-groups-shots.json").write_text(json.dumps(said, indent=1))
        shutil.rmtree(TOOLS, ignore_errors=True)
    t.done()
    return 1 if t.failed else 0


if __name__ == "__main__":
    sys.exit(main())
