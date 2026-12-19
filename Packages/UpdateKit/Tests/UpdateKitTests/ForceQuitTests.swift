import XCTest
@testable import UpdateKit

final class ForceQuitTests: XCTestCase {
    private func write(_ plist: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
    }

    /// iStat Menus-style: a daemon registered from inside the app
    /// (BundleProgram), plus a LaunchAgent in a Library folder that runs the
    /// app's helper, and someone else's job.
    private func layout() throws -> (app: URL, daemons: URL, agents: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fq-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Applications/iStat Menus.app")
        let daemons = root.appendingPathComponent("Library/LaunchDaemons")
        let agents = root.appendingPathComponent("Library/LaunchAgents")
        try write(["Label": "com.bjango.istatmenus.daemon", "BundleProgram": "Contents/Library/LaunchServices/com.bjango.istatmenus.daemon",
                   "KeepAlive": true],
                  to: app.appendingPathComponent("Contents/Library/LaunchDaemons/com.bjango.istatmenus.daemon.plist"))
        try write(["Label": "com.bjango.istatmenus.agent", "ProgramArguments": [app.appendingPathComponent("Contents/MacOS/iStatMenusAgent").path, "-x"]],
                  to: agents.appendingPathComponent("com.bjango.istatmenus.agent.plist"))
        try write(["Label": "org.other", "Program": "/usr/local/bin/other"], to: daemons.appendingPathComponent("org.other.plist"))
        return (app, daemons, agents)
    }

    func testFindsJobsRunningTheAppsCode() throws {
        let (app, daemons, agents) = try layout()
        let jobs = ForceQuit.jobs(appPath: app.path, folders: [daemons, agents])
        XCTAssertEqual(jobs.map(\.label), ["com.bjango.istatmenus.daemon", "com.bjango.istatmenus.agent"])
        XCTAssertTrue(jobs[0].isDaemon)
        XCTAssertTrue(jobs[0].isInBundle, "registered from inside the app")
        XCTAssertEqual(jobs[0].program, app.appendingPathComponent("Contents/Library/LaunchServices/com.bjango.istatmenus.daemon").path)
        XCTAssertFalse(jobs[1].isDaemon)
        XCTAssertFalse(jobs[1].isInBundle)
        XCTAssertTrue(ForceQuit.needsAdministrator(jobs: jobs, othersProcesses: false), "a daemon runs as root")
        XCTAssertFalse(ForceQuit.needsAdministrator(jobs: [jobs[1]], othersProcesses: false))
        XCTAssertTrue(ForceQuit.needsAdministrator(jobs: [], othersProcesses: true))
    }

    func testScriptsStopThenKillAndRestoreOnlyOutsideJobs() throws {
        let (app, daemons, agents) = try layout()
        let jobs = ForceQuit.jobs(appPath: app.path, folders: [daemons, agents])
        XCTAssertEqual(ForceQuit.script(jobs: jobs, pids: [412, 413], uid: 501),
                       "/bin/launchctl bootout 'system/com.bjango.istatmenus.daemon' >/dev/null 2>&1; "
                       + "/bin/launchctl bootout 'gui/501/com.bjango.istatmenus.agent' >/dev/null 2>&1; "
                       + "/bin/kill -9 412 413 >/dev/null 2>&1; true")
        XCTAssertEqual(ForceQuit.script(jobs: [], pids: [], uid: 501), "true")
        let restore = try XCTUnwrap(ForceQuit.restoreScript(jobs: jobs, uid: 501))
        XCTAssertEqual(restore, "/bin/launchctl bootstrap 'gui/501' \(Shell.quote(jobs[1].plist)) >/dev/null 2>&1; true",
                       "the in-app daemon comes back when the app opens")
        XCTAssertNil(ForceQuit.restoreScript(jobs: [jobs[0]], uid: 501))
    }

    func testForceQuestionWording() {
        let app = InstalledApp.make("iStat Menus", version: "7.50")
        let daemon = RunningProcess(pid: 90, name: "com.bjango.istatmenus.daemon",
                                    executablePath: "/Applications/iStat Menus.app/Contents/Library/LaunchServices/com.bjango.istatmenus.daemon",
                                    kind: .process)
        let ask = QuitRequest(app: app, processes: [daemon], reason: .update)
        let force = QuitRequest(app: app, processes: [daemon], reason: .update, isForce: true)
        XCTAssertEqual(ask.title, "Quit iStat Menus to update it?")
        XCTAssertEqual(force.title, "com.bjango.istatmenus.daemon didn't quit. Force quit to update iStat Menus?")
        XCTAssertTrue(force.summary.contains("unsaved work in them is lost"))
        XCTAssertFalse(ask.isForce)
    }
}
