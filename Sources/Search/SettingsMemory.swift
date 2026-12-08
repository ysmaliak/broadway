import AppKit

@MainActor
enum MemoryWords {
    static let footer = "Notes agents keep for later, as Markdown files on this Mac. Agents read and add to them with broadway memory, and nothing leaves this Mac."
    static let edit = "Edit…"
    static let reveal = "Show in Finder"

    static func symbol(_ scope: AgentMemoryScope) -> String {
        switch scope {
        case .shared: "brain"
        case .agent: "person.crop.circle"
        case .folder: "folder"
        }
    }

    static func title(_ file: AgentMemoryFile) -> String {
        file.scope == .shared ? "Shared memory" : file.name
    }

    static func detail(_ file: AgentMemoryFile) -> String {
        let notes = file.entries == 1 ? "1 note" : "\(file.entries) notes"
        switch file.scope {
        case .shared: return "Every agent reads it · \(notes)"
        case .agent: return "\(file.name)'s own · \(notes)"
        case .folder: return "\(file.folder.map(shown) ?? "A folder") · \(notes)"
        }
    }

    static func note(_ file: AgentMemoryFile) -> String {
        switch file.scope {
        case .shared: "Every agent reads and adds to this file"
        case .agent: "Only \(file.name) reads and adds to this file. Save it empty to remove it."
        case .folder: "Every agent working in \(file.folder.map(shown) ?? file.name) reads and adds to this file. Save it empty to remove it."
        }
    }

    static func shown(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

extension SettingsPageView {
    func memory() {
        let store = AgentMemoryStore.shared
        shape { [store.revision] as [AnyHashable] }
        section("Memory", footer: MemoryWords.footer) {
            for file in store.all {
                let edit = button(MemoryWords.edit) { [weak self] in MemorySheet.show(file.url, store: store, over: self?.window) }
                edit.kitAccess(id: "settings.memory.edit.\(file.scope.rawValue).\(file.url.deletingPathExtension().lastPathComponent)", label: "Edit \(MemoryWords.title(file))")
                _ = line(MemoryWords.title(file), MemoryWords.detail(file), symbol: MemoryWords.symbol(file.scope),
                         id: "agents.memory.\(file.scope.rawValue).\(file.url.deletingPathExtension().lastPathComponent)", control: edit)
            }
            let reveal = button(MemoryWords.reveal) { store.reveal() }
            reveal.kitAccess(id: "settings.memory.reveal", label: MemoryWords.reveal)
            _ = line("Memory files", MemoryWords.shown(store.folder.path), symbol: "folder.badge.gearshape", id: "agents.memory", control: reveal)
        }
    }
}

@MainActor
enum MemorySheet {
    private(set) static weak var shown: NSPanel?

    static func show(_ url: URL, store: AgentMemoryStore, over window: NSWindow?) {
        guard let file = store.all.first(where: { $0.url == url }) else { return }
        let opened = file.text
        var draft = opened.isEmpty && file.scope == .shared ? AgentMemory.header(.shared, name: AgentMemory.sharedTitle, folder: nil) : opened
        var trouble: String?
        let sheet = SettingsSheet(title: MemoryWords.title(file), width: 600)
        sheet.note(MemoryWords.note(file))
        sheet.editor(draft, height: 360, mono: true, label: MemoryWords.title(file)) { draft = $0 }
        sheet.live { trouble }
        sheet.finish {
            let now = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let kept = store.merged(draft, opened: opened, now: now)
            guard kept.utf8.count <= AgentMemory.fileMost else {
                trouble = "A memory file holds 64 KB at most"
                return false
            }
            guard store.save(kept, to: url) else {
                trouble = "Broadway couldn't save this file"
                return false
            }
            return true
        }
        shown = sheet.panel
        sheet.show(over: window)
    }
}
