// SPDX-License-Identifier: BSD-3-Clause

/// ScreenCaptureKit and PipeWire may send nothing while a screen is
/// unchanged. A displayed image remains valid until the renderer loses it.
public struct VideoDisplayMonitor: Sendable {
    public enum State: Sendable { case waiting, displaying, timedOut }

    private var waitingSince: ContinuousClock.Instant?

    public init(now: ContinuousClock.Instant = .now) {
        waitingSince = now
    }

    public mutating func update(displaying: Bool, now: ContinuousClock.Instant = .now) -> State {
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
