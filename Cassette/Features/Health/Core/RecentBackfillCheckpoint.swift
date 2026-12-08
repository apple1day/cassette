// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation

/// A date remains pending until its complete query and upload have been confirmed.
/// Keep the scheduled window too, so resuming does not re-add acknowledged dates.
nonisolated struct RecentBackfillCheckpoint: Codable, Equatable, Sendable {
    var pendingDays: [String]
    var scheduledDays: [String]
    var lastCompletedAt: Date?

    init(pendingDays: [String] = [], scheduledDays: [String] = [], lastCompletedAt: Date? = nil) {
        self.pendingDays = Self.unique(pendingDays)
        self.scheduledDays = Self.unique(scheduledDays + pendingDays)
        self.lastCompletedAt = lastCompletedAt
    }

    /// Outstanding dates bypass the throttle, including dates outside the recent window.
    /// New dates are added ahead of an older backlog without repeating confirmed dates.
    mutating func prepare(recentDays: [String], now: Date, manual: Bool) -> Bool {
        if pendingDays.isEmpty {
            if !manual, let lastCompletedAt, now.timeIntervalSince(lastCompletedAt) < 6 * 3600 {
                return false
            }
            scheduledDays = Self.unique(recentDays)
            pendingDays = scheduledDays
        } else {
            let added = Self.unique(recentDays).filter { !scheduledDays.contains($0) }
            pendingDays = added + pendingDays
            scheduledDays += added
        }
        return !pendingDays.isEmpty
    }

    private static func unique(_ days: [String]) -> [String] {
        var seen = Set<String>()
        return days.filter { seen.insert($0).inserted }
    }
}

/// One atomic document preserves independent queues and completion times per service.
/// A corrupt/unreadable checkpoint is an error, never an empty successful queue.
nonisolated struct RecentBackfillStore {
    let fileURL: URL

    private struct Document: Codable {
        var endpoints: [String: RecentBackfillCheckpoint] = [:]
    }

    func read(endpoint: String) throws -> RecentBackfillCheckpoint? {
        try document().endpoints[endpoint]
    }

    func write(_ checkpoint: RecentBackfillCheckpoint, endpoint: String) throws {
        var value = try document()
        value.endpoints[endpoint] = checkpoint
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        var privateFolder = folder
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try privateFolder.setResourceValues(attributes)
        #endif
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        try JSONEncoder().encode(value).write(to: fileURL, options: options)
    }

    private func document() throws -> Document {
        do {
            return try JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))
        } catch CocoaError.fileReadNoSuchFile {
            return Document()
        }
    }
}

nonisolated enum RecentBackfillDayResult: Sendable {
    case completed
    case retryLater
}

/// The app and regression tests share this exact persistence/acknowledgement loop.
@MainActor
enum RecentBackfillRunner {
    static func run(
        _ checkpoint: RecentBackfillCheckpoint,
        now: () -> Date = { Date() },
        isCurrent: () -> Bool = { true },
        save: (RecentBackfillCheckpoint) throws -> Void,
        process: (String) async throws -> RecentBackfillDayResult
    ) async throws -> RecentBackfillCheckpoint {
        var current = checkpoint
        // No HealthKit or network await may start before the entire queue is durable.
        try save(current)
        for day in checkpoint.pendingDays {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            let result = try await process(day)
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            if case .completed = result {
                var next = current
                next.pendingDays.removeAll { $0 == day }
                try save(next)
                current = next
            }
        }
        if current.pendingDays.isEmpty {
            current.lastCompletedAt = now()
            try save(current)
        }
        return current
    }
}
