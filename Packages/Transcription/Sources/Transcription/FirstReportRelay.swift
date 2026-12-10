/// Hands values reported from any thread (an SDK progress callback, the XPC
/// status channel) to an async handler: each distinct value once, one at a
/// time, in the order first reported.
///
/// Bridges a synchronous callback into actor state without racing the
/// caller's own end state: ``finish()`` waits for every report so far to be
/// handled, and reports after it are dropped. Call it on every path before
/// writing the end state, so a late report cannot overwrite it.
struct FirstReportRelay<Value: Hashable & Sendable> {
    private let continuation: AsyncStream<Value>.Continuation
    private let delivery: Task<Void, Never>

    init(_ handler: @escaping @Sendable (Value) async -> Void) {
        let (reports, continuation) = AsyncStream<Value>.makeStream()
        self.continuation = continuation
        delivery = Task {
            var handled: Set<Value> = []
            for await value in reports {
                guard handled.insert(value).inserted else { continue }
                await handler(value)
            }
        }
    }

    /// Reports `value`. Safe from any thread, any number of times.
    func report(_ value: Value) {
        continuation.yield(value)
    }

    /// Stops taking reports and waits until every earlier one is handled.
    func finish() async {
        continuation.finish()
        await delivery.value
    }
}
