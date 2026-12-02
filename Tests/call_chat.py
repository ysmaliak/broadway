#!/usr/bin/env python3
"""Meet's chat messages and other toasts show whole in the floating call, at its bottom right.

Build first (`./build.sh`), then `python3 Tests/call_chat.py [OUT] [--where out|in]`.
A fake Meet page with ten people in a two by five grid floats and raises toasts the
way Meet's markup does: cards that turn themselves visible, a message body that is
a button, a reply arrow, an empty card, and notices for someone joining. With
where=out the toasts sit beside the grid in a layer anchored to the stage, and
with where=in they sit inside the element that holds the tiles, and with where=pres
someone presents, so the float shows the shared screen alone. The probe checks
that each toast shows whole above the call bar at the float's right, at most two
at once with the newest lowest, that an empty one never shows, that long text
stops at two lines, that a line Meet cuts with its own ellipsis keeps it, that a
chip holding only a count, in a tile, in a layer over one or drawn larger than
it is laid out, is never taken for a toast, moved or clamped, that the tiles
stay inside the float, and that clicking a message or its reply arrow brings
the tab back with the chat open. Pictures go to OUT (default .context/call-chat).
"""
import json
import os
import subprocess
import sys
import time
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402
import visual_diff as vd  # noqa: E402

sv.use("page-call-chat")
t = sv.T()

NAMES = ["Sam Rowe", "Pia Sorensen", "Tomas Ferro", "Hana Ito", "Gil Navarro", "Ivo Brandt", "Jun Mercer", "Kit Moreau",
         "Lou Baxter", "Nadia Brooks"]
COLOURS = ["#1e8e3e", "#a142f4", "#e37400", "#1a73e8", "#d93025", "#12b5cb", "#f538a0", "#5f6368", "#188038", "#9334e6"]

PAGE = r"""<!doctype html><title>Garden sync - Meet</title><style>
html, body { margin: 0; height: 100%; background: #202124; color: #e8eaed; font: 14px system-ui; overflow: hidden; }
.app { position: absolute; inset: 0; display: flex; flex-direction: column; }
header { height: 48px; flex: none; display: flex; align-items: center; padding: 0 16px; }
.middle { flex: 1; display: flex; min-height: 0; }
.stage { flex: 1; position: relative; min-width: 0; }
.main { position: relative; }
.grid { position: relative; }
.wrap { position: absolute; }
.tile { position: absolute; inset: 0; border-radius: 10px; overflow: hidden; background: #3c4043; display: flex; align-items: center; justify-content: center; }
.tile video { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; }
.face { width: 30%; aspect-ratio: 1; border-radius: 50%; display: flex; align-items: center; justify-content: center; font-size: 28px; color: #fff; }
.name { position: absolute; left: 10px; bottom: 8px; font-weight: 500; text-shadow: 0 1px 2px #000; }
aside { width: 300px; flex: none; background: #fff; color: #202124; border-radius: 8px; margin: 8px; padding: 12px; display: none; }
aside.open { display: block; }
.bar { height: 80px; flex: none; display: flex; align-items: center; justify-content: center; gap: 10px; }
.bar button { border: 0; border-radius: 20px; background: #3c4043; color: #e8eaed; height: 40px; min-width: 40px; }
.bar .leave { background: #ea4335; width: 56px; }
.toasts { position: absolute; right: 16px; bottom: 16px; width: 360px; display: flex; flex-direction: column; gap: 8px; transform: translateX(0); overflow: hidden; }
.card { visibility: hidden; display: flex; align-items: flex-start; gap: 12px; padding: 12px 8px 12px 16px;
  background: #303134; border-radius: 8px; box-shadow: 0 1px 3px #0008; min-height: 40px; }
.card.open { visibility: visible; }
.avatar { width: 32px; height: 32px; border-radius: 16px; flex: none; display: flex; align-items: center; justify-content: center; color: #fff; font-weight: 600; }
.body { flex: 1; min-width: 0; cursor: pointer; }
.who { font-weight: 600; }
.reply { border: 0; background: transparent; color: #e8eaed; width: 32px; height: 32px; border-radius: 16px; flex: none; }
.gs { font-family: 'Google Symbols', 'Material Symbols Outlined', monospace; font-style: normal; }
.notices { position: absolute; left: 16px; bottom: 16px; display: flex; flex-direction: column; gap: 8px; }
.pill { visibility: hidden; background: #e8eaed; color: #202124; padding: 10px 16px; border-radius: 20px; min-width: 200px; min-height: 18px; }
.pill.open { visibility: visible; }
.pill.one { width: 300px; height: 38px; box-sizing: border-box; }
.pill.one .line { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.chip { position: absolute; left: 8px; top: 8px; display: flex; align-items: center; gap: 6px; height: 32px; padding: 0 12px; box-sizing: border-box;
  border-radius: 16px; background: rgba(60,64,67,.85); color: #fff; font-weight: 600; width: max-content; }
.chip .count { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.chip.tally { min-width: 140px; }
.chip.grown { min-width: 140px; transform: scale(1.25); transform-origin: 0 0; }
.aside { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
.marks { position: absolute; left: 0; top: 0; width: 0; height: 0; }
.raised { position: absolute; box-shadow: 0 0 0 0 transparent; }
.captions { position: absolute; left: 20%; right: 20%; bottom: 24px; background: #000c; padding: 8px; border-radius: 6px; }
</style>
<div class=app>
  <header role=banner><span>Garden sync</span></header>
  <div class=middle>
    <div class=stage><div class=main><div class=grid></div></div>
      <div class=captions role=region aria-label="Captions">Sam Rowe: the beds by the fence</div></div>
    <aside aria-label="In-call messages">Messages<div class=log></div><input aria-label="Send a message"></aside>
  </div>
  <div class=bar>
    <button aria-label="Turn off microphone" data-is-muted=false>m</button>
    <button aria-label="Turn off camera" data-is-muted=false>c</button>
    <button aria-label="Chat with everyone" aria-pressed=false onclick="chat(this.getAttribute('aria-pressed') !== 'true')">&#9993;</button>
    <button class=leave aria-label="Leave call" onclick="end()">x</button>
  </div>
</div>
<script>
const Q = new URLSearchParams(location.search);
const WHERE = Q.get('where') || 'out', N = 10, COLS = 5, PRES = Q.get('pres') === '1';
const NAMES = __NAMES__, COLOURS = __COLOURS__;
const grid = document.querySelector('.grid'), main = document.querySelector('.main'), stage = document.querySelector('.stage');
for (let i = 0; i < N; i++) {
  const wrap = document.createElement('div'); wrap.className = 'wrap';
  const face = i === 0 ? '<video id=me autoplay muted playsinline></video>' : '<div class=face style="background:' + COLOURS[i] + '">' + NAMES[i][0] + '</div>';
  wrap.innerHTML = '<div class=tile data-participant-id="spaces/garden/devices/' + (i + 1) + '">' + face + '<span class=name>' + NAMES[i] + '</span></div>';
  grid.appendChild(wrap);
}
if (PRES) {
  const wrap = document.createElement('div'); wrap.className = 'wrap';
  wrap.innerHTML = '<div class=tile data-participant-id="spaces/garden/devices/presentation"><video id=shared autoplay muted playsinline></video>'
    + '<span class=name>Sam Rowe (Presentation)</span></div>';
  grid.prepend(wrap);
  const c = document.createElement('canvas'); c.width = 1920; c.height = 1080;
  const g = c.getContext('2d');
  let tick = 0;
  const paint = () => { g.fillStyle = '#f4f1ea'; g.fillRect(0, 0, 1920, 1080); g.fillStyle = '#1e8e3e'; g.fillRect(160, 160, 900, 500);
    g.fillStyle = '#202124'; g.font = '600 72px system-ui'; g.fillText('Garden plan ' + tick++, 160, 860); };
  paint(); setInterval(paint, 400);
  const v = document.getElementById('shared'); v.srcObject = c.captureStream(5); v.play().catch(() => {});
}
const toasts = document.createElement('div'); toasts.className = 'toasts';
const notices = document.createElement('div'); notices.className = 'notices'; notices.setAttribute('aria-live', 'polite');
(WHERE === 'in' ? grid : main).append(toasts, notices);
function lay() {
  const W = stage.clientWidth, H = stage.clientHeight, gap = 8, rows = Math.ceil(N / COLS);
  if (PRES) {
    const wraps = [...grid.querySelectorAll('.wrap')], rest = wraps.length - 1, sw = (W - gap * (rest + 1)) / rest, sh = sw * 9 / 16;
    grid.style.height = H + 'px';
    wraps[0].style.cssText = 'left:' + gap + 'px;top:' + gap + 'px;width:' + (W - 2 * gap) + 'px;height:' + (H - sh - 3 * gap) + 'px';
    wraps.slice(1).forEach((el, i) => { el.style.cssText = 'left:' + (gap + i * (sw + gap)) + 'px;top:' + (H - sh - gap) + 'px;width:' + sw + 'px;height:' + sh + 'px'; });
    return;
  }
  const w = Math.min((W - gap * (COLS + 1)) / COLS, ((H - gap * (rows + 1)) / rows) * 16 / 9), h = w * 9 / 16;
  const left = (W - (COLS * w + (COLS - 1) * gap)) / 2, top = (H - (rows * h + (rows - 1) * gap)) / 2;
  grid.style.height = H + 'px';
  [...grid.querySelectorAll('.wrap')].forEach((el, i) => {
    el.style.cssText = 'left:' + (left + (i % COLS) * (w + gap)) + 'px;top:' + (top + Math.floor(i / COLS) * (h + gap)) + 'px;width:' + w + 'px;height:' + h + 'px';
  });
}
lay();
addEventListener('resize', () => setTimeout(lay, 120));
window.state = 'starting';
navigator.mediaDevices.getUserMedia({video: true, audio: true}).then(s => {
  window.stream = s; window.state = 'started'; document.getElementById('me').srcObject = s;
}).catch(e => { window.state = 'error ' + e.name; });
window.end = () => { stream.getTracks().forEach(x => x.stop()); };
window.opened = 0; window.replied = 0;
window.chat = on => {
  document.querySelector('aside').classList.toggle('open', on);
  document.querySelector('[aria-label="Chat with everyone"]').setAttribute('aria-pressed', on ? 'true' : 'false');
};
let seq = 0;
function raise(el, life) {
  el.dataset.seq = ++seq;
  setTimeout(() => el.classList.add('open'), 50);
  if (life) setTimeout(() => window.dismiss(el.dataset.seq), life);
  return seq;
}
window.say = (who, text, dead, life) => {
  const c = document.createElement('div'); c.className = 'card';
  const i = Math.max(0, NAMES.indexOf(who));
  c.innerHTML = '<div class=avatar style="background:' + COLOURS[i] + '">' + who[0] + '</div><div class=body role=button tabindex=0>'
    + '<div class=who>' + who + '</div><div class=said>' + text + '</div></div><button class=reply aria-label="Reply"><i class=gs>reply</i></button>';
  if (!dead) {
    c.querySelector('.body').addEventListener('click', () => { window.opened++; chat(true); });
    c.querySelector('.reply').addEventListener('click', () => { window.replied++; chat(true); document.querySelector('aside input').focus(); });
  }
  toasts.prepend(c);
  return raise(c, life);
};
window.shell = () => { const c = document.createElement('div'); c.className = 'card empty'; toasts.prepend(c); return raise(c); };
window.notice = (text, life) => {
  const p = document.createElement('div'); p.className = 'pill'; p.textContent = text; notices.appendChild(p); return raise(p, life);
};
window.oneLine = text => {
  const p = document.createElement('div'); p.className = 'pill one';
  const line = document.createElement('div'); line.className = 'line'; line.textContent = text; p.appendChild(line);
  notices.appendChild(p); return raise(p);
};
window.lineOf = n => {
  const el = document.querySelector('[data-seq="' + n + '"] .line'); if (!el) return JSON.stringify({gone: true});
  const s = getComputedStyle(el);
  return JSON.stringify({clamp: el.hasAttribute('data-broadway-tiles-clamp'), ws: s.whiteSpace, cut: el.scrollWidth > el.clientWidth + 1,
    lines: el.offsetHeight / (parseFloat(s.lineHeight) || parseFloat(s.fontSize) * 1.2), pill: el.parentElement.offsetHeight}); };
window.chips = () => {
  const tile = document.querySelectorAll('.tile')[6], wrap = tile.parentElement;
  const make = kind => { const c = document.createElement('div'); c.className = 'chip ' + kind;
    c.innerHTML = '<i class=gs>back_hand</i><span class=count>1</span><span class=aside>Sam Rowe raised a hand</span>'; return c; };
  tile.appendChild(make('own'));
  const marks = document.createElement('div'); marks.className = 'marks';
  const layer = document.createElement('div'); layer.className = 'raised';
  layer.style.cssText = 'left:' + wrap.offsetLeft + 'px;top:' + wrap.offsetTop + 'px;width:' + wrap.offsetWidth + 'px;height:' + wrap.offsetHeight + 'px';
  layer.appendChild(make('over'));
  const tally = make('tally'); tally.style.left = (wrap.offsetLeft + 8) + 'px'; tally.style.top = (wrap.offsetTop + 48) + 'px';
  const grown = make('grown'); grown.style.left = (wrap.offsetLeft + 8) + 'px'; grown.style.top = (wrap.offsetTop + 92) + 'px';
  marks.append(layer, tally, grown);
  (WHERE === 'in' ? grid : main).appendChild(marks);
  window.before = chipBoxes();
  return 1;
};
window.chipBoxes = () => JSON.stringify([...document.querySelectorAll('.chip')].map(c => { const n = c.querySelector('.count');
  return {kind: c.className, pos: getComputedStyle(c).position, x: c.offsetLeft, y: c.offsetTop, w: c.offsetWidth, h: c.offsetHeight,
    note: !!c.closest('[data-broadway-tiles-note]'), clamp: !!c.querySelector('[data-broadway-tiles-clamp]'), ws: getComputedStyle(n).whiteSpace,
    cut: n.scrollWidth > n.clientWidth + 1}; }));
window.unchip = () => { document.querySelectorAll('.chip, .marks').forEach(el => el.remove()); return 1; };
window.dismiss = n => {
  const el = document.querySelector('[data-seq="' + n + '"]'); if (!el) return 0;
  el.classList.remove('open'); setTimeout(() => el.remove(), 250); return 1;
};
window.look = n => {
  const el = document.querySelector('[data-seq="' + n + '"]');
  if (!el) return JSON.stringify({gone: true});
  const r = el.getBoundingClientRect(), css = getComputedStyle(el);
  const shown = css.visibility === 'visible' && r.width > 0 && !el.hasAttribute('data-broadway-tiles-over') && +css.opacity > 0.05;
  const part = sel => { const p = el.querySelector(sel); if (!p) return null; const q = p.getBoundingClientRect(), s = getComputedStyle(p);
    return {shown: s.visibility === 'visible' && q.width > 0 && q.height > 0, inside: q.left >= r.left - 1 && q.right <= r.right + 1 && q.top >= r.top - 1 && q.bottom <= r.bottom + 1,
      h: p.offsetHeight, line: parseFloat(s.lineHeight) || parseFloat(s.fontSize) * 1.2, clamp: s.webkitLineClamp, cut: p.scrollHeight > p.clientHeight + 1}; };
  return JSON.stringify({shown, x: r.left, y: r.top, w: r.width, h: r.height, right: innerWidth - r.right, bottom: innerHeight - r.bottom,
    lw: el.offsetWidth, note: el.getAttribute('data-broadway-tiles-note'), avatar: part('.avatar'), who: part('.who'), said: part('.said'), reply: part('.reply'),
    W: innerWidth, H: innerHeight});
};
window.tiles = () => JSON.stringify([...document.querySelectorAll('.tile')].map(el => { const r = el.getBoundingClientRect(); return [r.left, r.top, r.right, r.bottom]; }));
window.seen = sel => { const el = document.querySelector(sel); if (!el) return 'missing';
  return getComputedStyle(el).visibility === 'visible' && el.getClientRects().length > 0 ? 'shown' : 'hidden'; };
window.chatOpen = () => document.querySelector('aside').classList.contains('open');
</script>"""
PAGE = PAGE.replace("__NAMES__", json.dumps(NAMES)).replace("__COLOURS__", json.dumps(COLOURS))
ONE = "Sam Rowe raised a hand and is waiting to speak about the seed trays for Saturday morning before the beans go in"
LONG = ("Could someone bring the spare trowels and the seed trays to the garden on Saturday morning, and also check "
        "whether the water butt by the shed still leaks before we plant the beans along the fence")


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        name = urlparse(self.path).path.strip("/")
        html = PAGE if name == "meet" else "<!doctype html><title>idle</title><p>idle</p>"
        body = html.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


sv.srv.RequestHandlerClass = H


def call(action="state", *values):
    return sv.cmd({"do": "call", "action": action, "values": list(values)})


def notes():
    try:
        return call("notes")
    except RuntimeError as error:
        print("  ", str(error)[-200:])
        return {"notes": [], "chats": []}


def until(check, within=6):
    end = time.time() + within
    while time.time() < end:
        try:
            if check():
                return True
        except Exception:
            pass
        time.sleep(0.2)
    return check()


def launch_shown():
    if os.path.exists(sv.SOCK):
        os.remove(sv.SOCK)
    before = sv.running()
    subprocess.run(["open", "-n", "-g", "--env", f"SEARCH_PROBE={sv.W}", "--env", "SEARCH_SHOWN=1", sv.APP], check=True)
    for _ in range(200):
        if os.path.exists(sv.SOCK):
            break
        time.sleep(0.1)
    time.sleep(2)
    sv.started.update(sv.running() - before)


BLIND = []


def shoot(path):
    path = Path(path)
    path.unlink(missing_ok=True)
    if not BLIND:
        shot = vd.tool("shot", "WindowShot.swift")
        pid = next(iter(sv.holding() & sv.running()))
        number = call("show")["window"]
        time.sleep(0.8)
        ran = subprocess.run([str(shot), str(pid), str(number), str(path)], capture_output=True, text=True)
        call("hide")
        if path.exists():
            print("   picture", path)
            return True
        BLIND.append(True)
        print("   note  the screen cannot be recorded now, so the call's page is drawn off the screen, without the window's keys and edge")
    drawn = path.with_name(path.stem + "-drawn.png")
    drawn.unlink(missing_ok=True)
    try:
        call("draw", str(drawn.resolve()))
    except RuntimeError as error:
        print("  ", str(error)[-300:])
    if drawn.exists():
        print("   picture", drawn)
    return drawn.exists()


def sev(page, js):
    return sv.cmd({"do": "eval", "id": page, "js": js, "world": "search"}).get("value")


def look(meet, n):
    return json.loads(sv.ev(meet, f"look({n})"))


def float_it(idle, meet):
    sv.cmd({"do": "select", "id": idle})
    return until(lambda: call()["showing"] and call()["inPanel"], within=8)


def settled(meet, n, state, wide):
    def good():
        box = look(meet, n)
        k = box["W"] / state["width"]
        return box["shown"] and abs(box["right"] - 8 * k) <= 1.5 * k and abs(box["bottom"] - 58 * k) <= 1.5 * k and abs(box["w"] / k - wide) <= 1.5
    until(good, within=4)
    return look(meet, n)


def placed(name, box, state, wide):
    k = box["W"] / state["width"]
    t.ok(f"{name} sits at the float's right margin", abs(box["right"] - 8 * k) <= 1.5 * k, (box["right"] / k, box))
    t.ok(f"{name} sits just above the call bar", abs(box["bottom"] - 58 * k) <= 1.5 * k, (box["bottom"] / k, box))
    t.ok(f"{name} stays inside the float", box["y"] >= 8 * k - 1 and box["x"] >= 8 * k - 1, (box["x"] / k, box["y"] / k))
    t.ok(f"{name} is {wide:g} points wide", abs(box["w"] / k - wide) <= 1.5, box["w"] / k)


def press(state, x, y):
    for phase in ("down", "up"):
        sv.cmd({"do": "ui", "windowPointer": [x, y], "pointerPhase": phase, "pointerWindow": state["window"]})


def chips(meet, tag, out, where):
    before = json.loads(sv.ev(meet, "window.before"))
    now = json.loads(sv.ev(meet, "chipBoxes()"))
    for was, chip in zip(before, now):
        name = f"{tag}: a count chip ({chip['kind']})"
        t.ok(f"{name} is not taken for a toast", not chip["note"], chip)
        same = chip["pos"] == was["pos"] and all(abs(chip[k] - was[k]) <= 4 for k in ("x", "y"))
        t.ok(f"{name} stays where Meet put it", same, (was, chip))
        t.ok(f"{name} keeps its one line, not clamped", not chip["clamp"] and chip["ws"] == "nowrap" and not chip["cut"], chip)
    t.ok(f"{tag}: the count chip inside a tile shows", sv.ev(meet, "seen('.chip.own')") == "shown", sv.ev(meet, "seen('.chip.own')"))
    t.ok(f"{tag}: shot with count chips", shoot(out / f"{where}-chips.png"))
    sv.ev(meet, "unchip()")


def round_trip(where, out, idle, meet):
    tag = f"where={where}"
    sv.ev(meet, "chat(false), 1")
    sv.ev(meet, "chips()")
    t.ok(f"{tag}: the call floats", float_it(idle, meet), call())
    time.sleep(1.2)
    state = call()
    chips(meet, tag, out, where)
    k = lambda box: box["W"] / state["width"]
    first = sv.ev(meet, "say('Sam Rowe', 'Is the plan for the beds ready?')")
    t.ok(f"{tag}: a message shows in the float", until(lambda: look(meet, first)["shown"]), look(meet, first))
    box = settled(meet, first, state, 324)
    whole = all(box[p] and box[p]["shown"] and box[p]["inside"] for p in ("avatar", "who", "said", "reply"))
    t.ok(f"{tag}: the message is whole: avatar, name, text and reply arrow", whole, box)
    placed(f"{tag}: the message", box, state, 324)
    rules = [sev(meet, "(window.__broadwayCallFitNow(), document.getElementById('broadway-call-notes').textContent)") for _ in range(4)]
    t.ok(f"{tag}: placing settles, so the toast's rule stops changing", rules[1] == rules[2] == rules[3] and rules[3], rules)
    empty = sv.ev(meet, "shell()")
    time.sleep(0.8)
    t.ok(f"{tag}: an empty card never shows", not look(meet, empty)["shown"], look(meet, empty))
    long = sv.ev(meet, f"say('Pia Sorensen', {json.dumps(LONG)})")
    t.ok(f"{tag}: a long message shows", until(lambda: look(meet, long)["shown"]), look(meet, long))
    box = settled(meet, long, state, 324)
    said = box["said"] or {}
    lines = said.get("h", 0) / max(said.get("line", 1), 1)
    t.ok(f"{tag}: its text stops at two lines with an ellipsis", said.get("clamp") == "2" and said.get("cut") and 1.5 < lines <= 2.1, said)
    placed(f"{tag}: the newest message", box, state, 324)
    older = look(meet, first)
    t.ok(f"{tag}: the older message sits above the newest", older["shown"] and older["y"] + older["h"] <= box["y"] + 1, (older, box))
    third = sv.ev(meet, "say('Tomas Ferro', 'On my way')")
    t.ok(f"{tag}: a third message shows", until(lambda: look(meet, third)["shown"]), look(meet, third))
    time.sleep(0.6)
    shown = [n for n in (first, long, third) if look(meet, n)["shown"]]
    t.ok(f"{tag}: at most two show, the newest two", shown == [long, third], shown)
    t.ok(f"{tag}: the newest is lowest", look(meet, third)["y"] > look(meet, long)["y"], (look(meet, third)["y"], look(meet, long)["y"]))
    t.ok(f"{tag}: shot with messages", shoot(out / f"{where}-messages.png"))
    sv.ev(meet, f"dismiss({third})")
    t.ok(f"{tag}: a message Meet takes away leaves the float", until(lambda: look(meet, third).get("gone") or not look(meet, third)["shown"]), look(meet, third))
    t.ok(f"{tag}: the one before it comes back", until(lambda: look(meet, first)["shown"] and look(meet, long)["shown"]), (look(meet, first), look(meet, long)))
    for n in (first, long):
        sv.ev(meet, f"dismiss({n})")
    joined = sv.ev(meet, "notice('Hana Ito joined')")
    t.ok(f"{tag}: someone joining shows", until(lambda: look(meet, joined)["shown"]), look(meet, joined))
    box = settled(meet, joined, state, look(meet, joined)["w"] / (look(meet, joined)["W"] / state["width"]))
    k1 = box["W"] / state["width"]
    t.ok(f"{tag}: the notice sits at the same place", abs(box["right"] - 8 * k1) <= 1.5 * k1 and abs(box["bottom"] - 58 * k1) <= 1.5 * k1, box)
    blank = sv.ev(meet, "notice('')")
    time.sleep(0.8)
    t.ok(f"{tag}: an empty notice never shows", not look(meet, blank)["shown"], look(meet, blank))
    t.ok(f"{tag}: the captions stay hidden", sv.ev(meet, "seen('.captions')") == "hidden", sv.ev(meet, "seen('.captions')"))
    sv.ev(meet, f"dismiss({joined})")
    sv.ev(meet, f"dismiss({blank})")
    time.sleep(0.4)
    hand = sv.ev(meet, f"oneLine({json.dumps(ONE)})")
    t.ok(f"{tag}: a notice Meet cuts to one line shows", until(lambda: look(meet, hand)["shown"]), look(meet, hand))
    time.sleep(0.8)
    line = json.loads(sv.ev(meet, f"lineOf({hand})"))
    t.ok(f"{tag}: it keeps Meet's one line and Meet's own ellipsis",
         not line["clamp"] and line["ws"] == "nowrap" and line["cut"] and line["lines"] <= 1.3 and line["pill"] <= 38, line)
    t.ok(f"{tag}: shot with a one-line notice", shoot(out / f"{where}-one-line.png"))
    sv.ev(meet, f"dismiss({hand})")

    for wide in (state["width"], 520, state["largest"]):
        call("size", str(wide))
        until(lambda: abs(call()["width"] - wide) < 1, within=4)
        time.sleep(1.5)
        size = call()
        edges = json.loads(sv.ev(meet, "tiles()"))
        kk = sv.ev(meet, "innerWidth") / size["width"]
        inside = all(l >= 8 * kk - 1 and r <= sv.ev(meet, "innerWidth") - 8 * kk + 1 for l, _, r, _ in edges)
        t.ok(f"{tag}: at {size['width']:g} wide every tile is inside the float's sides", inside,
             (min(e[0] for e in edges) / kk, (sv.ev(meet, "innerWidth") - max(e[2] for e in edges)) / kk))
        n = sv.ev(meet, "say('Gil Navarro', 'The gate code changed, ask me for the new one')")
        placed(f"{tag}: at {size['width']:g} wide a message", settled(meet, n, size, min(size["width"] - 16, 360)), size, min(size["width"] - 16, 360))
        t.ok(f"{tag}: shot at {size['width']:g} wide", shoot(out / f"{where}-{int(size['width'])}.png"))
        sv.ev(meet, f"dismiss({n})")
        time.sleep(0.4)
    call("edge")
    until(lambda: abs(call()["width"] - 340) < 1, within=4)
    time.sleep(1)

    n = sv.ev(meet, "say('Sam Rowe', 'Shall we start with the herbs?')")
    until(lambda: look(meet, n)["shown"])
    time.sleep(0.8)
    found = notes()
    t.ok(f"{tag}: the float knows where the message is", len(found["notes"]) == 1 and found["chats"] == [True], found.get("notes"))
    if found["notes"]:
        x, y, w, h = found["notes"][-1]
        box = look(meet, n)
        kz = found["zoom"]
        t.ok(f"{tag}: and that is where the page draws it", abs(x - box["x"] * kz) <= 1 and abs(y - box["y"] * kz) <= 1, (found["notes"], box))
        press(found, x + w * 0.4, y + h / 2)
    t.ok(f"{tag}: clicking the message brings the tab back", until(lambda: not call()["showing"]), call())
    t.ok(f"{tag}: with Meet's chat open", until(lambda: sv.ev(meet, "chatOpen()") is True) and sv.ev(meet, "window.opened") == 1,
         (sv.ev(meet, "chatOpen()"), sv.ev(meet, "window.opened")))
    t.ok(f"{tag}: and no marks are left", sv.ev(meet, "document.querySelectorAll('[data-broadway-tiles-note],[data-broadway-tiles-lift],#broadway-call-notes').length") == 0)

    sv.ev(meet, "chat(false), 1")
    float_it(idle, meet)
    time.sleep(1.2)
    n = sv.ev(meet, "say('Pia Sorensen', 'Seeds are in the shed')")
    until(lambda: look(meet, n)["shown"])
    time.sleep(0.8)
    found = notes()
    box = look(meet, n)
    if found["notes"] and box.get("reply"):
        kz = found["zoom"]
        reply = json.loads(sv.ev(meet, f"(() => {{ const r = document.querySelector('[data-seq=\"{n}\"] .reply').getBoundingClientRect(); return JSON.stringify([r.left + r.width / 2, r.top + r.height / 2]); }})()"))
        press(found, reply[0] * kz, reply[1] * kz)
    t.ok(f"{tag}: clicking the reply arrow brings the tab back", until(lambda: not call()["showing"]), call())
    t.ok(f"{tag}: with Meet's chat open for a reply", until(lambda: sv.ev(meet, "chatOpen()") is True) and sv.ev(meet, "window.replied") == 1,
         (sv.ev(meet, "chatOpen()"), sv.ev(meet, "window.replied")))

    sv.ev(meet, "chat(false), 1")
    float_it(idle, meet)
    time.sleep(1.2)
    n = sv.ev(meet, "say('Tomas Ferro', 'Running late', true)")
    until(lambda: look(meet, n)["shown"])
    time.sleep(0.8)
    found = notes()
    if found["notes"]:
        x, y, w, h = found["notes"][-1]
        press(found, x + w * 0.4, y + h / 2)
    t.ok(f"{tag}: a message whose click Meet ignores still brings the tab back", until(lambda: not call()["showing"]), call())
    t.ok(f"{tag}: and opens Meet's chat", until(lambda: sv.ev(meet, "chatOpen()") is True, within=4), sv.ev(meet, "chatOpen()"))
    sv.ev(meet, "chat(false), 1")


def presenting(out, idle, meet):
    tag = "presenting"
    t.ok(f"{tag}: the call floats", float_it(idle, meet), call())
    shown = until(lambda: sv.ev(meet, "document.documentElement.getAttribute('data-broadway-tiles')") == "screen", within=10)
    t.ok(f"{tag}: the float shows the shared screen alone", shown, sv.ev(meet, "document.documentElement.getAttribute('data-broadway-tiles')"))
    state = call()
    n = sv.ev(meet, "say('Pia Sorensen', 'Can you zoom in on the beds?')")
    t.ok(f"{tag}: a message shows over the shared screen", until(lambda: look(meet, n)["shown"]), look(meet, n))
    box = settled(meet, n, state, 324)
    whole = all(box[p] and box[p]["shown"] and box[p]["inside"] for p in ("avatar", "who", "said", "reply"))
    t.ok(f"{tag}: the message is whole", whole, box)
    placed(f"{tag}: the message", box, state, 324)
    empty = sv.ev(meet, "shell()")
    time.sleep(1.2)
    t.ok(f"{tag}: an empty card never shows", not look(meet, empty)["shown"], look(meet, empty))
    t.ok(f"{tag}: the people's tiles stay hidden", sv.ev(meet, "seen('[data-participant-id=\"spaces/garden/devices/2\"]')") == "hidden")
    t.ok(f"{tag}: shot", shoot(out / "presenting.png"))
    call("return")
    t.ok(f"{tag}: going back lands it", until(lambda: not call()["showing"]), call())
    t.ok(f"{tag}: and no marks are left", sv.ev(meet, "document.querySelectorAll('[data-broadway-tiles-note],[data-broadway-tiles-lift],#broadway-call-notes').length") == 0)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    out = Path(args[0] if args else ".context/call-chat")
    out.mkdir(parents=True, exist_ok=True)
    wheres = ["out", "in", "pres"]
    if "--where" in sys.argv:
        wheres = [sys.argv[sys.argv.index("--where") + 1]]
    sv.setup()
    for kind in (0, 1, 2):
        subprocess.run(["defaults", "write", sv.SUITE, f"capture.{sv.BASE}|{kind}", "-bool", "true"])
    launch_shown()
    try:
        idle = sv.page("idle")
        for where in wheres:
            meet = sv.page("meet?where=out&pres=1" if where == "pres" else f"meet?where={where}")
            sv.cmd({"do": "select", "id": meet})
            t.ok(f"where={where}: the call starts", until(lambda: sv.ev(meet, "window.state") == "started"), sv.ev(meet, "window.state"))
            if where == "pres":
                presenting(out, idle, meet)
            else:
                round_trip(where, out, idle, meet)
            sv.cmd({"do": "select", "id": meet})
            sv.ev(meet, "end(), 1")
            time.sleep(2)
    finally:
        sv.quit()
        sv.finish()
    t.done()
    sys.exit(1 if t.failed else 0)


main()
