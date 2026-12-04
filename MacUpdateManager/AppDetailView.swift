import AppKit
import SwiftUI
import UpdateKit

/// Everything known about one app: its own details and each source's answer.
struct AppDetailView: View {
    let result: AppCheckResult

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                verdict
                if !result.candidates.isEmpty { sources }
                details
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            AppIcon(path: result.app.path, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.app.name).font(.title3.weight(.semibold))
                Text(versionLine).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private var versionLine: String {
        let app = result.app
        switch (app.shortVersion, app.buildVersion) {
        case let (short?, build?) where short != build: return "\(short) (\(build))"
        case let (short?, _): return short
        case let (nil, build?): return build
        default: return "No version"
        }
    }

    private var verdict: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                StatusLabel(status: result.status)
                Spacer()
                if result.best != nil { ConfidenceView(confidence: result.confidence, showsLabel: true) }
            }
            Text(result.explanation)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sources").font(.headline)
            ForEach(Array(result.candidates.enumerated()), id: \.offset) { index, candidate in
                CandidateRow(candidate: candidate, isBest: candidate == result.best)
                if index < result.candidates.count - 1 { Divider() }
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("App").font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                row("Bundle ID", result.app.bundleIdentifier)
                row("Team ID", result.app.teamIdentifier ?? "Not signed by a team")
                row("Location", (result.app.path as NSString).deletingLastPathComponent)
                if result.app.isAppStoreApp { row("Installed from", "Mac App Store") }
                if let feed = result.app.sparkleFeedURL { row("Sparkle feed", feed.host ?? feed.absoluteString) }
                if result.app.hasElectronUpdater { row("Updater", "Electron (electron-updater)") }
            }
            .font(.callout)
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.app.path)])
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        if let value {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled).lineLimit(2)
            }
        }
    }
}

private struct CandidateRow: View {
    let candidate: VersionCandidate
    let isBest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(candidate.source.displayName).fontWeight(isBest ? .semibold : .regular)
                if isBest {
                    Text("Used")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.tint.opacity(0.15), in: Capsule())
                }
                Spacer()
                Text(versionText).monospacedDigit()
            }
            Text(detailText).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                if let url = candidate.releaseNotesURL { Link("Release notes", destination: url) }
                if let url = candidate.pageURL { Link("Web page", destination: url) }
            }
            .font(.caption)
        }
    }

    private var versionText: String {
        if let build = candidate.build, build != candidate.version { return "\(candidate.version) (\(build))" }
        return candidate.version
    }

    private var detailText: String {
        var parts = ["Matched by \(candidate.matchStrength)"]
        if let id = candidate.identifier, candidate.source == .homebrewCask { parts.append("cask \(id)") }
        if let channel = candidate.channel { parts.append("\(channel) channel") }
        if candidate.selfUpdating { parts.append("updates itself") }
        return parts.joined(separator: " · ")
    }
}

struct StatusLabel: View {
    let status: UpdateStatus

    var body: some View {
        Label(status.displayName, systemImage: status.symbol)
            .foregroundStyle(color)
            .labelStyle(.titleAndIcon)
    }

    private var color: Color {
        switch status {
        case .updateAvailable: .accentColor
        case .possiblyNewer: .orange
        case .upToDate: .green
        case .unknown, .unsupported, .system: .secondary
        }
    }
}

struct ConfidenceView: View {
    let confidence: Confidence
    var showsLabel = false

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(0..<3) { i in
                    Capsule()
                        .fill(i <= confidence.rawValue ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
                        .frame(width: 5, height: 10)
                }
            }
            if showsLabel {
                Text("\(confidence.description.capitalized) confidence").font(.caption).foregroundStyle(.secondary)
            }
        }
        .help("\(confidence.description.capitalized) confidence")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(confidence.description) confidence")
    }
}

struct AppIcon: View {
    let path: String
    var size: CGFloat = 18

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}
