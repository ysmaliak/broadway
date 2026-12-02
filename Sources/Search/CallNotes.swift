import CoreGraphics
import Foundation

enum CallNotes {
    static let scale: Double = 0.8
    static let widest: Double = 360
    static let gap: Double = 6
    static let most = 2

    static let marks = ["data-broadway-tiles-note", "data-broadway-tiles-lift", "data-broadway-tiles-clamp", "data-broadway-tiles-over"]

    static let style = """
    [data-broadway-tiles-lift] { transform: none !important; filter: none !important; backdrop-filter: none !important; \
    perspective: none !important; contain: none !important; will-change: auto !important; clip-path: none !important; \
    mask: none !important; content-visibility: visible !important; background: transparent !important; box-shadow: none !important; \
    border-color: transparent !important; z-index: auto !important; isolation: auto !important; }
    [data-broadway-tiles-lift=out] { position: static !important; }
    [data-broadway-tiles-path] > [data-broadway-tiles-lift], html[data-broadway-tiles=screen] [data-broadway-tiles-path] > [data-broadway-tiles-lift] \
    { visibility: visible !important; }
    [data-broadway-tiles-lift] > :not([data-broadway-tiles-lift]):not([data-broadway-tiles-note]), \
    [data-broadway-tiles-lift] > :not([data-broadway-tiles-lift]):not([data-broadway-tiles-note]) * { visibility: hidden !important; }
    [data-broadway-tiles-note][data-broadway-tiles-over] { clip-path: inset(50%) !important; }
    [data-broadway-tiles-note] [data-broadway-tiles-clamp] { display: -webkit-box !important; -webkit-box-orient: vertical !important; \
    -webkit-line-clamp: 2 !important; overflow: hidden !important; white-space: normal !important; text-overflow: ellipsis !important; \
    overflow-wrap: anywhere !important; max-height: none !important; height: auto !important; }
    """

    static let finding = """
    function notes() {
      var room = window.__broadwayCallRoom, z = window.__broadwayCallZoom || 1;
      if (!room || !document.body) return;
      var state = window.__broadwayCallNotes;
      if (!state) state = window.__broadwayCallNotes = { seq: 0, list: [], fresh: new Set(), swept: 0, watch: null, lifts: '', boxes: [] };
      if (!state.watch) {
        state.watch = new MutationObserver(function (records) {
          records.forEach(function (m) {
            if (m.type === 'childList') [].forEach.call(m.addedNodes, function (n) { if (n.nodeType === 1) state.fresh.add(n); });
            else state.fresh.add(m.target);
          });
        });
        state.watch.observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style', 'hidden', 'aria-hidden'] });
      }
      var anchors = \(anchorList);
      var skip = '[role=dialog],[role=alertdialog],[role=menu],[role=listbox],[role=tooltip],[role=toolbar],[role=log],[aria-modal=true],[aria-label*=caption i]';
      var grid = document.querySelector('[data-broadway-tiles-grid]');
      var folks = grid ? find(grid) : [];
      var people = folks.map(function (p) { return [p.offsetWidth, p.offsetHeight]; });
      function holdsPerson(at) {
        for (var i = 0; i < folks.length; i++) if (at === folks[i] || at.contains(folks[i]) || folks[i].contains(at)) return true;
        return false;
      }
      function inTile(el) {
        for (var at = el; at && !edge(at); at = at.parentElement) if (holdsPerson(at)) return true;
        return false;
      }
      function tileSized(el) {
        var w = el.offsetWidth, h = el.offsetHeight;
        return people.some(function (p) { return Math.abs(p[0] - w) <= Math.max(2, p[0] * 0.03) && Math.abs(p[1] - h) <= Math.max(2, p[1] * 0.03); });
      }
      function edge(el) {
        return !el || el === document.body || el === document.documentElement || el.hasAttribute('data-broadway-tiles-path')
          || el.hasAttribute('data-broadway-tiles-grid') || el.hasAttribute('data-broadway-tiles-screen');
      }
      function opacity(color) {
        if (!color || /transparent/.test(color)) return 0;
        var slash = /\\/\\s*([\\d.]+)(%?)\\s*\\)/.exec(color);
        if (slash) return parseFloat(slash[1]) / (slash[2] ? 100 : 1);
        var m = /rgba?\\(([^)]+)\\)/.exec(color);
        if (m) {
          var parts = m[1].split(/[\\s,]+/).filter(Boolean);
          return parts.length > 3 ? parseFloat(parts[3]) : 1;
        }
        return /\\w\\(/.test(color) ? 1 : 0;
      }
      function shadowed(shadow) {
        if (!shadow || shadow === 'none') return false;
        return shadow.split(/,(?![^(]*\\))/).some(function (one) {
          var sizes = (one.replace(/rgba?\\([^)]*\\)/g, '').match(/-?[\\d.]+px/g) || []).map(parseFloat);
          return opacity(one) > 0.05 && sizes.some(function (n) { return Math.abs(n) > 0.5; });
        });
      }
      function painted(css) {
        return opacity(css.backgroundColor) > 0.5 || (css.backgroundImage || 'none') !== 'none' || shadowed(css.boxShadow);
      }
      function sized(el) {
        var w = el.offsetWidth, h = el.offsetHeight;
        return w >= 120 && w <= 720 && h >= 24 && h <= innerHeight * 2;
      }
      function holdsAnchor(el) {
        for (var i = 0; i < anchors.length; i++) if (el.querySelector(anchors[i])) return true;
        return false;
      }
      function card(el) {
        if (edge(el) || !sized(el) || /^(BUTTON|A|INPUT|SELECT|TEXTAREA)$/.test(el.tagName)) return false;
        if (el.closest('[data-participant-id],[data-broadway-tiles-screen]') || el.closest(skip)) return false;
        if (el.querySelector('video,canvas,input,textarea,[contenteditable],[data-participant-id],[data-broadway-tiles-grid],[data-broadway-tiles-screen]')
          || holdsAnchor(el)) return false;
        if (inTile(el)) return false;
        if (grid && grid.contains(el) && ((el.parentElement && el.parentElement.querySelector('[data-participant-id]')) || tileSized(el))) return false;
        var css = getComputedStyle(el);
        if (css.display === 'none' || !painted(css)) return false;
        var floats = false;
        for (var at = el, n = 0; at && !edge(at); at = at.parentElement, n++) {
          var c = at === el ? css : getComputedStyle(at);
          if (n < 8 && (/fixed|absolute|sticky/.test(c.position) || at.hasAttribute('data-broadway-tiles-lift'))) floats = true;
          if (/auto|scroll/.test(c.overflowY) && at.scrollHeight > at.clientHeight + 1) return false;
        }
        return floats && !counted(words(el, true));
      }
      function tucked(p, c) {
        for (var at = p; at && at !== c.parentElement; at = at.parentElement) {
          var s = getComputedStyle(at);
          if (/hidden|clip/.test(s.overflowX + s.overflowY) && (at.offsetWidth <= 1 || at.offsetHeight <= 1)) return true;
          if (/absolute|fixed/.test(s.position) && /rect\\(\\s*0(px)?[\\s,]+0(px)?[\\s,]+0(px)?[\\s,]+0(px)?\\s*\\)/.test(s.clip || '')) return true;
          if (/inset\\(\\s*(50|100)%/.test(s.clipPath || '')) return true;
        }
        return false;
      }
      function words(c, any) {
        var walk = document.createTreeWalker(c, NodeFilter.SHOW_TEXT), text = '';
        for (var t = walk.nextNode(); t; t = walk.nextNode()) {
          if (!/\\S/.test(t.nodeValue)) continue;
          var p = t.parentElement;
          if (!p) continue;
          var quiet = p.closest('[aria-hidden=true],svg');
          if (quiet && c.contains(quiet)) continue;
          var css = getComputedStyle(p);
          if (/symbol|icon/i.test(css.fontFamily) || !p.getClientRects().length) continue;
          var r = p.getBoundingClientRect();
          if (r.width <= 1 || r.height <= 1 || tucked(p, c)) continue;
          if (any) { text += ' ' + t.nodeValue; continue; }
          if (css.visibility !== 'visible') continue;
          var faded = false;
          for (var at = p; at && at !== c.parentElement; at = at.parentElement) {
            if (parseFloat(getComputedStyle(at).opacity) < 0.05) { faded = true; break; }
          }
          if (!faded) text += ' ' + t.nodeValue;
        }
        return text;
      }
      function counted(text) {
        return /\\S/.test(text) && !/[^\\s\\d.,:;+\\-\\/#()%·•…]/.test(text);
      }
      function live(c) {
        if (!c.isConnected || !c.getClientRects().length) return false;
        var css = getComputedStyle(c);
        if (css.visibility !== 'visible' || css.display === 'none') return false;
        for (var at = c; at && !edge(at); at = at.parentElement) if (parseFloat(getComputedStyle(at).opacity) < 0.05) return false;
        var text = words(c);
        return /\\S/.test(text) && !counted(text);
      }
      function message(c) {
        if (c.querySelector('[aria-label*=reply i],[aria-label*=message i],[aria-label*=chat i]')) return true;
        if (/reply|message|chat/i.test(c.getAttribute('aria-label') || '')) return true;
        return [].some.call(c.querySelectorAll('i, span'), function (el) { return el.textContent.trim() === 'reply'; });
      }
      var now = performance.now(), heap = [], swept = [];
      state.fresh.forEach(function (n) { heap.push(n); });
      state.fresh.clear();
      if (now - state.swept > 1000) {
        state.swept = now;
        var all = document.body.getElementsByTagName('*');
        for (var i = 0; i < all.length; i++) if (sized(all[i])) swept.push(all[i]);
      }
      var found = [];
      function add(el) { if (found.indexOf(el) < 0) found.push(el); }
      function look(n, deep) {
        if (n.nodeType !== 1 || !n.isConnected || n.closest('[data-participant-id],[data-broadway-tiles-note]')) return;
        var top = null;
        for (var at = n; at && !edge(at); at = at.parentElement) if (card(at)) top = at;
        if (top) return add(top);
        if (!deep) return;
        var inner = n.getElementsByTagName('*');
        if (inner.length > 300) return;
        for (var j = 0; j < inner.length; j++) if (card(inner[j])) add(inner[j]);
      }
      heap.forEach(function (n) { look(n, true); });
      swept.forEach(function (n) { look(n, false); });
      found.filter(function (c) { return !found.some(function (o) { return o !== c && o.contains(c); }); }).forEach(function (c) {
        [].forEach.call(c.querySelectorAll('[data-broadway-tiles-note]'), function (inner) { inner.removeAttribute('data-broadway-tiles-note'); });
        [].forEach.call(c.querySelectorAll('[data-broadway-tiles-chrome]'), function (el) { el.removeAttribute('data-broadway-tiles-chrome'); });
        c.removeAttribute('data-broadway-tiles-chrome');
        state.seq += 1;
        c.setAttribute('data-broadway-tiles-note', String(state.seq));
        c.__broadwayNote = null;
        state.list.push(c);
      });
      state.list = state.list.filter(function (c) {
        if (c.isConnected && c.hasAttribute('data-broadway-tiles-note')) return true;
        c.removeAttribute('data-broadway-tiles-note');
        c.removeAttribute('data-broadway-tiles-over');
        return false;
      });
      var key = state.list.map(function (c) { return c.getAttribute('data-broadway-tiles-note'); }).join(',') + (grid ? '+' : '');
      if (key !== state.lifts) {
        state.lifts = key;
        var lifted = [];
        state.list.forEach(function (c) {
          for (var at = c.parentElement; at && !edge(at); at = at.parentElement) {
            if (at.querySelector('[data-participant-id]') || holdsPerson(at)) break;
            if (lifted.indexOf(at) < 0) lifted.push(at);
          }
        });
        [].forEach.call(document.querySelectorAll('[data-broadway-tiles-lift]'), function (el) {
          if (lifted.indexOf(el) < 0) el.removeAttribute('data-broadway-tiles-lift');
        });
        lifted.forEach(function (el) {
          var way = grid && grid.contains(el) ? 'in' : 'out';
          if (el.getAttribute('data-broadway-tiles-lift') !== way) el.setAttribute('data-broadway-tiles-lift', way);
        });
      }
      var sheet = document.getElementById('broadway-call-notes');
      if (!sheet) {
        sheet = document.createElement('style');
        sheet.id = 'broadway-call-notes';
        (document.head || document.documentElement).appendChild(sheet);
      }
      var k = \(scale), wide = Math.max(0, Math.min(innerWidth * z - 2 * room.right * z, \(widest)));
      var Dw = wide / z, Wn = wide / k, f2 = k / z, right = innerWidth - room.right, top = room.top, gap = \(gap) / z;
      var shown = state.list.filter(live).sort(function (a, b) {
        return +a.getAttribute('data-broadway-tiles-note') - +b.getAttribute('data-broadway-tiles-note');
      }).slice(-\(most));
      function rule(c) {
        var t = c.__broadwayNote || (c.__broadwayNote = { dx: 0, dy: 0, zoom: k / z });
        return '[data-broadway-tiles-note="' + c.getAttribute('data-broadway-tiles-note') + '"] { position: fixed !important; left: 0 !important; '
          + 'top: 0 !important; right: auto !important; bottom: auto !important; margin: 0 !important; width: ' + Wn.toFixed(2) + 'px !important; '
          + 'min-width: 0 !important; max-width: none !important; height: auto !important; min-height: 0 !important; max-height: none !important; '
          + 'box-sizing: border-box !important; zoom: ' + t.zoom.toFixed(5) + ' !important; transform-origin: 0 0 !important; '
          + 'transform: translate(' + t.dx.toFixed(2) + 'px, ' + t.dy.toFixed(2) + 'px) !important; z-index: 2147483647 !important; '
          + 'transition-property: opacity !important; }';
      }
      function write() {
        var text = shown.map(rule).join('\\n');
        if (sheet.textContent !== text) sheet.textContent = text;
      }
      function clamp(c) {
        if (c.__broadwayClamp === Wn) return;
        c.__broadwayClamp = Wn;
        var walk = document.createTreeWalker(c, NodeFilter.SHOW_TEXT), done = [];
        for (var t = walk.nextNode(); t; t = walk.nextNode()) {
          if (!/\\S/.test(t.nodeValue)) continue;
          var b = t.parentElement;
          while (b && b !== c && /^(inline|contents)$/.test(getComputedStyle(b).display)) b = b.parentElement;
          if (!b || done.indexOf(b) >= 0) continue;
          done.push(b);
          var css = getComputedStyle(b);
          if (!/^(block|-webkit-box|flow-root|list-item|inline-block)$/.test(css.display) || /symbol|icon/i.test(css.fontFamily)) continue;
          var line = parseFloat(css.lineHeight) || parseFloat(css.fontSize) * 1.2;
          var one = /nowrap|pre/.test(css.whiteSpace);
          if (one && css.textOverflow === 'ellipsis' && css.overflowX !== 'visible') continue;
          var cut = one && b.scrollWidth > b.clientWidth + 1;
          if (cut || b.scrollHeight > line * 2.4) b.setAttribute('data-broadway-tiles-clamp', '');
        }
      }
      write();
      shown.forEach(clamp);
      var bottom = innerHeight - room.bottom, kept = [], moved = false;
      for (var s = shown.length - 1; s >= 0; s--) {
        var c = shown[s], t = c.__broadwayNote, r = c.getBoundingClientRect();
        if (!r.width) continue;
        var f = r.width / Wn, h = r.height / f * f2, y = bottom - h;
        if (kept.length && y < top - 0.5) break;
        var next = { dx: (right - Dw - (r.left - f * t.dx)) / f2, dy: (y - (r.top - f * t.dy)) / f2, zoom: t.zoom * f2 / f };
        if (Math.abs(next.dx - t.dx) > 0.1 || Math.abs(next.dy - t.dy) > 0.1 || Math.abs(next.zoom - t.zoom) > 0.00005) {
          c.__broadwayNote = next;
          moved = true;
        }
        kept.unshift(c);
        bottom = y - gap;
      }
      state.list.forEach(function (c) {
        var over = kept.indexOf(c) < 0;
        if (over === c.hasAttribute('data-broadway-tiles-over')) return;
        if (over) c.setAttribute('data-broadway-tiles-over', ''); else c.removeAttribute('data-broadway-tiles-over');
      });
      shown = kept;
      if (moved) write();
      state.boxes = kept.map(function (c) {
        var r = c.getBoundingClientRect();
        return { x: r.left, y: r.top, w: r.width, h: r.height, chat: message(c) };
      });
    }
    """

    static let read = """
    (function () {
      var state = window.__broadwayCallNotes;
      return JSON.stringify(state && document.documentElement.hasAttribute('data-broadway-tiles') ? state.boxes : []);
    })()
    """

    static let forget = """
    if (window.__broadwayCallNotes && window.__broadwayCallNotes.watch) window.__broadwayCallNotes.watch.disconnect();
    window.__broadwayCallNotes = null;
    """

    static func press(x: Double, y: Double) -> String {
        """
        (function (x, y) {
          var state = window.__broadwayCallNotes;
          if (!state) return '';
          var hit = null;
          state.list.forEach(function (c) {
            if (!c.isConnected || c.hasAttribute('data-broadway-tiles-over')) return;
            var r = c.getBoundingClientRect();
            if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) hit = c;
          });
          if (!hit) return '';
          var target = hit, all = hit.querySelectorAll('*');
          for (var i = 0; i < all.length; i++) {
            var r = all[i].getBoundingClientRect();
            if (r.width && r.height && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) target = all[i];
          }
          var act = target.closest('button, a[href], [role=button], [role=link], [jsaction], [onclick]');
          if (!act || !hit.contains(act)) act = target;
          var chat = (state.boxes || []).some(function (b) { return b.chat && x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h; });
          act.click();
          return chat ? 'chat' : 'note';
        })(\(x), \(y))
        """
    }

    static let chatKeys = [
        "[aria-label^='Chat with everyone']", "[aria-label='Chat']", "[aria-label^='Open chat']", "[aria-label^='Show chat']",
    ]

    static let openChat = """
    (function () {
      var keys = \(list(chatKeys));
      for (var i = 0; i < keys.length; i++) {
        var el = document.querySelector(keys[i]);
        if (!el) continue;
        if (el.getAttribute('aria-pressed') === 'false') { el.click(); return 'opened'; }
        return 'open';
      }
      return 'none';
    })()
    """

    struct Box: Equatable {
        var rect: CGRect
        var chat: Bool
    }

    static func boxes(_ text: String?) -> [Box] {
        guard let data = text?.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let x = item["x"] as? Double, let y = item["y"] as? Double, let w = item["w"] as? Double, let h = item["h"] as? Double,
                  w > 0, h > 0 else { return nil }
            return Box(rect: CGRect(x: x, y: y, width: w, height: h), chat: item["chat"] as? Bool ?? false)
        }
    }

    static func hit(_ boxes: [Box], at point: CGPoint) -> Box? {
        boxes.last { $0.rect.contains(point) }
    }

    private static var anchorList: String { list(CallButtons.mic + CallButtons.camera + CallButtons.leave) }

    private static func list(_ selectors: [String]) -> String {
        "[" + selectors.map { "\"\($0)\"" }.joined(separator: ",") + "]"
    }
}
