#if os(iOS)
import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var app: AppModel
    let openTrends: (HealthTrendMetric) -> Void
    let openSettings: () -> Void
    @State private var showingSettings = false

    init(openTrends: @escaping (HealthTrendMetric) -> Void = { _ in },
         openSettings: @escaping () -> Void = {}) {
        self.openTrends = openTrends
        self.openSettings = openSettings
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if app.isDemo { DemoBanner() }
                if let snapshot = app.displayedSnapshot {
                    if let error = app.errorMessage, !app.isDemo {
                        HealthMessage(text: error, symbol: "exclamationmark.circle", color: Palette.warning)
                    }
                    Button { openTrends(.sleep) } label: {
                        SleepOverviewCard(sleep: snapshot.sleep, isDemo: app.isDemo)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("overview-sleep")

                    ActivityCard(activity: snapshot.activity) { openTrends(.steps) }
                    HeartRateCard(heartRate: snapshot.heartRate) { openTrends(.heartRate) }
                    WorkoutCard(workout: snapshot.workout)
                    if !snapshot.warnings.isEmpty {
                        DisclosureGroup("读取详情") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(snapshot.warnings, id: \.self) { Text($0) }
                            }.font(.footnote).foregroundStyle(.secondary).padding(.top, 8)
                        }.healthPanel(padding: 14)
                    }
                } else {
                    HealthAccessCard(title: "连接你的健康记录",
                                     detail: "查看 Apple Watch、iPhone 已共享到 Apple 健康的睡眠和活动。") {
                        await readLatest()
                    }
                }
                shortcuts
            }
            .healthPageInsets()
        }
        .background(Palette.background)
        .refreshable { if !app.isDemo { await readLatest() } }
        .sheet(isPresented: $showingSettings) { HealthSyncSettingsView() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center) {
                HealthPageHeader(title: "健康概览", subtitle: headerDate)
                if !app.isDemo, app.displayedSnapshot != nil {
                    Button {
                        Task { await readLatest() }
                    } label: {
                        Group {
                            if app.isRefreshing || app.isAuthorizing {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise").font(.body.weight(.semibold))
                            }
                        }
                        .frame(width: 44, height: 44)
                        .background(Palette.card, in: Circle())
                        .overlay { Circle().strokeBorder(Palette.border, lineWidth: 1) }
                    }
                    .buttonStyle(.plain)
                    .disabled(app.isRefreshing || app.isAuthorizing)
                    .accessibilityLabel("刷新健康数据")
                }
            }
            if let snapshot = app.realSnapshot, !app.isDemo {
                Label("\(app.isCached ? "上次缓存" : "Apple 健康") · 读取于 \(snapshot.generatedAt.formatted(date: .omitted, time: .shortened))",
                      systemImage: app.isCached ? "clock.arrow.circlepath" : "heart.text.square")
                    .font(.caption)
                    .foregroundStyle(app.isCached ? Palette.warning : Color.secondary)
                if snapshot.day != HealthSnapshot.dayString(Date(), calendar: .current) {
                    Text("当前显示 \(snapshot.day) 的摘要，刷新可查看今天。")
                        .font(.footnote).foregroundStyle(Palette.warning)
                }
            }
        }
    }

    private var headerDate: String {
        let date = app.displayedSnapshot?.generatedAt ?? Date()
        return date.formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN")))
    }

    private var syncSubtitle: String {
        guard app.serverConfigured else { return "连接你的同步服务" }
        return app.autoUpload ? "自动同步已开启 · 点此查看状态" : "自动同步已关闭 · 点此开启"
    }

    private var shortcuts: some View {
        VStack(spacing: 10) {
            HealthActionRow(title: "眼镜同步", subtitle: syncSubtitle,
                            symbol: "eyeglasses", color: Palette.mint) {
                showingSettings = true
                openSettings()
            }
        }
    }

    private func readLatest() async {
        if app.hasRequestedReadAccess { await app.refresh() }
        else { await app.authorize() }
    }
}

private struct SleepOverviewCard: View {
    let sleep: SleepSummary
    let isDemo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "moon.stars.fill").font(.subheadline)
                Text("睡眠时长").font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold))
            }
            .foregroundStyle(Palette.rgb(0xE8DFFF))
            if let minutes = sleep.totalMinutes {
                Text(duration(minutes: minutes))
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                if let start = sleep.startedAt, let end = sleep.endedAt {
                    Text("\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened)) · \(isDemo ? "演示样本" : sleep.sourceName ?? "Apple 健康")")
                        .font(.footnote).foregroundStyle(Palette.rgb(0xE4D9FF))
                }
                SleepStageBar(sleep: sleep)
                    .padding(.top, 4)
                SleepStageLegend(sleep: sleep, labelColor: Palette.rgb(0xE4D9FF))
            } else {
                Text(sleep.status == .error ? "睡眠读取失败" : "暂无睡眠记录")
                    .font(.title2.bold())
                Text("统计范围为前一天中午至当天中午。")
                    .font(.footnote).foregroundStyle(Palette.rgb(0xE4D9FF))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background {
            RoundedRectangle(cornerRadius: 24)
                .fill(LinearGradient(colors: [Palette.rgb(0x2D215B), Palette.rgb(0x5943A0)],
                                     startPoint: .bottomLeading, endPoint: .topTrailing))
        }
        .contentShape(.rect)
        .accessibilityHint("打开睡眠趋势")
    }
}
#endif
