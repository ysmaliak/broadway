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
        let mode = NSSelectorFromString("_setContentSecurityPolicyModeForExtension:")
        if configuration.responds(to: mode) {
            typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
            unsafeBitCast(configuration.method(for: mode), to: Setter.self)(configuration, mode, 0)
        }
    }

    static func own(_ url: URL, base: URL) -> Bool {
        let schemes = Extensions.schemes
        guard schemes.contains(url.scheme?.lowercased() ?? ""), schemes.contains(base.scheme?.lowercased() ?? "") else { return false }
        return url.host()?.lowercased() == base.host()?.lowercased()
    }
}
