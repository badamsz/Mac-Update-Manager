import Foundation

/// Reads the small YAML files electron-updater uses (`app-update.yml`,
/// `latest-mac.yml`): top-level `key: value` pairs and one level of lists of
/// maps (`files:`). Not a general YAML parser.
public struct SimpleYAML: Sendable {
    public var values: [String: String] = [:]
    public var lists: [String: [[String: String]]] = [:]

    public init(_ text: String) {
        var currentList: String?
        var currentItem: [String: String]?

        func flushItem() {
            if let list = currentList, let item = currentItem { lists[list, default: []].append(item) }
            currentItem = nil
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.replacingOccurrences(of: "\t", with: "    ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix { $0 == " " }.count

            if indent == 0 {
                flushItem()
                currentList = nil
                guard let (key, value) = Self.pair(trimmed) else { continue }
                if value.isEmpty { currentList = key } else { values[key] = value }
            } else if let list = currentList {
                _ = list
                var body = Substring(trimmed)
                if body.hasPrefix("- ") || body == "-" {
                    flushItem()
                    currentItem = [:]
                    body = body.dropFirst(body.count >= 2 ? 2 : 1)
                }
                if currentItem != nil, let (key, value) = Self.pair(String(body)) {
                    currentItem?[key] = value
                }
            }
        }
        flushItem()
    }

    private static func pair(_ s: String) -> (String, String)? {
        guard let colon = s.firstIndex(of: ":") else { return nil }
        let key = s[..<colon].trimmingCharacters(in: .whitespaces)
        var value = s[s.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let first = value.first, first == "'" || first == "\"", value.last == first {
            value = String(value.dropFirst().dropLast())
        }
        return key.isEmpty ? nil : (key, value)
    }
}
