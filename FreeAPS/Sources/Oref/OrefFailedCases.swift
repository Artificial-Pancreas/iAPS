import Foundation
import os

/// The shadow comparisons that failed (a mismatch, or Swift failing where JavaScript answered), one JSON file
/// each under Caches, with the stage's full input and both results, kept until the user deletes them.
/// Per stage and label at most one file per `Limits.interval`; at most `Limits.maxFiles` files, the oldest
/// removed first; a case larger than `Limits.maxFileSize` is skipped. Never throws to the caller and logs only
/// file names, sizes and coding paths.
final class OrefFailedCases: Sendable {
    static let formatVersion = 1
    static let recordedOutcomes: Set<OrefShadowReport.Outcome> = [.mismatch, .swiftFailed]
    static let folderName = "oref-failed-cases"

    struct Limits: Sendable {
        var maxFiles = 20
        /// per stage and label
        var interval: TimeInterval = .minutes(5)
        /// bytes
        var maxFileSize = 5_000_000
        var maxDifferences = 200
    }

    /// A recorded case, as its file name and attributes tell it.
    struct Case: Sendable, Equatable, Identifiable {
        let name: String
        let stage: String
        let label: String?
        let outcome: String
        let time: Date
        /// bytes
        let size: Int

        var id: String { name }
    }

    enum ArchiveError: Error, CustomStringConvertible {
        case noCases

        var description: String {
            switch self {
            case .noCases: "There are no failed cases."
            }
        }
    }

    static let shared = OrefFailedCases(
        folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folderName, isDirectory: true)
    )

    let folder: URL
    /// Where `makeArchive()` puts the zip, replacing the previous one.
    let archiveURL: URL
    let limits: Limits
    private let now: @Sendable() -> Date
    private let timeZone: @Sendable() -> TimeZone
    private let appVersion: String
    private let appBuild: String
    private let logLine: @Sendable(String) -> Void
    /// When a file was last written, by stage and label. Held while files are written, removed or archived.
    private let lastWritten = OSAllocatedUnfairLock(initialState: [String: Date]())

    init(
        folder: URL,
        archiveDirectory: URL = FileManager.default.temporaryDirectory,
        limits: Limits = Limits(),
        now: @escaping @Sendable() -> Date = { Date() },
        timeZone: @escaping @Sendable() -> TimeZone = { TimeZone.current },
        appVersion: String = Bundle.main.releaseVersionNumber ?? "?",
        appBuild: String = Bundle.main.buildVersionNumber ?? "?",
        log: @escaping @Sendable(String) -> Void = { debug(.openAPS, $0) }
    ) {
        self.folder = folder
        archiveURL = archiveDirectory.appendingPathComponent("\(Self.folderName).zip")
        self.limits = limits
        self.now = now
        self.timeZone = timeZone
        self.appVersion = appVersion
        self.appBuild = appBuild
        logLine = log
    }

    // MARK: - Recording

    /// Writes a file for a mismatch or a Swift failure, if the limits allow it; any other outcome is ignored.
    /// `input` is called only when a file is due. `javascript` and `swift` are the results as the app holds
    /// them; `swiftComparedAsRead` notes that the comparison read Swift's result as the app reads JSON;
    /// `autotuneNow` is the instant autotune's Swift run was given.
    func record<Output: Encodable>(
        _ report: OrefShadowReport,
        input: () throws -> any Encodable,
        javascript: Output?,
        swift: Output?,
        swiftComparedAsRead: Bool = false,
        autotuneNow: Date? = nil
    ) {
        guard Self.recordedOutcomes.contains(report.outcome) else { return }
        let time = now()
        let key = Self.key(report)
        let interval = limits.interval
        guard lastWritten.withLock({ Self.isDue(key, at: time, lastWritten: $0, interval: interval) }) else { return }

        let data: Data
        do {
            let zone = timeZone()
            let differences = report.outcome == .mismatch ? report.differences : []
            let record = try Record(
                formatVersion: Self.formatVersion,
                stage: report.function.rawValue,
                label: report.detail,
                time: time,
                appVersion: appVersion,
                appBuild: appBuild,
                timeZone: RecordedZone(identifier: zone.identifier, secondsFromGMT: zone.secondsFromGMT(for: time)),
                autotuneNow: autotuneNow,
                outcome: report.outcome.rawValue,
                differenceCount: report.outcome == .mismatch ? differences.count : nil,
                differences: report.outcome == .mismatch
                    ? differences.prefix(limits.maxDifferences).map {
                        RecordedDifference(path: $0.path, javascript: $0.lhs, swift: $0.rhs)
                    }
                    : nil,
                swiftError: report.swiftError,
                swiftComparedAsRead: swift != nil && swiftComparedAsRead ? true : nil,
                input: AnyInput(value: input()),
                javascript: javascript,
                swift: swift
            )
            data = try Self.encoder().encode(record)
        } catch {
            logLine("oref failed case \(key) skipped: not encodable\(Self.location(of: error))")
            return
        }
        guard data.count <= limits.maxFileSize else {
            logLine("oref failed case \(key) skipped: \(data.count) bytes")
            return
        }

        let name = Self.fileName(time: time, key: key, outcome: report.outcome)
        let url = folder.appendingPathComponent(name)
        let folder = folder
        let maxFiles = limits.maxFiles
        let message = lastWritten.withLock { (lastWritten: inout [String: Date]) -> String? in
            guard Self.isDue(key, at: time, lastWritten: lastWritten, interval: interval) else { return nil }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                return "oref failed case \(name) not written: \(error.localizedDescription)"
            }
            lastWritten[key] = time
            Self.prune(folder, keeping: maxFiles)
            return "oref failed case written: \(name) (\(data.count) bytes)"
        }
        if let message { logLine(message) }
    }

    // MARK: - Reading

    /// Newest first.
    func cases() -> [Case] {
        Self.fileNames(in: folder).reversed().compactMap { name in
            let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path))
                .flatMap { ($0[.size] as? NSNumber)?.intValue }
            guard let size else { return nil }
            return Self.parse(name, size: size)
        }
    }

    var count: Int { Self.fileNames(in: folder).count }

    /// No files. The build's formatter writes `count == 0` as `isEmpty`.
    var isEmpty: Bool { count < 1 }

    func deleteAll() {
        let folder = folder
        let archiveURL = archiveURL
        lastWritten.withLock { lastWritten in
            for name in Self.fileNames(in: folder) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
            try? FileManager.default.removeItem(at: archiveURL)
            lastWritten = [:]
        }
    }

    /// One zip of the folder at `archiveURL`, made by the system's file coordination, replacing the previous one.
    func makeArchive() throws -> URL {
        let folder = folder
        let archiveURL = archiveURL
        return try lastWritten.withLock { _ in
            guard Self.fileNames(in: folder).isNotEmpty else { throw ArchiveError.noCases }
            try FileManager.default.createDirectory(
                at: archiveURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            var coordinationError: NSError?
            var copyError: (any Error)?
            NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zip in
                // the system's zip is removed when this block ends
                do {
                    try? FileManager.default.removeItem(at: archiveURL)
                    try FileManager.default.copyItem(at: zip, to: archiveURL)
                } catch {
                    copyError = error
                }
            }
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }
            return archiveURL
        }
    }

    // MARK: - Files

    /// e.g. `20260610T120000.000Z`: UTC, so names sort by time.
    static let fileTimeStyle = Date.ISO8601FormatStyle(
        dateSeparator: .omitted,
        dateTimeSeparator: .standard,
        timeSeparator: .omitted,
        includingFractionalSeconds: true,
        timeZone: .gmt
    )

    /// `<time>-<stage>[-<label>]-<outcome>.json`
    static func fileName(time: Date, key: String, outcome: OrefShadowReport.Outcome) -> String {
        "\(time.formatted(fileTimeStyle))-\(key)-\(outcome.rawValue).json"
    }

    /// `<stage>[-<label>]`, the label kept to letters and digits.
    static func key(_ report: OrefShadowReport) -> String {
        guard let detail = report.detail else { return report.function.rawValue }
        let label = detail.filter { $0.isLetter || $0.isNumber }
        return label.isEmpty ? report.function.rawValue : "\(report.function.rawValue)-\(label)"
    }

    private static func isDue(_ key: String, at time: Date, lastWritten: [String: Date], interval: TimeInterval) -> Bool {
        guard let last = lastWritten[key] else { return true }
        // a clock moved back does not block writing
        return time < last || time.timeIntervalSince(last) >= interval
    }

    /// The case files, oldest first.
    private static func fileNames(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .sorted()
    }

    private static func prune(_ folder: URL, keeping maxFiles: Int) {
        for name in fileNames(in: folder).dropLast(maxFiles) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private static func parse(_ name: String, size: Int) -> Case? {
        let parts = name.dropLast(".json".count).split(separator: "-").map(String.init)
        guard parts.count >= 3, let time = try? Date(parts[0], strategy: fileTimeStyle) else { return nil }
        let label = parts.count > 3 ? parts[2 ..< parts.count - 1].joined(separator: "-") : nil
        return Case(name: name, stage: parts[1], label: label, outcome: parts[parts.count - 1], time: time, size: size)
    }

    // MARK: - Encoding

    private static func encoder() -> JSONEncoder {
        let encoder = JSONCoding.encoder
        encoder.outputFormatting.insert(.sortedKeys)
        return encoder
    }

    /// Where encoding failed, by coding path, without the value; the error's type otherwise.
    private static func location(of error: any Error) -> String {
        guard let encodingError = error as? EncodingError,
              case let .invalidValue(_, context) = encodingError
        else { return " (\(type(of: error)))" }
        let path = context.codingPath.map { key in key.intValue.map { "[\($0)]" } ?? key.stringValue }
        return " at \(path.joined(separator: "."))"
    }

    private struct RecordedZone: Encodable {
        let identifier: String
        let secondsFromGMT: Int
    }

    /// `javascript` ≠ `swift` at `path`
    private struct RecordedDifference: Encodable {
        let path: String
        let javascript: String
        let swift: String
    }

    private struct Record<Output: Encodable>: Encodable {
        let formatVersion: Int
        let stage: String
        let label: String?
        let time: Date
        let appVersion: String
        let appBuild: String
        let timeZone: RecordedZone
        let autotuneNow: Date?
        let outcome: String
        let differenceCount: Int?
        let differences: [RecordedDifference]?
        let swiftError: String?
        let swiftComparedAsRead: Bool?
        let input: AnyInput
        let javascript: Output?
        let swift: Output?
    }

    /// The stage's input, encoded in place.
    private struct AnyInput: Encodable {
        let value: any Encodable

        func encode(to encoder: any Encoder) throws {
            try value.encode(to: encoder)
        }
    }
}
