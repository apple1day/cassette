import Foundation

// Relay payloads cross actor boundaries; their Codable operations must not inherit MainActor.
nonisolated enum DataMode: String, Codable, Sendable { case healthkit, demo }
nonisolated enum SectionStatus: String, Codable, Sendable { case ok, empty, error }
nonisolated enum MoveMode: String, Codable, Sendable { case energy, time, unknown }

nonisolated struct SleepSummary: Codable, Sendable {
    var status: SectionStatus = .empty
    var startedAt: Date?
    var endedAt: Date?
    var totalMinutes: Double?
    var coreMinutes: Double?
    var deepMinutes: Double?
    var remMinutes: Double?
    var unspecifiedMinutes: Double?
    var awakeMinutes: Double?
    var sourceName: String?
}

nonisolated struct ActivitySummary: Codable, Sendable {
    var status: SectionStatus = .empty
    var steps: Double?
    var distanceMeters: Double?
    var activeEnergyKcal: Double?
    var exerciseMinutes: Double?
    var standHours: Double?
    var activeEnergyGoalKcal: Double?
    var exerciseGoalMinutes: Double?
    var standGoalHours: Double?
    var moveMode: MoveMode = .unknown
    var moveMinutes: Double?
    var moveGoalMinutes: Double?
}

nonisolated struct HeartRateSummary: Codable, Sendable {
    var status: SectionStatus = .empty
    /// Most recent reading within the queried window; kept for today's card.
    var bpm: Double?
    var measuredAt: Date?
    /// Daily aggregates over the phone-local day; valid for both today and backfilled days.
    var averageBpm: Double?
    var minimumBpm: Double?
    var maximumBpm: Double?
}

nonisolated struct WorkoutSummary: Codable, Sendable {
    var status: SectionStatus = .empty
    var kind: String?
    var startedAt: Date?
    var endedAt: Date?
    var durationSeconds: Double?
    var distanceMeters: Double?
    var activeEnergyKcal: Double?
}

nonisolated struct HealthSnapshot: Codable, Sendable {
    var schemaVersion = 1
    var dataMode: DataMode = .healthkit
    var generatedAt: Date
    var timeZone: String
    var day: String
    var sourcePolicy = "healthKit"
    var sleep = SleepSummary()
    var activity = ActivitySummary()
    var heartRate = HeartRateSummary()
    var workout = WorkoutSummary()
    var warnings: [String] = []

    var hasQueryError: Bool {
        [sleep.status, activity.status, heartRate.status, workout.status].contains(.error)
    }

    static func empty(now: Date = Date(), calendar: Calendar = .current) -> Self {
        Self(generatedAt: now, timeZone: calendar.timeZone.identifier, day: dayString(now, calendar: calendar))
    }

    static func dayString(_ date: Date, calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    // Each operation owns its coder and date formatters; no mutable instances are shared.
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: date))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date")
        }
        return decoder
    }

    static func demo(now: Date = Date(), calendar: Calendar = .current) -> Self {
        let dayStart = calendar.startOfDay(for: now)
        let dayIndex = (calendar.ordinality(of: .day, in: .year, for: now) ?? 1) - 1
        let variation = dayIndex % 7
        let sleepMinutes: Double = [430, 461, 390, 479, 416, 447, 405][variation]
        let steps: Double = [6820, 9350, 5780, 8215, 11240, 7340, 4860][variation]
        let bpm: Double = [72, 68, 77, 70, 74, 67, 73][variation]
        let sleepEnd = min(now, dayStart.addingTimeInterval(7 * 3600 + 10 * 60))
        let sleepStart = sleepEnd.addingTimeInterval(-(sleepMinutes + 30) * 60)
        var result = empty(now: now, calendar: calendar)
        result.dataMode = .demo
        result.sleep = SleepSummary(
            status: .ok,
            startedAt: sleepStart,
            endedAt: sleepEnd,
            totalMinutes: sleepMinutes,
            coreMinutes: sleepMinutes - 185,
            deepMinutes: 70,
            remMinutes: 100,
            unspecifiedMinutes: 15,
            awakeMinutes: 30,
            sourceName: "演示 Apple Watch"
        )
        result.activity = ActivitySummary(status: .ok, steps: steps, distanceMeters: steps * 0.705,
            activeEnergyKcal: 328, exerciseMinutes: 24, standHours: 7,
            activeEnergyGoalKcal: 500, exerciseGoalMinutes: 30, standGoalHours: 12,
            moveMode: .energy)
        result.heartRate = HeartRateSummary(status: .ok, bpm: bpm,
            measuredAt: max(dayStart, now.addingTimeInterval(-8 * 60)),
            averageBpm: bpm, minimumBpm: bpm - 4, maximumBpm: bpm + 6)
        result.workout = WorkoutSummary(status: .ok, kind: "户外跑步",
            startedAt: dayStart.addingTimeInterval(-14 * 3600),
            endedAt: dayStart.addingTimeInterval(-14 * 3600 + 1920),
            durationSeconds: 1920, distanceMeters: 5020, activeEnergyKcal: 320)
        return result
    }
}
