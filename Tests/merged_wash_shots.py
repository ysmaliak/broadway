#!/usr/bin/env python3
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ARGS = sys.argv[1:]
sys.argv = sys.argv[:1]
sys.path.insert(0, str(ROOT / "Tests"))
import merged_stack as ms  # noqa: E402
import split_view as sv  # noqa: E402

OUT = (Path(ARGS[0]) if ARGS else ROOT / ".context" / "merged-wash-shots").resolve()
HOLD = 2.1
TIMES = [0.1, 0.4, 0.8, 1.2, 1.6, 2.0]
AFTER = [0.02, 0.06, 0.1, 0.4]
MOMENTS = ["before"] + [f"{m:.2f}" for m in TIMES] + [f"left-{m:.2f}" for m in AFTER]
LEAVING = "left-0.06"
GONE = "left-0.40"
LATE = 0.045
REST = "2.00"
FRONTS = ["0.10", "0.40", "0.80", "1.20"]
FULL = "1.60"
SLACK = 6
BLUR = 0.02
SIGN = 1
KEPT = [0.1, 0.4, 0.8, 1.2, 1.6, 2.0, 3.0]
AWAY = [0.02, 0.05, 0.08, 0.12, 0.16, 0.2, 0.25, 0.3, 0.4, 0.6, 1.0]
SHUT = [0.1, 0.5, 0.9, 1.04, 1.08, 1.14, 1.3, 1.6]
ONLY = os.environ.get("WASH_ONLY", "")
TINT = {"custom": "3139FB", "intensity": 2.0, "glass": False, "transparency": 0, "grain": 0}
PALE = {"custom": "FFD3E0", "intensity": 1.0, "glass": False, "transparency": 0, "grain": 0}
SCALE = 2
TALL = 150
TOOLS = ROOT / ".context" / "merged-wash-tools"
SHEET = TOOLS / "sheet"
t = sv.T()
rounds = [0]


def seed():
    rounds[0] += 1
    n = 100 * rounds[0]
    rows = {
        n + 1: ("acme/rocket", "main", f"guide-{n}", None, None, "Fix a typo in the guide"),
        n + 2: ("acme/rocket", "main", f"graph-{n}", None, None, "Cache the build graph so cold builds stop resolving every package"),
        n + 3: ("acme/rocket", "main", f"swift-{n}", None, None, "Bump Swift to 6.2"),
        n + 4: ("acme/rocket", "main", f"rail-model-{n}", n, 1, "Rail - Add the model"),
        n + 5: ("acme/rocket", f"rail-model-{n}", f"rail-store-{n}", n, 2, "Rail - Keep rails in the store"),
        n + 6: ("acme/rocket", f"rail-store-{n}", f"rail-view-{n}", n, 3, "Rail - Show the rail beside the list"),
        n + 7: ("acme/rocket", "main", f"count-{n}", None, None, "Teach the rocket to count"),
    }
    ms.PR.clear()
    ms.PR.update(rows)
    ms.ORDER[:] = sorted(rows)
    ms.STATE.clear()
    ms.STATE.update({k: "open" for k in rows})
    ms.STAMPS.clear()
    ms.STAMPS.update({k: "2026-11-10T09:00:00Z" for k in rows})
    found = ms.read()
    for _ in range(30):
        if sorted(found) == sorted(rows) and " 3/3" in (found.get(n + 6) or {}).get("byline", ""):
            break
        time.sleep(0.5)
        found = ms.read()
    for k in rows:
        ms.live("seen", ms.url(k))
    time.sleep(0.4)
    return n, found


def turn(**fields):
    return sv.cmd({"do": "mergedturn", **fields})


def frames(name, turned, around, extra=(), times=None, after=None, **fields):
    folder = OUT / name
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    for number in turned:
        ms.STATE[number] = "merged"
    drawn = Path(tempfile.mkdtemp())
    try:
        got = turn(frames=str(drawn), turn=[ms.url(k) for k in turned], place=[ms.url(around)] + [ms.url(k) for k in extra],
                   times=times or TIMES, after=AFTER if after is None else after, scale=SCALE, height=430, **fields)
        for file in sorted(drawn.glob("*.png")):
            shutil.move(str(file), str(folder / file.name))
    finally:
        shutil.rmtree(drawn, ignore_errors=True)
    got["folder"] = str(folder)
    (folder / "frames.json").write_text(json.dumps(got, indent=1, sort_keys=True))
    time.sleep(0.5)
    return got


def lateness(got):
    worst = 0
    for shot in got["frames"]:
        name = shot["name"]
        if name == "before":
            continue
        asked = float(name.split("-")[-1])
        worst = max(worst, abs(shot["t"] - asked))
    return worst


def crop(got, name, moment, around):
    shot = next((f for f in got["frames"] if f["name"] == moment and f.get("file")), None)
    if not shot:
        return None
    x, y, w, h = got["rows"][ms.url(around)]
    top = max(0, min(got["size"][1] - TALL, y + h / 2 - TALL / 2))
    out = OUT / f"{name}-{moment}.png"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(Path(got["folder"]) / shot["file"]), "-vf",
                    f"crop={int(got['size'][0] * SCALE)}:{int(TALL * SCALE)}:0:{int(top * SCALE)},scale=iw*2:ih*2:flags=lanczos", str(out)], check=True)
    return out


def sheet(out, columns, cells, width):
    if not SHEET.exists():
        TOOLS.mkdir(parents=True, exist_ok=True)
        subprocess.run(["swiftc", "-parse-as-library", str(ROOT / "Tests/ContactSheet.swift"), "-o", str(SHEET)], check=True)
    made = [f"{label}={path}" for label, path in cells if path]
    subprocess.run([str(SHEET), str(out), str(columns), str(width * SCALE * 2), str(TALL * SCALE * 2), *made], check=True, capture_output=True)
    return out.exists()


def tab_of(number):
    for tab in ms.prs().get("tabs", []):
        if tab["key"] == ms.url(number):
            return tab["id"]
    raise RuntimeError(f"no row for #{number}")


def pixel(got, moment, x, y):
    shot = next((f for f in got["frames"] if f["name"] == moment and f.get("file")), None)
    if not shot:
        return None
    px, py = int(x * SCALE), int(y * SCALE)
    raw = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", str(Path(got["folder"]) / shot["file"]), "-vf",
                          f"crop=3:3:{px - 1}:{py - 1}", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                         check=True, capture_output=True, stdin=subprocess.DEVNULL).stdout
    chans = [sorted(raw[i::3])[4] for i in range(3)]
    return tuple(c / 255 for c in chans)


def lab(rgb):
    def line(v):
        return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4
    r, g, b = (line(v) for v in rgb)
    l_ = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b) ** (1 / 3)
    m_ = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b) ** (1 / 3)
    s_ = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b) ** (1 / 3)
    return (0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_)


def apart(a, b):
    if a is None or b is None:
        return 0
    x, y = lab(a), lab(b)
    return sum((p - q) ** 2 for p, q in zip(x, y)) ** 0.5


INKS = [(0x82 / 255, 0x50 / 255, 0xDF / 255), (0xA3 / 255, 0x71 / 255, 0xF7 / 255), (0xC2 / 255, 0x97 / 255, 0xFF / 255),
        (0x66 / 255, 0x39 / 255, 0xBA / 255)]


def toward(plate, washed):
    if plate is None or washed is None or apart(plate, washed) < 0.02:
        return False
    a, b = lab(plate), lab(washed)
    moved = [q - p for p, q in zip(a, b)]
    for ink in INKS:
        way = [q - p for p, q in zip(a, lab(ink))]
        dot = sum(m * w for m, w in zip(moved, way))
        size = (sum(m * m for m in moved) * sum(w * w for w in way)) ** 0.5
        if size and dot / size > 0.75:
            return True
    return False


def ground_of(got, number, moment):
    x, y, w, h = got["rows"][ms.url(number)]
    return pixel(got, moment, x + w - 6, y + h / 2)


def side_of(got, number, moment):
    x, y, w, h = got["rows"][ms.url(number)]
    return pixel(got, moment, min(got["size"][0] - 2, x + w + 4), y + h / 2)


def ease(p):
    if p <= 0:
        return 0.0
    if p >= 1:
        return 1.0
    lo, hi = 0.0, 1.0
    for _ in range(60):
        s = (lo + hi) / 2
        x = 3 * (1 - s) ** 2 * s * 0.25 + 3 * (1 - s) * s * s * 0.4 + s ** 3
        if x < p:
            lo = s
        else:
            hi = s
    s = (lo + hi) / 2
    return 3 * (1 - s) ** 2 * s * 0.6 + 3 * (1 - s) * s * s + s ** 3


def line(got, moment, x, y, w):
    shot = next((f for f in got["frames"] if f["name"] == moment and f.get("file")), None)
    if not shot:
        return None
    raw = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", str(Path(got["folder"]) / shot["file"]), "-vf",
                          f"crop={int(w * SCALE)}:1:{int(x * SCALE)}:{int(y * SCALE)}", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                         check=True, capture_output=True, stdin=subprocess.DEVNULL).stdout
    return [tuple(raw[i:i + 3]) for i in range(0, len(raw) - 2, 3)]


def front_of(got, number, moment):
    x, y, w, h = got["rows"][ms.url(number)]
    then, now = line(got, "before", x, y + 5, w), line(got, moment, x, y + 5, w)
    if then is None or now is None:
        return None, 0
    washed = [i for i, (a, b) in enumerate(zip(then, now)) if max(abs(p - q) for p, q in zip(a, b)) > 5]
    return ((washed[-1] + 1) / SCALE if washed else 0.0), len(washed) / SCALE


def meant_front(got, number, moment, shift=0.0):
    x, y, w, h = got["rows"][ms.url(number)]
    shot = next(f for f in got["frames"] if f["name"] == moment)
    row = next((r for r in shot["rows"] if r["url"] == ms.url(number)), {})
    began, lasts = row.get("began", -1), row.get("lasts", 0)
    if began < 0 or lasts <= 0:
        return 0.0, began, lasts
    return w * ease((shot["t"] + shift - began) / lasts), began, lasts


def fronts(label, got, numbers):
    seen = {}
    for number in numbers:
        x, y, w, h = got["rows"][ms.url(number)]
        for moment in FRONTS:
            found, _ = front_of(got, number, moment)
            meant, began, lasts = meant_front(got, number, moment)
            early, _, _ = meant_front(got, number, moment, -BLUR)
            late, _, _ = meant_front(got, number, moment, BLUR)
            seen[f"{number - got['numbers'][0]} {moment}"] = (found, round(meant, 1), round(began, 3), round(lasts, 3))
            t.ok(f"{label}: at {moment} s the front of row {number % 100} is where the curve puts it",
                 found is not None and early - SLACK <= found <= late + SLACK, (found, round(early, 1), round(late, 1), began, lasts, w))
        found, span = front_of(got, number, FULL)
        t.ok(f"{label}: row {number % 100} is fully washed at {FULL} s", found is not None and found >= w - SLACK and span >= w - 2 * SLACK,
             (found, span, w))
    return seen


def departure(label, got, number, picked, below):
    x, y, w, h = got["rows"][ms.url(number)]
    under = got["rows"][ms.url(below)]
    moments = [f"{m:.2f}" for m in AWAY]
    track = []
    for moment in moments:
        rows = said_at(got, moment)
        shot = next((f for f in got["frames"] if f["name"] == moment), {})
        track.append({"t": shot.get("t"), "below": rows.get(ms.url(below), {}).get("y"), "merged": rows.get(ms.url(number), {}).get("shown"),
                      "leaving": rows.get(ms.url(below), {}).get("leaving", []),
                      "alpha": rows.get(ms.url(number), {}).get("alpha"), "picked": rows.get(ms.url(picked), {}).get("live"),
                      "ground": ground_of(got, number, moment), "side": side_of(got, number, moment)})
    for moment in ["before"] + moments:
        cell = crop(got, f"{label}-away", moment, number)
        if cell:
            AWAYCELLS.append((f"{label} away {moment}", cell))
    start, end = under[1], y
    ys = [p["below"] for p in track if p["below"] is not None and p["below"] >= 0]
    between = [v for v in ys if min(start, end) + 1 < v < max(start, end) - 1]
    t.ok(f"{label}: the row below closes the gap", ys and abs(ys[-1] - end) < 1.5, (start, end, ys))
    t.ok(f"{label}: the row below glides up over several frames, not in one jump", len(between) >= 2, (start, end, ys))
    t.ok(f"{label}: the picked row is selected from the first frame", track[0]["picked"], track)
    going = [(p["below"], g) for p in track for g in p["leaving"] if p["below"] is not None and p["below"] >= 0]
    t.ok(f"{label}: the merged row is seen leaving", len(going) >= 2, track)
    t.ok(f"{label}: the row below never runs over the leaving row", all(g["y"] + g["h"] <= b + 1.5 or g["alpha"] <= 0.1 for b, g in going),
         [(b, g) for b, g in going])
    t.ok(f"{label}: the leaving row folds where it stood", all(abs(g["y"] - y) <= 1.5 for _, g in going), (y, [g for _, g in going]))
    folding = [g for _, g in going if 1 < g["h"] < h - 1]
    t.ok(f"{label}: the leaving row folds shut over several frames", len(folding) >= 2 and any(g["h"] < 0.4 * h and g["alpha"] > 0.05 for g in folding),
         [g for _, g in going])
    fades = [g["alpha"] for _, g in going]
    t.ok(f"{label}: the leaving row fades as it folds", fades == sorted(fades, reverse=True) and min(fades) < 0.9, fades)
    return {"track": track, "from": start, "to": end}


AWAYCELLS = []


def together(label, got, numbers):
    places = sorted(got["rows"][ms.url(k)][1] for k in numbers)
    tall = got["rows"][ms.url(numbers[0])][3]
    pitch = places[1] - places[0]
    seen = 0
    for moment in ("left-0.06", "left-0.10"):
        going = sorted(next(iter(said_at(got, moment).values()), {}).get("leaving", []), key=lambda g: g["y"])
        if len(going) != len(places):
            continue
        seen += 1
        off = [abs((place - g["y"]) - i * pitch * (1 - g["h"] / tall)) for i, (place, g) in enumerate(zip(places, going))]
        t.ok(f"{label}: at {moment} each leaving row has risen by the room the leaving rows above it gave up", max(off) <= 2.5, (places, going))
    t.ok(f"{label}: the rows are seen leaving together", seen >= 1, [f["name"] for f in got["frames"]])


def said_at(got, moment):
    shot = next((f for f in got["frames"] if f["name"] == moment), None)
    return {row["url"]: row for row in (shot or {}).get("rows", [])}


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    sv.use("merged-wash-" + uuid.uuid4().hex[:6])
    sv.guarded = lambda: {sv.FIRST_SPACE, sv.PERSONAL.lower()}
    sv.setup(**{"live.on": True, "sidebar": True, "layout.cards": True, "start.fresh": False})
    subprocess.run(["defaults", "write", sv.SUITE, "integrations.api", "-string", ms.BASE], check=True)
    sv.launch()
    said = {"scenes": {}}
    cells = []
    try:
        ms.PR.clear()
        ms.ORDER[:] = []
        ms.live("add-page", "PRs", "pullRequests", ms.PULLS)
        ms.live("unfold", "PRs")
        set_up = turn(hold=HOLD, sight=True)
        t.ok("the row is held for the hold", set_up["hold"] == HOLD, set_up)
        width = None

        def scene(label, turned, forms, around=None, moments=None, before=None, also=(), **fields):
            nonlocal width
            slow = 0
            for attempt in range(4):
                n, found = seed()
                numbers = [n + k for k in turned]
                if before:
                    before(n)
                    time.sleep(0.6)
                middle = n + (around or turned[len(turned) // 2])
                got = frames(label, numbers, middle, extra=[n + k for k in also], **fields)
                slow = lateness(got)
                if slow <= LATE:
                    break
            width = got["size"][0]
            shown = [f for f in got["frames"] if f.get("file")]
            t.ok(f"{label}: every frame is drawn", len(shown) == len(MOMENTS), [f["name"] for f in got["frames"]])
            t.ok(f"{label}: every frame is taken at its moment", slow <= LATE, (slow, attempt))
            t.ok(f"{label}: the row is let go when the hold ends", HOLD - 0.01 <= got["left"] <= HOLD + 0.3, got["left"])
            held = said_at(got, REST)
            watched = numbers + [m for m in [middle] + [n + k for k in also] if m not in numbers]
            how = [held.get(ms.url(k), {}).get("form") for k in watched]
            t.ok(f"{label}: the rows turn as {' and '.join(forms)}", sorted(how) == sorted(forms), how)
            t.ok(f"{label}: every turning row wears the wash", all(held.get(ms.url(k), {}).get("drawn") == SIGN for k in watched), held)
            first = said_at(got, "before")
            played = sum(row.get("plays", 0) for row in held.values()) - sum(row.get("plays", 0) for row in first.values())
            t.ok(f"{label}: one row plays at most", played == forms.count("full"), (first, held))
            gone = said_at(got, GONE)
            t.ok(f"{label}: nothing of it is left after the hold",
                 all(not gone.get(ms.url(k), {}).get("merging") and gone.get(ms.url(k), {}).get("drawn", 0) == 0 for k in watched), gone)
            got["numbers"] = numbers
            got["watched"] = watched
            said["scenes"][label] = {"late": round(slow, 3), "left": got["left"], "tries": attempt + 1, "forms": how,
                                     "frames": [(f["name"], f["t"], [(r["merging"], r["shown"], r["form"], r["plays"], r["drawn"]) for r in f["rows"]])
                                                for f in got["frames"]]}
            for moment in moments or MOMENTS:
                cells.append((f"{label} {moment}", crop(got, label, moment, middle)))
            return got

        few = ["before", "0.10", "0.40", REST, LEAVING]
        opened = []

        def kept_scene(look):
            nonlocal width
            label = f"open-{look}"
            n, _ = seed()
            number = n + 2
            sv.cmd({"do": "select", "id": tab_of(number)})
            time.sleep(1.5)
            got = frames(label, [number], number, times=KEPT, after=[], **({"via": "page"} if look == "dark" else {}))
            width = got["size"][0]
            last = f"{KEPT[-1]:.2f}"
            row = said_at(got, last).get(ms.url(number), {})
            t.ok(f"{label}: the open row is still there and merged after the hold",
                 row.get("shown") and row.get("merging") and row.get("drawn") == SIGN, row)
            t.ok(f"{label}: the open row is not let go while its tab is open", got["left"] == -1, got["left"])
            full, rest = ground_of(got, number, REST), ground_of(got, number, last)
            t.ok(f"{label}: the purple at rest is the end of the sweep", apart(full, rest) < 0.01, (full, rest))
            got["numbers"] = [number]
            said.setdefault("fronts", {})[label] = fronts(label, got, [number])
            x, y, w, h = got["rows"][ms.url(number)]
            mid, _ = front_of(got, number, "0.40")
            t.ok(f"{label}: the open row is part filled at 0.40 s, not purple all at once", mid is not None and SLACK < mid < w - SLACK, (mid, w))
            for moment in ["before"] + [f"{m:.2f}" for m in KEPT]:
                opened.append((f"{label} {moment}", crop(got, label, moment, number)))
            def leaves():
                for _ in range(24):
                    time.sleep(0.25)
                    if number not in ms.rows():
                        return True
                return False

            if look == "light":
                page = tab_of(number)
                sv.cmd({"do": "go", "id": page, "url": ms.url(number) + "/files"})
                time.sleep(1.5)
                t.ok(f"{label}: a page of the same pull request keeps the row", number in ms.rows(), sorted(ms.rows()))
                sv.cmd({"do": "go", "id": page, "url": ms.BASE + "/garden"})
                gone = leaves()
                t.ok(f"{label}: the row leaves once its tab goes to another page", gone, sorted(ms.rows()))
                sv.cmd({"do": "select", "id": tab_of(n + 1)})
            else:
                away = frames(f"{label}-away", [], number, extra=[n + 1, n + 3], times=AWAY, after=[], pick=tab_of(n + 1))
                gone = leaves()
                t.ok(f"{label}: the row leaves once another tab is picked", gone, sorted(ms.rows()))
                said["scenes"][f"{label}-away"] = departure(label, away, number, n + 1, n + 3)
            said["scenes"][label] = {"left": got["left"], "rest": row, "gone": gone}

        shut = []

        def closed_scene(look):
            label = f"closed-{look}"
            n, _ = seed()
            number = n + 2
            got = frames(label, [number], number, extra=[n + 3], times=SHUT, after=[], closed=True)
            x, y, w, h = got["rows"][ms.url(number)]
            held = said_at(got, "0.50").get(ms.url(number), {})
            t.ok(f"{label}: the closed row stays for its moment with no wash", held.get("shown") and held.get("drawn") == 0 and not held.get("merging"), held)
            side, ground = side_of(got, number, "0.50"), ground_of(got, number, "0.50")
            t.ok(f"{label}: the closed row takes no ground of its own", apart(ground, side) < 0.02, (ground, side))
            going = [g for moment in ("1.04", "1.08", "1.14") for g in said_at(got, moment).get(ms.url(n + 3), {}).get("leaving", [])]
            t.ok(f"{label}: the closed row is seen folding shut where it stood",
                 going and all(abs(g["y"] - y) <= 1.5 for g in going) and any(1 < g["h"] < h - 1 for g in going), (y, h, going))
            last = said_at(got, f"{SHUT[-1]:.2f}")
            t.ok(f"{label}: the closed row is gone and the row below has its place",
                 not last.get(ms.url(number), {}).get("shown") and abs(last.get(ms.url(n + 3), {}).get("y", -9) - y) < 1.5, (y, last))
            for moment in ["before"] + [f"{m:.2f}" for m in SHUT]:
                shut.append((f"{label} {moment}", crop(got, label, moment, number)))
            said["scenes"][label] = {"held": held, "going": going}

        def unseen_scene():
            label = "open-unseen"
            n, _ = seed()
            number = n + 2
            sv.cmd({"do": "select", "id": tab_of(number)})
            time.sleep(1.5)
            got = frames(label, [number], number, times=KEPT, after=[], sight=False, seen=0.3)
            turn(sight=True)
            x, y, w, h = got["rows"][ms.url(number)]
            seen = {}
            for moment in ["0.10", "0.40", "0.80", "2.00"]:
                row = said_at(got, moment).get(ms.url(number), {})
                seen[moment] = {"front": front_of(got, number, moment)[0], "form": row.get("form"), "began": row.get("began"),
                                "lasts": row.get("lasts"), "plays": row.get("plays")}
            t.ok(f"{label}: unseen, the open row waits in its merged look", seen["0.10"]["form"] == "still", seen)
            t.ok(f"{label}: once seen, the open row plays the sweep from the start",
                 seen["0.80"]["form"] == "full" and 0.3 <= seen["0.80"]["began"] <= 0.45 and seen["0.80"]["lasts"] == 1.6, seen)
            mid = seen["0.80"]["front"]
            t.ok(f"{label}: once seen, the open row is part filled, not purple all at once", mid is not None and SLACK < mid < w - SLACK, seen)
            t.ok(f"{label}: the late sweep ends fully washed", seen["2.00"]["front"] is not None and seen["2.00"]["front"] >= w - SLACK, seen)
            for moment in ["before", "0.10", "0.40", "0.80", "1.20", "2.00"]:
                opened.append((f"{label} {moment}", crop(got, label, moment, number)))
            said["scenes"][label] = seen
            sv.cmd({"do": "select", "id": tab_of(n + 1)})
            time.sleep(1)

        clear = {}

        def measure(label, got, lit):
            number = got["numbers"][0]
            rest = ground_of(got, number, REST)
            side = side_of(got, number, REST)
            plate = ground_of(got, number, "before")
            stands = apart(rest, side)
            own = apart(rest, plate)
            purple = toward(plate, rest)
            clear[label] = {"rest": rest, "side": side, "plate": plate, "from side": round(stands, 4), "from plate": round(own, 4)}
            t.ok(f"{label}: the ground at rest has moved toward merge purple", purple, clear[label])
            if lit:
                plain = clear.get(lit)
                t.ok(f"{label}: the row in front stands apart from the sidebar at least as clearly as a plain row",
                     plain is not None and stands >= plain["from side"] * 0.95, (clear[label], plain))
                t.ok(f"{label}: the row in front is washed at least as clearly as a plain row",
                     plain is not None and own >= plain["from plate"] * 0.95, (clear[label], plain))
            leaving = ground_of(got, number, "left-0.02")
            t.ok(f"{label}: the ground is still on the row as it starts to leave",
                 apart(leaving, side) >= stands * 0.4, (leaving, rest, side))

        for look in ("light", "dark"):
            sv.cmd({"do": "ui", "look": look})
            time.sleep(0.5)
            if ONLY != "open":
                got = scene(f"plain-{look}", [2], ["full"])
                said.setdefault("fronts", {})[f"plain-{look}"] = fronts(f"plain-{look}", got, got["numbers"])
                measure(f"plain-{look}", got, None)
                got = scene(f"selected-{look}", [2], ["full"], before=lambda n: turn(lit=ms.url(n + 2)))
                said["fronts"][f"selected-{look}"] = fronts(f"selected-{look}", got, got["numbers"])
                measure(f"selected-{look}", got, f"plain-{look}")
                got = scene(f"stack-{look}", [6], ["full", "follow", "follow"], around=5, also=[4])
                n = got["numbers"][0] - 6
                said["fronts"][f"stack-{look}"] = fronts(f"stack-{look}", got, [n + 6, n + 5, n + 4])
                boxes = sorted((got["rows"][ms.url(n + k)] for k in (6, 5, 4)), key=lambda b: b[1])
                gaps = [round(lower[1] - (upper[1] + upper[3]), 2) for upper, lower in zip(boxes, boxes[1:])]
                t.ok(f"stack-{look}: the three rows keep the list's gap", all(2.5 <= g <= 3.5 for g in gaps), gaps)
                side = side_of(got, n + 6, REST)
                seams = [pixel(got, REST, b[0] + b[2] / 2, b[1] + b[3] + 1.5) for b in boxes[:2]]
                t.ok(f"stack-{look}: the sidebar shows between the washed rows", all(apart(s, side) < 0.02 for s in seams), (seams, side))
                frames_of = {f["name"]: {row["url"]: row for row in f["rows"]} for f in got["frames"]}
                started = [next((m for m in MOMENTS[1:] if frames_of.get(m, {}).get(ms.url(n + k), {}).get("form")), None) for k in (6, 5, 4)]
                t.ok(f"stack-{look}: the rows turn from the top down", all(s is not None for s in started)
                     and [MOMENTS.index(s) for s in started] == sorted(MOMENTS.index(s) for s in started), started)
                mid = [front_of(got, n + k, "0.40")[0] for k in (6, 5, 4)]
                t.ok(f"stack-{look}: mid-cascade the top row is further on than the bottom one",
                     None not in mid and mid[0] > mid[2], mid)
                together(f"stack-{look}", got, [n + 6, n + 5, n + 4])
            kept_scene(look)
            if ONLY != "open":
                closed_scene(look)
        sv.cmd({"do": "ui", "look": "light"})
        time.sleep(0.5)
        unseen_scene()
        t.ok("a contact sheet of the open rows", sheet(OUT / "sheet-open.png", len(KEPT) + 1, opened, width))
        if shut:
            t.ok("a contact sheet of the closed rows", sheet(OUT / "sheet-closed.png", len(SHUT) + 1, shut, width))
        if AWAYCELLS:
            t.ok("a contact sheet of the open row leaving", sheet(OUT / "sheet-away.png", len(AWAY) + 1, AWAYCELLS, width))
        if ONLY != "open":
            scene("hovered", [2], ["full"], moments=few, before=lambda n: sv.cmd({"do": "rowhover", "id": tab_of(n + 2), "on": True}))
            got = scene("three", [1, 2, 3], ["full", "quiet", "quiet"], moments=few)
            together("three", got, got["numbers"])
            turn(reduced=True)
            got = scene("reduced", [2], ["still"], moments=few)
            number = got["numbers"][0]
            rest = ground_of(got, number, REST)
            side = side_of(got, number, REST)
            t.ok("reduced: the ground is there from the first frame", apart(ground_of(got, number, "0.10"), rest) < 0.01,
                 (ground_of(got, number, "0.10"), rest))
            t.ok("reduced: the ground fades as the row leaves", apart(ground_of(got, number, "left-0.06"), side) > 0.005, (ground_of(got, number, "left-0.06"), side))
            turn(reduced=None)
            sv.cmd({"do": "space", "action": "look", **TINT})
            for look in ("light", "dark"):
                sv.cmd({"do": "ui", "look": look})
                time.sleep(0.6)
                measure(f"tinted-{look}", scene(f"tinted-{look}", [2], ["full"]), None)
                measure(f"tinted-selected-{look}", scene(f"tinted-selected-{look}", [2], ["full"], before=lambda n: turn(lit=ms.url(n + 2))), f"tinted-{look}")
            sv.cmd({"do": "space", "action": "look", **PALE})
            sv.cmd({"do": "ui", "look": "light"})
            time.sleep(0.6)
            measure("pale-light", scene("pale-light", [2], ["full"]), None)
            measure("pale-selected-light", scene("pale-selected-light", [2], ["full"], before=lambda n: turn(lit=ms.url(n + 2))), "pale-light")
            said["clear"] = clear
            ordered = [c for c in cells if c[0].startswith(("plain-", "tinted-", "selected-", "stack-", "pale-"))]
            t.ok("a contact sheet of the turn on four grounds", sheet(OUT / "sheet-turn.png", len(MOMENTS), ordered, width))
            rest = [c for c in cells if not c[0].startswith(("plain-", "tinted-", "selected-", "stack-", "pale-"))]
            t.ok("a contact sheet of the other rows", sheet(OUT / "sheet-rows.png", len(few), rest, width))
        said["width"] = width
    finally:
        sv.finish()
        (OUT / "merged-wash-shots.json").write_text(json.dumps(said, indent=1))
        shutil.rmtree(TOOLS, ignore_errors=True)
    t.done()
    return 1 if t.failed else 0


if __name__ == "__main__":
    sys.exit(main())
