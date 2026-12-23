import SwiftUI

/// Help > Mac Update Manager Help (⌘?).
struct HelpView: View {
    @State private var topic: HelpTopic? = .start

    var body: some View {
        NavigationSplitView {
            List(HelpTopic.allCases, selection: $topic) { topic in
                Label(topic.title, systemImage: topic.symbol).tag(topic)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let topic {
                        Text(topic.title).font(.largeTitle.weight(.semibold))
                        ForEach(Array(topic.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                            Text(LocalizedStringKey(paragraph))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(28)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 760, minHeight: 480)
    }
}

enum HelpTopic: String, CaseIterable, Identifiable, Hashable {
    case start, menuBar, sources, review, installing, uninstalling, safety, appManagement, history, homebrew, macPorts, commandLine, selfUpdate, files, troubleshooting

    var id: Self { self }

    var title: String {
        switch self {
        case .start: "Getting Started"
        case .menuBar: "Menu Bar and Background Checks"
        case .sources: "How Updates Are Found"
        case .review: "Needs Review and Your Choices"
        case .installing: "Installing Updates"
        case .uninstalling: "Uninstalling Apps"
        case .safety: "Safety Checks"
        case .appManagement: "App Management Permission"
        case .history: "History and Restore"
        case .homebrew: "Homebrew Command-Line Tools"
        case .macPorts: "MacPorts"
        case .commandLine: "The mum Command"
        case .selfUpdate: "Updating Mac Update Manager"
        case .files: "Settings and Files"
        case .troubleshooting: "Troubleshooting"
        }
    }

    var symbol: String {
        switch self {
        case .start: "sparkles"
        case .menuBar: "menubar.arrow.up.rectangle"
        case .sources: "magnifyingglass"
        case .review: "checkmark.seal"
        case .installing: "arrow.down.circle"
        case .uninstalling: "trash"
        case .safety: "lock.shield"
        case .appManagement: "hand.raised"
        case .history: "clock.arrow.circlepath"
        case .homebrew: "terminal"
        case .macPorts: "shippingbox"
        case .commandLine: "chevron.left.forwardslash.chevron.right"
        case .selfUpdate: "arrow.triangle.2.circlepath.circle"
        case .files: "folder"
        case .troubleshooting: "wrench.and.screwdriver"
        }
    }

    var paragraphs: [String] {
        switch self {
        case .start: [
            "Mac Update Manager looks at the apps in **/Applications** and **~/Applications**, asks several sources for the newest version of each, and installs updates for you.",
            "**Updates** lists apps with a newer version. **Needs Review** lists apps matched only by name — check that the match is right. **All Apps** shows everything, **Unsupported** the apps no source knows, **Ignored** the apps you've set aside, and **History** what was installed.",
            "Select an app to see, in the inspector on the right, what each source reports, how the update would be installed, and its settings. Press **⌘R** to check again.",
        ]
        case .menuBar: [
            "Mac Update Manager keeps running in the menu bar. The icon shows how many updates are waiting; click it for the list with **Update** buttons, **Update All**, outdated Homebrew formulae, and any macOS updates (shown for information — install those from Software Update).",
            "It checks every 6 hours (change this in **Settings › General**). macOS may put a check off a little while on battery or when the Mac is busy. When you install or change an app, it's re-checked within seconds.",
            "**Notifications:** one per check, for updates you haven't been told about, with **Update All** and **Show**. Nothing is announced while you're using the app or during quiet hours (**Settings › Notifications**). To silence one app, turn on **Mute notifications** in its settings.",
            "**Automatic updates:** turn on **Install updates automatically** for an app to have background checks install its updates — only those that can finish without you, never installer packages or App Store pages. **Settings › Automatic Updates** lists these apps and can upgrade Homebrew formulae automatically too.",
            "Turn on **Open at login** in Settings to start in the menu bar without a window. It only works for the copy in your Applications folder. If macOS refuses (\"Operation not permitted\"), Mac Update Manager is turned off under System Settings › General › Login Items & Extensions: **Open Login Items Settings** takes you there. Closing the window keeps Mac Update Manager running there (and hides its Dock icon, if you choose). Use **Quit** in the menu bar menu to stop it.",
        ]
        case .sources: [
            "Each app is checked against every source that applies:",
            "• **Sparkle** — the update feed built into many Mac apps.\n• **Mac App Store** — for apps installed from the App Store.\n• **Electron updater** — the feed built into many Electron apps.\n• **Homebrew casks** — Homebrew's catalogue of Mac apps.\n• **GitHub Releases** — for apps whose code lives on GitHub.\n• **winget catalog** — Windows package data, used only as a hint for apps nothing else knows.",
            "A source's answer counts for more the more surely it recognised the app: from a feed inside the app, by bundle ID, by name, or by a guess. Between equally sure answers, the vendor's own feed beats the App Store, then GitHub, then Homebrew, then winget.",
            "**Confidence** is high for in-app and bundle-ID matches, medium for name matches and low for guesses. A guess alone only ever shows **Possibly newer**, never **Update available**, and is never installed.",
        ]
        case .review: [
            "Apps matched only by name appear in **Needs Review**. In the inspector, **Confirm** a source to trust its match, or choose **Not This App** to drop it (Undo brings it back).",
            "**Ignore This App** hides an app permanently or for a day, a week or a month. **Skip** (under the verdict, or by right-clicking) hides just the version on offer — for good or for a while — and the skip clears itself as soon as a newer release comes out. Ignored apps and skipped versions are listed under **Ignored**, with **Stop Ignoring** and **Show Again**.",
            "Under **Settings for This App** you can also follow its beta releases, or point it at a GitHub repository (and tag prefix) or a Homebrew cask when the automatic match is wrong.",
        ]
        case .installing: [
            "Click **Update to …** in the inspector, right-click an app, or use **Update All** in the toolbar. Updates install one at a time; progress shows in the Status column, and apps you updated stay in the list until you check again.",
            "Each update uses the most trustworthy way available:",
            "1. Apps their vendor's updater manages (Microsoft AutoUpdate, Adobe, JetBrains Toolbox) are left to it.\n2. App Store apps update through the App Store.\n3. Apps installed with Homebrew update with `brew upgrade --cask` (or `brew reinstall` when Homebrew already lists the new version). If Homebrew needs your administrator password — for an app owned by the system, such as Google Chrome, or a cask with an installer package — macOS asks with its password dialog; the password goes straight to Homebrew's `sudo`.\n4. Otherwise the new version is downloaded — preferring a Sparkle feed, then an Electron feed, then Homebrew's download, then the GitHub release.",
            "Before an app is replaced, you're asked to quit it and the background processes running from it — menu bar helpers, updaters, XPC services — with **Quit and Update**, **Always Quit Without Asking** or **Cancel**. Turn on **Quit apps and their background processes without asking** in Settings › General to skip the question. Each is asked to quit normally, so an app with unsaved work can ask you to save it, and the app reopens afterwards. Automatic updates leave open apps alone unless that setting is on. The same happens before a Homebrew upgrade.",
            "If something still hasn't quit — often a background service macOS keeps running, such as iStat Menus' daemon — you're asked whether to **Force Quit** it. Its background service is stopped (otherwise macOS would start it again at once), the process is stopped, and the service starts again after the update (or when the app opens). Unsaved work in it is lost, and one that belongs to the system asks for your password. **Force quit what doesn't quit when asked** in Settings › General skips the question; automatic updates never force quit.",
            "While a download runs, the Status column, the inspector and the menu bar show how far it's got, when the server says how big the file is. The old version goes to the Trash. An app updated from Homebrew's download is then handed to Homebrew (adopted), so later updates go through `brew`.",
            "**Installer packages** (.pkg) are checked and then opened in Installer for you to finish.",
        ]
        case .uninstalling: [
            "Choose **Uninstall…** in an app's inspector, or right-click it. You're asked before the app and its background processes are quit (unless you quit without asking); they're only force quit if you choose Force Quit.",
            "Apps Homebrew installed are removed with `brew uninstall --cask`. Everything else goes to the Trash, and **Restore** in History puts it back while it's still there.",
            "Turn on **Also move its settings and data to the Trash** to remove what the app keeps in your Library — preferences, caches, containers and similar, found by its bundle ID and from its Homebrew cask's list. Untick anything you want to keep. These go to the Trash too, so Finder's **Put Back** can return them.",
            "If an installer package put the app in place, the sheet lists what the package added outside the app, grouped: background services, helper tools, command-line tools, plug-ins and support files. They're found from the package's receipt, along with background jobs its setup script added that run the app's code. **Also remove what its installer added** is on by default and asks for your password once: background services are stopped, everything goes to the Trash, and the package's receipt is removed once nothing it lists is left. Untick anything you want to keep.",
            "Files another package also installed, and system extensions, are shown with a lock and left alone (remove system extensions in System Settings › General › Login Items & Extensions). If the developer ships an uninstaller, **Open** it instead — it may know more. When it's a script (Jump Desktop Connect's `uninstall_mac.sh`, for example), the sheet shows the Terminal command to run it, with **Copy**. **Restore** in History puts back only the app, not these. Apps that are part of macOS can't be uninstalled.",
            "Homebrew formulae: right-click one in **Command-Line Tools** and choose **Uninstall**. Homebrew won't remove a formula other formulae need.",
        ]
        case .safety: [
            "Before an app is replaced, the download must match its published checksum or signature (Sparkle Ed25519, SHA-512 or SHA-256) where one exists, and the new app must have a valid code signature from the **same developer (Team ID)** with the **same bundle ID** and a **newer version**.",
            "An installer package signed by a different developer than the installed app is refused unless the download also matched a checksum or signature and Apple notarized it. Then you're shown who signed it and can open it once or always trust that signer for that app. Trusted signers are listed, with **Forget**, in the app's settings.",
            "If a vendor's server still serves the version you already have (common with download links that don't include a version), the update stops and says so.",
        ]
        case .appManagement: [
            "macOS only lets an updater replace other developers' apps once it's allowed in **System Settings › Privacy & Security › App Management**. There's no way for an app to ask for this ahead of time.",
            "Mac Update Manager tests the permission after the first check and before **Update All**, by creating and deleting an empty file inside one of your apps; macOS shows its prompt then. While it's off, a banner links to the setting. You can also use **Mac Update Manager › Check App Management Permission** and **Open App Management Settings…**.",
            "After turning it on, quit and reopen Mac Update Manager. Updates through Homebrew, the App Store or Installer don't need it. The `mum` command runs under your terminal app, so the terminal needs the permission instead.",
        ]
        case .history: [
            "**History** lists every update with how it was installed. Select one to see the details.",
            "**Restore** puts the previous version back from the Trash (the newer one goes to the Trash), as long as it's still there. If the update had handed the app to Homebrew, Homebrew's record is removed too. Updates done by Homebrew or the App Store can't be restored this way.",
        ]
        case .homebrew: [
            "**Command-Line Tools** lists your Homebrew formulae, with outdated ones first. Click **Upgrade** on a row, right-click several, or use **Upgrade All**. Pinned formulae are left alone.",
            "Upgrades run `brew upgrade --formula` one formula at a time and are recorded in History.",
        ]
        case .macPorts: [
            "If MacPorts is installed, the **Ports** section lists your ports with outdated ones first, their variants, and whether each came in as a dependency. **Upgrade** a row, right-click several, or use **Upgrade All**; right-click to **Uninstall** (MacPorts refuses if other ports depend on it).",
            "MacPorts runs as an administrator, so each upgrade, removal or sync asks for your password once. Upgrades can take a while when MacPorts builds from source; they're recorded in History.",
            "MacPorts only knows about new versions after its ports tree is synced. The top of the section says when that last happened; **Sync Ports Tree** runs `port selfupdate`.",
            "Apps MacPorts installed in /Applications/MacPorts show as **Updated by MacPorts**: update or remove them through their port, never directly, so MacPorts' records stay right.",
        ]
        case .commandLine: [
            "Choose **Mac Update Manager › Install Command-Line Tool…** to add `mum` to /usr/local/bin. It reads the same settings and history as the app.",
            "`mum check` — apps with updates (`--all` for every app, `--json` for details)\n`mum update APP…` or `mum update --all` — install updates (`--dry-run` shows the plan, `--yes` skips the question)\n`mum history` and `mum restore N`\n`mum uninstall APP` (`--zap` for its settings and data), `mum brew uninstall FORMULA`\n`mum brew` — outdated formulae; `mum brew upgrade FORMULA…` or `--all`\n`mum ignore APP --for 7d` or `--version V`, `mum unignore APP` — ignore an app or skip a version\n`mum github-token set` — save a GitHub token\n`mum permissions` — test App Management for your terminal\n`mum macos` — macOS updates from Software Update\n`mum help COMMAND` — details for any command\n`mum scan` — the app inventory",
        ]
        case .selfUpdate: [
            "Mac Update Manager looks for new versions of itself in its GitHub releases (github.com/badamsz/Mac-Update-Manager) with each background check. A new version shows as a strip above the list, in the menu bar menu and as a notification. **What's New…** shows the release notes with **Install and Relaunch**, **Skip This Version** and **Later**.",
            "To check yourself, choose **Mac Update Manager › Check for a New Version of Mac Update Manager…**, or **Check Now** in Settings › General. Turn on **Include beta versions** there to get pre-releases; a beta tester is always offered the final release.",
            "The new version is checked like any other update — GitHub's SHA-256 checksum, the code signature, the developer (Team ID), the bundle ID and a newer version — then the current copy goes to the Trash and the app relaunches. History lists it, so **Restore** can put the previous version back.",
            "Opened straight from Downloads or a disk image, macOS runs the app from a read-only copy that can't be replaced: move it to Applications first.",
        ]
        case .files: [
            "Per-app settings: `~/Library/Application Support/com.badamsz.MacUpdateManager/preferences.json`\nHistory: `…/com.badamsz.MacUpdateManager/history.json`\nCaches and downloads: `~/Library/Caches/com.badamsz.MacUpdateManager`",
            "Deleting the cache folder is safe; it's rebuilt on the next check.",
        ]
        case .troubleshooting: [
            "**An update failed.** Select the app; the inspector shows the full message. The Status column keeps it until you check again.",
            "**\"Can't replace apps\"** — turn on App Management (see that topic), then reopen the app.",
            "**An update keeps coming back.** If the status said **Finish in Installer**, the update only counts once you've completed it there. If a new app *replaces* yours (RealVNC Viewer became RealVNC Connect), the list says so: installing the new app doesn't update the old one — switch to it from its web page, then uninstall or ignore the old app.",
            "**A wrong version is shown.** Choose **Not This App** on the source that's wrong, or set the right GitHub repository or Homebrew cask in the app's settings.",
            "**Diagnostics:** Mac Update Manager logs problems it works around (a source it couldn't reach, a file it couldn't write) to the system log. In Console.app, search for the subsystem **com.badamsz.MacUpdateManager**.",
            "**Source problems** at the bottom of the sidebar lists sources that couldn't be reached during the last check. If GitHub shows up there with HTTP 403 or 429, add a GitHub token in **Settings › GitHub**: it raises GitHub's hourly limit and lets GitHub downloads be checked against their published SHA-256.",
        ]
        }
    }
}

/// Replaces the Help menu's default item.
struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Mac Update Manager Help") { openWindow(id: "help") }
                .keyboardShortcut("?", modifiers: .command)
        }
    }
}
