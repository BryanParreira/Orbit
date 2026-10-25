import OSLog

/// Structured logging. Nothing leaves the Mac: entries live in the unified log, and
/// Help → Export Diagnostics bundles them for the user to attach to a report if they choose.
enum Log {
    static let subsystem = "com.orbitvm.Orbit"

    static let lifecycle = Logger(subsystem: subsystem, category: "lifecycle")
    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let library = Logger(subsystem: subsystem, category: "library")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let updater = Logger(subsystem: subsystem, category: "updater")
}
