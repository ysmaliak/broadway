import Foundation

@MainActor
enum ExtensionInstalled {
    static var fresh: Set<String> = []
    static var reloaded: Set<String> = []
    private static var pending: [String: [String: String]] = [:]

    static func key(_ id: String) -> String { "extensions.seen.\(id)" }

    nonisolated static var browserVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static func decide(_ id: String, version: String, browser: String = browserVersion) -> [String: String]? {
        let before = Store.settings.dictionary(forKey: key(id)) as? [String: String]
        Store.settings.set(["version": version, "browser": browser], forKey: key(id))
        if fresh.remove(id) != nil {
            reloaded.remove(id)
            return ["reason": "install"]
        }
        if reloaded.remove(id) != nil { return ["reason": "update", "previousVersion": before?["version"] ?? version] }
        guard let before else { return nil }
        if let was = before["version"], was != version { return ["reason": "update", "previousVersion": was] }
        if let was = before["browser"], was != browser { return ["reason": "chrome_update"] }
        return nil
    }

    static func hold(_ details: [String: String]?, for id: String) {
        pending[id] = details
    }

    static func take(_ id: String) -> Any {
        pending.removeValue(forKey: id) ?? NSNull()
    }

    static func forget(_ id: String) {
        Store.settings.removeObject(forKey: key(id))
        pending[id] = nil
        fresh.remove(id)
        reloaded.remove(id)
    }
}
