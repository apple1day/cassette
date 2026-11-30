#if os(iOS)
import Foundation
import Combine
import UIKit

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    /// 局域网健康同步服务的默认地址，未配置时自动使用，可在同步设置里修改。
    static let defaultRelayBaseURL = "http://192.168.168.2:8787"
    private let health = HealthKitService()
    private let relay = RelayClient()
    private let cache = SnapshotCache()
    private let defaults = UserDefaults.standard

    @Published private(set) var realSnapshot: HealthSnapshot?
    @Published private(set) var isDemo = false
    @Published private(set) var isCached = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var isAuthorizing = false
    @Published private(set) var isUploading = false
    @Published private(set) var isBackfilling = false
    @Published private(set) var backfillProgress: String?
    private var lastBackfillAt: Date? {
        get { defaults.object(forKey: "relay.lastBackfillAt") as? Date }
        set { defaults.set(newValue, forKey: "relay.lastBackfillAt") }
    }
    /// Last per-day backfill outcome for diagnostics; plist-compatible strings/arrays only.
    private var lastBackfillReport: [String: Any]? {
        get { defaults.dictionary(forKey: "relay.lastBackfillReport") }
        set { defaults.set(newValue, forKey: "relay.lastBackfillReport") }
    }
    /// 待回补日期队列（yyyy-MM-dd）。被系统挂起时留下的空白，下次进来接着做，不会从头重来。
    private var pendingBackfillDays: [String] {
        get { defaults.stringArray(forKey: "relay.backfillPending") ?? [] }
        set { defaults.set(newValue, forKey: "relay.backfillPending") }
    }
    @Published private(set) var isCheckingConnection = false
    @Published private(set) var hasRequestedReadAccess = false
    @Published private(set) var backgroundEnabled = false
    @Published private(set) var serverURL = ""
    @Published var autoUpload = false {
        didSet { defaults.set(autoUpload, forKey: "relay.autoUpload") }
    }
    @Published var notice: String?
    @Published var errorMessage: String?
    @Published private(set) var lastQueryAt: Date?
    @Published private(set) var lastUploadAt: Date?
    @Published private(set) var diagnosticsURL: URL?
    private var demoSnapshot = HealthSnapshot.demo()
    private var lastFailureCode: String?

    var displayedSnapshot: HealthSnapshot? { isDemo ? demoSnapshot : realSnapshot }
    var healthAvailable: Bool { health.isAvailable }
    var serverConfigured: Bool { !serverURL.isEmpty }
    var mayUpload: Bool {
        !isDemo && !isCached && realSnapshot?.hasQueryError == false && serverConfigured && !isRefreshing && !isUploading
    }

    private init() {
        hasRequestedReadAccess = defaults.bool(forKey: "health.requestedReadAccess")
        backgroundEnabled = defaults.bool(forKey: "health.backgroundEnabled")
        autoUpload = defaults.bool(forKey: "relay.autoUpload")
        serverURL = defaults.string(forKey: "relay.baseURL") ?? Self.defaultRelayBaseURL
        if serverURL.isEmpty { serverURL = Self.defaultRelayBaseURL }
        LegacyRelayCredential.remove()
        realSnapshot = cache.read()
        isCached = realSnapshot != nil
        // Old timestamps were not tied to a server address and are not proof of a current upload.
        defaults.removeObject(forKey: "relay.lastUploadAt")
        RelayStatusStore.shared.configure(serverURL)
    }

    func authorize() async {
        guard await requestReadAccess() else { return }
        await refresh()
    }

    func requestReadAccess() async -> Bool {
        guard !isAuthorizing, !isRefreshing else { return false }
        isAuthorizing = true; errorMessage = nil; notice = nil
        defer { isAuthorizing = false }
        do {
            try await health.requestReadAccess()
            hasRequestedReadAccess = true
            defaults.set(true, forKey: "health.requestedReadAccess")
            return true
        } catch {
            let systemError = error as NSError
            lastFailureCode = "authorizationRequestFailed"
            if health.isAvailable {
                errorMessage = "Apple 健康授权请求失败。\(systemError.localizedDescription)（\(systemError.domain) \(systemError.code)）"
            } else {
                errorMessage = "此设备不支持 Apple 健康。请连接 iPhone 真机，或使用演示模式。"
            }
            return false
        }
    }

    func readDay(_ day: Date, now: Date = Date(), calendar: Calendar = .current) async throws -> HealthSnapshot {
        let reference = HistoryDayWindow.reference(day, now: now, calendar: calendar)
        if isDemo { return .demo(now: reference, calendar: calendar) }
        guard UIApplication.shared.isProtectedDataAvailable else { throw HealthFailure.protectedDataUnavailable }
        return await health.snapshot(now: reference, calendar: calendar)
    }

    func readTrend(metric: HealthTrendMetric, window: HealthTrendWindow) async throws -> HealthTrend {
        if isDemo { return .demo(metric: metric, window: window) }
        guard UIApplication.shared.isProtectedDataAvailable else { throw HealthFailure.protectedDataUnavailable }
        return try await health.trend(metric: metric, window: window)
    }

    func refresh(background: Bool = false) async {
        guard !isRefreshing, !isAuthorizing || !background else { return }
        if background && (isDemo || !backgroundEnabled) { return }
        if !UIApplication.shared.isProtectedDataAvailable {
            if !background { errorMessage = "请先解锁 iPhone，再读取健康数据。当前保留上次内容。" }
            lastFailureCode = "protectedDataUnavailable"
            return
        }
        isRefreshing = true
        if !background { isDemo = false; errorMessage = nil; notice = nil }
        defer { isRefreshing = false }
        let snapshot = await health.snapshot()
        lastQueryAt = Date()
        if snapshot.hasQueryError && realSnapshot != nil {
            isCached = true
            lastFailureCode = "healthQueryIncomplete"
            errorMessage = "部分健康数据暂未读取成功，已保留上次摘要。解锁手机后下拉刷新，或检查健康中的数据访问设置。"
            return
        }
        realSnapshot = snapshot
        isCached = false
        if snapshot.hasQueryError {
            lastFailureCode = "healthQueryIncomplete"
            errorMessage = "部分健康数据读取失败；已有结果已显示。请解锁手机后重试。"
        } else {
            lastFailureCode = nil
            do { try cache.write(snapshot) }
            catch { notice = "本次读取完成，但暂时无法保存本机缓存。" }
            if autoUpload && serverConfigured && !isDemo {
                await upload(snapshot: snapshot)
                // 前台和后台刷新都回补近 7 天；节流 + 断点队列保证重复运行不会重复写。
                // 这里等它跑完而不是另起 Task：否则 App 一切后台，回补就被系统挂起打断。
                await uploadRecentDays(manual: false)
            }
        }
    }

    func foregroundRefresh() async {
        guard hasRequestedReadAccess, !isDemo, !isRefreshing, !isAuthorizing else { return }
        guard lastQueryAt.map({ Date().timeIntervalSince($0) >= 30 }) ?? true else { return }
        await refresh()
    }

    func showDemo() {
        guard !isRefreshing, !isAuthorizing else { return }
        demoSnapshot = .demo()
        isDemo = true
        notice = nil; errorMessage = nil
    }

    func leaveDemo() {
        isDemo = false
        notice = realSnapshot == nil ? "已退出演示，请连接 Apple 健康读取你的数据。" : "已回到本机健康摘要，可下拉刷新。"
    }

    func saveConnection(base: String) {
        guard !HistorySyncModel.shared.isRunning else { errorMessage = "请先暂停历史同步，再修改服务地址。"; return }
        do {
            _ = try RelayClient.endpoint(base: base)
            let next = base.trimmingCharacters(in: .whitespacesAndNewlines)
            if RelaySyncState.normalized(next) != RelaySyncState.normalized(serverURL) {
                lastUploadAt = nil
                HistorySyncModel.shared.invalidateView()
            }
            serverURL = next
            RelayStatusStore.shared.configure(serverURL)
            defaults.set(serverURL, forKey: "relay.baseURL")
            LegacyRelayCredential.remove()
            notice = "服务地址已保存；免 Token 模式，点击“同步到眼镜服务”发送摘要。"
            errorMessage = nil
            lastFailureCode = nil
        } catch let error as RelayFailure { errorMessage = error.message; lastFailureCode = error.code }
        catch { errorMessage = "服务地址无效，请检查后重试。"; lastFailureCode = "invalidURL" }
    }

    func disconnect() {
        guard !HistorySyncModel.shared.isRunning else { errorMessage = "请先暂停历史同步。"; return }
        HistorySyncModel.shared.invalidateView()
        autoUpload = false
        LegacyRelayCredential.remove()
        serverURL = Self.defaultRelayBaseURL
        RelayStatusStore.shared.configure(serverURL)
        lastUploadAt = nil
        errorMessage = nil; lastFailureCode = nil
        defaults.set(serverURL, forKey: "relay.baseURL")
        notice = "已恢复默认同步地址 \(Self.defaultRelayBaseURL)。服务端旧摘要如需删除，请先使用原配置执行删除。"
    }

    func uploadNow() async {
        guard !isDemo else { errorMessage = "演示数据不会上传，请先读取 Apple 健康。"; return }
        if isCached || realSnapshot == nil { await refresh() }
        guard !isCached else { errorMessage = "请先刷新真实数据，再同步到服务。"; return }
        guard let snapshot = realSnapshot else { errorMessage = "请先读取 Apple 健康。"; return }
        let todayConfirmed = await upload(snapshot: snapshot)
        // 手动同步同时回补最近 7 天，避免今天传了、昨天漏了。
        guard serverConfigured else { return }
        await uploadRecentDays(manual: true)
        if todayConfirmed, let text = notice, text.hasPrefix("最近 7 天回补") {
            notice = "今日摘要已同步；" + text
        }
    }

    /// Re-read the last `days` days from HealthKit and upload one summary per day.
    /// This fills gaps left by days the app was not opened; older days are accepted
    /// by the backend as long as they do not overwrite a newer same-day summary.
    /// Automatic runs are throttled to once per 6 hours and stay silent on guards.
    /// Returns the per-day outcome so callers can show which dates were uploaded.
    @discardableResult
    func uploadRecentDays(days: Int = 7, manual: Bool = false) async -> (uploaded: [String], skipped: [String]) {
        guard !isDemo else {
            if manual { errorMessage = "演示数据不会上传，请先读取 Apple 健康。" }
            return ([], [])
        }
        guard serverConfigured else {
            if manual { errorMessage = "请先在设置中保存同步服务地址。" }
            return ([], [])
        }
        guard !isBackfilling, !isUploading else {
            if manual { errorMessage = "正在同步，请等这一轮结束后再补。" }
            return ([], [])
        }
        // 还有上次没做完的日期时不受 6 小时节流限制：那些是确定的缺口。
        let hasPending = !pendingBackfillDays.isEmpty
        if !manual, !hasPending, let last = lastBackfillAt, Date().timeIntervalSince(last) < 6 * 3600 { return ([], []) }
        guard UIApplication.shared.isProtectedDataAvailable else {
            if manual { errorMessage = "请先解锁 iPhone，再回补历史摘要。" }
            return ([], [])
        }
        isBackfilling = true
        backfillProgress = nil
        if manual { errorMessage = nil; notice = nil }
        let baseGeneration = RelayStatusStore.shared.state.generation
        var uploadedDays: [String] = []
        var skippedDays: [String] = []
        var dayReports: [[String: Any]] = []
        // 回补要连续读取多天 HealthKit，短则十几秒；没有前台保护很容易被系统挂起打断。
        let bgTask = UIApplication.shared.beginBackgroundTask(withName: "recent-summary-backfill")
        defer {
            isBackfilling = false
            backfillProgress = nil
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let todayString = HealthSnapshot.dayString(today, calendar: calendar)
        let stamp = DateFormatter()
        stamp.calendar = calendar
        stamp.timeZone = calendar.timeZone
        stamp.dateFormat = "yyyy-MM-dd"
        var queue = pendingBackfillDays.filter { $0 < todayString }
        if queue.isEmpty {
            for offset in 1...max(1, days) {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
                queue.append(HealthSnapshot.dayString(day, calendar: calendar))
            }
        }
        for (index, dayString) in queue.enumerated() {
            if Task.isCancelled { break }
            guard RelayStatusStore.shared.state.generation == baseGeneration else { break }
            var report: [String: Any] = ["day": dayString]
            var handled = true
            if let day = stamp.date(from: dayString) {
                handled = await backfillDay(day, dayString: dayString, report: &report,
                                            uploaded: &uploadedDays, skipped: &skippedDays, manual: manual)
            } else {
                report["outcome"] = "skipped"
                report["reason"] = "日期解析失败"
                skippedDays.append("\(dayString)：日期解析失败")
            }
            dayReports.append(report)
            // 每处理完一天就落盘：App 被挂起后下次接着做，不会丢掉已完成的天数。
            pendingBackfillDays = Array(queue.dropFirst(index + 1))
            if !handled { break }
        }
        lastBackfillAt = Date()
        lastBackfillReport = [
            "finishedAt": ISO8601DateFormatter().string(from: Date()),
            "uploaded": uploadedDays,
            "skipped": skippedDays,
            "days": dayReports
        ]
        guard manual else { return (uploadedDays, skippedDays) }
        var parts: [String] = []
        if !uploadedDays.isEmpty {
            parts.append("上传 \(uploadedDays.count) 天（\(uploadedDays.joined(separator: "、"))）")
        }
        if !skippedDays.isEmpty {
            parts.append("跳过 \(skippedDays.count) 天（\(skippedDays.joined(separator: "、"))）")
        }
        notice = parts.isEmpty
            ? "最近 7 天摘要此前均已上传，本次没有变化。"
            : "最近 7 天回补：" + parts.joined(separator: "；") + "。"
        return (uploadedDays, skippedDays)
    }

    /// 处理单日回补：true 表示这一天已经处理完（成功或确定的跳过），false 表示需要下次重试。
    private func backfillDay(_ day: Date, dayString: String, report: inout [String: Any],
                             uploaded: inout [String], skipped: inout [String],
                             manual: Bool) async -> Bool {
        if manual { backfillProgress = "正在读取 \(dayString)…" }
        do {
            var snapshot = try await readDay(day)
            guard snapshot.dataMode == .healthkit else {
                skipped.append("\(dayString)：无有效数据")
                report["outcome"] = "skipped"; report["reason"] = "非健康模式"
                return true
            }
            report["statuses"] = [
                "sleep": snapshot.sleep.status.rawValue,
                "activity": snapshot.activity.status.rawValue,
                "heartRate": snapshot.heartRate.status.rawValue,
                "workout": snapshot.workout.status.rawValue
            ]
            // The latest reading and workout are "most recent within 30 days" values, not
            // per-day values: clear them on backfilled days so today's reading is not
            // attached to an earlier date. Daily HR aggregates (avg/min/max) stay, because
            // they are computed over the historical day itself.
            snapshot.heartRate.bpm = nil
            snapshot.heartRate.measuredAt = nil
            snapshot.workout = WorkoutSummary()
            // A backfilled day is still worth uploading when at least sleep or activity
            // came through. Downgrade errored sections to empty instead of dropping the
            // whole day: the backend accepts partial history, and a partial day beats a gap.
            let sleepHasData = snapshot.sleep.totalMinutes.map { $0 > 0 } ?? false
            let activityValues = [snapshot.activity.steps, snapshot.activity.distanceMeters,
                snapshot.activity.activeEnergyKcal, snapshot.activity.exerciseMinutes, snapshot.activity.standHours]
            let activityHasData = activityValues.contains { $0.map { $0 > 0 } ?? false }
            let usable = sleepHasData || activityHasData
            if snapshot.hasQueryError {
                if snapshot.sleep.status == .error { snapshot.sleep.status = .empty }
                if snapshot.activity.status == .error { snapshot.activity.status = .empty }
                snapshot.warnings = []
            }
            guard usable else {
                skipped.append("\(dayString)：无有效数据")
                report["outcome"] = "skipped"; report["reason"] = "无可用睡眠或活动数据"
                return true
            }
            if manual { backfillProgress = "正在上传 \(dayString)…" }
            try await relay.upload(snapshot, base: serverURL)
            uploaded.append(dayString)
            report["outcome"] = "uploaded"
            return true
        } catch let failure as RelayFailure {
            // 409（stale）说明服务端已有相同或更新版本，这一天算处理完；
            // 传输失败保留在队列里，等下一轮重试。
            let reason: String
            if failure.code == "stale" {
                reason = "服务端已有相同或更新版本"
            } else if failure.isTransportFailure {
                reason = "网络未确认"
            } else {
                reason = "上传失败（\(failure.code)）"
            }
            skipped.append("\(dayString)：\(reason)")
            report["outcome"] = "skipped"; report["reason"] = reason
            return !failure.isTransportFailure
        } catch {
            skipped.append("\(dayString)：读取失败")
            report["outcome"] = "skipped"; report["reason"] = "读取失败"
            return true
        }
    }

    @discardableResult
    private func upload(snapshot: HealthSnapshot) async -> Bool {
        guard !isUploading, !isDemo else { return false }
        guard serverConfigured else { errorMessage = "请先在设置中保存同步服务地址。"; return false }
        isUploading = true
        let base = serverURL
        let generation = RelayStatusStore.shared.state.generation
        defer { isUploading = false }
        do {
            let receipt = try await relay.upload(snapshot, base: base)
            guard generation == RelayStatusStore.shared.state.generation else { return true }
            lastUploadAt = receipt.receivedAt
            notice = receipt.recoveredByReadback ? "已回查服务器，确认这份摘要已保存。" : "摘要已获服务端确认。可在眼镜插件中刷新查看。"
            // Do not clear an unrelated HealthKit failure produced while this request was in flight.
            return true
        } catch {
            // RelayStatusStore owns request-scoped failures for BOTH summary and history.
            // A failed request must not leave a global "cannot connect" banner after recovery.
            guard generation == RelayStatusStore.shared.state.generation else { return false }
            notice = nil
            return false
        }
    }

    func checkConnection() async {
        guard serverConfigured, !isCheckingConnection else { return }
        isCheckingConnection = true
        defer { isCheckingConnection = false }
        do { try await relay.checkConnection(base: serverURL) }
        catch { /* The shared request state displays the precise result; never mark an upload successful. */ }
    }

    func deleteRemote() async {
        guard !isUploading, serverConfigured, !HistorySyncModel.shared.isRunning else { errorMessage = "请先暂停历史同步后再删除。"; return }
        autoUpload = false
        isUploading = true
        let base = serverURL
        defer { isUploading = false }
        do {
            try await relay.delete(base: base)
            guard RelaySyncState.normalized(base) == RelaySyncState.normalized(serverURL) else { return }
            HistorySyncModel.shared.invalidateView()
            notice = "服务端全部摘要与原始历史已删除，自动上传已关闭。Apple 健康原始数据保持不变。"
            lastUploadAt = nil
            defaults.removeObject(forKey: "relay.lastUploadAt")
        } catch { notice = nil }
    }

    func setupBackgroundAtLaunch() {
        guard backgroundEnabled, hasRequestedReadAccess else { return }
        health.installObservers { [weak self] in await self?.refresh(background: true) }
    }

    func setBackgroundEnabled(_ enabled: Bool) async {
        if enabled {
            guard hasRequestedReadAccess else { errorMessage = "请先完成一次 Apple 健康读取授权。"; return }
            do {
                health.installObservers { [weak self] in await self?.refresh(background: true) }
                try await health.enableBackgroundDelivery()
                backgroundEnabled = true
                defaults.set(true, forKey: "health.backgroundEnabled")
                notice = "已请求后台更新。实际送达由系统决定，锁屏时可能延后；打开 App 仍会主动刷新。"
            } catch {
                await health.disableBackgroundDelivery()
                backgroundEnabled = false
                defaults.set(false, forKey: "health.backgroundEnabled")
                errorMessage = "后台更新未能启用。请检查 HealthKit Background Delivery 签名能力；前台读取仍可使用。"
                lastFailureCode = "backgroundDelivery"
            }
        } else {
            backgroundEnabled = false
            defaults.set(false, forKey: "health.backgroundEnabled")
            await health.disableBackgroundDelivery()
        }
    }

    func clearLocalCache() {
        cache.delete()
        realSnapshot = nil; isCached = false
        diagnosticsURL = nil
        notice = "本机摘要缓存已清除。下次读取会重新生成。"
    }

    func exportDiagnostics() {
        // Intentionally no metric values, sample times, source names, server URL, identifiers or tokens.
        var report: [String: Any] = [
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            "osVersion": UIDevice.current.systemVersion,
            "healthKitAvailable": healthAvailable,
            "readAuthorizationRequested": hasRequestedReadAccess,
            "readAuthorizationResult": "not_disclosed_by_HealthKit",
            "displayMode": isDemo ? "demo" : "healthkit",
            "displayingCache": isCached,
            "relayConfigured": serverConfigured,
            "relayAuthMode": "none",
            "autoUploadEnabled": autoUpload,
            "backgroundDeliveryEnabled": backgroundEnabled,
            "lastFailureCode": lastFailureCode ?? "none"
        ]
        let sync = RelayStatusStore.shared.state
        report["relayContactConfirmedThisSession"] = sync.lastContactAt != nil
        report["snapshotConfirmedThisSession"] = sync.lastSnapshotAt != nil
        report["historyBatchConfirmedThisSession"] = sync.lastHistoryBatchAt != nil
        report["relayRequestIssues"] = sync.issues.mapValues { issue -> [String: Any] in
            var value: [String: Any] = ["code": issue.code, "transport": issue.transport]
            if let code = issue.networkCode { value["urlErrorCode"] = code }
            return value
        }.reduce(into: [String: [String: Any]]()) { $0[$1.key.rawValue] = $1.value }
        if let snapshot = realSnapshot {
            report["sectionStatuses"] = ["sleep": snapshot.sleep.status.rawValue,
                "activity": snapshot.activity.status.rawValue, "heartRate": snapshot.heartRate.status.rawValue,
                "workout": snapshot.workout.status.rawValue]
        }
        let formatter = ISO8601DateFormatter()
        report["exportedAt"] = formatter.string(from: Date())
        if let lastQueryAt { report["lastQueryAttemptAt"] = formatter.string(from: lastQueryAt) }
        if let lastUploadAt { report["lastUploadAt"] = formatter.string(from: lastUploadAt) }
        if let lastBackfillAt { report["lastBackfillAt"] = formatter.string(from: lastBackfillAt) }
        if let backfillReport = lastBackfillReport { report["lastBackfillReport"] = backfillReport }
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("G3Health-diagnostics.json")
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            diagnosticsURL = file
        } catch { errorMessage = "暂时无法生成诊断文件，请稍后重试。" }
    }
}
#endif
