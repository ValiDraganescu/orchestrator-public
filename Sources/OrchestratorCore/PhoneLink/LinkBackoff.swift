import Foundation

/// Pure backoff state machine for `LinkClient`'s reconnects: feed it
/// `attempt` numbers, get back a delay. The client resets the attempt on
/// every successful hello.
///
/// Curve: 1s, 2s, 4s, 8s, 16s, 30s, 30s, ... — each delay then has ±20%
/// jitter applied. The 30s cap keeps the gap short once the Mac is back.
public struct LinkBackoff: Sendable {
    public var baseSeconds: Double = 1.0
    public var maxSeconds: Double = 30.0
    /// Jitter multiplier range; 0.2 = ±20%.
    public var jitter: Double = 0.2
    /// Random source — injected so tests can pin it.
    public var random: @Sendable () -> Double = { Double.random(in: 0...1) }

    public init(
        baseSeconds: Double = 1.0,
        maxSeconds: Double = 30.0,
        jitter: Double = 0.2,
        random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }
    ) {
        self.baseSeconds = baseSeconds
        self.maxSeconds = maxSeconds
        self.jitter = jitter
        self.random = random
    }

    /// Delay for the Nth attempt (0-indexed). Attempt 0 returns the base
    /// delay. The doubling stops once the cap is hit; further attempts stay
    /// at the cap (still with jitter).
    public func delay(attempt: Int) -> TimeInterval {
        let n = max(0, attempt)
        let raw = min(maxSeconds, baseSeconds * pow(2.0, Double(n)))
        return applyJitter(raw)
    }

    /// Center delay (no jitter) for the Nth attempt — exposed so tests can
    /// assert the curve before jitter is applied.
    public func centerDelay(attempt: Int) -> TimeInterval {
        let n = max(0, attempt)
        return min(maxSeconds, baseSeconds * pow(2.0, Double(n)))
    }

    private func applyJitter(_ raw: Double) -> Double {
        guard jitter > 0 else { return raw }
        // random() returns [0, 1) → map to [-jitter, +jitter]
        let mult = 1.0 + (random() * 2.0 - 1.0) * jitter
        return raw * mult
    }
}
