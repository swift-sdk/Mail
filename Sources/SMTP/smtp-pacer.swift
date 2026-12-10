import Foundation

/// Spaces submissions to at most a given rate, across connections, such as a
/// provider's per-second sending limit. Each `wait()` takes the next slot;
/// a caller that is already late does not wait.
public actor SMTPPacer {
    public typealias Now = @Sendable () -> Duration
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    public let interval: Duration
    private let now: Now
    private let sleep: Sleep
    private var next: Duration?

    /// `messagesPerSecond` above zero; fractions are allowed (`0.5` is one every two seconds).
    public init(
        messagesPerSecond: Double
    ) {
        let clock = ContinuousClock()
        let start = clock.now
        self.init(
            interval: .nanoseconds(Int64(1_000_000_000 / max(messagesPerSecond, 0.001))),
            now: { start.duration(to: clock.now) },
            sleep: { try await Task.sleep(for: $0) }
        )
    }

    /// With its own time source, for tests.
    public init(
        interval: Duration,
        now: @escaping Now,
        sleep: @escaping Sleep
    ) {
        self.interval = interval
        self.now = now
        self.sleep = sleep
    }

    public func wait() async {
        let current = now()
        let slot = max(current, next ?? current)
        // Reserved before sleeping, so a concurrent caller takes the slot after.
        next = slot + interval
        if slot > current {
            try? await sleep(slot - current)
        }
    }
}
