import Foundation

public enum ZeroizableDataError: Error, Sendable, Equatable {
    case alreadyZeroized
}

// swiftlint:disable:next no_unchecked_sendable_abuse
public final class ZeroizableData: @unchecked Sendable {
    private let lock = NSLock()
    private let storage: UnsafeMutableRawBufferPointer
    public let count: Int
    // swiftlint:disable:next empty_count
    public var isEmpty: Bool { count == 0 }
    private var _isZeroized: Bool = false
    private var _onDeinitZeroize: (@Sendable ([UInt8]) -> Void)?

    public var isZeroized: Bool {
        lock.withLock { _isZeroized }
    }

    internal func setOnDeinitZeroize(_ handler: (@Sendable ([UInt8]) -> Void)?) {
        lock.withLock {
            _onDeinitZeroize = handler
        }
    }

    public init(byteCount: Int) {
        let clamped = max(0, byteCount)
        self.count = clamped
        if clamped > 0 {
            self.storage = UnsafeMutableRawBufferPointer.allocate(
                byteCount: clamped,
                alignment: MemoryLayout<UInt8>.alignment
            )
            self.storage.initializeMemory(as: UInt8.self, repeating: 0)
        } else {
            self.storage = UnsafeMutableRawBufferPointer(start: nil, count: 0)
        }
    }

    public convenience init(bytes: [UInt8]) {
        self.init(byteCount: bytes.count)
        if !bytes.isEmpty, let dest = storage.baseAddress {
            bytes.withUnsafeBytes { src in
                if let srcBase = src.baseAddress {
                    dest.copyMemory(from: srcBase, byteCount: bytes.count)
                }
            }
        }
    }

    public convenience init(data: Data) {
        self.init(byteCount: data.count)
        if !data.isEmpty, let dest = storage.baseAddress {
            data.withUnsafeBytes { src in
                if let srcBase = src.baseAddress {
                    dest.copyMemory(from: srcBase, byteCount: data.count)
                }
            }
        }
    }

    public func withUnsafeBytes<T>(_ body: (UnsafeRawBufferPointer) throws -> T) throws -> T {
        try lock.withLock {
            if _isZeroized {
                throw ZeroizableDataError.alreadyZeroized
            }
            return try body(UnsafeRawBufferPointer(storage))
        }
    }

    public func copyData() throws -> Data {
        try withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress, !rawBuffer.isEmpty else {
                return Data()
            }
            return Data(bytes: baseAddress, count: rawBuffer.count)
        }
    }

    public func zeroize() {
        lock.withLock {
            guard !_isZeroized else { return }
            if let baseAddress = storage.baseAddress, !isEmpty {
                MemoryZeroizer.zeroize(baseAddress, count: count)
            }
            _isZeroized = true
        }
    }

    deinit {
        if !_isZeroized, let baseAddress = storage.baseAddress, !isEmpty {
            MemoryZeroizer.zeroize(baseAddress, count: count)
            _isZeroized = true
            if let handler = _onDeinitZeroize {
                let snapshot = Array(UnsafeRawBufferPointer(start: baseAddress, count: count))
                handler(snapshot)
            }
        }
        storage.deallocate()
    }
}
