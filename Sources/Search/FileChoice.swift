import AppKit
import UniformTypeIdentifiers
import WebKit

struct FileChoiceRules {
    let accept: String
    let multiple: Bool
    let directories: Bool

    var types: [UTType] {
        accept.split(separator: ",").compactMap { part in
            let token = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if token.hasPrefix(".") { return UTType(filenameExtension: String(token.dropFirst())) }
            switch token {
            case "image/*": return .image
            case "audio/*": return .audio
            case "video/*": return .movie
            default: return UTType(mimeType: token)
            }
        }
    }

    func accepts(_ url: URL) -> Bool {
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .contentTypeKey]) else { return false }
        if values.isDirectory == true { return directories }
        guard values.isRegularFile == true, !directories else { return false }
        let tokens = accept.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard !tokens.isEmpty else { return true }
        let known = types
        if tokens.contains(where: { $0.hasPrefix(".") && url.lastPathComponent.lowercased().hasSuffix($0) }) { return true }
        if let type = values.contentType ?? UTType(filenameExtension: url.pathExtension),
           known.contains(where: { type.conforms(to: $0) }) { return true }
        return known.isEmpty && !tokens.contains(where: { $0.hasPrefix(".") })
    }

    func validated(_ urls: [URL]) -> [URL]? {
        var seen = Set<String>()
        let unique = urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
        guard !unique.isEmpty, multiple || unique.count == 1, unique.allSatisfy(accepts) else { return nil }
        return unique
    }
}

@MainActor
final class FileChoiceReply {
    private var completion: (([URL]?) -> Void)?
    private(set) var finished = false

    init(_ completion: @escaping ([URL]?) -> Void) { self.completion = completion }

    func finish(_ urls: [URL]?) {
        guard !finished else { return }
        finished = true
        let completion = completion
        self.completion = nil
        completion?(urls)
    }

    deinit { completion?(nil) }
}

@MainActor
final class FileChoice: NSObject, NSOpenSavePanelDelegate {
    static var probing: Bool { Store.testing && Store.settings.bool(forKey: "filebox.probe") }
    let tabID: Tab.ID
    let host: String
    let reply: FileChoiceReply
    private(set) var rules: FileChoiceRules
    private(set) var ready = false
    private weak var browser: Browser?
    private weak var webView: WKWebView?
    private var panel: NSOpenPanel?
    private var observers: [Any] = []
    private var ending = false

    init(browser: Browser, tab: Tab, webView: WKWebView, host: String, rules: FileChoiceRules, reply: FileChoiceReply) {
        self.browser = browser
        self.tabID = tab.id
        self.webView = webView
        self.host = host
        self.rules = rules
        self.reply = reply
        super.init()
    }

    func activeMoved(to id: Tab.ID?) {
        if id != tabID { cancel() }
    }

    func setAccept(_ accept: String) {
        rules = FileChoiceRules(accept: accept, multiple: rules.multiple, directories: rules.directories)
    }

    func show() {
        guard !reply.finished, !ready, let browser else { return }
        guard browser.activeID == tabID || browser.peekTab?.id == tabID else { return cancel() }
        ready = true
        if Store.testing { return }
        guard let window = webView?.window ?? browser.window else { return cancel() }
        let panel = NSOpenPanel()
        self.panel = panel
        panel.delegate = self
        panel.canChooseFiles = !rules.directories
        panel.canChooseDirectories = rules.directories
        panel.allowsMultipleSelection = rules.multiple
        panel.resolvesAliases = true
        if !rules.types.isEmpty { panel.allowedContentTypes = rules.types }
        panel.message = Self.message(host: host, rules: rules)
        panel.prompt = Self.prompt
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        })
        panel.beginSheetModal(for: window) { [weak self, weak panel] answer in
            guard let self, !self.reply.finished, !self.ending else { return }
            self.panel = nil
            if answer == .OK, let urls = panel?.urls, self.submit(urls) { return }
            self.cancel()
        }
    }

    static let prompt = "Choose"

    static func message(host: String, rules: FileChoiceRules) -> String {
        let what = rules.directories ? "a folder" : rules.multiple ? "files" : "a file"
        return "Choose \(what) for \(host.isEmpty ? "this page" : host)"
    }

    @discardableResult
    func submit(_ urls: [URL]) -> Bool {
        guard !reply.finished, let valid = rules.validated(urls) else { return false }
        if webView?.configuration.websiteDataStore.isPersistent == true, webView.flatMap({ browser?.anyTab(for: $0) })?.shy != true {
            Uploads.shared.add(valid, to: host)
        }
        finish(valid)
        return true
    }

    func cancel() { finish(nil) }

    private func finish(_ urls: [URL]?) {
        guard !reply.finished, !ending else { return }
        ending = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel?.cancel(nil)
        panel = nil
        reply.finish(urls)
        if browser?.fileChoice === self { browser?.fileChoice = nil }
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return true }
        return rules.accepts(url)
    }
}

@MainActor
enum FileInputCapture {
    static let script = WKUserScript(source: """
    (() => {
      let last = null;
      document.addEventListener('click', event => {
        const input = event.composedPath().find(e => e instanceof HTMLInputElement && e.type === 'file');
        if (input) last = { input, at: performance.now() };
      }, true);
      window.__broadwayFileInput = () => {
        const active = document.activeElement;
        const input = last && performance.now() - last.at < 2000 ? last.input : active;
        last = null;
        if (!(input instanceof HTMLInputElement) || input.type !== 'file') return null;
        return { accept: input.accept };
      };
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Web.world)
}
