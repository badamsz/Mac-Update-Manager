import XCTest
#if canImport(CryptoKit)
import CryptoKit
#endif
@testable import UpdateKit

final class VerificationTests: XCTestCase {
    private func temp(_ bytes: [UInt8], name: String = UUID().uuidString) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testSniffsArchiveKinds() throws {
        XCTAssertEqual(DownloadVerifier.sniff(try temp([0x50, 0x4B, 0x03, 0x04, 0, 0])), .zip)
        XCTAssertEqual(DownloadVerifier.sniff(try temp(Array("xar!....".utf8))), .pkg)
        XCTAssertEqual(DownloadVerifier.sniff(try temp([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00, 1, 2])), .tarXZ)
        XCTAssertEqual(DownloadVerifier.sniff(try temp([0x1F, 0x8B, 8, 0])), .tarGZ)
        var dmg = [UInt8](repeating: 0, count: 2048)
        let koly = Array("koly".utf8)
        for (i, b) in koly.enumerated() { dmg[2048 - 512 + i] = b }
        XCTAssertEqual(DownloadVerifier.sniff(try temp(dmg)), .dmg)
        XCTAssertNil(DownloadVerifier.sniff(try temp(Array("<html>".utf8))))
    }

    func testNoPublishedChecksumPassesTheFileCheck() throws {
        let file = try temp([1, 2, 3])
        XCTAssertNoThrow(try DownloadVerifier.verify(file, against: DownloadSpec(url: URL(string: "https://e.com/a.zip")!, source: .github, version: "1")))
    }

    #if canImport(CryptoKit)
    func testSHA256AndSHA512() throws {
        let bytes = Array("hello update".utf8)
        let file = try temp(bytes)
        let sha256 = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
        let sha512 = Data(SHA512.hash(data: Data(bytes))).base64EncodedString()
        let url = URL(string: "https://e.com/a.zip")!
        XCTAssertNoThrow(try DownloadVerifier.verify(file, against: DownloadSpec(url: url, source: .homebrewCask, version: "1", sha256: sha256)))
        XCTAssertNoThrow(try DownloadVerifier.verify(file, against: DownloadSpec(url: url, source: .electron, version: "1", sha512: sha512)))
        XCTAssertThrowsError(try DownloadVerifier.verify(file, against: DownloadSpec(url: url, source: .homebrewCask, version: "1", sha256: String(repeating: "0", count: 64))))
        XCTAssertThrowsError(try DownloadVerifier.verify(file, against: DownloadSpec(url: url, source: .electron, version: "1", sha512: "AAAA")))
    }

    func testSparkleEd25519() throws {
        let key = Curve25519.Signing.PrivateKey()
        let bytes = Data("the update archive".utf8)
        let file = try temp([UInt8](bytes))
        let signature = try key.signature(for: bytes).base64EncodedString()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        let url = URL(string: "https://e.com/a.zip")!
        let good = DownloadSpec(url: url, source: .sparkle, version: "1", edSignature: signature, edPublicKey: publicKey)
        XCTAssertNoThrow(try DownloadVerifier.verify(file, against: good))

        let otherKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let wrongKey = DownloadSpec(url: url, source: .sparkle, version: "1", edSignature: signature, edPublicKey: otherKey)
        XCTAssertThrowsError(try DownloadVerifier.verify(file, against: wrongKey)) { XCTAssertEqual($0 as? VerificationError, .badSignature) }
    }
    #endif

    func testHistoryKeepsNewestFirstAndCapsLength() throws {
        var history = UpdateHistory()
        for i in 0..<205 {
            history.record(HistoryEntry(appName: "App \(i)", bundleIdentifier: nil, appPath: "/Applications/A.app",
                                        fromVersion: "1", toVersion: "2", method: "test"))
        }
        XCTAssertEqual(history.entries.count, 200)
        XCTAssertEqual(history.entries.first?.appName, "App 204")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try history.save(to: url)
        XCTAssertEqual(UpdateHistory.load(from: url).entries.count, 200)
        XCTAssertFalse(history.entries[0].canRestore, "nothing in the Trash")
    }
}
