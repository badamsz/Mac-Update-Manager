import Foundation
#if canImport(Security) && os(macOS)
import Security
#endif

/// Reads code-signing details of a bundle.
public enum CodeSignature {
    /// The signing team ID, or nil when unsigned, ad-hoc signed, or not on
    /// macOS. Reads the signature only; it does not validate the bundle.
    public static func teamIdentifier(of url: URL) -> String? {
        #if canImport(Security) && os(macOS)
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode
        else { return nil }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any]
        else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
        #else
        return nil
        #endif
    }
}
