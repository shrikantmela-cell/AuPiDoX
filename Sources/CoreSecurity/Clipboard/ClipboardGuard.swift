import Foundation
#if canImport(UIKit)
import UIKit
#endif

public protocol PasteboardProviding: Sendable {
    var changeCount: Int { get }
    var string: String? { get set }
    func setString(_ string: String, expirationDate: Date?)
}

#if canImport(UIKit)
// swiftlint:disable:next no_unchecked_sendable_abuse
public final class UIKitPasteboardAdapter: PasteboardProviding, @unchecked Sendable {
    public init() {}

    public var changeCount: Int {
        Self.onMainSync {
            MainActor.assumeIsolated {
                UIPasteboard.general.changeCount
            }
        }
    }

    public var string: String? {
        get {
            Self.onMainSync {
                MainActor.assumeIsolated {
                    UIPasteboard.general.string
                }
            }
        }
        set {
            Self.onMainSync {
                MainActor.assumeIsolated {
                    if let value = newValue {
                        UIPasteboard.general.string = value
                    } else {
                        UIPasteboard.general.items = []
                    }
                }
            }
        }
    }

    public func setString(_ string: String, expirationDate: Date?) {
        Self.onMainSync {
            MainActor.assumeIsolated {
                var options: [UIPasteboard.OptionsKey: Any] = [
                    .localOnly: true
                ]
                if let expirationDate {
                    options[.expirationDate] = expirationDate
                }
                UIPasteboard.general.setItems(
                    [["public.utf8-plain-text": string]],
                    options: options
                )
            }
        }
    }

    private static func onMainSync<T: Sendable>(_ work: @Sendable () -> T) -> T {
        if Thread.isMainThread {
            return work()
        }
        return DispatchQueue.main.sync(execute: work)
    }
}
#endif

// swiftlint:disable:next no_unchecked_sendable_abuse
public final class ClipboardGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var pasteboard: any PasteboardProviding
    private var snapshotChangeCount: Int?
    private var expiresAt: Date?
    private var expirationTask: Task<Void, Never>?

    public init(
        pasteboard: any PasteboardProviding,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.pasteboard = pasteboard
        self.now = now
    }

    #if canImport(UIKit)
    public convenience init() {
        self.init(pasteboard: UIKitPasteboardAdapter())
    }
    #endif

    deinit {
        expirationTask?.cancel()
    }

    public func copySensitive(_ text: String, expiresAfter: TimeInterval = 30) {
        guard !text.isEmpty else { return }

        let clampedInterval = max(0, expiresAfter)
        let expirationDate = now().addingTimeInterval(clampedInterval)

        lock.withLock {
            expirationTask?.cancel()
            expirationTask = nil

            pasteboard.setString(text, expirationDate: expirationDate)
            snapshotChangeCount = pasteboard.changeCount
            expiresAt = expirationDate

            expirationTask = Task { [weak self] in
                let nanoseconds = UInt64(clampedInterval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                self?.clearIfExpired()
            }
        }
    }

    @discardableResult
    public func clearIfExpired() -> Bool {
        lock.withLock {
            guard let expiresAt, let expectedCount = snapshotChangeCount else {
                return false
            }
            guard now() >= expiresAt else {
                return false
            }
            if pasteboard.changeCount == expectedCount {
                pasteboard.string = nil
                self.snapshotChangeCount = nil
                self.expiresAt = nil
                self.expirationTask?.cancel()
                self.expirationTask = nil
                return true
            }
            self.snapshotChangeCount = nil
            self.expiresAt = nil
            self.expirationTask?.cancel()
            self.expirationTask = nil
            return false
        }
    }

    @discardableResult
    public func clearNowIfUnchanged() -> Bool {
        lock.withLock {
            expirationTask?.cancel()
            expirationTask = nil
            guard let expectedCount = snapshotChangeCount else {
                return false
            }
            defer {
                self.snapshotChangeCount = nil
                self.expiresAt = nil
            }
            if pasteboard.changeCount == expectedCount {
                pasteboard.string = nil
                return true
            }
            return false
        }
    }
}
