import Foundation
import os.log

/// Writes to the macOS log and to the app's own log file.
enum Logger {
    struct Category {
        let name: String
        let osLog: OSLog

        init(_ name: String) {
            self.name = name
            osLog = OSLog(subsystem: Bundle.main.bundleIdentifier ?? "com.tonioriol.scroblebler", category: name)
        }
    }

    static let general = Category("General")
    static let scrobbling = Category("Scrobbling")
    static let network = Category("Network")
    static let merge = Category("Merge")
    static let cache = Category("Cache")
    static let ui = Category("UI")
    static let authentication = Category("Authentication")
    static let sync = Category("Sync")
    static let api = Category("API")
    static let playback = Category("Playback")
    static let lifecycle = Category("Lifecycle")
    static let database = Category("Database")

    static func debug(_ message: String, log: Category = general) {
        write(message, log, .debug, "DEBUG")
    }

    static func info(_ message: String, log: Category = general) {
        write(message, log, .info, "INFO")
    }

    static func error(_ message: String, log: Category = general) {
        write(message, log, .error, "ERROR")
    }

    static func fault(_ message: String, log: Category = general) {
        write(message, log, .fault, "FAULT")
    }

    private static func write(_ message: String, _ category: Category, _ type: OSLogType, _ level: String) {
        os_log("%{public}@", log: category.osLog, type: type, message)
        LogFile.shared.append("\(level) [\(category.name)] \(message)")
    }
}
