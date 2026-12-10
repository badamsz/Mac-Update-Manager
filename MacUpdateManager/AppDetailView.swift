import AppKit
import SwiftUI
import UpdateKit

/// Everything known about one app: its own details and each source's answer.
struct AppDetailView: View {
    @Environment(AppModel.self) private var model
    let result: AppCheckResult

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                verdict
                if let plan = model.plan(for: result) {
                    InstallSection(plan: plan)
                } else if let state = model.installStates[result.id] {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Install").font(.headline)
                        InstallStateLabel(state: state, transfer: model.installs.transfers[result.id], showsDetail: true)
                    }
                }
                if !result.candidates.isEmpty { sources }
                if !result.rejected.isEmpty { rejected }
                AppSettingsView(app: result.app)
                    .id(result.app.id)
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
                Button("Open App") { model.launch(result.app) }
                    .buttonStyle(.link)
                    .font(.callout)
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
            if result.status.isActionable, let version = result.availableVersion {
                SkipVersionMenu(app: result.app, version: version)
            } else if result.status == .ignored, let version = result.availableVersion,
                      model.preference(for: result.app).skip(for: version) != nil {
                Button("Show \(version) Again") { model.unskip(version, of: result.app) }
                    .buttonStyle(.link)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sources").font(.headline)
            ForEach(Array(result.candidates.enumerated()), id: \.offset) { index, candidate in
                CandidateRow(candidate: candidate, isBest: candidate == result.best, app: result.app)
                if index < result.candidates.count - 1 { Divider() }
            }
        }
    }

    private var rejected: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Rejected").font(.headline)
            ForEach(Array(result.rejected.enumerated()), id: \.offset) { _, candidate in
                HStack {
                    Text("\(candidate.source.displayName) \(candidate.identifier ?? "")")
                        .foregroundStyle(.secondary)
                        .strikethrough()
                    Spacer()
                    Button("Undo") { model.undoReject(candidate, for: result.app) }
                        .buttonStyle(.link)
                }
                .font(.callout)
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
            HStack {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.app.path)])
                }
                if !result.app.isAppleSystemApp {
                    Button("Uninstall\u{2026}", role: .destructive) { model.prepareUninstall(result) }
                        .disabled(model.isPreparingUninstall || model.installStates[result.id]?.isPending == true)
                }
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
    @Environment(AppModel.self) private var model
    let candidate: VersionCandidate
    let isBest: Bool
    let app: InstalledApp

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
                if let url = candidate.pageURL, url != candidate.releaseNotesURL { Link("Web page", destination: url) }
                Spacer()
                // Matches the app made itself (its own feed or receipt)
                // need no review.
                if candidate.matchStrength < .embedded {
                    if candidate.matchStrength <= .name, candidate.replacement == nil {
                        Button("Confirm") { model.confirm(candidate, for: app) }
                            .help("This is the right app; trust this source.")
                    }
                    Button("Not This App") { model.reject(candidate, for: app) }
                        .help("Ignore this source for this app.")
                }
            }
            .font(.caption)
            .buttonStyle(.link)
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
        case .unknown, .unsupported, .system, .managed, .ignored: .secondary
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
    var bundleIdentifier: String? = nil
    var size: CGFloat = 18

    /// The app at `path`, or wherever the bundle ID lives now (an app that
    /// was renamed or moved by an update).
    private var resolvedPath: String {
        if FileManager.default.fileExists(atPath: path) { return path }
        if let id = bundleIdentifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return url.path
        }
        return path
    }

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: resolvedPath))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

/// The user's choices for one app: ignore, beta releases, and where to look.
private struct AppSettingsView: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp

    @State private var github = ""
    @State private var tagPrefix = ""
    @State private var cask = ""

    var body: some View {
        let pref = model.preference(for: app)
        VStack(alignment: .leading, spacing: 8) {
            Text("Settings for This App").font(.headline)
            IgnoreControls(app: app, pref: pref)
            Toggle("Include beta releases", isOn: Binding(
                get: { pref.channels.contains("beta") },
                set: { model.setBetaChannel($0, for: app) }
            ))
            .help("Follow the beta channel where a source has one: Sparkle channels, electron-updater beta feeds, GitHub pre-releases and Homebrew @beta casks.")

            Toggle("Mute notifications", isOn: Binding(
                get: { pref.muted },
                set: { model.setMuted($0, for: app) }
            ))
            .help("Still listed under Updates, but background checks don't announce it.")
            Toggle("Install updates automatically", isOn: Binding(
                get: { pref.autoInstall },
                set: { model.setAutoInstall($0, for: app) }
            ))
            .help("Background checks install this app's updates when they can finish without you (not installer packages or App Store pages). The same safety checks apply.")

            if !pref.trustedPackageSigners.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Trusted installer signers").font(.subheadline.weight(.semibold))
                    ForEach(pref.trustedPackageSigners.sorted(), id: \.self) { team in
                        HStack {
                            Text(team).monospaced()
                            Spacer()
                            Button("Forget") { model.forgetSigner(team, for: app) }
                                .buttonStyle(.link)
                        }
                    }
                    Text("Installer packages signed by these Team IDs open without asking, even though the app itself is signed by \(app.teamIdentifier ?? "another developer").")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            DisclosureGroup("Sources") {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        Text("GitHub").foregroundStyle(.secondary)
                        TextField("owner/repo", text: $github)
                    }
                    GridRow {
                        Text("Tag prefix").foregroundStyle(.secondary)
                        TextField("e.g. desktop-v", text: $tagPrefix)
                    }
                    GridRow {
                        Text("Homebrew cask").foregroundStyle(.secondary)
                        TextField("token", text: $cask)
                    }
                }
                .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Save and Check") {
                        model.setMappings(github: github, tagPrefix: tagPrefix, cask: cask, for: app)
                    }
                    .disabled(!changed(pref))
                }
            }
            .font(.callout)
        }
        .onAppear {
            github = pref.githubRepository ?? ""
            tagPrefix = pref.githubTagPrefix ?? ""
            cask = pref.caskToken ?? ""
        }
    }

    private func changed(_ pref: AppPreference) -> Bool {
        github != (pref.githubRepository ?? "") || tagPrefix != (pref.githubTagPrefix ?? "") || cask != (pref.caskToken ?? "")
    }
}

/// Choices for how long to ignore something.
enum IgnorePeriod: CaseIterable, Identifiable {
    case day, week, month, forever

    var id: Self { self }

    var title: String {
        switch self {
        case .day: "For a Day"
        case .week: "For a Week"
        case .month: "For a Month"
        case .forever: "Permanently"
        }
    }

    var until: Date? {
        let calendar = Calendar.current
        switch self {
        case .day: return calendar.date(byAdding: .day, value: 1, to: Date())
        case .week: return calendar.date(byAdding: .weekOfYear, value: 1, to: Date())
        case .month: return calendar.date(byAdding: .month, value: 1, to: Date())
        case .forever: return nil
        }
    }
}

/// "Skip 3.0.24 ▾": hide this version until a newer one comes out.
struct SkipVersionMenu: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    let version: String

    var body: some View {
        Menu("Skip \(version)") {
            Section("Hide this version; a newer release shows again") {
                ForEach(IgnorePeriod.allCases) { period in
                    Button(period == .forever ? "Until a Newer Release" : period.title) {
                        model.skip(version, of: app, until: period.until)
                    }
                }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.callout)
    }
}

/// Ignore the whole app, for good or for a while; and the skipped versions.
private struct IgnoreControls: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    let pref: AppPreference

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if pref.ignored {
                    Label("Ignored", systemImage: "eye.slash")
                } else if let until = pref.ignoredUntil, until > Date() {
                    Label("Ignored until \(until.formatted(date: .abbreviated, time: .shortened))", systemImage: "moon.zzz")
                } else {
                    Menu("Ignore This App") {
                        ForEach(IgnorePeriod.allCases) { period in
                            Button(period.title) { model.ignore(app, until: period.until) }
                        }
                    }
                    .fixedSize()
                }
                Spacer()
                if pref.isIgnored() {
                    Button("Stop Ignoring") { model.stopIgnoring(app) }
                        .buttonStyle(.link)
                }
            }
            ForEach(pref.skippedVersions, id: \.self) { skip in
                HStack {
                    Text(skip.until.map { "Skipping \(skip.version) until \($0.formatted(date: .abbreviated, time: .omitted))" }
                         ?? "Skipping \(skip.version) until a newer release")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Show Again") { model.unskip(skip.version, of: app) }
                        .buttonStyle(.link)
                }
            }
        }
    }
}
