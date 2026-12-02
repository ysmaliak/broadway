#!/usr/bin/env python3
import hashlib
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
import split_view as sv

theme = sys.argv[1] if len(sys.argv) > 1 else "dark"
label = sys.argv[2] if len(sys.argv) > 2 else "now"
SIDEBAR = int(sys.argv[3]) if len(sys.argv) > 3 else 260
REDUCED = len(sys.argv) > 4 and sys.argv[4] == "reduced"
sys.argv = sys.argv[:1]
sv.use("live-groups-film-" + uuid.uuid4().hex[:6])
OUT = ROOT / ".context" / "live-groups-film" / label
FRAMES = ROOT / ".context" / "live-groups-film" / "frames"
CAPTURE = FRAMES / "capture"
PULLS = "https://github.com/pulls?q=is%3Aopen+is%3Apr+involves%3A%40me+archived%3Afalse"


def live(*args):
    return sv.cmd({"do": "live", "args": list(args)})


def film(pid, number, name, act, seconds=1.0):
    folder = FRAMES / f"{name}-{theme}"
    shutil.rmtree(folder, ignore_errors=True)
    p = subprocess.Popen([str(CAPTURE), str(pid), str(folder), str(seconds), str(number)], stdout=subprocess.PIPE, text=True,
                         stdin=subprocess.DEVNULL)
    for _ in range(200):
        if (folder / "ready").exists() or p.poll() is not None:
            break
        time.sleep(0.025)
    time.sleep(0.15)
    act()
    print(name, p.communicate()[0].strip(), flush=True)
    return folder


def video(name, folder, height=640):
    frames = sorted(folder.glob("0*.png"))
    if len(frames) < 2:
        return False
    times = json.loads((folder / "times.json").read_text())
    wide = int(subprocess.run(["sips", "-g", "pixelWidth", str(frames[0])], capture_output=True, text=True).stdout.split()[-1])
    scale = 2 if wide > 1500 else 1
    lines = []
    for i, frame in enumerate(frames):
        held = times[i + 1] - times[i] if i + 1 < len(frames) else 0.4
        lines += [f"file '{frame}'", f"duration {max(held, 0.001):.4f}"]
    lines.append(f"file '{frames[-1]}'")
    listing = folder / "frames.txt"
    listing.write_text("\n".join(lines) + "\n")
    OUT.mkdir(parents=True, exist_ok=True)
    out = OUT / f"{name}-{theme}.mp4"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", str(listing),
                    "-vf", f"crop={SIDEBAR * scale}:{height * scale}:0:0,fps=60,format=yuv420p", "-c:v", "libx264", "-crf", "14",
                    "-movflags", "+faststart", str(out)], check=True, stdin=subprocess.DEVNULL)
    return out.exists()


def sheet(name, folder, span=0.5, columns=8, height=640):
    frames = sorted(folder.glob("0*.png"))
    if not frames:
        return False
    times = json.loads((folder / "times.json").read_text())
    settled = min(3, len(frames) - 1)
    first = hashlib.sha1(frames[settled].read_bytes()).hexdigest()
    start = next((i for i in range(settled, len(frames)) if hashlib.sha1(frames[i].read_bytes()).hexdigest() != first), settled + 1)
    start = max(0, min(start, len(frames)) - 1)
    picked = [i for i in range(start, len(frames)) if times[i] - times[start] <= span]
    work = FRAMES / f"sheet-{name}"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    for n, i in enumerate(picked):
        os.symlink(frames[i], work / f"{n:04d}.png")
    rows = (len(picked) + columns - 1) // columns
    wide = int(subprocess.run(["sips", "-g", "pixelWidth", str(frames[0])], capture_output=True, text=True).stdout.split()[-1])
    scale = 2 if wide > 1500 else 1
    OUT.mkdir(parents=True, exist_ok=True)
    out = OUT / f"{name}-{theme}.png"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", "60", "-i", str(work / "%04d.png"),
                    "-vf", f"crop={SIDEBAR * scale}:{height * scale}:0:0,tile={columns}x{rows}:padding=4:color=gray",
                    "-frames:v", "1", str(out)], check=True, stdin=subprocess.DEVNULL)
    print("  sheet", out.relative_to(ROOT), f"frames {start}..{picked[-1]} of {len(frames)}",
          [round((times[i] - times[start]) * 1000) for i in picked], flush=True)
    return out.exists()


def main():
    t = sv.T()
    FRAMES.mkdir(parents=True, exist_ok=True)
    subprocess.run(["swiftc", "-parse-as-library", str(ROOT / "Tests/WindowCapture.swift"), "-o", str(CAPTURE)], check=True)
    sv.guarded = lambda: {sv.FIRST_SPACE, sv.PERSONAL.lower()}
    sv.setup(**{"live.on": True, "sidebar": True, "layout.cards": True, "start.fresh": False})
    subprocess.run(["defaults", "write", sv.SUITE, "integrations.api", "-string", "http://[::1]:9"], check=True)
    subprocess.run(["defaults", "write", sv.SUITE, "look", "-string", theme], check=True)
    subprocess.run(["defaults", "write", sv.SUITE, "sidebar.width", "-float", str(SIDEBAR)], check=True)
    if REDUCED:
        subprocess.run(["defaults", "write", sv.SUITE, "motion.testReduced", "-bool", "true"], check=True)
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
        sv.cmd({"do": "resize", "width": 1000, "height": 760, "steps": 1})
        live("add", "PRs", PULLS)
        live("force", "PRs", "grouped")
        live("unfold", "PRs")
        time.sleep(1.5)
        number = sv.cmd({"do": "idle", "action": "unhide"})["number"]
        sv.cmd({"do": "idle", "action": "front"})
        time.sleep(0.8)
        def twice(state):
            def act():
                live("stateclick", "PRs", state)
                time.sleep(0.1)
                live("stateclick", "PRs", state)
            return act

        def front():
            tabs = next(f for f in live("show")["folders"] if f["name"] == "PRs")["tabs"]
            sv.sp("select", id=next(tab["id"] for tab in tabs if tab["key"].endswith("/35")))

        scenes = [
            ("fold-draft", lambda: live("stateclick", "PRs", "draft")),
            ("unfold-draft", lambda: live("stateclick", "PRs", "draft")),
            ("fold-review", lambda: live("stateclick", "PRs", "review")),
            ("unfold-review", lambda: live("stateclick", "PRs", "review")),
            ("turn-fold", twice("review")),
            ("shut-open", lambda: live("stateclick", "PRs", "open")),
            ("turn-unfold", twice("open")),
            ("open-open", lambda: live("stateclick", "PRs", "open")),
            ("hover", lambda: live("statehover", "PRs", "open", "on")),
            ("unhover", lambda: live("statehover", "PRs", "open", "off")),
            ("groups-off", lambda: live("groups", "PRs", "off")),
            ("groups-on", lambda: live("groups", "PRs", "on")),
            ("ready", lambda: live("force", "PRs", "grouped", "ready")),
            ("unready", lambda: live("force", "PRs", "grouped")),
            ("leave", lambda: live("force", "PRs", "grouped", "fewer")),
            ("arrive", lambda: live("force", "PRs", "grouped")),
            ("drafts-leave", lambda: live("force", "PRs", "grouped", "undrafted")),
            ("drafts-arrive", lambda: live("force", "PRs", "grouped")),
            ("front", front),
            ("front-fold", lambda: live("stateclick", "PRs", "open")),
            ("front-unfold", lambda: live("stateclick", "PRs", "open")),
            ("stack-fold", lambda: live("stack")),
            ("stack-unfold", lambda: live("stack")),
            ("folder-fold", lambda: live("fold", "PRs")),
            ("folder-unfold", lambda: live("unfold", "PRs")),
        ]
        for name, act in scenes:
            folder = film(pid, number, name, act)
            t.ok(f"a contact sheet of {name}", sheet(name, folder))
            t.ok(f"a film of {name}", video(name, folder))
            time.sleep(1.2)
        heads = next(f for f in live("show")["folders"] if f["name"] == "PRs")["groups"]["heads"]
        t.ok("the folder ends as it began, three groups unfolded", [(h["state"], h["folded"]) for h in heads]
             == [("review", False), ("open", False), ("draft", False)], heads)
    finally:
        sv.finish()
        t.done()
    return int(t.failed != 0)


if __name__ == "__main__":
    sys.exit(main())
