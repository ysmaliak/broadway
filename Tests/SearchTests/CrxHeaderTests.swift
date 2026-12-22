import Foundation
import Testing
@testable import Search

struct CrxHeaderTests {
    @Test func aHeaderFieldWithAnImpossibleLengthIsRefusedAsUnsigned() {
        let header: [UInt8] = [0x12, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F]
        let crx = Data(Array("Cr24".utf8) + [3, 0, 0, 0] + [UInt8(header.count), 0, 0, 0] + header + [0x50, 0x4B])
        var refused: Crx.Refused?

        do { _ = try Crx.verifiedZip(crx, id: String(repeating: "a", count: 32)) } catch let error as Crx.Refused { refused = error } catch {}

        guard case .unsignedOrWrong = refused else {
            Issue.record("expected the signature refusal, got \(String(describing: refused))")
            return
        }
    }
}
