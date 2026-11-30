import WebKit

@MainActor
enum ExtensionOpener {
    static func release(_ configuration: WKWebViewConfiguration, toward url: URL?) {
        let read = NSSelectorFromString("_requiredWebExtensionBaseURL")
        let set = NSSelectorFromString("_setRequiredWebExtensionBaseURL:")
        guard configuration.responds(to: read), configuration.responds(to: set),
              let base = configuration.perform(read)?.takeUnretainedValue() as? URL else { return }
        if let url, own(url, base: base) { return }
        configuration.perform(set, with: nil)
        unpolice(configuration)
    }

    static func page(_ configuration: WKWebViewConfiguration, of context: WKWebExtensionContext) -> WKWebViewConfiguration {
        if strict(context.webExtension.manifest) { unpolice(configuration) }
        return configuration
    }

    static func strict(_ manifest: [String: Any]) -> Bool {
        let version = manifest["manifest_version"] as? Int ?? 2
        let declared = manifest["content_security_policy"]
        guard let declared else { return true }
        let policy: String?
        if version >= 3 {
            guard let pages = declared as? [String: Any] else { return false }
            guard let given = pages["extension_pages"] else { return true }
            policy = given as? String
        } else {
            policy = declared as? String
        }
        guard let policy else { return false }
        let allowed: Set<String> = version >= 3 ? ["'self'", "'none'", "'wasm-unsafe-eval'"] : ["'self'", "'none'", "'wasm-unsafe-eval'", "'unsafe-eval'"]
        let scripts: Set<String> = ["default-src", "script-src", "script-src-elem", "script-src-attr", "object-src", "worker-src"]
        var covered = false
        for directive in policy.split(separator: ";") {
            let words = directive.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
            guard let name = words.first, scripts.contains(name) else { continue }
            if !words.dropFirst().allSatisfy(allowed.contains) { return false }
            if name == "script-src" || name == "default-src" { covered = true }
        }
        return covered
    }

    private static func unpolice(_ configuration: WKWebViewConfiguration) {
        let mode = NSSelectorFromString("_setContentSecurityPolicyModeForExtension:")
        guard configuration.responds(to: mode) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(configuration.method(for: mode), to: Setter.self)(configuration, mode, 0)
    }

    static func own(_ url: URL, base: URL) -> Bool {
        let schemes = Extensions.schemes
        guard schemes.contains(url.scheme?.lowercased() ?? ""), schemes.contains(base.scheme?.lowercased() ?? "") else { return false }
        return url.host()?.lowercased() == base.host()?.lowercased()
    }
}
