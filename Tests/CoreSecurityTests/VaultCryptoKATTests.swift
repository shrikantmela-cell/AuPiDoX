import Foundation
import XCTest
@testable import CoreSecurity

final class VaultCryptoKATTests: XCTestCase {
    private let crypto = VaultCrypto()

    // MARK: - RFC 5869 HKDF-SHA256

    func testRFC5869TestCase1() throws {
        let ikm = Data(repeating: 0x0b, count: 22)
        let salt = HexCodec.data(from: "000102030405060708090a0b0c")
        let info = HexCodec.data(from: "f0f1f2f3f4f5f6f7f8f9")
        let expected = "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"

        let okm = try crypto.deriveKey(masterKey: ikm, salt: salt, info: info, outputByteCount: 42)
        XCTAssertEqual(HexCodec.hex(from: okm), expected)
    }

    func testRFC5869TestCase2() throws {
        let ikm = Data(0x00...0x4f)
        let salt = Data(0x60...0xaf)
        let info = Data(0xb0...0xff)
        let expected =
            "b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c59045a99cac7827271cb"
            + "41c65e590e09da3275600c2f09b8367793a9aca3db71cc30c58179ec3e87c14c01d5c1f3434f1d87"

        let okm = try crypto.deriveKey(masterKey: ikm, salt: salt, info: info, outputByteCount: 82)
        XCTAssertEqual(HexCodec.hex(from: okm), expected)
    }

    func testRFC5869TestCase3EmptySaltAndInfo() throws {
        let ikm = Data(repeating: 0x0b, count: 22)
        let expected = "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"

        let okm = try crypto.deriveKey(masterKey: ikm, salt: Data(), info: Data(), outputByteCount: 42)
        XCTAssertEqual(HexCodec.hex(from: okm), expected)
    }

    func testProtocolDefault32ByteDeriveKeyMatchesExplicit() throws {
        let provider: any VaultCryptoProviding = crypto
        let ikm = Data(repeating: 0x42, count: 32)
        let salt = Data(repeating: 0x11, count: 16)
        let info = Data("AuPiDoX.Test".utf8)

        let derivedDefault = try provider.deriveKey(masterKey: ikm, salt: salt, info: info)
        let derivedExplicit = try provider.deriveKey(masterKey: ikm, salt: salt, info: info, outputByteCount: 32)
        XCTAssertEqual(derivedDefault.count, 32)
        XCTAssertEqual(derivedDefault, derivedExplicit)
    }

    // MARK: - NIST SP 800-38D AES-256-GCM

    func testNISTTestCase13EmptyPlaintextAndAAD() throws {
        let key = Data(repeating: 0x00, count: 32)
        let nonce = Data(repeating: 0x00, count: 12)
        let expectedTag = HexCodec.data(from: "530f8afbc74536b9a963b4f1c4cb738b")

        let combined = try crypto.sealGCMRaw(plaintext: Data(), key: key, nonce: nonce, associatedData: nil)
        XCTAssertEqual(combined.count, 28)
        XCTAssertEqual(combined.prefix(12), nonce)
        XCTAssertEqual(combined.suffix(16), expectedTag)

        let decrypted = try crypto.openGCMRaw(combined: combined, key: key, associatedData: nil)
        XCTAssertEqual(decrypted, Data())
    }

    func testNISTTestCase14ZeroBlockPlaintext() throws {
        let key = Data(repeating: 0x00, count: 32)
        let nonce = Data(repeating: 0x00, count: 12)
        let plaintext = Data(repeating: 0x00, count: 16)
        let expectedCT = HexCodec.data(from: "cea7403d4d606b6e074ec5d3baf39d18")
        let expectedTag = HexCodec.data(from: "d0d1c8a799996bf0265b98b5d48ab919")

        let combined = try crypto.sealGCMRaw(plaintext: plaintext, key: key, nonce: nonce, associatedData: Data())
        XCTAssertEqual(combined, nonce + expectedCT + expectedTag)

        let decrypted = try crypto.openGCMRaw(combined: combined, key: key, associatedData: Data())
        XCTAssertEqual(decrypted, plaintext)
    }

    func testNISTTestCase15MultiBlockPlaintext() throws {
        let key = HexCodec.data(from: "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308")
        let nonce = HexCodec.data(from: "cafebabefacedbaddecaf888")
        let plaintext = HexCodec.data(
            from: "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                + "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255"
        )
        let expectedCT = HexCodec.data(
            from: "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa"
                + "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662898015ad"
        )
        let expectedTag = HexCodec.data(from: "b094dac5d93471bdec1a502270e3cc6c")

        let combined = try crypto.sealGCMRaw(plaintext: plaintext, key: key, nonce: nonce)
        XCTAssertEqual(combined, nonce + expectedCT + expectedTag)

        let decrypted = try crypto.openGCMRaw(combined: combined, key: key)
        XCTAssertEqual(decrypted, plaintext)
    }

    func testNISTTestCase16WithAAD() throws {
        let key = HexCodec.data(from: "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308")
        let nonce = HexCodec.data(from: "cafebabefacedbaddecaf888")
        let plaintext = HexCodec.data(
            from: "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                + "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39"
        )
        let aad = HexCodec.data(from: "feedfacedeadbeeffeedfacedeadbeefabaddad2")
        let expectedCT = HexCodec.data(
            from: "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa"
                + "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662"
        )
        let expectedTag = HexCodec.data(from: "76fc6ece0f4e1768cddf8853bb2d551b")

        let combined = try crypto.sealGCMRaw(plaintext: plaintext, key: key, nonce: nonce, associatedData: aad)
        XCTAssertEqual(combined, nonce + expectedCT + expectedTag)

        let decrypted = try crypto.openGCMRaw(combined: combined, key: key, associatedData: aad)
        XCTAssertEqual(decrypted, plaintext)
    }

    // MARK: - Envelope v1 KAT & Security Properties

    func testEnvelopeV1DeterministicKAT82Bytes() throws {
        let masterKey = Data(repeating: 0x01, count: 32)
        let salt = Data(repeating: 0x02, count: 32)
        let nonce = Data(repeating: 0x03, count: 12)
        let aad = Data("note-id:00000000-0000-0000-0000-000000000001".utf8)
        let plaintext = Data("Top secret vault note".utf8)
        let expectedEnvelope =
            "010202020202020202020202020202020202020202020202020202020202020202030303030303030303030303"
            + "4e15df5452eec38cd20a11c229275c925280191238c811621709b08852b032ef5fb3906ef3"

        let derivedBlobKey = try crypto.deriveKey(
            masterKey: masterKey,
            salt: salt,
            info: VaultCrypto.envelopeInfo,
            outputByteCount: 32
        )
        XCTAssertEqual(
            HexCodec.hex(from: derivedBlobKey),
            "89177e38a6f3dcef384fc7ed335138d676492ce4d7a03001bdfaed3b5ed4cfc9"
        )

        let sealed = try crypto.sealEnvelope(
            plaintext: plaintext,
            key: masterKey,
            associatedData: aad,
            salt: salt,
            nonce: nonce
        )
        XCTAssertEqual(sealed.count, 82)
        XCTAssertEqual(HexCodec.hex(from: sealed), expectedEnvelope)

        let opened = try crypto.open(sealed, key: masterKey, associatedData: aad)
        XCTAssertEqual(opened, plaintext)
    }

    func testRandomizedSealOpenRoundTripsAndUniqueSaltNonce() throws {
        let key = try crypto.randomBytes(count: 32)
        let aad = Data("vault-aad".utf8)

        let payloads = [
            Data(),
            Data("Hello 🔐 Vault!".utf8),
            Data(repeating: 0xAB, count: 1_048_576)
        ]

        for payload in payloads {
            let sealed1 = try crypto.seal(payload, key: key, associatedData: aad)
            let sealed2 = try crypto.seal(payload, key: key, associatedData: aad)
            XCTAssertNotEqual(sealed1, sealed2, "Unique random salt+nonce must produce distinct ciphertexts")
            XCTAssertEqual(try crypto.open(sealed1, key: key, associatedData: aad), payload)
            XCTAssertEqual(try crypto.open(sealed2, key: key, associatedData: aad), payload)
        }
    }

    func testTamperedAndTruncatedEnvelopesRejected() throws {
        let key = try crypto.randomBytes(count: 32)
        let wrongKey = try crypto.randomBytes(count: 32)
        let aad = Data("note-1".utf8)
        let sealed = try crypto.seal(Data("sensitive content".utf8), key: key, associatedData: aad)

        XCTAssertThrowsError(try crypto.open(sealed, key: wrongKey, associatedData: aad)) { error in
            XCTAssertEqual(error as? VaultCryptoError, .authenticationFailed)
        }

        XCTAssertThrowsError(try crypto.open(sealed, key: key, associatedData: Data("note-2".utf8))) { error in
            XCTAssertEqual(error as? VaultCryptoError, .authenticationFailed)
        }

        var badVersion = sealed
        badVersion[0] = 0x02
        XCTAssertThrowsError(try crypto.open(badVersion, key: key, associatedData: aad)) { error in
            XCTAssertEqual(error as? VaultCryptoError, .unsupportedVersion(0x02))
        }

        for index in [1, 33, 45, sealed.count - 1] {
            var tampered = sealed
            tampered[index] ^= 0xFF
            XCTAssertThrowsError(try crypto.open(tampered, key: key, associatedData: aad)) { error in
                XCTAssertEqual(error as? VaultCryptoError, .authenticationFailed)
            }
        }

        let truncated = sealed.prefix(VaultCrypto.minimumEnvelopeByteCount - 1)
        XCTAssertThrowsError(try crypto.open(truncated, key: key, associatedData: aad)) { error in
            let minBytes = VaultCrypto.minimumEnvelopeByteCount
            XCTAssertEqual(
                error as? VaultCryptoError,
                .truncatedEnvelope(minimum: minBytes, actual: minBytes - 1)
            )
        }
    }

    func testPBKDF2KAT() throws {
        let pin = Data("258019".utf8)
        let salt = Data(0x00...0x1f)
        let derived = try crypto.pbkdf2SHA256(password: pin, salt: salt, iterations: 1000, keyByteCount: 32)
        XCTAssertEqual(HexCodec.hex(from: derived), "3a8e42734be6be8755d56890a589841a39fc21049786923e5d35dbc17dcce49f")
    }
}
