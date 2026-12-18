import Foundation
import Testing
@testable import Search

@Suite(.sharedWorld, .timeLimit(.minutes(5)))
@MainActor
struct WithoutWWWTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let byHand = try! NSRegularExpression(pattern: #"hasPrefix\("www\."\)[^\n]*(\n[^\n]*){0,3}?(dropFirst|removeFirst)\((4|"www\."\.count)\)|replacingOccurrences\(of: "www\."|trimmingPrefix\("www\."\)|(dropFirst|removeFirst)\("www\."\.count\)"#)

    static func dropsWWWByHand(_ text: String) -> [Int] {
        byHand.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).map { text[..<$0.lowerBound].count(where: { $0 == "\n" }) + 1 }
        }
    }

    static func handMadeCopies(under folder: URL) -> [String] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return files.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Address.swift" }.flatMap { file in
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let name = file.path.replacingOccurrences(of: folder.deletingLastPathComponent().path + "/", with: "")
            return dropsWWWByHand(text).map { "\(name):\($0)" }
        }.sorted()
    }

    @Test func noSourceFileDropsWWWByHand() {
        let copies = Self.handMadeCopies(under: Self.root.appendingPathComponent("Sources"))

        #expect(copies.isEmpty, "These drop \"www.\" by hand. Call Address.withoutWWW(_:) in Sources/Search/Address.swift, the one rule for it:\n\(copies.joined(separator: "\n"))")
    }

    @Test func theHandMadeCopiesAreRecognised() {
        let ternary = "let bare = host.hasPrefix(\"www.\") ? String(host.dropFirst(4)) : host"
        let statement = "if host.hasPrefix(\"www.\") {\n    host.removeFirst(4)\n}"
        let replaced = "let host = url.host()?.replacingOccurrences(of: \"www.\", with: \"\") ?? \"\""
        let spread = "if key.hasPrefix(\"www.\"),\n   let host = parts.host {\n    parts.host = String(host.dropFirst(4))\n}"
        let trimmed = "let bare = String(host.trimmingPrefix(\"www.\"))"
        let counted = "let bare = host.hasPrefix(\"www.\") ? String(host.dropFirst(\"www.\".count)) : host"
        let punycode = "let decoded = Punycode.decode(String(label.dropFirst(4)))"

        #expect(Self.dropsWWWByHand(ternary) == [1])
        #expect(Self.dropsWWWByHand(statement) == [1])
        #expect(Self.dropsWWWByHand(replaced) == [1])
        #expect(Self.dropsWWWByHand("let x = 1\n" + spread) == [2])
        #expect(Self.dropsWWWByHand(trimmed) == [1])
        #expect(Self.dropsWWWByHand(counted) == [1])
        #expect(Self.dropsWWWByHand(punycode).isEmpty)
        #expect(Self.dropsWWWByHand("let bare = Address.withoutWWW(host)").isEmpty)
    }

    @Test func onlyOneLeadingWWWLabelIsDroppedWhateverItsCase() {
        #expect(Address.withoutWWW("www.example.com") == "example.com")
        #expect(Address.withoutWWW("WWW.example.com") == "example.com")
        #expect(Address.withoutWWW("www.www.example.com") == "www.example.com")
        #expect(Address.withoutWWW("wwwexample.com") == "wwwexample.com")
        #expect(Address.withoutWWW("www.") == "")
        #expect(Address.withoutWWW("shop.example") == "shop.example")
    }

    @Test func everySiteNameDropsTheSameWWW() {
        #expect(Vault.host(of: "www.example.com") == "example.com")
        #expect(Vault.host(of: "https://WWW.Example.com/login") == "example.com")
        #expect(Vault.host(of: "wwwexample.com") == "wwwexample.com")
        #expect(AgentSignInMatch.bare("[WWW.example.com]") == "example.com")
        #expect(AgentSignInMatch.bare("www.www.example.com") == "www.example.com")
        #expect(SiteCard.site(URL(string: "https://www.example.com/a")!) == "example.com")
        #expect(SiteCard.site(URL(string: "https://wwwexample.com/")!) == "wwwexample.com")
        #expect(Shared.curtain.host(of: URL(string: "https://www.shop.example/a")) == "shop.example")
        #expect(SavedAlready.sameSite("www.example.com", "EXAMPLE.com", registrable: { $0 }))
        #expect(!SavedAlready.sameSite("wwwexample.com", "example.com", registrable: { $0 }))
        #expect(ApplePasswords.belongs(["https://www.example.com"], to: "example.com", wide: false))
        #expect(SiteSearch.sameSite("https://www.shop.example/find?q=%s", "www.shop.example"))
    }
}
