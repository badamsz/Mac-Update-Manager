import Foundation

/// How far a download has got.
public struct TransferProgress: Sendable, Equatable {
    public var received: Int64
    /// Nil when the server didn't send a length.
    public var expected: Int64?

    public init(received: Int64, expected: Int64?) {
        self.received = max(0, received)
        self.expected = expected.flatMap { $0 > 0 ? $0 : nil }
    }

    /// 0…1, when the length is known.
    public var fraction: Double? {
        guard let expected else { return nil }
        return min(1, Double(received) / Double(expected))
    }

    /// "12.3 MB of 80.1 MB", or "12.3 MB" without a length.
    public var text: String {
        let got = Self.bytes(received)
        guard let expected else { return got }
        return "\(got) of \(Self.bytes(expected))"
    }

    /// "45% · 12.3 MB of 80.1 MB".
    public var summary: String {
        guard let fraction else { return text }
        return "\(Int((fraction * 100).rounded(.down)))% · \(text)"
    }

    static func bytes(_ count: Int64) -> String {
        let units = ["bytes", "KB", "MB", "GB"]
        var value = Double(count)
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        if unit == 0 { return "\(count) bytes" }
        return String(format: value < 10 ? "%.1f %@" : "%.0f %@", value, units[unit])
    }

    /// Keeps progress reports to a few a second: the first, then each new
    /// whole percent (or 1 MB without a length) at least `interval` apart,
    /// and always the last.
    public struct Throttle: Sendable {
        public var interval: TimeInterval
        private var last: TransferProgress?
        private var lastTime: Date?

        public init(interval: TimeInterval = 0.25) {
            self.interval = interval
        }

        public mutating func shouldReport(_ progress: TransferProgress, at now: Date = Date()) -> Bool {
            guard decide(progress, at: now) else { return false }
            last = progress
            lastTime = now
            return true
        }

        private func decide(_ progress: TransferProgress, at now: Date) -> Bool {
            guard let last, let lastTime else { return true }
            if let expected = progress.expected, progress.received >= expected { return last != progress }
            guard now.timeIntervalSince(lastTime) >= interval else { return false }
            if let f = progress.fraction, let g = last.fraction { return Int(f * 100) != Int(g * 100) }
            return progress.received - last.received >= 1_000_000
        }
    }
}

/// Passes download progress on, a few times a second. Safe to call from any
/// thread, and from inside its own `report` closure: the lock only guards
/// the throttle and is never held while calling out.
public final class TransferReporter: @unchecked Sendable {
    private let report: @Sendable (TransferProgress) -> Void
    private let lock = NSLock()
    private var throttle: TransferProgress.Throttle

    public init(interval: TimeInterval = 0.25, report: @escaping @Sendable (TransferProgress) -> Void) {
        self.report = report
        throttle = TransferProgress.Throttle(interval: interval)
    }

    public func record(_ progress: TransferProgress, at now: Date = Date()) {
        lock.lock()
        let send = throttle.shouldReport(progress, at: now)
        lock.unlock()
        if send { report(progress) }
    }
}
