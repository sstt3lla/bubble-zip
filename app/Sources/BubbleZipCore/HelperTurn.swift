import Foundation

/// Runs the helper's root steps one after another. Turning protection off never waits for
/// a check that is still polling: such a check looks at `offIsWaiting` and gives up.
public final class HelperTurn: @unchecked Sendable {
    private let step = NSLock()
    private let state = NSLock()
    private var waiting = 0

    public init() {}

    public var offIsWaiting: Bool { state.withLock { waiting > 0 } }

    public func take<T>(off: Bool = false, _ body: () throws -> T) rethrows -> T {
        if off { state.withLock { waiting += 1 } }
        step.lock()
        defer { step.unlock() }
        if off { state.withLock { waiting -= 1 } }
        return try body()
    }
}
