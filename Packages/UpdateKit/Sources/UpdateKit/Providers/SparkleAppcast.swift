import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A parsed Sparkle appcast (RSS with the `sparkle:` namespace).
public struct SparkleAppcast: Sendable {
    public struct Item: Sendable, Hashable {
        public var title: String?
        /// `sparkle:version`: the build, compared with CFBundleVersion.
        public var version: String?
        /// `sparkle:shortVersionString`: the version people see.
        public var shortVersion: String?
        public var channel: String?
        public var minimumSystemVersion: String?
        public var maximumSystemVersion: String?
        public var releaseNotesURL: URL?
        public var link: URL?
        public var downloadURL: URL?
        public var edSignature: String?
        public var length: Int?
        /// An informational update has no download; the user is sent to a page.
        public var isInformational: Bool
        public var isCritical: Bool
        public var descriptionHTML: String?

        /// The version used for comparison: the build when present.
        public var comparableVersion: String? { version ?? shortVersion }
        public var displayVersion: String? { shortVersion ?? version }
    }

    public var items: [Item]

    /// Channel names some feeds give their normal releases (Proton Drive
    /// tags them "stable"); they count as the default channel.
    static let defaultChannels: Set<String> = ["stable", "release", "production", "default"]

    public init(items: [Item]) { self.items = items }

    public init(data: Data) throws {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            throw parser.parserError ?? CocoaError(.propertyListReadCorrupt)
        }
        items = delegate.items
    }

    /// The newest item this Mac can run, on the stable channel plus any
    /// channels the user opted into.
    public func newestItem(channels: Set<String> = [], systemVersion: String = SystemVersion.current) -> Item? {
        let os = AppVersion(systemVersion)
        let eligible = items.filter { item in
            if let channel = item.channel, !Self.defaultChannels.contains(channel.lowercased()), !channels.contains(channel) { return false }
            if let os, let min = item.minimumSystemVersion.flatMap(AppVersion.init), os < min { return false }
            if let os, let max = item.maximumSystemVersion.flatMap(AppVersion.init), max < os { return false }
            return item.comparableVersion.flatMap(AppVersion.init) != nil
        }
        return eligible.max { a, b in
            AppVersion(a.comparableVersion!)! < AppVersion(b.comparableVersion!)!
        }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [Item] = []
        private var current: Item?
        private var text = ""
        /// Enclosures inside <sparkle:deltas> are patches, not the full app.
        private var deltaDepth = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            switch name {
            case "item":
                current = Item(isInformational: false, isCritical: false)
            case "sparkle:deltas":
                deltaDepth += 1
            case "enclosure" where deltaDepth == 0 && current != nil:
                if let url = attributes["url"] { current?.downloadURL = URL(string: url) }
                if let v = attributes["sparkle:version"], current?.version == nil { current?.version = v }
                if let v = attributes["sparkle:shortVersionString"], current?.shortVersion == nil { current?.shortVersion = v }
                current?.edSignature = attributes["sparkle:edSignature"]
                current?.length = attributes["length"].flatMap { Int($0) }
            case "sparkle:informationalUpdate":
                current?.isInformational = true
            case "sparkle:criticalUpdate":
                current?.isCritical = true
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { text = "" }
            guard current != nil else { return }
            switch name {
            case "item":
                if let item = current { items.append(item) }
                current = nil
            case "sparkle:deltas":
                deltaDepth = max(0, deltaDepth - 1)
            case "title" where deltaDepth == 0:
                current?.title = value.isEmpty ? nil : value
            case "sparkle:version" where !value.isEmpty:
                current?.version = value
            case "sparkle:shortVersionString" where !value.isEmpty:
                current?.shortVersion = value
            case "sparkle:channel" where !value.isEmpty:
                current?.channel = value
            case "sparkle:minimumSystemVersion" where !value.isEmpty:
                current?.minimumSystemVersion = value
            case "sparkle:maximumSystemVersion" where !value.isEmpty:
                current?.maximumSystemVersion = value
            case "sparkle:releaseNotesLink", "sparkle:fullReleaseNotesLink":
                if current?.releaseNotesURL == nil { current?.releaseNotesURL = URL(string: value) }
            case "link" where !value.isEmpty:
                current?.link = URL(string: value)
            case "description" where !value.isEmpty:
                current?.descriptionHTML = value
            default:
                break
            }
        }
    }
}
