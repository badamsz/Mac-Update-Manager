import XCTest
@testable import UpdateKit

final class UninstallTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        for path in [
            "Library/Application Support/com.example.foo",
            "Library/Application Support/Foo",
            "Library/Caches/com.example.foo.ShipIt",
            "Library/Caches/com.example.foobar",         // another app sharing a prefix
            "Library/Containers/com.example.foo",
            "Library/Saved Application State/com.example.foo.savedState",
            "Library/Group Containers/ABCDE12345.com.example.shared",
            "Library/Application Support/Other",
        ] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data(repeating: 1, count: 2048).write(to: home.appendingPathComponent("Library/Application Support/Foo/data.bin"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Preferences"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: home.appendingPathComponent("Library/Preferences/com.example.foo.plist"))
        try Data("x".utf8).write(to: home.appendingPathComponent("Library/Preferences/com.example.foo.helper.plist"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func relative(_ leftovers: [Leftover]) -> [String] {
        leftovers.map { String($0.path.dropFirst(home.path.count + 1)) }
    }

    func testFindsDataByBundleIDAndName() {
        let app = InstalledApp.make("Foo", version: "1.0", bundleID: "com.example.foo")
        let found = LeftoverFinder.find(for: app, home: home)
        XCTAssertEqual(relative(found), [
            "Library/Application Support/Foo",
            "Library/Application Support/com.example.foo",
            "Library/Caches/com.example.foo.ShipIt",
            "Library/Containers/com.example.foo",
            "Library/Preferences/com.example.foo.helper.plist",
            "Library/Preferences/com.example.foo.plist",
            "Library/Saved Application State/com.example.foo.savedState",
        ])
        XCTAssertFalse(relative(found).contains("Library/Caches/com.example.foobar"), "a different app with a longer ID")
        XCTAssertFalse(relative(found).contains { $0.hasPrefix("Library/Group Containers") }, "shared containers only via the cask")
        XCTAssertEqual(found.first { $0.path.hasSuffix("Support/Foo") }?.size, 2048)
    }

    func testCaskZapPathsAddSharedItems() {
        let app = InstalledApp.make("Foo", version: "1.0", bundleID: "com.example.foo")
        let found = LeftoverFinder.find(for: app, zapPaths: [
            "~/Library/Group Containers/ABCDE12345.com.example.*",
            "/Library/Application Support/Foo",            // outside the home folder: left alone
            "~/Library/Application Support/Missing",
        ], home: home)
        XCTAssertTrue(relative(found).contains("Library/Group Containers/ABCDE12345.com.example.shared"))
        XCTAssertFalse(relative(found).contains { $0.contains("Missing") })
    }

    /// Jump Desktop Connect: the name match finds "Caches/Jump Desktop" and
    /// the cask's zap list names "Caches/Jump Desktop/jump.connect" inside it.
    func testNestedLeftoversAreListedOnce() throws {
        let inner = home.appendingPathComponent("Library/Caches/Foo/foo.connect")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1000).write(to: inner.appendingPathComponent("cache.db"))
        let app = InstalledApp.make("Foo", version: "1.0", bundleID: "com.example.foo")
        let found = LeftoverFinder.find(for: app, zapPaths: ["~/Library/Caches/Foo/foo.connect"], home: home)
        XCTAssertTrue(relative(found).contains("Library/Caches/Foo"))
        XCTAssertFalse(relative(found).contains("Library/Caches/Foo/foo.connect"), "inside a folder already listed")
        XCTAssertEqual(relative(found).filter { $0.hasPrefix("Library/Caches/Foo") }.count, 1, "so its size is counted once")
    }

    func testNothingForAppleApps() {
        var safari = InstalledApp.make("Safari", version: "26.0", bundleID: "com.apple.Safari")
        safari.path = "/Applications/Safari.app"
        XCTAssertTrue(safari.isAppleSystemApp ? LeftoverFinder.find(for: safari, home: home).isEmpty : true)
    }

    func testBrewErrorsAreSummarized() {
        let message = """
        ==> Downloading https://example.com/affinity.dmg
        Error: It seems there is already an App at '/Applications/Affinity.app'.
        /opt/homebrew/Library/Homebrew/brew.rb:147:in '<main>'
        You have disabled automatic updates and have not updated today.
        Do not report this issue until you've run `brew update` and tried again.
        """
        XCTAssertEqual(ProcessRunner.summarize(message), "It seems there is already an App at '/Applications/Affinity.app'.")
        XCTAssertEqual(ProcessRunner.summarize("just one line"), "just one line")
    }

    func testOldHistoryStillLoads() throws {
        let json = #"{"entries":[{"id":"\#(UUID().uuidString)","date":0,"appName":"VLC","appPath":"/Applications/VLC.app","fromVersion":"1","toVersion":"2","method":"x","restored":false,"notes":[]}]}"#
        let history = try JSONDecoder().decode(UpdateHistory.self, from: Data(json.utf8))
        XCTAssertEqual(history.entries.first?.kind, .appUpdate)
    }
}
