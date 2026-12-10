import XCTest
@testable import UpdateKit

final class PackageCleanupTests: XCTestCase {
    private let appPath = "/Applications/Acme VPN.app"

    func testParsesPkgutilOutput() {
        XCTAssertEqual(PackageCleanup.owners(fromFileInfo: """
        volume: /
        path: /Applications/Acme VPN.app

        pkgid: com.acme.vpn.pkg
        pkg-version: 4.2.0
        install-time: 1765000000
        uid: 0

        pkgid: com.acme.shared
        """), ["com.acme.vpn.pkg", "com.acme.shared"])
        XCTAssertEqual(PackageCleanup.owners(fromFileInfo: "volume: /\npath: /tmp/x\n"), [])

        let info = PackageCleanup.info(fromPkgInfo: """
        package-id: com.acme.vpn.pkg
        version: 4.2.0
        volume: /
        location: Applications/..
        install-time: 1765000000
        """)
        XCTAssertEqual(info.version, "4.2.0")
        XCTAssertEqual(info.base, "/")
        XCTAssertEqual(info.installedAt, Date(timeIntervalSince1970: 1_765_000_000))
        XCTAssertEqual(PackageCleanup.info(fromPkgInfo: "volume: /\nlocation: Library/Application Support").base, "/Library/Application Support")
    }

    func testItemRoots() {
        func root(_ p: String, app: String? = nil) -> String? { PackageCleanup.itemRoot(for: p, appPath: app ?? appPath) }
        // Inside the app: removed with it.
        XCTAssertNil(root("/Applications/Acme VPN.app/Contents/MacOS/Acme VPN"))
        // The vendor's folder in a shared folder is one item.
        XCTAssertEqual(root("/Library/Application Support/Acme/VPN/profiles/a.xml"), "/Library/Application Support/Acme")
        XCTAssertEqual(root("/Library/LaunchDaemons/com.acme.vpnd.plist"), "/Library/LaunchDaemons/com.acme.vpnd.plist")
        XCTAssertEqual(root("/Library/PrivilegedHelperTools/com.acme.helper"), "/Library/PrivilegedHelperTools/com.acme.helper")
        XCTAssertEqual(root("/Library/Audio/Plug-Ins/HAL/AcmeAudio.driver/Contents/Info.plist"), "/Library/Audio/Plug-Ins/HAL/AcmeAudio.driver")
        // A bundle anywhere is one item; a loose file stays a file.
        XCTAssertEqual(root("/usr/local/acme/Acme.framework/Versions/A/Acme"), "/usr/local/acme/Acme.framework")
        XCTAssertEqual(root("/usr/local/bin/acmectl"), "/usr/local/bin/acmectl")
        XCTAssertEqual(root("/usr/local/share/man/man1/acmectl.1"), "/usr/local/share/man/man1/acmectl.1", "never the shared man folder")
        // Never system locations or other people's homes.
        XCTAssertNil(root("/System/Library/Extensions/x.kext"))
        XCTAssertNil(root("/usr/lib/libacme.dylib"))
        XCTAssertNil(root("/Users/someone/Library/x"))
        XCTAssertNil(root("/etc"), "too shallow")
        // A vendor folder holding the app isn't removed as a whole.
        let nested = "/Applications/Acme/Acme VPN.app"
        XCTAssertEqual(root("/Applications/Acme/Uninstall Acme.app/Contents/MacOS/u", app: nested), "/Applications/Acme/Uninstall Acme.app")
        XCTAssertEqual(root("/Applications/Acme/readme.txt", app: nested), "/Applications/Acme/readme.txt")
    }

    func testKinds() {
        XCTAssertEqual(PackageCleanup.kind(of: "/Library/LaunchDaemons/com.acme.vpnd.plist"), .backgroundService)
        XCTAssertEqual(PackageCleanup.kind(of: "/Users/me/Library/LaunchAgents/com.acme.agent.plist"), .backgroundService)
        XCTAssertEqual(PackageCleanup.kind(of: "/Library/PrivilegedHelperTools/com.acme.helper"), .helperTool)
        XCTAssertEqual(PackageCleanup.kind(of: "/usr/local/bin/acmectl"), .commandLineTool)
        XCTAssertEqual(PackageCleanup.kind(of: "/Library/Audio/Plug-Ins/HAL/AcmeAudio.driver"), .plugin)
        XCTAssertEqual(PackageCleanup.kind(of: "/Library/Extensions/Acme.kext"), .systemExtension)
        XCTAssertEqual(PackageCleanup.kind(of: "/Library/Application Support/Acme"), .supportFile)
        XCTAssertEqual(PackageCleanup.kind(of: "/Applications/Acme/Uninstall Acme.app"), .app)
        // RevoScan6's package lists "Applications/._RevoScan6.app": metadata, not an app.
        XCTAssertEqual(PackageCleanup.kind(of: "/Applications/._RevoScan6.app"), .supportFile)
        XCTAssertEqual(PackageCleanup.itemRoot(for: "/Applications/._RevoScan6.app", appPath: "/Applications/RevoScan6.app"),
                       "/Applications/._RevoScan6.app")
        XCTAssertTrue(PackageCleanup.isUninstaller("/Applications/Uninstall Acme.app"))
        XCTAssertFalse(PackageCleanup.isUninstaller("/Applications/._Uninstall Acme.app"))
    }

    /// A fake `pkgutil` for an app installed by one package.
    private func inspector(launchFolder: URL, existing: Set<String>? = nil) -> PackageInspector {
        let files = """
        Applications/Acme VPN.app/Contents/Info.plist
        Applications/Acme VPN.app/Contents/MacOS/Acme VPN
        Library/LaunchDaemons/com.acme.vpnd.plist
        Library/PrivilegedHelperTools/com.acme.helper
        Library/Application Support/Acme/VPN/vpnd
        Library/Application Support/Acme/VPN/profiles/default.xml
        Library/Application Support/Microsoft/MAU2.0/AutoUpdate.app/Contents/Info.plist
        Library/Extensions/AcmeTun.kext/Contents/Info.plist
        usr/local/bin/acmectl
        Applications/Uninstall Acme VPN.app/Contents/Info.plist
        """
        return PackageInspector(pkgutil: { args in
            // Like the real pkgutil: --only-files needs --files.
            if args.contains("--only-files"), !args.contains("--files") { throw ProcessRunner.Failure.exited(tool: "pkgutil", code: 1, output: "Usage: pkgutil") }
            if args.starts(with: ["--only-files", "--files"]) { return args.last == "com.acme.vpn.pkg" ? files : "" }
            switch (args.first ?? "", args.last ?? "") {
            case ("--file-info", "/Applications/Acme VPN.app"):
                return "volume: /\npath: /Applications/Acme VPN.app\n\npkgid: com.acme.vpn.pkg\n"
            case ("--file-info", "/Library/Application Support/Microsoft"):
                return "pkgid: com.acme.vpn.pkg\npkgid: com.microsoft.package.Microsoft_AutoUpdate.app\n"
            case ("--file-info", "/Applications/Other.app"):
                return "volume: /\npath: /Applications/Other.app\n"
            case ("--file-info", _):
                return "pkgid: com.acme.vpn.pkg\n"
            case ("--pkg-info", "com.acme.vpn.pkg"):
                return "package-id: com.acme.vpn.pkg\nversion: 4.2.0\nvolume: /\nlocation: \ninstall-time: 1765000000\n"
            default:
                throw ProcessRunner.Failure.exited(tool: "pkgutil", code: 1, output: "No receipt")
            }
        }, fileExists: { existing?.contains($0) ?? true }, launchFolders: [launchFolder])
    }

    private func launchFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("launch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        func plist(_ name: String, _ body: String) throws {
            try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>\(body)</dict></plist>
            """.utf8).write(to: dir.appendingPathComponent(name))
        }
        // Written by a postinstall script: runs code from the app.
        try plist("com.acme.vpn.agent.plist", "<key>Label</key><string>com.acme.vpn.agent</string><key>ProgramArguments</key><array><string>/Applications/Acme VPN.app/Contents/Helpers/agent</string><string>--daemon</string></array>")
        // Runs the package's helper tool.
        try plist("com.acme.helper.plist", "<key>Label</key><string>com.acme.helper</string><key>Program</key><string>/Library/PrivilegedHelperTools/com.acme.helper</string>")
        // Someone else's job: left alone.
        try plist("org.other.plist", "<key>Label</key><string>org.other</string><key>Program</key><string>/usr/local/bin/other</string>")
        return dir
    }

    func testInspectorFindsWhatThePackageAdded() async throws {
        let folder = try launchFolder()
        let found = await inspector(launchFolder: folder).cleanup(for: .make("Acme VPN", version: "4.2.0"))
        let cleanup = try XCTUnwrap(found)
        XCTAssertEqual(cleanup.receipts.map(\.id), ["com.acme.vpn.pkg"])
        XCTAssertEqual(cleanup.receipts.first?.version, "4.2.0")

        let byPath = Dictionary(uniqueKeysWithValues: cleanup.items.map { ($0.path, $0) })
        XCTAssertNil(byPath[appPath], "the app itself isn't a package item")
        XCTAssertEqual(byPath["/Library/LaunchDaemons/com.acme.vpnd.plist"]?.kind, .backgroundService)
        XCTAssertEqual(byPath["/Library/PrivilegedHelperTools/com.acme.helper"]?.kind, .helperTool)
        XCTAssertEqual(byPath["/Library/Application Support/Acme"]?.kind, .supportFile)
        XCTAssertEqual(byPath["/usr/local/bin/acmectl"]?.kind, .commandLineTool)
        XCTAssertEqual(byPath["/Library/Extensions/AcmeTun.kext"]?.kind, .systemExtension)
        XCTAssertFalse(byPath["/Library/Extensions/AcmeTun.kext"]!.isRemovable)
        // Shared with another package: kept.
        let shared = try XCTUnwrap(byPath["/Library/Application Support/Microsoft"])
        XCTAssertEqual(shared.sharedWith, ["com.microsoft.package.Microsoft_AutoUpdate.app"])
        XCTAssertFalse(shared.isRemovable)
        // Jobs that run the app's or the package's code, with labels.
        let agent = try XCTUnwrap(byPath[folder.appendingPathComponent("com.acme.vpn.agent.plist").path])
        XCTAssertEqual(agent.label, "com.acme.vpn.agent")
        XCTAssertNil(agent.packageID, "found through launchd, not the receipt")
        XCTAssertNotNil(byPath[folder.appendingPathComponent("com.acme.helper.plist").path])
        XCTAssertNil(byPath[folder.appendingPathComponent("org.other.plist").path])
        // The vendor's uninstaller is offered.
        XCTAssertEqual(cleanup.vendorUninstallers, ["/Applications/Uninstall Acme VPN.app"])
        XCTAssertEqual(cleanup.groups.first?.kind, .backgroundService)
    }

    func testMissingFilesAndAppsWithoutAPackage() async throws {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)")
        let found = await inspector(launchFolder: empty, existing: ["/usr/local/bin/acmectl"])
            .cleanup(for: .make("Acme VPN", version: "4.2.0"))
        let partial = try XCTUnwrap(found)
        XCTAssertEqual(partial.items.map(\.path), ["/usr/local/bin/acmectl"], "only what is still there")

        let none = await inspector(launchFolder: empty).cleanup(for: .make("Other", version: "1"))
        XCTAssertNil(none, "no receipt and no jobs: nothing to show")
    }

    func testForgetsOnlyFullyRemovedReceipts() throws {
        let items = [
            PackageItem(path: "/Library/LaunchDaemons/a.plist", kind: .backgroundService, packageID: "p", label: "a"),
            PackageItem(path: "/Library/Application Support/Acme", kind: .supportFile, packageID: "p"),
            PackageItem(path: "/Library/Extensions/A.kext", kind: .systemExtension, packageID: "p"),
            PackageItem(path: "/Library/Application Support/Shared", kind: .supportFile, packageID: "p", sharedWith: ["q"]),
        ]
        let cleanup = PackageCleanup(receipts: [.init(id: "p")], items: items)
        XCTAssertEqual(cleanup.removableItems.count, 2)
        XCTAssertEqual(cleanup.receiptsToForget(chosen: cleanup.removableItems), ["p"], "kept items don't block forgetting")
        XCTAssertEqual(cleanup.receiptsToForget(chosen: [items[0]]), [], "something it lists is left: keep the receipt")
    }

    func testRemovalScript() {
        let items = [
            PackageItem(path: "/Library/LaunchDaemons/com.acme.vpnd.plist", kind: .backgroundService, packageID: "p", label: "com.acme.vpnd"),
            PackageItem(path: "/Users/me/Library/LaunchAgents/com.acme.agent.plist", kind: .backgroundService, packageID: nil, label: "com.acme.agent"),
            PackageItem(path: "/Library/Application Support/Acme's Folder", kind: .supportFile, packageID: "p"),
            PackageItem(path: "/usr/local/acme/Acme.framework", kind: .supportFile, packageID: "p"),
            PackageItem(path: "/opt/other/Acme.framework", kind: .supportFile, packageID: "p"),
        ]
        let script = PackageCleanup.removalScript(items: items, forget: ["p"], uid: 501, trash: "/Users/me/.Trash", stamp: 7)
        let steps = script.components(separatedBy: "; ")
        XCTAssertEqual(steps[0], "/bin/launchctl bootout 'system/com.acme.vpnd' >/dev/null 2>&1")
        XCTAssertEqual(steps[1], "/bin/launchctl bootout 'gui/501/com.acme.agent' >/dev/null 2>&1", "services stop before files move")
        XCTAssertEqual(steps[4], #"/bin/mv -f '/Library/Application Support/Acme'\''s Folder' '/Users/me/.Trash/Acme'\''s Folder 7' 2>/dev/null"#)
        XCTAssertTrue(steps[5].hasSuffix("'/Users/me/.Trash/Acme 7.framework' 2>/dev/null"))
        XCTAssertTrue(steps[6].hasSuffix("'/Users/me/.Trash/Acme 7 1.framework' 2>/dev/null"), "same names don't collide")
        XCTAssertEqual(steps[7], "/usr/sbin/pkgutil --forget 'p' >/dev/null 2>&1")
        XCTAssertEqual(steps.last, "true")
    }

    /// Jump Desktop Connect: two audio drivers outside the app, and an
    /// uninstall script inside it.
    func testJumpDesktopConnectLayout() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jump-\(UUID().uuidString)", isDirectory: true)
        let resources = root.appendingPathComponent("Jump Desktop Connect.app/Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: resources.appendingPathComponent("uninstall_mac.sh"))
        try Data("#!/bin/sh\n".utf8).write(to: resources.appendingPathComponent("uninstall_mac_legacy.sh"))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var app = InstalledApp.make("Jump Desktop Connect", version: "9")
        app.path = root.appendingPathComponent("Jump Desktop Connect.app").path

        // (The app's own files are left out: the app sits in a temporary folder here.)
        let files = """
        Library/Audio/Plug-Ins/HAL/JumpAudio.driver/Contents/Info.plist
        Library/Audio/Plug-Ins/HAL/JumpAudio.driver/Contents/MacOS/JumpAudio
        Library/Audio/Plug-Ins/HAL/JumpAudioMic.driver/Contents/Info.plist
        Library/Audio/Plug-Ins/HAL/JumpAudioMic.driver/Contents/MacOS/JumpAudioMic
        """
        let inspector = PackageInspector(pkgutil: { args in
            if args.starts(with: ["--only-files", "--files"]) { return files }
            if args.first == "--pkg-info" { return "volume: /\nlocation: \nversion: 9\n" }
            if args.first == "--file-info", args.last == app.path { return "pkgid: com.p5sys.jump.connect\n" }
            return "pkgid: com.p5sys.jump.connect\n"
        }, fileExists: { _ in true }, launchFolders: [])
        let found = await inspector.cleanup(for: app)
        let cleanup = try XCTUnwrap(found)
        XCTAssertEqual(cleanup.items.map(\.path), ["/Library/Audio/Plug-Ins/HAL/JumpAudio.driver", "/Library/Audio/Plug-Ins/HAL/JumpAudioMic.driver"])
        XCTAssertEqual(Set(cleanup.items.map(\.kind)), [.plugin])
        XCTAssertEqual(cleanup.vendorUninstallers.map { ($0 as NSString).lastPathComponent }.sorted(), ["uninstall_mac.sh", "uninstall_mac_legacy.sh"])
        let script = resources.appendingPathComponent("uninstall_mac.sh").path
        XCTAssertEqual(PackageCleanup.uninstallCommand(for: script), "sudo /bin/sh \(Shell.quote(script))")
        XCTAssertNil(PackageCleanup.uninstallCommand(for: "/Applications/Uninstall Acme.app"), "apps are opened")
    }
}
