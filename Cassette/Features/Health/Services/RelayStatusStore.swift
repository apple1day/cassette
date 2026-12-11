import Foundation
#if canImport(Combine)
import Combine
#endif

@MainActor
final class RelayStatusStore {
    static let shared = RelayStatusStore()
    #if canImport(Combine)
    @Published private(set) var state = RelaySyncState()
    #else
    // Foundation-only protocol tests use the same state transitions without UI publishing.
    private(set) var state = RelaySyncState()
    #endif

    func configure(_ base: String) { state.configure(base) }
    func begin(_ operation: RelaySyncState.Operation, base: String) -> RelaySyncState.Attempt? {
        state.begin(operation, base: base)
    }
    func succeed(_ attempt: RelaySyncState.Attempt?, snapshot: Date? = nil) {
        guard let attempt else { return }
        state.succeed(attempt, snapshot: snapshot)
    }
    func fail(_ attempt: RelaySyncState.Attempt?, error: Error) {
        guard let attempt else { return }
        let failure = error as? RelayFailure ?? (error is CancellationError ? RelayFailure.transport(error) : RelayFailure(code: "requestPreparation", message: "本次请求未能完成准备或验证，请刷新数据后重试。"))
        state.fail(attempt, code: failure.code, message: failure.message,
                   transport: failure.isTransportFailure, networkCode: failure.networkCode, responseReceived: failure.reachedServer)
    }
}

#if canImport(Combine)
extension RelayStatusStore: ObservableObject {}
#endif
