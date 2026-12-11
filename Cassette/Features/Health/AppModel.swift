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
    private let backfillStore = RecentBackfillStore(fileURL: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HealthBackfill", isDirectory: true)
        .appendingPathComponent("checkpoint-v2.json"))

    @Published private(set) var realSnapshot: HealthSnapshot?
    @Published private(set) var isDemo = false
    @Published private(set) var isCached = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var isAuthorizing = false
    @Published private(set) var isUploading = false
    @Published private(set) var isBackfilling = false
    @Published private(set) var backfillProgress: String?
    @Published private(set) var pendingBackfillCount = 0
    private var lastBackfillAt: Date? {
        (try? backfillStore.read(endpoint: RelaySyncState.normalized(serverURL)))?.lastCompletedAt
    }
    /// Last per-day backfill outcome for diagnostics; plist-compatible strings/arrays only.
    private var lastBackfillReport: [String: Any]? {
        get { defaults.dictionary(forKey: "relay.lastBackfillReport") }
        set { defaults.set(newValue, forKey: "relay.lastBackfillReport") }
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
        !isDemo && !isCached && realSnapshot?.hasQueryError == false && serverConfigured && !isRefreshing && !isUploading && !isBackfilling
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
        do {
            pendingBackfillCount = try loadBackfillCheckpoint(endpoint: RelaySyncState.normalized(serverURL)).pendingDays.count
        } catch {
            errorMessage = "无法读取或保存历史摘要续传进度；请解锁手机后重试。"
        }
    }

    private func loadBackfillCheckpoint(endpoint: String) throws -> RecentBackfillCheckpoint {
        let value: RecentBackfillCheckpoint
        if let saved = try backfillStore.read(endpoint: endpoint) { value = saved }
        else {
            // The old completion timestamp could have been set after a failed upload.
            // Preserve its remaining dates, but never inherit that unverified throttle.
            value = RecentBackfillCheckpoint(pendingDays: defaults.stringArray(forKey: "relay.backfillPending") ?? [])
            try backfillStore.write(value, endpoint: endpoint)
        }
        defaults.removeObject(forKey: "relay.backfillPending")
        defaults.removeObject(forKey: "relay.lastBackfillAt")
        return value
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
        guard (autoUpload && pendingBackfillCount > 0)
                || (lastQueryAt.map({ Date().timeIntervalSince($0) >= 30 }) ?? true) else { return }
        await refresh()
    }

    func showDemo() {
        guard !isRefreshing, !isAuthorizing, !isBackfilling, !isUploading else { return }
        demoSnapshot = .demo()
        isDemo = true
        notice = nil; errorMessage = nil
    }

    func leaveDemo() {
        isDemo = false
        notice = realSnapshot == nil ? "已退出演示，请连接 Apple 健康读取你的数据。" : "已回到本机健康摘要，可下拉刷新。"
    }

    func saveConnection(base: String) {
        guard !isBackfilling, !isUploading else { errorMessage = "正在同步，请等这一轮结束后再修改服务地址。"; return }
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
            pendingBackfillCount = (try? backfillStore.read(endpoint: RelaySyncState.normalized(serverURL)))?.pendingDays.count ?? 0
            lastBackfillReport = nil
            LegacyRelayCredential.remove()
            notice = "服务地址已保存；免 Token 模式，点击“同步到眼镜服务”发送摘要。"
            errorMessage = nil
            lastFailureCode = nil
        } catch let error as RelayFailure { errorMessage = error.message; lastFailureCode = error.code }
        catch { errorMessage = "服务地址无效，请检查后重试。"; lastFailureCode = "invalidURL" }
    }

    func disconnect() {
        guard !isBackfilling, !isUploading else { errorMessage = "正在同步，请等这一轮结束后再移除配置。"; return }
        guard !HistorySyncModel.shared.isRunning else { errorMessage = "请先暂停历史同步。"; return }
        HistorySyncModel.shared.invalidateView()
        autoUpload = false
        LegacyRelayCredential.remove()
        serverURL = Self.defaultRelayBaseURL
        RelayStatusStore.shared.configure(serverURL)
        lastUploadAt = nil
        errorMessage = nil; lastFailureCode = nil
        defaults.set(serverURL, forKey: "relay.baseURL")
        pendingBackfillCount = (try? backfillStore.read(endpoint: RelaySyncState.normalized(serverURL)))?.pendingDays.count ?? 0
        lastBackfillReport = nil
        notice = "已恢复默认同步地址 \(Self.defaultRelayBaseURL)。服务端旧摘要如需删除，请先使用原配置执行删除。"
    }

    func uploadNow() async {
        guard !isUploading, !isBackfilling else { return }
        guard !isDemo else { errorMessage = "演示数据不会上传，请先读取 Apple 健康。"; return }
        if isCached || realSnapshot == nil { await refresh() }
        guard !isCached else { errorMessage = "请先刷新真实数据，再同步到服务。"; return }
        guard let snapshot = realSnapshot else { errorMessage = "请先读取 Apple 健康。"; return }
        let todayConfirmed = await upload(snapshot: snapshot)
        // 手动同步同时回补最近 7 天，避免今天传了、昨天漏了。
        guard serverConfigured else { return }
        await uploadRecentDays(manual: true)
        if todayConfirmed, let text = notice, text.hasPrefix("历史摘要回补") {
            notice = "今日摘要已同步；" + text
        }
    }

    /// Persist the whole queue before reading, and remove only confirmed dates.
    /// Pending dates bypass the six-hour throttle and survive beyond the recent window.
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
        guard UIApplication.shared.isProtectedDataAvailable else {
            if manual { errorMessage = "请先解锁 iPhone，再回补历史摘要。" }
            return ([], [])
        }
        let base = serverURL
        let endpoint = RelaySyncState.normalized(base)
        let baseGeneration = RelayStatusStore.shared.state.generation
        let isCurrent = { [self] in
            !isDemo && RelayStatusStore.shared.state.generation == baseGeneration
                && RelaySyncState.normalized(serverURL) == endpoint
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = Date()
        let today = calendar.startOfDay(for: now)
        let recentDays = (1...max(1, days)).compactMap { offset -> String? in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return HealthSnapshot.dayString(day, calendar: calendar)
        }
        var checkpoint: RecentBackfillCheckpoint
        do {
            checkpoint = try loadBackfillCheckpoint(endpoint: endpoint)
            pendingBackfillCount = checkpoint.pendingDays.count
            guard checkpoint.prepare(recentDays: recentDays, now: now, manual: manual) else { return ([], []) }
        } catch {
            errorMessage = "无法读取或保存历史摘要续传进度，本轮未开始上传。请解锁手机后重试。"
            return ([], [])
        }
        isBackfilling = true
        backfillProgress = nil
        if manual { errorMessage = nil; notice = nil }
        var uploadedDays: [String] = []
        var skippedDays: [String] = []
        var dayReports: [[String: Any]] = []
        var snapshotProtocol: RelayClient.SnapshotProtocol?
        var interruption: String?
        let bgTask = UIApplication.shared.beginBackgroundTask(withName: "recent-summary-backfill")
        defer {
            isBackfilling = false
            backfillProgress = nil
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
        }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.calendar = calendar
        stamp.timeZone = calendar.timeZone
        stamp.dateFormat = "yyyy-MM-dd"
        stamp.isLenient = false
        do {
            _ = try await RecentBackfillRunner.run(checkpoint, isCurrent: isCurrent, save: { [self] value in
                try backfillStore.write(value, endpoint: endpoint)
                pendingBackfillCount = value.pendingDays.count
            }, process: { [self] dayString in
                var report: [String: Any] = ["day": dayString]
                defer { dayReports.append(report) }
                guard let day = stamp.date(from: dayString), stamp.string(from: day) == dayString else {
                    report["outcome"] = "retry"; report["reason"] = "日期解析失败"
                    return .retryLater
                }
                // A time-zone change can make an unfinished date current/future locally.
                // Keep it until it is a complete past day, rather than silently dropping it.
                guard day < today else {
                    report["outcome"] = "retry"; report["reason"] = "等待该日期结束"
                    return .retryLater
                }
                return try await backfillDay(day, dayString: dayString, calendar: calendar,
                    base: base, snapshotProtocol: &snapshotProtocol, isCurrent: isCurrent, report: &report,
                    uploaded: &uploadedDays, skipped: &skippedDays)
            })
        } catch is CancellationError {
            interruption = "本轮已暂停，未确认日期已保留。"
        } catch let failure as RelayFailure {
            interruption = failure.message + " 未确认日期已保留，恢复后可继续。"
        } catch {
            interruption = "历史读取或保存进度失败，已保留待传日期。请解锁手机并检查可用空间后重试。"
        }
        guard isCurrent() else { return (uploadedDays, skippedDays) }
        lastBackfillReport = [
            "attemptedAt": ISO8601DateFormatter().string(from: Date()),
            "completed": pendingBackfillCount == 0 && interruption == nil,
            "pendingCount": pendingBackfillCount,
            "uploaded": uploadedDays,
            "skipped": skippedDays,
            "days": dayReports
        ]
        guard manual else { return (uploadedDays, skippedDays) }
        if let interruption { errorMessage = interruption }
        else if dayReports.contains(where: { $0["failureCode"] as? String == "stale" }) {
            errorMessage = "部分历史日期收到服务器冲突响应，尚未确认保存，已保留待续传。请检查后端是否支持历史日期摘要回补。"
        } else if dayReports.contains(where: { $0["failureCode"] as? String == "queryIncomplete" }) {
            errorMessage = "部分历史数据尚未读取完整，已保留待续传。请保持手机解锁并检查健康读取权限。"
        }
        var parts: [String] = []
        if !uploadedDays.isEmpty { parts.append("已确认上传 \(uploadedDays.count) 天（\(uploadedDays.joined(separator: "、"))）") }
        if !skippedDays.isEmpty { parts.append("无可读取数据 \(skippedDays.count) 天（\(skippedDays.joined(separator: "、"))）") }
        if pendingBackfillCount > 0 { parts.append("仍有 \(pendingBackfillCount) 天待续传") }
        notice = "历史摘要回补：" + (parts.isEmpty ? "本轮未确认新的日期" : parts.joined(separator: "；")) + "。"
        return (uploadedDays, skippedDays)
    }

    private func backfillDay(_ day: Date, dayString: String, calendar: Calendar,
                             base: String, snapshotProtocol: inout RelayClient.SnapshotProtocol?,
                             isCurrent: () -> Bool, report: inout [String: Any],
                             uploaded: inout [String], skipped: inout [String]) async throws -> RecentBackfillDayResult {
        backfillProgress = "正在读取 \(dayString)…"
        do {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            var snapshot = try await readDay(day, calendar: calendar)
            let readAt = Date()
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            guard snapshot.dataMode == .healthkit else {
                throw RelayFailure(code: "demoBlocked", message: "演示数据不会上传。")
            }
            report["statuses"] = [
                "sleep": snapshot.sleep.status.rawValue,
                "activity": snapshot.activity.status.rawValue,
                "heartRate": snapshot.heartRate.status.rawValue,
                "workout": snapshot.workout.status.rawValue
            ]
            // Never turn a temporary query error into an empty, permanently acknowledged day.
            guard !snapshot.hasQueryError else {
                throw RelayFailure(code: "queryIncomplete", message: "该日健康数据尚未读取完整。")
            }
            snapshot.heartRate.bpm = nil
            snapshot.heartRate.measuredAt = nil
            snapshot.workout = WorkoutSummary()
            let dailyValues = [snapshot.sleep.totalMinutes, snapshot.activity.steps,
                snapshot.activity.distanceMeters, snapshot.activity.activeEnergyKcal,
                snapshot.activity.exerciseMinutes, snapshot.activity.standHours, snapshot.activity.moveMinutes,
                snapshot.heartRate.averageBpm, snapshot.heartRate.minimumBpm, snapshot.heartRate.maximumBpm]
            guard dailyValues.contains(where: { $0 != nil }) else {
                skipped.append(dayString)
                report["outcome"] = "skipped"; report["reason"] = "查询完成，无可读取的每日数据"
                return .completed
            }
            // Discover capabilities only for dates that need an upload. Reuse this
            // address-bound result for the run, but probe afresh next time.
            if snapshotProtocol == nil {
                snapshotProtocol = try await relay.snapshotProtocol(base: base)
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
            }
            guard let snapshotProtocol else { throw CancellationError() }
            snapshot = snapshotProtocol.preparingBackfill(snapshot, readAt: readAt)
            backfillProgress = "正在上传 \(dayString)…"
            try await relay.upload(snapshot, base: base, snapshotProtocol: snapshotProtocol, asBackfill: true)
            uploaded.append(dayString)
            report["outcome"] = "uploaded"
            return .completed
        } catch let failure as RelayFailure {
            report["outcome"] = "retry"
            report["failureCode"] = failure.code
            report["reason"] = failure.message
            // A 409 can mean a newer GLOBAL snapshot, not that this historical day exists.
            // Keep conflicts and incomplete queries pending, while trying the other dates once.
            if failure.code == "stale" || failure.code == "queryIncomplete" { return .retryLater }
            throw failure
        } catch {
            report["outcome"] = "retry"
            report["reason"] = error is CancellationError ? "本轮已暂停" : "读取失败"
            throw error
        }
    }

    @discardableResult
    private func upload(snapshot: HealthSnapshot) async -> Bool {
        guard !isUploading, !isBackfilling, !isDemo else { return false }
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
        guard !isUploading, !isBackfilling, serverConfigured, !HistorySyncModel.shared.isRunning else { errorMessage = "请先等待摘要回补结束并暂停历史同步后再删除。"; return }
        autoUpload = false
        isUploading = true
        let base = serverURL
        defer { isUploading = false }
        do {
            try await relay.delete(base: base)
            guard RelaySyncState.normalized(base) == RelaySyncState.normalized(serverURL) else { return }
            HistorySyncModel.shared.invalidateView()
            lastUploadAt = nil
            lastBackfillReport = nil
            defaults.removeObject(forKey: "relay.lastUploadAt")
            do {
                try backfillStore.write(RecentBackfillCheckpoint(), endpoint: RelaySyncState.normalized(base))
                pendingBackfillCount = 0
            } catch {
                errorMessage = "服务端历史已删除，但本机续传进度未能重置。自动上传已关闭，请解锁手机并检查可用空间后重试。"
                return
            }
            notice = "服务端全部摘要与原始历史已删除，自动上传已关闭。Apple 健康原始数据保持不变。"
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
        report["backfillPendingCount"] = pendingBackfillCount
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
