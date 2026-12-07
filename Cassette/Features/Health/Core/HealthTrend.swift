import Foundation

enum HealthTrendMetric: String, CaseIterable, Identifiable {
    case sleep, steps, heartRate

    var id: Self { self }

    func value(in snapshot: HealthSnapshot) -> Double? {
        switch self {
        case .sleep: return snapshot.sleep.totalMinutes
        case .steps: return snapshot.activity.steps
        case .heartRate: return snapshot.heartRate.averageBpm ?? snapshot.heartRate.bpm
        }
    }
}

enum HealthTrendRange: Int, CaseIterable, Identifiable {
    case week = 7
    case month = 30

    var id: Self { self }
}

struct HealthTrendWindow {
    let now: Date
    let calendar: Calendar
    let days: [Date]

    init(range: HealthTrendRange, now: Date = Date(), calendar: Calendar = .current) {
        self.now = now
        self.calendar = calendar
        let today = calendar.startOfDay(for: now)
        days = (1 - range.rawValue...0).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: today).map { calendar.startOfDay(for: $0) }
        }
    }

    var sleepWindows: [SleepWindow] {
        days.map { day in
            let reference = HistoryDayWindow.reference(day, now: now, calendar: calendar)
            return SleepWindow.overnight(now: reference, calendar: calendar)
        }
    }
}

struct HealthTrend {
    struct Day {
        let date: Date
        let value: Double?
    }

    let days: [Day]

    init(window: HealthTrendWindow, value: (Int, Date) -> Double?) {
        days = window.days.enumerated().map { index, date in
            let reading = value(index, date).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            return Day(date: date, value: reading)
        }
    }

    var recordedDays: Int { days.compactMap(\.value).count }

    var dailyAverage: Double? {
        let readings = days.compactMap(\.value)
        guard !readings.isEmpty else { return nil }
        return readings.reduce(0, +) / Double(readings.count)
    }

    static func demo(metric: HealthTrendMetric, window: HealthTrendWindow) -> Self {
        Self(window: window) { _, date in
            let reference = HistoryDayWindow.reference(date, now: window.now, calendar: window.calendar)
            return metric.value(in: .demo(now: reference, calendar: window.calendar))
        }
    }
}
