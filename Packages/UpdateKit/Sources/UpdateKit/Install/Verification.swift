import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum VerificationError: LocalizedError, Equatable {
    case hashMismatch(String)
    case badSignature
    case unsupported(String)
    case codeSignature(String)
    case wrongTeam(expected: String, found: String?)
    /// An installer package signed by someone other than the app's developer.
    case packageSigner(expected: String, signer: String?)
    case wrongBundle(expected: String, found: String?)
    case olderVersion(installed: String, found: String)
    case unverifiable

    public var errorDescription: String? {
        switch self {
        case let .hashMismatch(kind): "The download's \(kind) does not match what the source published."
        case .badSignature: "The download's Sparkle signature is not valid for this app's key."
        case let .unsupported(what): "\(what) cannot be checked on this system."
        case let .codeSignature(detail): "The new app's code signature is not valid: \(detail)"
        case let .wrongTeam(expected, found): "The new app is signed by \(found ?? "no team"), not by the installed app's developer (\(expected))."
        case let .packageSigner(expected, signer):
            "The installer package is signed by \(signer ?? "an unknown developer"), not by the installed app's developer (\(expected)), so it was not opened."
        case let .wrongBundle(expected, found): "The download contains \(found ?? "an app without a bundle ID"), not \(expected)."
        case let .olderVersion(installed, found): "The download holds \(found), which is not newer than the installed \(installed)."
        case .unverifiable: "Neither the installed app nor the download can be verified (no developer signature and no published checksum)."
        }
    }
}

/// Checks a downloaded file against what its source published.
public enum DownloadVerifier {
    /// Throws when a published hash or signature does not match.
    public static func verify(_ file: URL, against spec: DownloadSpec) throws {
        #if canImport(CryptoKit)
        if let signature = spec.edSignature, let key = spec.edPublicKey {
            guard let keyData = Data(base64Encoded: key), let sigData = Data(base64Encoded: signature),
                  let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
            else { throw VerificationError.badSignature }
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            guard publicKey.isValidSignature(sigData, for: data) else { throw VerificationError.badSignature }
            return
        }
        if let expected = spec.sha512 {
            var hasher = SHA512()
            try stream(file) { hasher.update(data: $0) }
            let digest = Data(hasher.finalize())
            // electron-updater publishes base64; accept hex too.
            guard digest.base64EncodedString() == expected || hex(digest) == expected.lowercased() else {
                throw VerificationError.hashMismatch("SHA-512")
            }
            return
        }
        if let expected = spec.sha256 {
            var hasher = SHA256()
            try stream(file) { hasher.update(data: $0) }
            guard hex(Data(hasher.finalize())) == expected.lowercased() else { throw VerificationError.hashMismatch("SHA-256") }
        }
        #else
        if spec.edSignature != nil || spec.sha512 != nil || spec.sha256 != nil {
            throw VerificationError.unsupported("Checksums")
        }
        #endif
    }

    static func stream(_ file: URL, _ body: (Data) -> Void) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            body(chunk)
        }
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// What the file is, from its first and last bytes, for downloads whose
    /// URL does not say ("rotation.php?file=…").
    public static func sniff(_ file: URL) -> ArchiveKind? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 8)) ?? Data()
        let bytes = [UInt8](head)
        func starts(_ prefix: [UInt8]) -> Bool { bytes.count >= prefix.count && Array(bytes.prefix(prefix.count)) == prefix }
        if starts([0x50, 0x4B, 0x03, 0x04]) { return .zip }
        if starts([0x78, 0x61, 0x72, 0x21]) { return .pkg } // "xar!"
        if starts([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return .tarXZ }
        if starts([0x1F, 0x8B]) { return .tarGZ }
        if starts([0x42, 0x5A, 0x68]) { return .tarBZ2 } // "BZh"
        // A disk image ends with a 512-byte "koly" trailer.
        if let size = try? handle.seekToEnd(), size >= 512 {
            try? handle.seek(toOffset: size - 512)
            if let trailer = try? handle.read(upToCount: 4), trailer == Data("koly".utf8) { return .dmg }
        }
        return nil
    }
}
