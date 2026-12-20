import AppKit

@MainActor
enum AgentMemoryWords {
    static let about = "Notes agents keep for later, in Markdown files that stay on this Mac"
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
        section("Memory") {
            for file in store.all {
                let edit = button(AgentMemoryWords.edit) { [weak self] in AgentMemorySheet.show(file, store: store, over: self?.window) }
                edit.kitAccess(id: "settings.memory.edit.\(file.scope.rawValue).\(file.url.deletingPathExtension().lastPathComponent)", label: "Edit \(AgentMemoryWords.title(file))")
                _ = line(AgentMemoryWords.title(file), AgentMemoryWords.detail(file), symbol: AgentMemoryWords.symbol(file.scope),
                         id: "agents.memory.\(file.scope.rawValue).\(file.url.deletingPathExtension().lastPathComponent)", control: edit)
            }
            let reveal = button(AgentMemoryWords.reveal) { store.reveal() }
            reveal.kitAccess(id: "settings.memory.reveal", label: AgentMemoryWords.reveal)
            _ = line("Memory files", AgentMemoryWords.about, symbol: "folder.badge.gearshape", id: "agents.memory", control: reveal)
        }
    }
}

@MainActor
enum AgentMemorySheet {
    private(set) static weak var shown: NSPanel?

    static func show(_ picked: AgentMemoryFile, store: AgentMemoryStore, over window: NSWindow?) {
        let url = picked.url
        let file = store.read(url, scope: picked.scope, fallback: picked.name, folder: picked.folder)
        let opened = file.text
        var draft = opened.isEmpty && file.scope == .shared ? AgentMemory.header(.shared, name: AgentMemory.sharedTitle, folder: nil) : opened
        var trouble: String?
        let sheet = SettingsSheet(title: AgentMemoryWords.title(file), width: 600)
        sheet.note(AgentMemoryWords.note(file))
        sheet.editor(draft, height: 360, mono: true, label: AgentMemoryWords.title(file)) { draft = $0 }
        sheet.live { trouble }
        sheet.finish {
            guard let now = (FileManager.default.fileExists(atPath: url.path) ? try? String(contentsOf: url, encoding: .utf8) : "") else {
                trouble = "Memory changed on disk. Reload it before saving."
                return false
            }
            let merge = store.merge(draft, opened: opened, now: now)
            let kept: String
            let expected: String
            switch merge {
            case .unchanged(let text):
                kept = text
                expected = now
            case .appended(let text, current: let current):
                kept = text
                expected = current
            case .conflict:
                trouble = "Memory changed on disk. Reload it before saving."
                return false
            }
            guard kept.utf8.count <= AgentMemory.fileMost else {
                trouble = "A memory file holds 64 KB at most"
                return false
            }
            switch store.saveIfCurrent(kept, to: url, expected: expected) {
            case .saved:
                return true
            case .changed:
                trouble = "Memory changed on disk. Reload it before saving."
            case .failed:
                trouble = "Broadway couldn't save this file"
            }
            return false
        }
        shown = sheet.panel
        sheet.show(over: window)
    }
}
