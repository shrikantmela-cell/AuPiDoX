import Foundation

public enum AutoLockInterval: TimeInterval, Sendable, CaseIterable, Codable, Equatable {
    case immediate = 0
    case thirtySeconds = 30
    case oneMinute = 60
    case fiveMinutes = 300
}

// swiftlint:disable:next no_unchecked_sendable_abuse
public final class AutoLockTimer: @unchecked Sendable {
    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var _interval: AutoLockInterval
    private var lastActivity: Date
    private var backgroundedWhileImmediate: Bool = false

    public init(
        interval: AutoLockInterval = .immediate,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self._interval = interval
        self.now = now
        self.lastActivity = now()
    }

    public var interval: AutoLockInterval {
        lock.withLock { _interval }
    }

    public func setInterval(_ interval: AutoLockInterval) {
        lock.withLock {
            _interval = interval
            lastActivity = now()
            backgroundedWhileImmediate = false
        }
    }

    public func recordActivity() {
        lock.withLock {
            lastActivity = now()
            backgroundedWhileImmediate = false
        }
    }

    public func recordBackgroundEntry() {
        lock.withLock {
            if _interval == .immediate {
                backgroundedWhileImmediate = true
            }
        }
    }

    public func hasExpired() -> Bool {
        lock.withLock {
            if _interval == .immediate {
                return backgroundedWhileImmediate
            }
            return now().timeIntervalSince(lastActivity) >= _interval.rawValue
        }
    }

    public func reset() {
        lock.withLock {
            lastActivity = now()
            backgroundedWhileImmediate = false
        }
    }
}
