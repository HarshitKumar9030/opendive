import Foundation

/// Per-task log: ~/Library/Logs/OpenDive/<time>/{log.jsonl, step-N.jpg}.
/// Never receives credentials.
public final class TaskLog: @unchecked Sendable {
    public let folder: URL
    private let file: FileHandle?
    private let start = Date()
    private let lock = NSLock()

    public static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/OpenDive")
    }

    public init(task: String) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        folder = Self.root.appendingPathComponent(stamp)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("log.jsonl")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try? FileHandle(forWritingTo: url)
        event("task", ["text": task])
    }

    public func event(_ type: String, _ fields: [String: Any] = [:]) {
        var f = fields
        f["type"] = type
        f["t"] = (Date().timeIntervalSince(start) * 1000).rounded() / 1000
        guard let data = try? JSONSerialization.data(withJSONObject: f, options: [.sortedKeys]) else { return }
        lock.lock(); defer { lock.unlock() }
        file?.write(data + Data("\n".utf8))
    }

    public func frame(_ step: Int, _ jpeg: Data) {
        try? jpeg.write(to: folder.appendingPathComponent("step-\(step).jpg"))
        event("frame", ["step": step, "bytes": jpeg.count])
    }
}
