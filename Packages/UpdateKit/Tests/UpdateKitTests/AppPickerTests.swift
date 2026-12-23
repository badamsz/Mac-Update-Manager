import XCTest
@testable import UpdateKit

final class AppPickerTests: XCTestCase {
    private func makeApp(_ name: String, bundleID: String, in folder: URL) throws {
        let contents = folder.appendingPathComponent("\(name).app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleName": name, "CFBundleShortVersionString": "1.0"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    /// PreForm's disk image: FormWashCureUpdater.app sorts before PreForm.app.
    private func preformImage() throws -> URL {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("PreForm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: mount) }
        try makeApp("FormWashCureUpdater", bundleID: "com.formlabs.FormWashCureUpdater", in: mount)
        try makeApp("PreForm", bundleID: "com.formlabs.PreForm", in: mount)
        try FileManager.default.createSymbolicLink(at: mount.appendingPathComponent("Applications"),
                                                   withDestinationURL: URL(fileURLWithPath: "/Applications"))
        try Data().write(to: mount.appendingPathComponent("COPYRIGHT.txt"))
        return mount
    }

    func testPicksTheAppBeingUpdatedFromSeveral() throws {
        let mount = try preformImage()
        XCTAssertEqual(AppPicker.apps(in: mount, depth: 2).map(\.lastPathComponent), ["FormWashCureUpdater.app", "PreForm.app"],
                       "the Applications link isn't followed")
        let preform = InstalledApp.make("PreForm", version: "3.65.2", bundleID: "com.formlabs.PreForm")
        XCTAssertEqual(AppPicker.pick(in: mount, matching: preform, depth: 2)?.lastPathComponent, "PreForm.app")
        // Matched by file name when the bundle ID isn't known.
        var named = InstalledApp.make("PreForm", version: "3.65.2")
        named.bundleIdentifier = nil
        XCTAssertEqual(AppPicker.pick(in: mount, matching: named, depth: 2)?.lastPathComponent, "PreForm.app")
        // Neither matches and there are several: none, so nothing wrong is installed.
        let other = InstalledApp.make("Other", version: "1", bundleID: "com.example.other")
        XCTAssertNil(AppPicker.pick(in: mount, matching: other, depth: 2))
        XCTAssertEqual(AppPicker.pick(in: mount, matching: nil, depth: 2)?.lastPathComponent, "FormWashCureUpdater.app")
    }

    func testOnlyAppIsTakenEvenIfRenamed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("one-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try makeApp("Foo 2", bundleID: "com.example.foo2", in: folder.appendingPathComponent("nested"))
        let foo = InstalledApp.make("Foo", version: "1", bundleID: "com.example.foo")
        XCTAssertEqual(AppPicker.pick(in: folder, matching: foo)?.lastPathComponent, "Foo 2.app",
                       "the only app; the bundle ID check decides whether it may replace Foo")
    }

    /// Jump Desktop Connect's disk image: the package Homebrew runs is hidden.
    func testFindsTheNamedPackageEvenWhenHidden() throws {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("Jump-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: mount) }
        for name in [".jdc.sparkle_guided.pkg", "._.jdc.sparkle_guided.pkg", "Other.pkg", "Read Me.rtf"] {
            try Data().write(to: mount.appendingPathComponent(name))
        }
        XCTAssertEqual(AppPicker.package(in: mount, named: [".jdc.sparkle_guided.pkg"])?.lastPathComponent,
                       ".jdc.sparkle_guided.pkg")
        XCTAssertEqual(AppPicker.package(in: mount, named: [])?.lastPathComponent, "Other.pkg",
                       "without a name, only visible packages")
        XCTAssertNil(AppPicker.package(in: mount, named: ["Missing.pkg"]), "a named package is the only one taken")
        XCTAssertTrue(AppPicker.apps(in: mount, depth: 2).isEmpty)
    }
}
