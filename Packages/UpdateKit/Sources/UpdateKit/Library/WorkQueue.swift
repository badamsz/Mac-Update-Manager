import Foundation

/// Where an install has got to, for progress display.
public enum InstallStage: String, Sendable, Equatable {
    case preparing = "Preparing"
    case downloading = "Downloading"
    case verifying = "Verifying"
    case extracting = "Unpacking"
    case waitingToQuit = "Waiting for the app to quit"
    case replacing = "Installing"
    case runningHomebrew = "Running Homebrew"
    case runningMacPorts = "Running MacPorts"
    case adopting = "Adopting into Homebrew"
    case removing = "Removing"
    case done = "Done"
}

/// The state of one queued job (an app update, a formula upgrade, an
/// uninstall), as the list shows it.
public enum WorkState: Equatable, Sendable {
    case queued
    case running(InstallStage)
    case done(String)
    /// Opened in Installer or the App Store for the user to finish.
    case handedOff(String)
    case failed(String)

    public var isPending: Bool {
        switch self {
        case .queued, .running: true
        case .done, .handedOff, .failed: false
        }
    }
}

/// A first-in-first-out queue of jobs that run one at a time, with each
/// job's state kept after it finishes so the result can be read. Used for
/// app installs and formula upgrades.
public struct WorkQueue<ID: Hashable & Sendable, Job: Sendable>: Sendable {
    public private(set) var states: [ID: WorkState] = [:]
    /// Download progress of jobs that are downloading.
    public private(set) var transfers: [ID: TransferProgress] = [:]
    private var waiting: [(id: ID, job: Job)] = []

    public init() {}

    public var hasWaiting: Bool { !waiting.isEmpty }

    public subscript(id: ID) -> WorkState? { states[id] }

    public func isPending(_ id: ID) -> Bool { states[id]?.isPending == true }

    /// Queues jobs that aren't already queued or running; returns how many
    /// were added.
    @discardableResult
    public mutating func enqueue(_ jobs: [(id: ID, job: Job)]) -> Int {
        var added = 0
        for item in jobs where !isPending(item.id) {
            states[item.id] = .queued
            waiting.append(item)
            added += 1
        }
        return added
    }

    /// Takes the next job and marks it running.
    public mutating func next() -> (id: ID, job: Job)? {
        guard !waiting.isEmpty else { return nil }
        let item = waiting.removeFirst()
        states[item.id] = .running(.preparing)
        return item
    }

    /// Marks a job that runs outside the queue (an uninstall) as running;
    /// false if that ID already has a pending job.
    @discardableResult
    public mutating func begin(_ id: ID, _ stage: InstallStage) -> Bool {
        guard !isPending(id) else { return false }
        states[id] = .running(stage)
        return true
    }

    /// Progress from a running job; ignored once the job has finished (a
    /// late progress report can't overwrite the result).
    public mutating func progress(_ id: ID, _ stage: InstallStage) {
        guard case .running = states[id] else { return }
        states[id] = .running(stage)
        if stage != .downloading { transfers[id] = nil }
    }

    /// Download progress; kept only while the job is downloading.
    public mutating func transfer(_ id: ID, _ progress: TransferProgress) {
        guard states[id] == .running(.downloading) else { return }
        transfers[id] = progress
    }

    public mutating func finish(_ id: ID, _ state: WorkState) {
        states[id] = state
        transfers[id] = nil
    }

    /// Forgets a job (the app was removed).
    public mutating func remove(_ id: ID) {
        states[id] = nil
        transfers[id] = nil
        waiting.removeAll { $0.id == id }
    }

    /// Drops jobs that haven't started.
    public mutating func cancelWaiting() {
        for item in waiting { states[item.id] = nil }
        waiting.removeAll()
    }

    /// Forgets finished jobs' results (a new check the user started).
    public mutating func clearFinished() {
        states = states.filter { $0.value.isPending }
    }
}
