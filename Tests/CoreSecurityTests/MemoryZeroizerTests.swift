import Foundation
import XCTest
@testable import CoreSecurity

final class MemoryZeroizerTests: XCTestCase {
    func testZeroizeByteArrayClearsAllBytes() {
        var bytes: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF, 0xCA, 0xFE, 0xBA, 0xBE]
        MemoryZeroizer.zeroize(&bytes)
        XCTAssertEqual(bytes.count, 8)
        XCTAssertTrue(bytes.allSatisfy { $0 == 0 })
    }

    func testZeroizeDataClearsBytesAndEmptiesData() {
        var data = Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66])
        MemoryZeroizer.zeroize(&data)
        XCTAssertTrue(data.isEmpty)
        XCTAssertTrue(data.allSatisfy { $0 == 0 })
    }

    func testZeroizableDataWipesOwnedBufferOnZeroizeAndDeinit() throws {
        let secret = [UInt8](0x10...0x2F)
        let container = ZeroizableData(bytes: secret)
        XCTAssertEqual(container.count, secret.count)
        XCTAssertFalse(container.isZeroized)

        var capturedAddress: UnsafeRawPointer?
        try container.withUnsafeBytes { rawBuf in
            capturedAddress = rawBuf.baseAddress
            XCTAssertEqual(Array(rawBuf), secret)
        }
        XCTAssertEqual(try container.copyData(), Data(secret))

        container.zeroize()
        XCTAssertTrue(container.isZeroized)

        if let addr = capturedAddress {
            // Memory is still allocated until deinit, so inspect directly that all bytes were wiped to 0x00
            let wiped = UnsafeRawBufferPointer(start: addr, count: secret.count)
            XCTAssertTrue(wiped.allSatisfy { $0 == 0 })
        }

        XCTAssertThrowsError(try container.withUnsafeBytes { _ in }) { error in
            XCTAssertEqual(error as? ZeroizableDataError, .alreadyZeroized)
        }
        XCTAssertThrowsError(try container.copyData()) { error in
            XCTAssertEqual(error as? ZeroizableDataError, .alreadyZeroized)
        }
    }

    func testZeroizableDataDeinitZeroizesAutomatically() throws {
        final class DeinitCaptureBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _callCount: Int = 0
            private var _snapshot: [UInt8]?

            var callCount: Int { lock.withLock { _callCount } }
            var snapshot: [UInt8]? { lock.withLock { _snapshot } }

            func record(_ bytes: [UInt8]) {
                lock.withLock {
                    _callCount += 1
                    _snapshot = bytes
                }
            }
        }

        let capture = DeinitCaptureBox()
        weak var weakRef: ZeroizableData?

        try {
            let scoped = ZeroizableData(data: Data(repeating: 0x7F, count: 64))
            scoped.setOnDeinitZeroize { bytes in
                capture.record(bytes)
            }
            weakRef = scoped
            XCTAssertNotNil(weakRef)
            XCTAssertFalse(scoped.isZeroized)
            try scoped.withUnsafeBytes { rawBuf in
                XCTAssertEqual(rawBuf.count, 64)
                XCTAssertTrue(rawBuf.allSatisfy { $0 == 0x7F })
            }
            XCTAssertEqual(capture.callCount, 0)
        }()

        XCTAssertNil(weakRef)
        XCTAssertEqual(capture.callCount, 1)
        let wipedBytes = try XCTUnwrap(capture.snapshot)
        XCTAssertEqual(wipedBytes.count, 64)
        XCTAssertTrue(wipedBytes.allSatisfy { $0 == 0 })
    }

    func testZeroizableDataExplicitZeroizeDoesNotRezeroizeInDeinit() {
        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _count = 0
            var count: Int { lock.withLock { _count } }
            func increment() { lock.withLock { _count += 1 } }
        }

        let counter = CounterBox()
        weak var weakRef: ZeroizableData?

        do {
            let scoped = ZeroizableData(data: Data(repeating: 0x42, count: 32))
            scoped.setOnDeinitZeroize { _ in
                counter.increment()
            }
            weakRef = scoped
            scoped.zeroize()
            XCTAssertTrue(scoped.isZeroized)
        }

        XCTAssertNil(weakRef)
        XCTAssertEqual(counter.count, 0)
    }

    func testZeroizeDataSliceWithNonZeroStartIndex() {
        let parent = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
        var slice = parent[2..<5]
        XCTAssertEqual(slice.startIndex, 2)
        MemoryZeroizer.zeroize(&slice)
        XCTAssertTrue(slice.isEmpty)
        XCTAssertEqual(parent, Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE]))
    }

    func testConstantTimeEqual() {
        let first = Data([0x01, 0x02, 0x03, 0x04])
        let second = Data([0x01, 0x02, 0x03, 0x04])
        let diffFirst = Data([0x00, 0x02, 0x03, 0x04])
        let diffLast = Data([0x01, 0x02, 0x03, 0x05])
        let diffLen = Data([0x01, 0x02, 0x03])

        XCTAssertTrue(MemoryZeroizer.constantTimeEqual(first, second))
        XCTAssertTrue(MemoryZeroizer.constantTimeEqual(Data(), Data()))
        XCTAssertFalse(MemoryZeroizer.constantTimeEqual(first, diffFirst))
        XCTAssertFalse(MemoryZeroizer.constantTimeEqual(first, diffLast))
        XCTAssertFalse(MemoryZeroizer.constantTimeEqual(first, diffLen))

        XCTAssertTrue(MemoryZeroizer.constantTimeEqual([UInt8](first), [UInt8](second)))
        XCTAssertFalse(MemoryZeroizer.constantTimeEqual([UInt8](first), [UInt8](diffLast)))
        XCTAssertFalse(MemoryZeroizer.constantTimeEqual([UInt8](first), [UInt8](diffLen)))
    }
}
