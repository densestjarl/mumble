// SPDX-License-Identifier: BSD-3-Clause

/// ScreenCaptureKit and PipeWire may send nothing while a screen is
/// unchanged. A displayed image remains valid until the renderer loses it.
public struct VideoDisplayMonitor: Sendable {
    public enum State: Sendable { case waiting, displaying, timedOut }

    private var waitingSince: ContinuousClock.Instant?
    private var rejectedSince: ContinuousClock.Instant?
    private var lastRejected: ContinuousClock.Instant?

    public init(now: ContinuousClock.Instant = .now) {
        waitingSince = now
    }

    /// Repeated undecodable frames can leave an old picture on screen.
    /// A gap in traffic or a newly accepted sample ends that run.
    public mutating func rejected(now: ContinuousClock.Instant = .now) {
        if let previous = lastRejected, now - previous > .seconds(2) { rejectedSince = nil }
        if rejectedSince == nil { rejectedSince = now }
        lastRejected = now
    }

    public mutating func enqueued() {
        rejectedSince = nil
        lastRejected = nil
    }

    public mutating func update(displaying: Bool, now: ContinuousClock.Instant = .now) -> State {
        if let rejectedSince, let lastRejected, now - lastRejected <= .seconds(2),
           now - rejectedSince >= .seconds(12) { return .timedOut }
        if displaying {
            waitingSince = nil
            return .displaying
        }
        guard let waitingSince else {
            self.waitingSince = now
            return .waiting
        }
        return now - waitingSince >= .seconds(12) ? .timedOut : .waiting
    }
}
