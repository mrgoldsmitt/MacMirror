import Foundation
import AppKit
import os

/// Persistent file and Unified Logging service for SMART Mirror Native (`~/Library/Application Support/SMARTMirrorNative/logs/macmirror.log`).
public final class FileLogger: @unchecked Sendable {
    public static let shared = FileLogger()

    public enum Level: String, Sendable {
        case debug = "DEBUG"
        case info = "INFO"
        case warn = "WARN"
        case error = "ERROR"
    }

    public let logsDirectory: URL
    public let logFileURL: URL
    public let backupLogFileURL: URL

    private let queue = DispatchQueue(label: "com.smarttech.smartmirrorapp.native.filelogger", qos: .utility)
    private let osLogger = Logger(subsystem: "com.smarttech.smartmirrorapp.native", category: "general")
    private let maxFileSizeBytes: UInt64 = 5 * 1024 * 1024 // 5 MB
    private let timestampFormatter: DateFormatter

    private init() {
        let fm = FileManager.default
        let baseSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let logsDir = baseSupport
            .appendingPathComponent("SMARTMirrorNative", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)

        self.logsDirectory = logsDir
        self.logFileURL = logsDir.appendingPathComponent("macmirror.log")
        self.backupLogFileURL = logsDir.appendingPathComponent("macmirror.prev.log")

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        self.timestampFormatter = df

        if !fm.fileExists(atPath: logFileURL.path) {
            fm.createFile(atPath: logFileURL.path, contents: nil)
        }
    }

    public func log(_ level: Level, category: String, _ message: String) {
        let now = Date()
        let line = "[\(timestampFormatter.string(from: now))] [\(level.rawValue)] [\(category)] \(message)"

        switch level {
        case .debug:
            osLogger.debug("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .info:
            osLogger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .warn:
            osLogger.warning("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .error:
            osLogger.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        }

        queue.async { [weak self] in
            self?.appendLineToDisk(line)
        }
    }

    public func logSync(_ level: Level, category: String, _ message: String) {
        let now = Date()
        let line = "[\(timestampFormatter.string(from: now))] [\(level.rawValue)] [\(category)] \(message)"

        switch level {
        case .debug:
            osLogger.debug("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .info:
            osLogger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .warn:
            osLogger.warning("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .error:
            osLogger.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        }

        queue.sync {
            self.appendLineToDisk(line)
        }
    }

    public func recentLines(limit: Int = 200) -> [String] {
        queue.sync {
            guard let data = try? Data(contentsOf: logFileURL),
                  let content = String(data: data, encoding: .utf8) else {
                return []
            }
            let lines = content.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            if lines.count <= limit {
                return lines
            }
            return Array(lines.suffix(limit))
        }
    }

    @MainActor
    public func openLogFolderInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([logFileURL])
    }

    private func appendLineToDisk(_ line: String) {
        let fm = FileManager.default
        rotateIfNeeded(fm: fm)

        if !fm.fileExists(atPath: logFileURL.path) {
            fm.createFile(atPath: logFileURL.path, contents: nil)
        }

        guard let payload = (line + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logFileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: payload)
        }
    }

    private func rotateIfNeeded(fm: FileManager) {
        guard let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
              let fileSize = attrs[.size] as? UInt64,
              fileSize >= maxFileSizeBytes else {
            return
        }
        try? fm.removeItem(at: backupLogFileURL)
        try? fm.moveItem(at: logFileURL, to: backupLogFileURL)
        fm.createFile(atPath: logFileURL.path, contents: nil)
    }
}
