import Foundation

/// An update from Apple's Software Update (`softwareupdate --list`), shown
/// for information only; Mac Update Manager never installs them.
public struct MacOSUpdate: Codable, Sendable, Hashable, Identifiable {
    public var id: String { label }
    public var label: String
    public var title: String
    public var version: String?
    public var size: String?
    public var recommended: Bool
    public var needsRestart: Bool

    /// Parses `softwareupdate --list` output.
    public static func parse(_ output: String) -> [MacOSUpdate] {
        var updates: [MacOSUpdate] = []
        var label: String?
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("* Label:") {
                label = line.dropFirst("* Label:".count).trimmingCharacters(in: .whitespaces)
            } else if let current = label, line.hasPrefix("Title:") {
                var fields: [String: String] = [:]
                for part in line.split(separator: ",") {
                    let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if pair.count == 2 { fields[pair[0]] = pair[1] }
                }
                updates.append(MacOSUpdate(
                    label: current, title: fields["Title"] ?? current, version: fields["Version"],
                    size: fields["Size"].map(Self.readableSize), recommended: fields["Recommended"] == "YES",
                    needsRestart: (fields["Action"] ?? "").contains("restart")))
                label = nil
            }
        }
        return updates
    }

    /// "7351603KiB" → "7.4 GB".
    static func readableSize(_ raw: String) -> String {
        let digits = raw.prefix { $0.isNumber }
        guard let value = Double(digits) else { return raw }
        let unit = raw.dropFirst(digits.count).uppercased()
        let bytes = value * (unit.hasPrefix("KI") || unit == "K" ? 1024 : unit.hasPrefix("MI") || unit == "M" ? 1_048_576 : 1)
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Runs `softwareupdate --list` (can take a minute).
    public static func fetch(timeout: TimeInterval = 240) async throws -> [MacOSUpdate] {
        let tool = "/usr/sbin/softwareupdate"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return [] }
        let data = try await HomebrewFormulae.run(tool, ["--list"], timeout: timeout)
        return parse(String(decoding: data, as: UTF8.self))
    }
}
