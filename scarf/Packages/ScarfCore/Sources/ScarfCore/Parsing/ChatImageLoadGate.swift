import Foundation

/// Caps how many chat-image loads run at once (gh#153). Both chat lists
/// are plain stacks, so opening a long chat would otherwise start every
/// image load together. FIFO; a waiter that is cancelled leaves the queue
/// and never holds a slot.
public actor ChatImageLoadGate {
    public static let shared = ChatImageLoadGate(limit: 3)

    public let limit: Int
    private var active = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    public init(limit: Int) { self.limit = max(1, limit) }

    /// Loads holding a slot right now.
    public var inFlight: Int { active }
    /// Callers queued for a slot.
    public var waiting: Int { waiters.count }

    /// Waits for a slot. Throws `CancellationError` if the caller is
    /// cancelled first; then no slot is taken. Pair every successful call
    /// with `release()`.
    public func acquire() async throws {
        try Task.checkCancellation()
        if active < limit {
            active += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                // Runs on the actor: catches a cancel that landed before
                // the waiter was queued.
                if Task.isCancelled {
                    c.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, c))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Frees a slot, handing it straight to the oldest waiter if any.
    public func release() {
        if waiters.isEmpty {
            active = max(0, active - 1)
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
