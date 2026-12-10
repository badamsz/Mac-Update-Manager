import XCTest
@testable import UpdateKit

final class QuitAndProgressTests: XCTestCase {
    private let zoom = "/Applications/zoom.us.app"

    private var processes: [RunningProcess] {
        [
            RunningProcess(pid: 10, name: "zoom.us", executablePath: "\(zoom)/Contents/MacOS/zoom.us", bundlePath: zoom, kind: .app),
            RunningProcess(pid: 11, name: "ZoomAutoUpdater", executablePath: "\(zoom)/Contents/Frameworks/ZoomAutoUpdater.app/Contents/MacOS/ZoomAutoUpdater",
                           bundlePath: "\(zoom)/Contents/Frameworks/ZoomAutoUpdater.app", kind: .backgroundApp),
            RunningProcess(pid: 12, name: "caphost", executablePath: "\(zoom)/Contents/Frameworks/caphost", kind: .process),
            // Same name prefix, different bundle: not Zoom's.
            RunningProcess(pid: 13, name: "zoom.us helper", executablePath: "/Applications/zoom.us.app.old/Contents/MacOS/x", kind: .process),
            RunningProcess(pid: 14, name: "Safari", executablePath: "/Applications/Safari.app/Contents/MacOS/Safari",
                           bundlePath: "/Applications/Safari.app", kind: .app),
            // Listed twice (NSWorkspace and the process table).
            RunningProcess(pid: 12, name: "caphost", executablePath: "\(zoom)/Contents/Frameworks/caphost", kind: .process),
        ]
    }

    func testFindsTheAppAndItsBackgroundProcesses() {
        let found = ProcessMatcher.blocking(processes, appPath: zoom + "/")
        XCTAssertEqual(found.map(\.pid), [10, 11, 12], "app first, then background app, then plain process; no duplicates")
        XCTAssertTrue(ProcessMatcher.includesApp(found, appPath: zoom))
        XCTAssertFalse(ProcessMatcher.includesApp(Array(found.dropFirst()), appPath: zoom), "helpers alone don't reopen the app")
        XCTAssertEqual(ProcessMatcher.blocking(processes, appPath: zoom, excludingPID: 10).map(\.pid), [11, 12])
        XCTAssertTrue(ProcessMatcher.blocking(processes, appPath: "/Applications/Nothing.app").isEmpty)
    }

    func testQuitRequestSummary() {
        let app = InstalledApp.make("zoom.us", version: "6.0")
        let all = ProcessMatcher.blocking(processes, appPath: zoom)
        let request = QuitRequest(app: app, processes: all, reason: .update)
        XCTAssertEqual(request.summary, "zoom.us and 2 background processes are running from zoom.us.")
        XCTAssertEqual(request.details, "zoom.us\nZoomAutoUpdater (in the background)\ncaphost (in the background)")
        let helperOnly = QuitRequest(app: app, processes: [all[2]], reason: .update)
        XCTAssertEqual(helperOnly.summary, "1 background process is running from zoom.us.")
    }

    func testTransferProgressText() {
        let half = TransferProgress(received: 40_100_000, expected: 80_200_000)
        XCTAssertEqual(half.fraction ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(half.summary, "50% · 40 MB of 80 MB")
        let small = TransferProgress(received: 1_234_567, expected: -1)
        XCTAssertNil(small.fraction, "a negative length means unknown")
        XCTAssertEqual(small.summary, "1.2 MB")
        XCTAssertEqual(TransferProgress(received: 900, expected: nil).text, "900 bytes")
    }

    func testThrottleKeepsReportsFew() {
        var throttle = TransferProgress.Throttle(interval: 0.25)
        let start = Date()
        func p(_ n: Int64) -> TransferProgress { TransferProgress(received: n, expected: 1000) }
        XCTAssertTrue(throttle.shouldReport(p(0), at: start), "the first report")
        XCTAssertFalse(throttle.shouldReport(p(500), at: start.addingTimeInterval(0.1)), "too soon")
        XCTAssertTrue(throttle.shouldReport(p(500), at: start.addingTimeInterval(0.3)))
        XCTAssertFalse(throttle.shouldReport(p(503), at: start.addingTimeInterval(0.6)), "same whole percent")
        XCTAssertTrue(throttle.shouldReport(p(1000), at: start.addingTimeInterval(0.61)), "the end, however soon")
        XCTAssertFalse(throttle.shouldReport(p(1000), at: start.addingTimeInterval(0.7)), "the end only once")
    }

    func testWorkQueueKeepsProgressOnlyWhileDownloading() {
        var queue = WorkQueue<String, Int>()
        queue.enqueue([(id: "a", job: 1)])
        let progress = TransferProgress(received: 5, expected: 10)
        queue.transfer("a", progress)
        XCTAssertNil(queue.transfers["a"], "queued, not downloading")
        _ = queue.next()
        queue.progress("a", .downloading)
        queue.transfer("a", progress)
        XCTAssertEqual(queue.transfers["a"], progress)
        queue.progress("a", .verifying)
        XCTAssertNil(queue.transfers["a"], "cleared when the download is done")
        queue.progress("a", .downloading)
        queue.transfer("a", progress)
        queue.finish("a", .failed("x"))
        XCTAssertNil(queue.transfers["a"])
        queue.transfer("a", progress)
        XCTAssertNil(queue.transfers["a"], "late reports are ignored")
    }

    func testReporterCanBeCalledFromItsOwnReport() {
        // The 0.1.2 hang: a report arriving while the lock was held. The
        // reporter must never hold its lock while calling out.
        let done = expectation(description: "nested report returns")
        final class Box: @unchecked Sendable { var reporter: TransferReporter?; var count = 0 }
        let box = Box()
        box.reporter = TransferReporter(interval: 0) { progress in
            box.count += 1
            if progress.received == 1 { box.reporter?.record(TransferProgress(received: 100, expected: 100)) }
        }
        DispatchQueue.global().async {
            box.reporter?.record(TransferProgress(received: 1, expected: 100))
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(box.count, 2)
    }

    func testReporterFromManyThreads() {
        final class Last: @unchecked Sendable {
            let lock = NSLock()
            var value: TransferProgress?
        }
        let last = Last()
        let reporter = TransferReporter(interval: 0) { p in last.lock.lock(); last.value = p; last.lock.unlock() }
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            reporter.record(TransferProgress(received: Int64(i), expected: 199))
        }
        reporter.record(TransferProgress(received: 199, expected: 199))
        last.lock.lock(); defer { last.lock.unlock() }
        XCTAssertNotNil(last.value)
    }
}
