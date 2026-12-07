import Foundation

/// 类型化应用事件。事件只描述“发生了什么”，不携带业务对象。
public enum AppEvent: Sendable, Equatable {
    case appDidBecomeActive
    case appDidEnterBackground
    case appWillTerminate
    case taskStateChanged(UUID)
    case refreshStateChanged
    case backgroundFetchCompleted(Bool)
}

/// 事件总线：actor 隔离的 typed event 发布 / 订阅中心。
///
/// 订阅方调用 `stream()` 得到一个 `AsyncStream<AppEvent>`；取消订阅只需
/// 丢弃该 stream（`onTermination` 会自动注销 continuation）。
/// 发布方调用 `publish(_:)`；发布是同步分发给所有当前订阅者，不做持久化、
/// 不做重放——错过事件的订阅者应主动读取当前状态（`AppState` / `TaskManager`）。
public actor EventBus {

    private var continuations: [UUID: AsyncStream<AppEvent>.Continuation] = [:]

    public init() {}

    public func publish(_ event: AppEvent) {
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    public func stream() -> AsyncStream<AppEvent> {
        AsyncStream { continuation in
            let id = UUID()
            Task { await self.addContinuation(id: id, continuation: continuation) }
            continuation.onTermination = { _ in
                Task { await self.removeContinuation(id: id) }
            }
        }
    }

    private func addContinuation(id: UUID, continuation: AsyncStream<AppEvent>.Continuation) {
        continuations[id] = continuation
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)?.finish()
    }
}
