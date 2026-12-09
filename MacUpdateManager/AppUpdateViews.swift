import AppKit
import SwiftUI
import UpdateKit

/// "A new version of Mac Update Manager is available": what's new, and
/// Install and Relaunch / Skip This Version / Later.
struct AppUpdateSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let release = model.appUpdate {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Mac Update Manager \(release.version) is available").font(.title3.bold())
                        Text("You have \(model.currentAppVersion).\(release.isPrerelease ? " This is a beta release." : "")")
                            .foregroundStyle(.secondary)
                        if let date = release.publishedAt {
                            Text("Released \(date, format: .dateTime.day().month().year())").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                ScrollView {
                    ReleaseNotesView(markdown: release.notes)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(minHeight: 140, maxHeight: 280)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                Text("Downloaded from GitHub and checked like any other update: GitHub's SHA-256 checksum, the code signature, the developer (Team ID) and the bundle ID. The current version goes to the Trash.")
                    .font(.caption).foregroundStyle(.secondary)
                if let blocker = model.appUpdateBlocker {
                    Label(blocker, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
                HStack {
                    Button("Skip This Version") { model.skipAppUpdate() }
                    if let page = release.page { Link("Release Page", destination: page) }
                    Spacer()
                    Button("Later") { model.showsAppUpdate = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Install and Relaunch") { model.installAppUpdate() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.appUpdateBlocker != nil || model.appUpdateState?.isPending == true)
                }
            }
            .padding(20)
            .frame(width: 520)
        }
    }

}

/// Release notes from CHANGELOG.md: `#` headings in bold, `- ` items as
/// bullets, inline Markdown (bold, links, code) in each line.
struct ReleaseNotesView: View {
    let markdown: String

    private enum Line: Hashable {
        case heading(String), bullet(String), text(String)
    }

    private var lines: [Line] {
        markdown.split(separator: "\n", omittingEmptySubsequences: true).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return nil }
            if line.hasPrefix("#") { return .heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { return .bullet(String(line.dropFirst(2))) }
            return .text(line)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if lines.isEmpty { Text("No release notes.").foregroundStyle(.secondary) }
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                switch line {
                case let .heading(text):
                    Text(text).font(.headline).padding(.top, index == 0 ? 0 : 6)
                case let .bullet(text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                        Text(Self.inline(text))
                    }
                case let .text(text):
                    Text(Self.inline(text))
                }
            }
        }
        .textSelection(.enabled)
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}

/// A strip above the list while a new version is waiting or installing.
struct AppUpdateBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let release = model.appUpdate {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                if let state = model.appUpdateState, state.isPending {
                    Text("Updating Mac Update Manager to \(release.version)…")
                    InstallStateLabel(state: state, transfer: model.appUpdateTransfer)
                } else if case let .failed(message)? = model.appUpdateState {
                    Text("Mac Update Manager \(release.version) couldn't be installed: \(message)").lineLimit(2)
                    Spacer()
                    Button("Try Again") { model.installAppUpdate() }
                } else {
                    Text("Mac Update Manager \(release.version) is available.")
                    Spacer()
                    Button("What's New…") { model.showsAppUpdate = true }
                }
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.blue.opacity(0.12))
        }
    }
}
