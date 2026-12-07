#if os(iOS)
import SwiftUI

enum Palette {
    static let background = adaptive(0xF4F5FA, 0x11141D)
    static let card = adaptive(0xFFFFFF, 0x1A1E2A)
    static let border = adaptive(0xE4E7F0, 0x2B3141)
    static let mint = adaptive(0x176C55, 0x90F2BD)
    static let lavender = adaptive(0x5744A6, 0xBFB1FF)
    static let cyan = adaptive(0x176883, 0x81D7EF)
    static let coral = adaptive(0xAD3D53, 0xFFA1AC)
    static let warning = adaptive(0x964708, 0xFFB672)
    static let buttonText = adaptive(0xFFFFFF, 0x11261B)

    static func rgb(_ hex: UInt32) -> Color { Color(uiColor(hex)) }

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { traits in uiColor(traits.userInterfaceStyle == .dark ? dark : light) })
    }

    private static func uiColor(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

extension View {
    func healthPanel(padding: CGFloat = 18) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22)
        return self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: shape)
            .overlay { shape.strokeBorder(Palette.border, lineWidth: 1).allowsHitTesting(false) }
    }

    func healthPageInsets() -> some View {
        self.padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
    }
}

struct HealthPageHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let subtitle {
                Text(subtitle).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }
            Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HealthIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 36, height: 36)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
            .accessibilityHidden(true)
    }
}

struct HealthActionRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                HealthIcon(symbol: symbol, color: color)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .healthPanel(padding: 14)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct HealthMessage: View {
    let text: String
    let symbol: String
    let color: Color

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(color)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct DemoBanner: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").accessibilityHidden(true)
            Text("演示数据 · 仅供预览").font(.footnote.weight(.semibold))
            Spacer(minLength: 2)
            Button("退出演示") { app.leaveDemo() }
                .font(.footnote.weight(.semibold))
                .padding(.vertical, 7)
        }
        .foregroundStyle(Palette.lavender)
        .padding(.horizontal, 12)
        .background(Palette.lavender.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct HealthAccessCard: View {
    @EnvironmentObject private var app: AppModel
    let title: String
    let detail: String
    let connect: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HealthIcon(symbol: "heart.text.square.fill", color: Palette.mint)
            Text(title).font(.title2.bold())
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
            if let error = app.errorMessage {
                HealthMessage(text: error, symbol: "exclamationmark.circle", color: Palette.warning)
            }
            Button {
                Task { await connect() }
            } label: {
                HStack {
                    if app.isAuthorizing || app.isRefreshing { ProgressView().tint(Palette.buttonText) }
                    Text(app.isAuthorizing ? "等待授权…" : app.isRefreshing ? "正在读取…" : "连接 Apple 健康")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Palette.buttonText)
                .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .disabled(app.isAuthorizing || app.isRefreshing)
            .accessibilityIdentifier("connect-health")
            Button("查看演示数据") { app.showDemo() }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 32)
                .disabled(app.isAuthorizing || app.isRefreshing)
                .accessibilityIdentifier("show-demo")
        }
        .healthPanel(padding: 22)
    }
}

// MARK: - Summary cards

struct SummaryCard<Content: View>: View {
    let title: String
    let symbol: String
    let color: Color
    let content: Content

    init(_ title: String, symbol: String, color: Color, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
            content
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24))
    }
}

struct EmptySection: View {
    let status: SectionStatus
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("—").font(.largeTitle).foregroundStyle(.secondary)
            Text(status == .error ? "暂时读取失败，请解锁 iPhone 后重试。" : text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

struct SleepCard: View {
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    let sleep: SleepSummary
    var periodNote = "昨日中午至今日中午；上午读取时截止到读取时刻，包含区间内的小睡。"
    var emptyMessage = "此统计区间暂无可汇总的已睡记录。请确认 Apple Watch 或 iPhone 已将睡眠共享到苹果健康，并允许本 App 读取。"

    private var stages: [(String, Double?, Color)] {
        [("核心", sleep.coreMinutes, Palette.lavender), ("深度", sleep.deepMinutes, .indigo),
         ("REM", sleep.remMinutes, Palette.cyan), ("未分类", sleep.unspecifiedMinutes, .gray)]
    }

    var body: some View {
        SummaryCard("睡眠汇总", symbol: "moon.zzz.fill", color: Palette.lavender) {
            if let minutes = sleep.totalMinutes {
                Text(duration(minutes: minutes))
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                if let start = sleep.startedAt, let end = sleep.endedAt {
                    Text("\(start.formatted(date: .abbreviated, time: .shortened)) — \(end.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                GeometryReader { geometry in
                    HStack(spacing: 2) {
                        ForEach(0..<stages.count, id: \.self) { index in
                            if let value = stages[index].1, value > 0 {
                                RoundedRectangle(cornerRadius: 3).fill(stages[index].2)
                                    .frame(width: max(0, (geometry.size.width - 6) * value / max(minutes, 1)))
                            }
                        }
                    }
                }.frame(height: 10).accessibilityHidden(true)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 12) {
                    ForEach(0..<stages.count, id: \.self) { index in
                        HStack(spacing: 6) {
                            Circle().fill(stages[index].2).frame(width: 6, height: 6)
                            Text(stages[index].0).foregroundStyle(.secondary)
                            Spacer(minLength: 2)
                            Text(stages[index].1.map { duration(minutes: $0) } ?? "—")
                        }.font(.caption)
                    }
                }
                Text("夜间清醒 \(sleep.awakeMinutes.map { duration(minutes: $0) } ?? "—") · \(sleep.sourceName ?? "Apple 健康")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                EmptySection(status: sleep.status, text: emptyMessage)
            }
            Text(periodNote)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct ActivityCard: View {
    let activity: ActivitySummary
    let day: String?
    let action: (() -> Void)?

    init(activity: ActivitySummary, day: String) {
        self.activity = activity
        self.day = day
        self.action = nil
    }

    init(activity: ActivitySummary, action: @escaping () -> Void) {
        self.activity = activity
        self.day = nil
        self.action = action
    }

    var body: some View {
        let card = SummaryCard("活动三环", symbol: "circle.hexagongrid.fill", color: Palette.mint) {
            VStack(spacing: 18) {
                RingProgress(title: activity.moveMode == .time ? "活动时间" : "活动能量",
                             value: activity.moveMode == .time ? activity.moveMinutes : activity.activeEnergyKcal,
                             goal: activity.moveMode == .time ? activity.moveGoalMinutes : activity.activeEnergyGoalKcal,
                             unit: activity.moveMode == .time ? "分钟" : "千卡",
                             color: Palette.coral)
                RingProgress(title: "锻炼", value: activity.exerciseMinutes, goal: activity.exerciseGoalMinutes,
                             unit: "分钟", color: Palette.mint)
                RingProgress(title: "站立", value: activity.standHours, goal: activity.standGoalHours,
                             unit: "小时", color: Palette.cyan)
            }
            if let day {
                Text("\(day) · 目标来自 Apple 健康；站立为达标小时数。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if activity.status != .ok {
                Text(activity.status == .error ? "部分活动数据暂未读取完成。" : "暂无可读取的活动摘要，空白不代表零。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        Group {
            if let action {
                Button(action: action) { card }
                    .buttonStyle(.plain)
                    .contentShape(.rect)
            } else {
                card
            }
        }
    }
}

struct RingProgress: View {
    let title: String
    let value: Double?
    let goal: Double?
    let unit: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text("\(number(value)) / \(number(goal)) \(unit)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(color)
            }
            if let value, let goal, goal > 0 {
                ProgressView(value: min(max(value / goal, 0), 1))
                    .tint(color)
                    .accessibilityLabel("\(title)，完成 \(number(value))，目标 \(number(goal)) \(unit)")
            } else {
                Capsule().fill(.white.opacity(0.08)).frame(height: 4).accessibilityHidden(true)
            }
        }
    }
}

struct SmallMetric: View {
    let title: String
    let symbol: String
    let value: String
    let unit: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(color)
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.title, design: .rounded, weight: .semibold)).minimumScaleFactor(0.6).lineLimit(1)
            Text(unit).font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24))
    }
}

struct HeartRateCard: View {
    let heartRate: HeartRateSummary
    let action: (() -> Void)?

    init(heartRate: HeartRateSummary) {
        self.heartRate = heartRate
        self.action = nil
    }

    init(heartRate: HeartRateSummary, action: @escaping () -> Void) {
        self.heartRate = heartRate
        self.action = action
    }

    var body: some View {
        let main = heartRate.bpm ?? heartRate.averageBpm
        let card = SummaryCard("心率", symbol: "heart.fill", color: Palette.coral) {
            if let bpm = main {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(number(bpm)).font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    Text("次 / 分").foregroundStyle(.secondary)
                }
                if let time = heartRate.measuredAt {
                    Text("测量于 \(time.formatted(date: .abbreviated, time: .shortened))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let avg = heartRate.averageBpm {
                    let low = heartRate.minimumBpm ?? avg
                    let high = heartRate.maximumBpm ?? avg
                    Text("当日日均 \(number(avg)) · 最低 \(number(low)) · 最高 \(number(high))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("最近 30 天内最后一条可读取记录，非实时心率。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                EmptySection(status: heartRate.status, text: "最近 30 天暂无可读取的心率记录。")
            }
        }
        Group {
            if let action {
                Button(action: action) { card }
                    .buttonStyle(.plain)
                    .contentShape(.rect)
            } else {
                card
            }
        }
    }
}

struct WorkoutCard: View {
    let workout: WorkoutSummary

    var body: some View {
        SummaryCard("最近一次运动", symbol: "figure.run", color: Palette.cyan) {
            if workout.status == .ok {
                Text(workout.kind ?? "体能训练").font(.title2.bold())
                if let time = workout.startedAt {
                    Text(time.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .top) {
                    workoutMetric(workout.durationSeconds.map { duration(minutes: $0 / 60) } ?? "—", label: "用时")
                    Spacer()
                    workoutMetric(decimal(workout.distanceMeters.map { $0 / 1000 }), label: "公里")
                    Spacer()
                    workoutMetric(number(workout.activeEnergyKcal), label: "千卡")
                }
            } else {
                EmptySection(status: workout.status, text: "最近 30 天暂无可读取的已完成运动。")
            }
        }
    }

    private func workoutMetric(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(value).font(.headline.monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SleepStageBar: View {
    let sleep: SleepSummary

    private var stages: [(String, Double?, Color)] {
        [("核心", sleep.coreMinutes, Palette.lavender), ("深度", sleep.deepMinutes, .indigo),
         ("REM", sleep.remMinutes, Palette.cyan), ("未分类", sleep.unspecifiedMinutes, .gray)]
    }

    private var total: Double { stages.compactMap { $0.1 }.reduce(0, +) }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 2) {
                ForEach(0..<stages.count, id: \.self) { index in
                    if let value = stages[index].1, value > 0 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(stages[index].2)
                            .frame(width: max(0, (geometry.size.width - CGFloat(stages.count - 1) * 2) * value / max(total, 1)))
                    }
                }
            }
        }
    }
}

struct SleepStageLegend: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let sleep: SleepSummary
    let labelColor: Color

    private var stages: [(String, Double?, Color)] {
        [("核心", sleep.coreMinutes, Palette.lavender), ("深度", sleep.deepMinutes, .indigo),
         ("REM", sleep.remMinutes, Palette.cyan), ("未分类", sleep.unspecifiedMinutes, .gray)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 12) {
                ForEach(0..<stages.count, id: \.self) { index in
                    HStack(spacing: 6) {
                        Circle().fill(stages[index].2).frame(width: 6, height: 6)
                        Text(stages[index].0).foregroundStyle(labelColor)
                        Spacer(minLength: 2)
                        Text(stages[index].1.map { duration(minutes: $0) } ?? "—").foregroundStyle(labelColor)
                    }.font(.caption)
                }
            }
            if let awake = sleep.awakeMinutes {
                Text("夜间清醒 \(duration(minutes: awake))")
                    .font(.caption)
                    .foregroundStyle(labelColor)
            }
        }
    }
}

func number(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "—" }
    return value.formatted(.number.precision(.fractionLength(0)))
}

func decimal(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "—" }
    return value.formatted(.number.precision(.fractionLength(1)))
}

func duration(minutes: Double) -> String {
    guard minutes.isFinite, minutes >= 0 else { return "—" }
    let total = Int(minutes.rounded())
    if total >= 60 { return "\(total / 60)小时\(total % 60)分" }
    return "\(total)分钟"
}
#endif
