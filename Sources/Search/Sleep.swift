import AppKit
import WebKit

// Tabs you aren't using, put to sleep.
//
// A page open in a tab keeps its whole content process — a hundred to three
// hundred megabytes, running its timers, holding its sockets — for as long as
// the tab exists. Twenty tabs is two or three gigabytes spent on the nineteen
// nobody is looking at. So a tab left alone for hours gives its page
// back, and keeps what it takes to come back exactly where it was: its
// history, its scroll position, and a picture to show while the page is
// rebuilt underneath (see Tab.sleep).
//
// Some tabs never sleep, because waking them couldn't give back what they
// were doing: the one on screen, pinned tabs (those are put down by hand,
// with ⌘W), a tab playing sound, on a call, sending a download, holding its
// video out in the little window, or holding something typed and not sent.
// A pin stays awake only in the space on screen: in a space you aren't in it
// sleeps after the same wait as the tabs beside it, unless its site may send
// notifications, which a page asleep couldn't (#569). Five spaces of five
// pins was twenty-five pages that never let go.
//
// With the last window closed and the app still running, there is nothing
// on screen to wait for: the tabs the same rules let go sleep at once (see
// sleepShut), and the ones on screen wake when the window comes back.

/// How soon tabs sleep, as chosen in Settings. Three levels rather than
/// numbers: what someone decides is how much a waking tab bothers them, not
/// how many minutes.
enum SleepPace: String, CaseIterable, Identifiable {
    case later, normal, sooner

    nonisolated static let key = "tabs.sleep.pace"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .later: return "Later"
        case .normal: return "Normal"
        case .sooner: return "Sooner"
        }
    }

    /// Away this long, a tab sleeps.
    var wait: TimeInterval {
        switch self {
        case .later: return 24 * 60 * 60
        case .normal: return SleepPace.normalWait(memory: ProcessInfo.processInfo.physicalMemory)
        case .sooner: return 60 * 60
        }
    }

    static func normalWait(memory: UInt64) -> TimeInterval {
        let gigabytes = Double(memory) / 1_073_741_824
        return min(12, max(2, gigabytes / 4)) * 60 * 60
    }

    /// What the line in Settings says under the choice.
    var detail: String {
        switch self {
        case .later: return "After a day away"
        case .normal: return "After a few hours away"
        case .sooner: return "After an hour away"
        }
    }

    /// The one chosen, Normal until someone chooses.
    nonisolated static var chosen: SleepPace {
        Store.settings.string(forKey: key).flatMap(SleepPace.init) ?? .normal
    }
}

extension Browser {
    /// How long a tab has to go without being looked at: the chosen pace's
    /// wait, or `sleep.after` in seconds — for the bench and the measurements.
    static var sleepAfter: TimeInterval {
        let set = Store.settings.double(forKey: "sleep.after")
        return set > 0 ? set : SleepPace.chosen.wait
    }

    static func idleWait(critical: Bool) -> TimeInterval {
        critical ? min(5 * 60, sleepAfter) : sleepAfter
    }

    /// Started once, at launch. The same look closes the tabs left alone
    /// longest, when tabs close themselves (see Closing.swift).
    func watchForSleep() {
        let every = min(60, max(5, Browser.sleepAfter / 4))
        let timer = Timer(timeInterval: every, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sleepIdle()
                self?.closeLeftAlone()
            }
        }
        timer.tolerance = every / 4
        RunLoop.main.add(timer, forMode: .common)
        dozing = timer

        let source = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let event = self.pressure?.data else { return }
                self.squeezed = event.contains(.critical)
                if self.squeezed { self.sleepIdle() }
            }
        }
        source.resume()
        pressure = source
    }

    /// Every tab that has gone long enough without being looked at, the one
    /// left longest first.
    func sleepIdle(within given: TimeInterval? = nil) {
        let wait = given ?? Browser.idleWait(critical: squeezed)
        let now = Date()
        // The rows of the other spaces too: parked is not the same as used.
        let idle = (tabs + parkedTabs)
            .filter { now.timeIntervalSince($0.touched) >= wait && awake(because: $0) == nil }
            .sorted { $0.touched < $1.touched }
        for tab in idle { self.sleep(tab) }
    }

    /// The last window closed with the app running (Browsers.closing):
    /// nothing is on screen any more, so every tab the rules here let go
    /// sleeps now rather than hours on, as Safari and Chrome close
    /// theirs. The tabs stay, with their history, place and picture, for
    /// the window that comes back (see `shut`). One playing sound, on a
    /// call, downloading, with its video out or holding something typed
    /// stays awake, as it would at any other time. A page still loading is
    /// looked at once more a little later.
    func sleepShut(again: Bool = true) {
        guard shut else { return }
        for tab in tabs + parkedTabs { tab.cancelImageText() }
        peekTab?.cancelImageText()
        var loading = false
        for tab in tabs + parkedTabs {
            if awake(because: tab) == "still loading" { loading = true }
            sleep(tab)
        }
        guard again, loading else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.sleepShut(again: false) }
    }

    /// The window back after `sleepShut`: the tabs it shows wake, the others
    /// wait to be looked at, as after a launch.
    func wakeShown() {
        let visible = visibleTabIDs
        for tab in tabs where visible.contains(tab.id) { _ = tab.wake() }
    }

    /// Why a tab has to stay awake — nil when nothing keeps it. The clock is
    /// the caller's business; this is everything else.
    func awake(because tab: Tab) -> String? {
        // With the last window closed (`shut`) nothing is on screen.
        if !shut, visibleTabIDs.contains(tab.id) { return "on screen" }
        if tab.pin != nil, let kept = pinKept(tab) { return kept }
        if tab.bench { return "a bench tab" }
        if tab.isBlank { return "blank" }
        if tab.asleep { return "already asleep" }
        if tab.memoryStopped { return "stopped for its memory" }
        guard tab.built != nil else { return "no page" }
        if tab.loading { return "still loading" }
        return busy(tab)
    }

    func keepsAwake(_ tab: Tab) -> Bool {
        guard prefs.keepsSitesAwake, let host = tab.awakeHost else { return false }
        let sites = tab.shy ? tab.awakeSites : prefs.awakeSites
        return sites.contains(host) || host.hasPrefix("www.") && sites.contains(String(host.dropFirst(4)))
    }

    func keepAwake(_ on: Bool, for tab: Tab) {
        guard let host = tab.awakeHost else { return }
        if tab.shy {
            if on { tab.awakeSites.insert(host) } else { tab.awakeSites.remove(host) }
        } else {
            if on {
                prefs.awakeSites.insert(host)
            } else {
                prefs.awakeSites.subtract([host, host.hasPrefix("www.") ? String(host.dropFirst(4)) : host])
            }
        }
    }

    /// Why a pin stays awake: always in the space on screen; in one you
    /// aren't in, or with the last window closed, only while its site may
    /// send notifications.
    private func pinKept(_ tab: Tab) -> String? {
        guard shut || parked.values.contains(where: { $0.tabs.contains { $0 === tab } }) else { return "pinned" }
        return mayNotify(tab) ? "pinned, and its site may send notifications" : nil
    }

    /// Whether the site on the tab is allowed to send notifications (see
    /// Notifications.swift): answered yes, with notifications on in Settings.
    func mayNotify(_ tab: Tab) -> Bool {
        guard prefs.siteNotifications, !tab.shy, let url = tab.address,
              let scheme = url.scheme, let host = url.host(), !host.isEmpty else { return false }
        let site = Browser.origin(scheme, host, url.port ?? 0)
        return Store.settings.object(forKey: SiteNotifications.key(site)) as? Bool == true
    }

    /// What the page is in the middle of that letting it go would cut off:
    /// the part of staying awake that closing a tab asks too (Closing.swift).
    func busy(_ tab: Tab) -> String? {
        if keepsAwake(tab) { return "kept awake for this site" }
        if tab.noisy { return "playing sound" }
        if onCall(tab) { return "on a call" }
        if tab.floating || floating == tab.id { return "its video is out" }
        if tab.immersed || tab.built.map({ $0.fullscreenState != .notInFullscreen }) == true { return "filling the screen" }
        if let web = tab.built {
            if web.cameraCaptureState != .none || web.microphoneCaptureState != .none { return "on a call" }
            if ExtensionCapture.screen(web) { return "recording the screen" }
            if downloading.contains(where: { $0.webView === web }) { return "downloading" }
        }
        if heldDialogs[tab.id]?.isEmpty == false || paneQuestions.contains(where: { $0.tab == tab.id }) || tab.leaveQuestion != nil {
            return "a question waiting"
        }
        // A sign-in window hands its answer back to the page that opened it.
        if let pair = activeSplit {
            if tabs.contains(where: { pair.contains($0.id) && $0.opener == tab.id }) {
                return "the page on screen came from it"
            }
        } else if active?.opener == tab.id {
            return "the page on screen came from it"
        }
        return nil
    }

    /// Asks the page whether it holds anything typed, pictures it, then lets
    /// it go — looking again at each step, since each takes a moment and you
    /// may have gone back to the tab in the meantime.
    func sleep(_ tab: Tab, done: ((String) -> Void)? = nil) {
        if let reason = awake(because: tab) {
            done?(reason)
            return
        }
        if tab.isStuck {
            tab.sleep(picture: nil)
            done?("asleep")
            return
        }
        tab.unsaved { [weak self, weak tab] typed in
            guard let self, let tab else { return }
            if typed {
                done?("holding something typed")
                return
            }
            if let reason = self.awake(because: tab) {
                done?(reason)
                return
            }
            tab.snapshot { [weak self, weak tab] picture in
                guard let self, let tab else { return }
                if let reason = self.awake(because: tab) {
                    done?(reason)
                    return
                }
                tab.sleep(picture: picture)
                done?("asleep")
            }
        }
    }
}

@MainActor
final class SleepPictures {
    static let shared = SleepPictures()
    static let room = 32 << 20

    private struct Held {
        weak var tab: Tab?
        var bytes: Int
    }

    var room = SleepPictures.room
    private var held: [Held] = []

    var bytes: Int { held.reduce(0) { $0 + ($1.tab == nil ? 0 : $1.bytes) } }

    func kept(_ bytes: Int, by tab: Tab) {
        held.removeAll { $0.tab == nil || $0.tab === tab }
        guard bytes > 0 else { return }
        held.append(Held(tab: tab, bytes: bytes))
        while held.count > 1, self.bytes > room {
            held.removeFirst().tab?.dropPicture()
        }
    }
}

