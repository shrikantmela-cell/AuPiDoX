#if os(Linux)
import COpenSSLLinux
import Foundation

internal enum LinuxOpenSSLBackend {
    static func hkdfSHA256(
        ikm: Data,
        salt: Data,
        info: Data,
        outputByteCount: Int
    ) throws -> Data {
        var out = [UInt8](repeating: 0, count: outputByteCount)
        let statusCode = ikm.withUnsafeBytes { ikmBuf in
            salt.withUnsafeBytes { saltBuf in
                info.withUnsafeBytes { infoBuf in
                    out.withUnsafeMutableBytes { outBuf in
                        copenssl_hkdf_sha256(
                            ikmBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            ikmBuf.count,
                            saltBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            saltBuf.count,
                            infoBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            infoBuf.count,
                            outBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            outBuf.count
                        )
                    }
                }
            }
        }
        guard statusCode == 1 else {
            MemoryZeroizer.zeroize(&out)
            throw VaultCryptoError.keyDerivationFailed
        }
        defer { MemoryZeroizer.zeroize(&out) }
        return Data(out)
    }

    static func aesGCMEncrypt(
        plaintext: Data,
        key: Data,
        nonce: Data,
        associatedData: Data?
    ) throws -> Data {
        let aad = associatedData ?? Data()
        var ciphertext = [UInt8](repeating: 0, count: plaintext.count)
        var tag = [UInt8](repeating: 0, count: VaultCrypto.tagByteCount)

        let statusCode = key.withUnsafeBytes { keyBuf in
            nonce.withUnsafeBytes { nonceBuf in
                aad.withUnsafeBytes { aadBuf in
                    plaintext.withUnsafeBytes { ptBuf in
                        ciphertext.withUnsafeMutableBytes { ctBuf in
                            tag.withUnsafeMutableBytes { tagBuf in
                                copenssl_aes_256_gcm_encrypt(
                                    keyBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    keyBuf.count,
                                    nonceBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    nonceBuf.count,
                                    aadBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    aadBuf.count,
                                    ptBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    ptBuf.count,
                                    ctBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    tagBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    tagBuf.count
                                )
                            }
                        }
                    }
                }
            }
        }

        guard statusCode == 1 else {
            MemoryZeroizer.zeroize(&ciphertext)
            MemoryZeroizer.zeroize(&tag)
            throw VaultCryptoError.encryptionFailed
        }

        var combined = Data()
        combined.reserveCapacity(nonce.count + ciphertext.count + tag.count)
        combined.append(nonce)
        combined.append(contentsOf: ciphertext)
        combined.append(contentsOf: tag)
        return combined
    }

    static func aesGCMDecrypt(
        combined: Data,
        key: Data,
        associatedData: Data?
    ) throws -> Data {
        let headerLen = VaultCrypto.nonceByteCount
        let tagLen = VaultCrypto.tagByteCount
        guard combined.count >= headerLen + tagLen else {
            throw VaultCryptoError.truncatedEnvelope(minimum: headerLen + tagLen, actual: combined.count)
        }

        let start = combined.startIndex
        let nonceSlice = combined[start..<(start + headerLen)]
        let ctStart = start + headerLen
        let ctEnd = combined.endIndex - tagLen
        let ciphertextSlice = combined[ctStart..<ctEnd]
        let tagSlice = combined[ctEnd..<combined.endIndex]

        let nonceData = Data(nonceSlice)
        let ciphertextData = Data(ciphertextSlice)
        let tagData = Data(tagSlice)
        let aad = associatedData ?? Data()
        var plaintext = [UInt8](repeating: 0, count: ciphertextData.count)

        let statusCode = key.withUnsafeBytes { keyBuf in
            nonceData.withUnsafeBytes { nonceBuf in
                aad.withUnsafeBytes { aadBuf in
                    ciphertextData.withUnsafeBytes { ctBuf in
                        tagData.withUnsafeBytes { tagBuf in
                            plaintext.withUnsafeMutableBytes { ptBuf in
                                copenssl_aes_256_gcm_decrypt(
                                    keyBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    keyBuf.count,
                                    nonceBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    nonceBuf.count,
                                    aadBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    aadBuf.count,
                                    ctBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    ctBuf.count,
                                    tagBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    tagBuf.count,
                                    ptBuf.baseAddress?.assumingMemoryBound(to: UInt8.self)
                                )
                            }
                        }
                    }
                }
            }
        }

        guard statusCode == 1 else {
            MemoryZeroizer.zeroize(&plaintext)
            throw VaultCryptoError.authenticationFailed
        }

        defer { MemoryZeroizer.zeroize(&plaintext) }
        return Data(plaintext)
    }

    static func pbkdf2SHA256(
        password: Data,
        salt: Data,
        iterations: Int,
        keyByteCount: Int
    ) throws -> Data {
        guard iterations > 0, iterations <= Int(Int32.max) else {
            throw VaultCryptoError.keyDerivationFailed
        }
        guard keyByteCount > 0 else {
            throw VaultCryptoError.invalidOutputByteCount(keyByteCount)
        }

        var out = [UInt8](repeating: 0, count: keyByteCount)
        let statusCode = password.withUnsafeBytes { passBuf in
            salt.withUnsafeBytes { saltBuf in
                out.withUnsafeMutableBytes { outBuf in
                    copenssl_pbkdf2_hmac_sha256(
                        passBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        passBuf.count,
                        saltBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        saltBuf.count,
                        Int32(iterations),
                        outBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        outBuf.count
                    )
                }
            }
        }
        guard statusCode == 1 else {
            MemoryZeroizer.zeroize(&out)
            throw VaultCryptoError.keyDerivationFailed
        }
        defer { MemoryZeroizer.zeroize(&out) }
        return Data(out)
    }

    static func randomBytes(count: Int) throws -> Data {
        guard count > 0 else {
            return Data()
        }
        var out = [UInt8](repeating: 0, count: count)
        let statusCode = out.withUnsafeMutableBytes { outBuf in
            copenssl_random_bytes(
                outBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                outBuf.count
            )
        }
        guard statusCode == 1 else {
            MemoryZeroizer.zeroize(&out)
            throw VaultCryptoError.randomGenerationFailed
        }
        defer { MemoryZeroizer.zeroize(&out) }
        return Data(out)
    }
}
#endif
