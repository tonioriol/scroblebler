import Foundation

/// The app's log on this Mac, in ~/Library/Logs/Scroblebler. macOS keeps its own copy for minutes only.
/// When the file is full it becomes the previous one, so at least `maxSize` of history is kept.
final class LogFile {
    static let shared = LogFile(
        folder: FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Scroblebler")
    )

    private let current: URL
    private let previous: URL
    private let maxSize: Int
    private let queue = DispatchQueue(label: "com.tonioriol.scroblebler.log")
    private var handle: FileHandle?
    private var size = 0
    private var secrets: Set<String> = []

    private let timestamps: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
        return formatter
    }()

    init(folder: URL, maxSize: Int = 8_000_000) {
        current = folder.appendingPathComponent("Scroblebler.log")
        previous = folder.appendingPathComponent("Scroblebler.previous.log")
        self.maxSize = maxSize
    }

    /// Never write this text, whatever message it turns up in.
    func hide(_ secret: String) {
        guard !secret.isEmpty else { return }
        queue.sync { _ = secrets.insert(secret) }
    }

    func append(_ message: String) {
        let now = Date()
        queue.sync {
            var line = message
            for secret in secrets {
                line = line.replacingOccurrences(of: secret, with: "[hidden]")
            }
            // Some errors print whole certificates.
            if line.count > 1000 { line = line.prefix(1000) + "…" }
            write(Data("\(timestamps.string(from: now)) \(line)\n".utf8))
        }
    }

    /// Everything kept, oldest first.
    func contents() -> Data {
        queue.sync {
            ((try? Data(contentsOf: previous)) ?? Data()) + ((try? Data(contentsOf: current)) ?? Data())
        }
    }

    private func write(_ data: Data) {
        // The user may have deleted the file.
        if handle == nil || !FileManager.default.fileExists(atPath: current.path) { open() }
        if size > 0, size + data.count > maxSize {
            try? handle?.close()
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: current, to: previous)
            open()
        }
        try? handle?.write(contentsOf: data)
        size += data.count
    }

    private func open() {
        try? FileManager.default.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Appending keeps the lines of a second running copy of the app.
        let file = Darwin.open(current.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        handle = file < 0 ? nil : FileHandle(fileDescriptor: file, closeOnDealloc: true)
        size = Int((try? handle?.seekToEnd()) ?? 0)
    }
}
