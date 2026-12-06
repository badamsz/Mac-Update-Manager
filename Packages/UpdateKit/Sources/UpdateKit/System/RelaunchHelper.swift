import Foundation

/// Starts a small shell process that waits for this process to exit, then
/// opens the app at `path` again. Used after the app replaced itself.
public enum RelaunchHelper {
    /// `/bin/sh -c <script> <pid> <path>`: the values go in as arguments,
    /// never into the script text. Gives up after about a minute.
    static func arguments(pid: Int32, path: String) -> [String] {
        let script = #"i=0; while /bin/kill -0 "$1" 2>/dev/null && [ $i -lt 300 ]; do /bin/sleep 0.2; i=$((i+1)); done; /usr/bin/open "$2""#
        return ["-c", script, "relaunch", String(pid), path]
    }

    /// Starts the waiting process; the caller then quits.
    public static func start(path: String, pid: Int32 = ProcessInfo.processInfo.processIdentifier) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments(pid: pid, path: path)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
