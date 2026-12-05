import XCTest
@testable import UpdateKit

final class LibraryTests: XCTestCase {
    private func result(_ name: String, _ status: UpdateStatus, path: String? = nil) -> AppCheckResult {
        var app = InstalledApp.make(name, version: "1.0", bundleID: "com.example.\(name.lowercased())")
        if let path { app.path = path }
        var r = Resolver().resolve(app, candidates: [])
        r.status = status
        return r
    }

    func testWorkQueueRunsInOrderAndKeepsResults() {
        var queue = WorkQueue<String, Int>()
        XCTAssertEqual(queue.enqueue([(id: "a", job: 1), (id: "b", job: 2)]), 2)
        XCTAssertEqual(queue.enqueue([(id: "a", job: 1)]), 0, "already queued")
        XCTAssertEqual(queue["a"], .queued)

        let first = queue.next()
        XCTAssertEqual(first?.id, "a")
        XCTAssertEqual(queue["a"], .running(.preparing))
        queue.progress("a", .downloading)
        XCTAssertEqual(queue["a"], .running(.downloading))
        queue.finish("a", .done("Updated"))
        queue.progress("a", .verifying)
        XCTAssertEqual(queue["a"], .done("Updated"), "late progress doesn't overwrite the result")
        XCTAssertEqual(queue.enqueue([(id: "a", job: 1)]), 1, "finished jobs can run again")

        queue.cancelWaiting()
        XCTAssertNil(queue["b"])
        XCTAssertNil(queue["a"])
        XCTAssertFalse(queue.hasWaiting)

        queue.enqueue([(id: "c", job: 3)])
        _ = queue.next()
        queue.finish("c", .failed("no"))
        queue.enqueue([(id: "d", job: 4)])
        queue.clearFinished()
        XCTAssertNil(queue["c"])
        XCTAssertEqual(queue["d"], .queued)
    }

    func testWorkQueueBeginRunsOutsideTheQueue() {
        var queue = WorkQueue<String, Int>()
        XCTAssertTrue(queue.begin("a", .removing))
        XCTAssertEqual(queue["a"], .running(.removing))
        XCTAssertFalse(queue.hasWaiting)
        XCTAssertFalse(queue.begin("a", .removing), "already running")
        queue.enqueue([(id: "b", job: 2)])
        XCTAssertFalse(queue.begin("b", .removing), "already queued")
        queue.remove("a")
        XCTAssertNil(queue["a"])
    }

    func testSectionsSearchAndCounts() {
        let all = [
            result("Alpha", .updateAvailable), result("Beta", .possiblyNewer), result("Gamma", .upToDate),
            result("Delta", .unsupported), result("Epsilon", .unknown), result("Zeta", .ignored),
        ]
        XCTAssertEqual(ResultList.results(all, in: .updates).map(\.app.name), ["Alpha", "Beta"])
        XCTAssertEqual(ResultList.results(all, in: .unsupported).map(\.app.name), ["Delta", "Epsilon"])
        XCTAssertEqual(ResultList.results(all, in: .ignored).map(\.app.name), ["Zeta"])
        XCTAssertEqual(ResultList.results(all, in: .all, search: "ta").map(\.app.name), ["Beta", "Delta", "Zeta"])
        XCTAssertEqual(ResultList.results(all, in: .all, search: "com.example.gamma").map(\.app.name), ["Gamma"])
        XCTAssertTrue(ResultList.results(all, in: .history).isEmpty)

        let gammaID = all[2].id
        XCTAssertEqual(ResultList.results(all, in: .updates, keeping: [gammaID]).map(\.app.name), ["Alpha", "Beta", "Gamma"],
                       "an app just updated stays in the list")
        XCTAssertEqual(ResultList.menuBar([all[1], all[2], all[0]], keeping: [gammaID]).map(\.app.name), ["Alpha", "Beta", "Gamma"])

        let tools = [CLIToolResult(name: "zsh", installedVersion: "1", latestVersion: "2", isOutdated: true, isPinned: false),
                     CLIToolResult(name: "git", installedVersion: "1", latestVersion: "1", isOutdated: false, isPinned: false),
                     CLIToolResult(name: "awk", installedVersion: "1", latestVersion: "2", isOutdated: true, isPinned: false)]
        XCTAssertEqual(ResultList.tools(tools).map(\.name), ["awk", "zsh", "git"])
        XCTAssertEqual(ResultList.tools(tools, search: "G").map(\.name), ["git"])

        let counts = ResultList.Counts(results: all, tools: tools)
        XCTAssertEqual(counts.updates, 2)
        XCTAssertEqual(counts.pending, 1)
        XCTAssertEqual(counts.unsupported, 2)
        XCTAssertEqual(counts.ignored, 1)
        XCTAssertEqual(counts.outdatedTools, 2)
    }

    func testRescanMergeReplacesChangedAndDropsRemoved() {
        let run = CheckRun(results: [result("A", .upToDate, path: "/Applications/A.app"),
                                     result("B", .updateAvailable, path: "/Applications/B.app"),
                                     result("C", .upToDate, path: "/Applications/C.app")], issues: [])
        let partial = CheckRun(results: [result("B", .upToDate, path: "/Applications/B.app"),
                                         result("D", .updateAvailable, path: "/Applications/D.app")], issues: [])
        let merged = run.merging(partial, changed: ["/Applications/B.app", "/Applications/D.app"],
                                 present: ["/Applications/A.app", "/Applications/B.app", "/Applications/D.app"])
        XCTAssertEqual(merged.results.map(\.app.name).sorted(), ["A", "B", "D"])
        XCTAssertEqual(merged.results.first { $0.app.name == "B" }?.status, .upToDate)
    }

    func testNotificationDelivery() {
        XCTAssertEqual(NotificationPlanner.delivery(appIsActive: true, notificationsEnabled: true, quietNow: false), .markSeen)
        XCTAssertEqual(NotificationPlanner.delivery(appIsActive: false, notificationsEnabled: true, quietNow: false), .post)
        XCTAssertEqual(NotificationPlanner.delivery(appIsActive: false, notificationsEnabled: true, quietNow: true), .hold)
        XCTAssertEqual(NotificationPlanner.delivery(appIsActive: false, notificationsEnabled: false, quietNow: false), .hold)
    }

    func testWhichPlansReplaceBundles() {
        let app = InstalledApp.make("VLC", version: "1", bundleID: "org.videolan.vlc")
        let url = URL(string: "https://e.com/vlc.dmg")!
        XCTAssertTrue(UpdatePlan(app: app, targetVersion: "2", method: .download(DownloadSpec(url: url, source: .homebrewCask, version: "2"))).replacesBundle)
        XCTAssertFalse(UpdatePlan(app: app, targetVersion: "2", method: .homebrewCask(token: "vlc")).replacesBundle)
    }
}
