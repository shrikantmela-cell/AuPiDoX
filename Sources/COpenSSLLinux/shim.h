#ifndef MIVAULT_COPENSSL_LINUX_SHIM_H
#define MIVAULT_COPENSSL_LINUX_SHIM_H

#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <openssl/core_names.h>
#include <openssl/crypto.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/kdf.h>
#include <openssl/params.h>
#include <openssl/rand.h>

static inline int copenssl_random_bytes(uint8_t *out, size_t len) {
    if (len == 0) {
        return 1;
    }
    if (!out || len > (size_t)INT_MAX) {
        return 0;
    }
    return RAND_bytes(out, (int)len) == 1 ? 1 : 0;
}

static inline void copenssl_cleanse(void *ptr, size_t len) {
    if (ptr && len > 0) {
        OPENSSL_cleanse(ptr, len);
    }
}

static inline int copenssl_constant_time_equal(
    const uint8_t *a,
    const uint8_t *b,
    size_t len
) {
    if (len == 0) {
        return 1;
    }
    if (!a || !b) {
        return 0;
    }
    return CRYPTO_memcmp(a, b, len) == 0 ? 1 : 0;
}

static inline int copenssl_sha256(
    const uint8_t *input,
    size_t input_len,
    uint8_t *out32
) {
    if (!out32) {
        return 0;
    }
    uint8_t empty = 0;
    const uint8_t *src = (input && input_len > 0) ? input : &empty;
    unsigned int out_len = 0;
    if (EVP_Digest(src, input_len, out32, &out_len, EVP_sha256(), NULL) != 1) {
        return 0;
    }
    return out_len == 32 ? 1 : 0;
}

static inline int copenssl_pbkdf2_hmac_sha256(
    const uint8_t *pass, size_t pass_len,
    const uint8_t *salt, size_t salt_len,
    int iterations,
    uint8_t *out, size_t out_len
) {
    if (iterations <= 0 || out_len == 0 || !out) {
        return 0;
    }
    if (pass_len > (size_t)INT_MAX || salt_len > (size_t)INT_MAX || out_len > (size_t)INT_MAX) {
        return 0;
    }
    uint8_t empty = 0;
    const char *pass_ptr = (pass && pass_len > 0) ? (const char *)pass : (const char *)&empty;
    const unsigned char *salt_ptr = (salt && salt_len > 0) ? (const unsigned char *)salt : (const unsigned char *)&empty;
    return PKCS5_PBKDF2_HMAC(
        pass_ptr,
        (int)pass_len,
        salt_ptr,
        (int)salt_len,
        iterations,
        EVP_sha256(),
        (int)out_len,
        out
    ) == 1 ? 1 : 0;
}

static inline int copenssl_hkdf_sha256(
    const uint8_t *ikm, size_t ikm_len,
    const uint8_t *salt, size_t salt_len,
    const uint8_t *info, size_t info_len,
    uint8_t *out, size_t out_len
) {
    if (out_len == 0) {
        return 1;
    }
    if (!out) {
        return 0;
    }
    EVP_KDF *kdf = EVP_KDF_fetch(NULL, OSSL_KDF_NAME_HKDF, NULL);
    if (!kdf) {
        return 0;
    }
    EVP_KDF_CTX *kctx = EVP_KDF_CTX_new(kdf);
    EVP_KDF_free(kdf);
    if (!kctx) {
        return 0;
    }

    char digest[] = "SHA256";
    int mode = EVP_KDF_HKDF_MODE_EXTRACT_AND_EXPAND;
    uint8_t empty_byte = 0;

    OSSL_PARAM params[6];
    size_t idx = 0;
    params[idx++] = OSSL_PARAM_construct_int(OSSL_KDF_PARAM_MODE, &mode);
    params[idx++] = OSSL_PARAM_construct_utf8_string(
        OSSL_KDF_PARAM_DIGEST,
        digest,
        sizeof(digest) - 1
    );
    params[idx++] = OSSL_PARAM_construct_octet_string(
        OSSL_KDF_PARAM_KEY,
        (void *)(ikm && ikm_len > 0 ? ikm : &empty_byte),
        ikm_len
    );
    if (salt && salt_len > 0) {
        params[idx++] = OSSL_PARAM_construct_octet_string(
            OSSL_KDF_PARAM_SALT,
            (void *)salt,
            salt_len
        );
    }
    if (info && info_len > 0) {
        params[idx++] = OSSL_PARAM_construct_octet_string(
            OSSL_KDF_PARAM_INFO,
            (void *)info,
            info_len
        );
    }
    params[idx] = OSSL_PARAM_construct_end();

    int rc = EVP_KDF_derive(kctx, out, out_len, params);
    EVP_KDF_CTX_free(kctx);
    return rc > 0 ? 1 : 0;
}

static inline int copenssl_aes_256_gcm_encrypt(
    const uint8_t *key, size_t key_len,
    const uint8_t *nonce, size_t nonce_len,
    const uint8_t *aad, size_t aad_len,
    const uint8_t *plaintext, size_t plaintext_len,
    uint8_t *ciphertext_out,
    uint8_t *tag_out, size_t tag_len
) {
    if (!key || key_len != 32 || !nonce || nonce_len != 12 || !tag_out || tag_len != 16) {
        return 0;
    }
    if (plaintext_len > 0 && (!plaintext || !ciphertext_out)) {
        return 0;
    }
    if (aad_len > 0 && !aad) {
        return 0;
    }
    if (plaintext_len > (size_t)INT_MAX || aad_len > (size_t)INT_MAX) {
        return 0;
    }

    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) {
        return 0;
    }

    int ok = 0;
    int len = 0;
    int total_len = 0;
    int final_len = 0;
    uint8_t dummy[16] = {0};

    if (EVP_EncryptInit_ex(ctx, EVP_aes_256_gcm(), NULL, NULL, NULL) != 1) {
        goto cleanup;
    }
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, (int)nonce_len, NULL) != 1) {
        goto cleanup;
    }
    if (EVP_EncryptInit_ex(ctx, NULL, NULL, key, nonce) != 1) {
        goto cleanup;
    }
    if (aad_len > 0) {
        if (EVP_EncryptUpdate(ctx, NULL, &len, aad, (int)aad_len) != 1) {
            goto cleanup;
        }
    }
    if (plaintext_len > 0) {
        if (EVP_EncryptUpdate(ctx, ciphertext_out, &len, plaintext, (int)plaintext_len) != 1) {
            goto cleanup;
        }
        total_len = len;
    }
    uint8_t *final_ptr = (plaintext_len > 0) ? (ciphertext_out + total_len) : dummy;
    if (EVP_EncryptFinal_ex(ctx, final_ptr, &final_len) != 1) {
        goto cleanup;
    }
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, (int)tag_len, tag_out) != 1) {
        goto cleanup;
    }
    ok = 1;

cleanup:
    EVP_CIPHER_CTX_free(ctx);
    return ok;
}

static inline int copenssl_aes_256_gcm_decrypt(
    const uint8_t *key, size_t key_len,
    const uint8_t *nonce, size_t nonce_len,
    const uint8_t *aad, size_t aad_len,
    const uint8_t *ciphertext, size_t ciphertext_len,
    const uint8_t *tag, size_t tag_len,
    uint8_t *plaintext_out
) {
    if (!key || key_len != 32 || !nonce || nonce_len != 12 || !tag || tag_len != 16) {
        return 0;
    }
    if (ciphertext_len > 0 && (!ciphertext || !plaintext_out)) {
        return 0;
    }
    if (aad_len > 0 && !aad) {
        return 0;
    }
    if (ciphertext_len > (size_t)INT_MAX || aad_len > (size_t)INT_MAX) {
        return 0;
    }

    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) {
        return 0;
    }

    int ok = 0;
    int len = 0;
    int total_len = 0;
    int final_len = 0;
    uint8_t dummy[16] = {0};
    uint8_t tag_buf[16];
    memcpy(tag_buf, tag, 16);

    if (EVP_DecryptInit_ex(ctx, EVP_aes_256_gcm(), NULL, NULL, NULL) != 1) {
        goto cleanup;
    }
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, (int)nonce_len, NULL) != 1) {
        goto cleanup;
    }
    if (EVP_DecryptInit_ex(ctx, NULL, NULL, key, nonce) != 1) {
        goto cleanup;
    }
    if (aad_len > 0) {
        if (EVP_DecryptUpdate(ctx, NULL, &len, aad, (int)aad_len) != 1) {
            goto cleanup;
        }
    }
    if (ciphertext_len > 0) {
        if (EVP_DecryptUpdate(ctx, plaintext_out, &len, ciphertext, (int)ciphertext_len) != 1) {
            goto cleanup;
        }
        total_len = len;
    }
    if (EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, (int)tag_len, tag_buf) != 1) {
        goto cleanup;
    }
    uint8_t *final_ptr = (ciphertext_len > 0) ? (plaintext_out + total_len) : dummy;
    if (EVP_DecryptFinal_ex(ctx, final_ptr, &final_len) != 1) {
        goto cleanup;
    }
    ok = 1;

cleanup:
    OPENSSL_cleanse(tag_buf, sizeof(tag_buf));
    if (!ok && plaintext_out && ciphertext_len > 0) {
        OPENSSL_cleanse(plaintext_out, ciphertext_len);
    }
    EVP_CIPHER_CTX_free(ctx);
    return ok;
}

#endif
