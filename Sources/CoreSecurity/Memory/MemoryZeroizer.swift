import Foundation

#if os(Linux)
import COpenSSLLinux
#endif

public final class MemoryZeroizer: Sendable {
    private init() {}

    public static func zeroize(_ pointer: UnsafeMutableRawPointer, count: Int) {
        guard count > 0 else { return }
        #if os(Linux)
        copenssl_cleanse(pointer, count)
        #else
        volatileZeroBytes(pointer, count: count)
        #endif
    }

    public static func zeroize(_ bytes: inout [UInt8]) {
        guard !bytes.isEmpty else { return }
        bytes.withUnsafeMutableBytes { rawBuffer in
            if let baseAddress = rawBuffer.baseAddress {
                zeroize(baseAddress, count: rawBuffer.count)
            }
        }
    }

    public static func zeroize(_ data: inout Data) {
        if !data.isEmpty {
            data.withUnsafeMutableBytes { rawBuffer in
                if let baseAddress = rawBuffer.baseAddress {
                    zeroize(baseAddress, count: rawBuffer.count)
                }
            }
            data.resetBytes(in: data.startIndex..<data.endIndex)
        }
        data = Data()
    }

    public static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else {
            return false
        }
        if lhs.isEmpty {
            return true
        }
        #if os(Linux)
        return lhs.withUnsafeBytes { lhsBuf in
            rhs.withUnsafeBytes { rhsBuf in
                copenssl_constant_time_equal(
                    lhsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    rhsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    lhsBuf.count
                ) == 1
            }
        }
        #else
        return constantTimeXOREqual(lhs, rhs)
        #endif
    }

    public static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else {
            return false
        }
        if lhs.isEmpty {
            return true
        }
        #if os(Linux)
        return lhs.withUnsafeBytes { lhsBuf in
            rhs.withUnsafeBytes { rhsBuf in
                copenssl_constant_time_equal(
                    lhsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    rhsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    lhsBuf.count
                ) == 1
            }
        }
        #else
        var accumulator: UInt8 = 0
        for index in 0..<lhs.count {
            accumulator |= lhs[index] ^ rhs[index]
        }
        return accumulator == 0
        #endif
    }

    @inline(never)
    private static func volatileZeroBytes(_ pointer: UnsafeMutableRawPointer, count: Int) {
        let bytePointer = pointer.assumingMemoryBound(to: UInt8.self)
        for index in 0..<count {
            bytePointer[index] = 0
        }
        var verifyMask: UInt8 = 0
        for index in 0..<count {
            verifyMask |= bytePointer[index]
        }
        if verifyMask != 0 {
            bytePointer[0] = 0
        }
    }

    @inline(never)
    private static func constantTimeXOREqual(_ lhs: Data, _ rhs: Data) -> Bool {
        lhs.withUnsafeBytes { lhsBuf in
            rhs.withUnsafeBytes { rhsBuf in
                let left = lhsBuf.bindMemory(to: UInt8.self)
                let right = rhsBuf.bindMemory(to: UInt8.self)
                var accumulator: UInt8 = 0
                for index in 0..<left.count {
                    accumulator |= left[index] ^ right[index]
                }
                return accumulator == 0
            }
        }
    }
}
