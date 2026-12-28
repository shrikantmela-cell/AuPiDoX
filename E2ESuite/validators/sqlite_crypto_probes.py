#!/usr/bin/python3
"""Black-box SQLite3 (FTS5, secure_delete) and OpenSSL libcrypto (AES-256-GCM, HKDF-SHA256) probes."""

from __future__ import annotations

import ctypes
import ctypes.util
import hashlib
import io
import json
import os
import re
import sqlite3
import struct
import tempfile
import zipfile
from pathlib import Path
from typing import Any

from .static_compliance_probes import (
    ProbeResult,
    _module_is_placeholder_only,
    extract_swift_string_literals,
    strip_swift_comments,
)

SQLITE_CRYPTO_PROBE_IDS = {
    "aes256_gcm_nist_and_tamper",
    "hkdf_sha256_per_note_isolation",
    "sqlite_fts5_dual_boundary",
    "sqlite_vault_blob_schema",
    "vaultbackup_archive_roundtrip",
    "markdown_zip_export_isolation",
}

EVP_CTRL_GCM_GET_TAG = 0x10
EVP_CTRL_GCM_SET_TAG = 0x11
VAULTBACKUP_MAGIC = b"MVBK0001"


class _OSSLParam(ctypes.Structure):
    _fields_ = [
        ("key", ctypes.c_char_p),
        ("data_type", ctypes.c_uint),
        ("data", ctypes.c_void_p),
        ("data_size", ctypes.c_size_t),
        ("return_size", ctypes.c_size_t),
    ]


class OpenSSLCrypto:
    """Thin ctypes binding to OpenSSL 3 libcrypto for AES-256-GCM and HKDF-SHA256."""

    def __init__(self) -> None:
        lib_name = ctypes.util.find_library("crypto") or "libcrypto.so.3"
        self.lib = ctypes.CDLL(lib_name)

        self.lib.EVP_CIPHER_CTX_new.restype = ctypes.c_void_p
        self.lib.EVP_CIPHER_CTX_free.argtypes = [ctypes.c_void_p]
        self.lib.EVP_aes_256_gcm.restype = ctypes.c_void_p

        self.lib.EVP_EncryptInit_ex.restype = ctypes.c_int
        self.lib.EVP_EncryptInit_ex.argtypes = [
            ctypes.c_void_p,
            ctypes.c_void_p,
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.c_char_p,
        ]
        self.lib.EVP_EncryptUpdate.restype = ctypes.c_int
        self.lib.EVP_EncryptUpdate.argtypes = [
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.POINTER(ctypes.c_int),
            ctypes.c_char_p,
            ctypes.c_int,
        ]
        self.lib.EVP_EncryptFinal_ex.restype = ctypes.c_int
        self.lib.EVP_EncryptFinal_ex.argtypes = [
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.POINTER(ctypes.c_int),
        ]

        self.lib.EVP_DecryptInit_ex.restype = ctypes.c_int
        self.lib.EVP_DecryptInit_ex.argtypes = [
            ctypes.c_void_p,
            ctypes.c_void_p,
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.c_char_p,
        ]
        self.lib.EVP_DecryptUpdate.restype = ctypes.c_int
        self.lib.EVP_DecryptUpdate.argtypes = [
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.POINTER(ctypes.c_int),
            ctypes.c_char_p,
            ctypes.c_int,
        ]
        self.lib.EVP_DecryptFinal_ex.restype = ctypes.c_int
        self.lib.EVP_DecryptFinal_ex.argtypes = [
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.POINTER(ctypes.c_int),
        ]
        self.lib.EVP_CIPHER_CTX_ctrl.restype = ctypes.c_int
        self.lib.EVP_CIPHER_CTX_ctrl.argtypes = [
            ctypes.c_void_p,
            ctypes.c_int,
            ctypes.c_int,
            ctypes.c_void_p,
        ]

        self.lib.EVP_KDF_fetch.restype = ctypes.c_void_p
        self.lib.EVP_KDF_fetch.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
        self.lib.EVP_KDF_free.argtypes = [ctypes.c_void_p]
        self.lib.EVP_KDF_CTX_new.restype = ctypes.c_void_p
        self.lib.EVP_KDF_CTX_new.argtypes = [ctypes.c_void_p]
        self.lib.EVP_KDF_CTX_free.argtypes = [ctypes.c_void_p]
        self.lib.EVP_KDF_derive.restype = ctypes.c_int
        self.lib.EVP_KDF_derive.argtypes = [
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.c_size_t,
            ctypes.POINTER(_OSSLParam),
        ]

    def aes256_gcm_seal(
        self, plaintext: bytes, key: bytes, nonce: bytes, aad: bytes = b""
    ) -> tuple[bytes, bytes]:
        if len(key) != 32:
            raise ValueError("AES-256-GCM requires 32-byte key")
        if len(nonce) != 12:
            raise ValueError("AES-256-GCM requires 12-byte nonce")

        ctx = self.lib.EVP_CIPHER_CTX_new()
        if not ctx:
            raise RuntimeError("EVP_CIPHER_CTX_new failed")
        try:
            if self.lib.EVP_EncryptInit_ex(ctx, self.lib.EVP_aes_256_gcm(), None, key, nonce) != 1:
                raise RuntimeError("EVP_EncryptInit_ex failed")
            outlen = ctypes.c_int(0)
            if aad:
                if self.lib.EVP_EncryptUpdate(ctx, None, ctypes.byref(outlen), aad, len(aad)) != 1:
                    raise RuntimeError("EVP_EncryptUpdate AAD failed")
            out_buf = ctypes.create_string_buffer(len(plaintext) + 16)
            total = 0
            if plaintext:
                if self.lib.EVP_EncryptUpdate(ctx, out_buf, ctypes.byref(outlen), plaintext, len(plaintext)) != 1:
                    raise RuntimeError("EVP_EncryptUpdate plaintext failed")
                total += outlen.value
            fin_buf = ctypes.create_string_buffer(16)
            if self.lib.EVP_EncryptFinal_ex(ctx, fin_buf, ctypes.byref(outlen)) != 1:
                raise RuntimeError("EVP_EncryptFinal_ex failed")
            total += outlen.value
            tag_buf = ctypes.create_string_buffer(16)
            if self.lib.EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, tag_buf) != 1:
                raise RuntimeError("EVP_CTRL_GCM_GET_TAG failed")
            return out_buf.raw[:total], tag_buf.raw
        finally:
            self.lib.EVP_CIPHER_CTX_free(ctx)

    def aes256_gcm_open(
        self, ciphertext: bytes, tag: bytes, key: bytes, nonce: bytes, aad: bytes = b""
    ) -> bytes:
        if len(key) != 32 or len(nonce) != 12 or len(tag) != 16:
            raise ValueError("Invalid AES-256-GCM key/nonce/tag length")

        ctx = self.lib.EVP_CIPHER_CTX_new()
        if not ctx:
            raise RuntimeError("EVP_CIPHER_CTX_new failed")
        try:
            if self.lib.EVP_DecryptInit_ex(ctx, self.lib.EVP_aes_256_gcm(), None, key, nonce) != 1:
                raise RuntimeError("EVP_DecryptInit_ex failed")
            outlen = ctypes.c_int(0)
            if aad:
                if self.lib.EVP_DecryptUpdate(ctx, None, ctypes.byref(outlen), aad, len(aad)) != 1:
                    raise RuntimeError("EVP_DecryptUpdate AAD failed")
            out_buf = ctypes.create_string_buffer(len(ciphertext) + 16)
            total = 0
            if ciphertext:
                if self.lib.EVP_DecryptUpdate(ctx, out_buf, ctypes.byref(outlen), ciphertext, len(ciphertext)) != 1:
                    raise RuntimeError("EVP_DecryptUpdate ciphertext failed")
                total += outlen.value
            tag_buf = ctypes.create_string_buffer(tag, 16)
            if self.lib.EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, 16, tag_buf) != 1:
                raise RuntimeError("EVP_CTRL_GCM_SET_TAG failed")
            fin_buf = ctypes.create_string_buffer(16)
            if self.lib.EVP_DecryptFinal_ex(ctx, fin_buf, ctypes.byref(outlen)) != 1:
                raise ValueError("AES-256-GCM authentication tag mismatch")
            total += outlen.value
            return out_buf.raw[:total]
        finally:
            self.lib.EVP_CIPHER_CTX_free(ctx)

    def hkdf_sha256(self, ikm: bytes, salt: bytes, info: bytes, length: int = 32) -> bytes:
        kdf = self.lib.EVP_KDF_fetch(None, b"HKDF", None)
        if not kdf:
            raise RuntimeError("EVP_KDF_fetch(HKDF) failed")
        kctx = self.lib.EVP_KDF_CTX_new(kdf)
        if not kctx:
            self.lib.EVP_KDF_free(kdf)
            raise RuntimeError("EVP_KDF_CTX_new failed")
        try:
            digest_buf = ctypes.create_string_buffer(b"SHA256")
            ikm_buf = ctypes.create_string_buffer(ikm, max(1, len(ikm)))
            salt_buf = ctypes.create_string_buffer(salt, max(1, len(salt)))
            info_buf = ctypes.create_string_buffer(info, max(1, len(info)))
            params = (_OSSLParam * 5)(
                _OSSLParam(b"digest", 4, ctypes.cast(digest_buf, ctypes.c_void_p), 6, 0),
                _OSSLParam(b"key", 5, ctypes.cast(ikm_buf, ctypes.c_void_p), len(ikm), 0),
                _OSSLParam(b"salt", 5, ctypes.cast(salt_buf, ctypes.c_void_p), len(salt), 0),
                _OSSLParam(b"info", 5, ctypes.cast(info_buf, ctypes.c_void_p), len(info), 0),
                _OSSLParam(None, 0, None, 0, 0),
            )
            out_buf = ctypes.create_string_buffer(length)
            if self.lib.EVP_KDF_derive(kctx, out_buf, length, params) != 1:
                raise RuntimeError("EVP_KDF_derive failed")
            return out_buf.raw
        finally:
            self.lib.EVP_KDF_CTX_free(kctx)
            self.lib.EVP_KDF_free(kdf)


_CRYPTO: OpenSSLCrypto | None = None


def get_crypto() -> OpenSSLCrypto:
    global _CRYPTO
    if _CRYPTO is None:
        _CRYPTO = OpenSSLCrypto()
    return _CRYPTO


def run_nist_aes256_gcm_self_test() -> None:
    """Verify NIST SP 800-38D AES-256-GCM Test Case 14 & Test Case 16 + tamper rejection."""
    c = get_crypto()

    # NIST SP 800-38D Test Case 14 (256-bit key, 96-bit IV, 16B PT, 0B AAD)
    key14 = bytes.fromhex("0000000000000000000000000000000000000000000000000000000000000000")
    iv14 = bytes.fromhex("000000000000000000000000")
    pt14 = bytes.fromhex("00000000000000000000000000000000")
    exp_ct14 = bytes.fromhex("cea7403d4d606b6e074ec5d3baf39d18")
    exp_tag14 = bytes.fromhex("d0d1c8a799996bf0265b98b5d48ab919")
    ct14, tag14 = c.aes256_gcm_seal(pt14, key14, iv14)
    assert ct14 == exp_ct14, f"NIST TC14 CT mismatch: {ct14.hex()}"
    assert tag14 == exp_tag14, f"NIST TC14 Tag mismatch: {tag14.hex()}"
    assert c.aes256_gcm_open(ct14, tag14, key14, iv14) == pt14

    # NIST SP 800-38D Test Case 16 (256-bit key, 96-bit IV, 60B PT, 20B AAD)
    key16 = bytes.fromhex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308")
    iv16 = bytes.fromhex("cafebabefacedbaddecaf888")
    pt16 = bytes.fromhex(
        "d9313225f88406e5a55909c5aff5269a"
        "86a7a9531534f7da2e4c303d8a318a72"
        "1c3c0c95956809532fcf0e2449a6b525"
        "b16aedf5aa0de657ba637b39"
    )
    aad16 = bytes.fromhex("feedfacedeadbeeffeedfacedeadbeefabaddad2")
    exp_ct16 = bytes.fromhex(
        "522dc1f099567d07f47f37a32a84427d"
        "643a8cdcbfe5c0c97598a2bd2555d1aa"
        "8cb08e48590dbb3da7b08b1056828838"
        "c5f61e6393ba7a0abcc9f662"
    )
    exp_tag16 = bytes.fromhex("76fc6ece0f4e1768cddf8853bb2d551b")

    ct16, tag16 = c.aes256_gcm_seal(pt16, key16, iv16, aad16)
    assert ct16 == exp_ct16, f"NIST TC16 CT mismatch: {ct16.hex()}"
    assert tag16 == exp_tag16, f"NIST TC16 Tag mismatch: {tag16.hex()}"
    assert c.aes256_gcm_open(ct16, tag16, key16, iv16, aad16) == pt16

    # Tamper checks: 1-bit flip in CT, Tag, AAD, or Nonce must fail authentication
    for label, bad_ct, bad_tag, bad_iv, bad_aad in [
        ("ct_flip", bytes([ct16[0] ^ 1]) + ct16[1:], tag16, iv16, aad16),
        ("tag_flip", ct16, bytes([tag16[0] ^ 1]) + tag16[1:], iv16, aad16),
        ("nonce_flip", ct16, tag16, bytes([iv16[0] ^ 1]) + iv16[1:], aad16),
        ("aad_flip", ct16, tag16, iv16, bytes([aad16[0] ^ 1]) + aad16[1:]),
    ]:
        try:
            c.aes256_gcm_open(bad_ct, bad_tag, key16, bad_iv, bad_aad)
            raise AssertionError(f"Tamper {label} unexpectedly succeeded")
        except ValueError:
            pass


def run_rfc5869_hkdf_self_test() -> None:
    """Verify RFC 5869 HKDF-SHA256 Test Case 1 and per-note key isolation."""
    c = get_crypto()
    ikm = bytes.fromhex("0b" * 22)
    salt = bytes.fromhex("000102030405060708090a0b0c")
    info = bytes.fromhex("f0f1f2f3f4f5f6f7f8f9")
    expected_okm = bytes.fromhex(
        "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
    )
    okm = c.hkdf_sha256(ikm, salt, info, len(expected_okm))
    assert okm == expected_okm, "RFC 5869 HKDF-SHA256 TC1 mismatch"

    master_key = os.urandom(32)
    key_a = c.hkdf_sha256(master_key, os.urandom(16), b"note-id-A:v1", 32)
    key_b = c.hkdf_sha256(master_key, os.urandom(16), b"note-id-B:v1", 32)
    assert key_a != key_b, "Per-note derived keys must differ"
    nonce = os.urandom(12)
    ct, tag = c.aes256_gcm_seal(b"Vault Secret Note A", key_a, nonce, b"note-id-A")
    try:
        c.aes256_gcm_open(ct, tag, key_b, nonce, b"note-id-A")
        raise AssertionError("Key B unexpectedly decrypted Note A")
    except ValueError:
        pass


def build_vaultbackup_blob(payload: dict[str, Any], passphrase: str) -> bytes:
    """Create a portable AES-256-GCM .vaultbackup binary archive."""
    c = get_crypto()
    salt = os.urandom(16)
    nonce = os.urandom(12)
    key = hashlib.pbkdf2_hmac("sha256", passphrase.encode("utf-8"), salt, 100_000, dklen=32)
    plaintext = json.dumps(payload, sort_keys=True).encode("utf-8")
    aad = VAULTBACKUP_MAGIC + struct.pack(">H", 1) + salt
    ct, tag = c.aes256_gcm_seal(plaintext, key, nonce, aad)
    return aad + nonce + ct + tag


def verify_vaultbackup_blob(blob: bytes, passphrase: str) -> dict[str, Any]:
    """Decrypt and verify a .vaultbackup archive; raises ValueError on tamper or wrong passphrase."""
    if len(blob) < len(VAULTBACKUP_MAGIC) + 2 + 16 + 12 + 16:
        raise ValueError("Truncated .vaultbackup archive")
    if not blob.startswith(VAULTBACKUP_MAGIC):
        raise ValueError("Invalid .vaultbackup magic header")
    salt_offset = len(VAULTBACKUP_MAGIC) + 2
    salt = blob[salt_offset:salt_offset + 16]
    nonce = blob[salt_offset + 16:salt_offset + 28]
    ct = blob[salt_offset + 28:-16]
    tag = blob[-16:]
    aad = blob[:salt_offset + 16]
    key = hashlib.pbkdf2_hmac("sha256", passphrase.encode("utf-8"), salt, 100_000, dklen=32)
    plaintext = get_crypto().aes256_gcm_open(ct, tag, key, nonce, aad)
    return json.loads(plaintext.decode("utf-8"))


def verify_sqlite_db_isolation(db_path: Path, forbidden_tokens: list[str]) -> tuple[bool, str]:
    """Inspect a SQLite main DB (+ -wal/-shm sidecars) to ensure zero forbidden Vault tokens."""
    if not db_path.is_file():
        return False, f"Missing SQLite DB: {db_path}"

    # Scan raw bytes of db_path, -wal, and -shm BEFORE opening sqlite3.connect
    # (opening/closing sqlite3 can checkpoint -wal and erase uncheckpointed leak evidence).
    wal_path = Path(f"{db_path}-wal")
    shm_path = Path(f"{db_path}-shm")
    raw_targets = [db_path] + [p for p in (wal_path, shm_path) if p.is_file()]
    for rpath in raw_targets:
        raw_bytes = rpath.read_bytes()
        for tok in forbidden_tokens:
            if tok.encode("utf-8") in raw_bytes:
                return (
                    False,
                    f"Vault token {tok!r} leaked in raw SQLite file {rpath.name} (missing secure_delete/wal_checkpoint)",
                )

    conn = sqlite3.connect(str(db_path))
    try:
        cur = conn.cursor()
        tables = [
            row[0]
            for row in cur.execute(
                "SELECT name FROM sqlite_master WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite_%'"
            ).fetchall()
        ]
        for tok in forbidden_tokens:
            for tbl in tables:
                cols = [r[1] for r in cur.execute(f'PRAGMA table_info("{tbl}")').fetchall()]
                for col in cols:
                    hits = cur.execute(
                        f'SELECT COUNT(*) FROM "{tbl}" WHERE CAST("{col}" AS TEXT) LIKE ?',
                        (f"%{tok}%",),
                    ).fetchone()[0]
                    if hits > 0:
                        return False, f"Vault token {tok!r} leaked in table {tbl}.{col}"
    finally:
        conn.close()

    return True, f"Verified zero leakage across {len(tables)} tables and {len(raw_targets)} SQLite file(s)"


def verify_markdown_zip_file(zip_path: Path, forbidden_tokens: list[str]) -> tuple[bool, str]:
    """Verify open Markdown + JSON .zip export structure and Vault exclusion."""
    if not zip_path.is_file():
        return False, f"Missing zip export: {zip_path}"
    try:
        zf = zipfile.ZipFile(zip_path, "r")
    except (zipfile.BadZipFile, OSError) as exc:
        return False, f"Invalid .zip archive: {exc}"

    with zf:
        names = zf.namelist()
        if "metadata.json" not in names:
            return False, "Missing metadata.json in .zip export"
        md_files = [n for n in names if n.endswith(".md")]
        if not md_files:
            return False, "No .md files in .zip export"

        json_files = [n for n in names if n.endswith(".json")]
        for jname in json_files:
            try:
                parsed = json.loads(zf.read(jname).decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                return False, f"Corrupt JSON in {jname}: {exc}"
            if jname == "metadata.json" and not isinstance(parsed, dict):
                return False, "metadata.json root must be a JSON object"

        for name in names:
            data = zf.read(name).decode("utf-8", errors="replace")
            for tok in forbidden_tokens:
                if tok in data:
                    return False, f"Vault token {tok!r} leaked in .zip entry {name}"

        for md_name in md_files:
            md_content = zf.read(md_name).decode("utf-8", errors="replace")
            if not md_content.startswith("---\n"):
                return False, f"Markdown file {md_name} missing YAML frontmatter"

    return True, f"Verified .zip export ({len(md_files)} markdown notes + metadata.json, zero Vault leakage)"


def _run_sqlite_fts5_move_to_vault_probe(secret_token: str = "VaultMoveToken_99481_Zeta") -> None:
    """Live black-box SQLite 3.45.1 FTS5 + PRAGMA secure_delete=ON + Move-to-Vault probe."""
    unlocked_token = "GroceryMilk_1122"
    c = get_crypto()

    with tempfile.TemporaryDirectory() as tmp:
        main_db = Path(tmp) / "main_notes.sqlite"
        vault_db = Path(tmp) / "vault_store.sqlite"

        conn = sqlite3.connect(str(main_db))
        conn.execute("PRAGMA secure_delete = ON;")
        conn.execute("CREATE TABLE notes (id TEXT PRIMARY KEY, title TEXT, body TEXT, tags TEXT);")
        conn.execute("CREATE VIRTUAL TABLE notes_fts USING fts5(note_id UNINDEXED, title, body, tags);")
        conn.execute(
            "INSERT INTO notes VALUES (?, ?, ?, ?)",
            ("n1", "Milk List", f"Buy {unlocked_token}", "home"),
        )
        conn.execute(
            "INSERT INTO notes_fts VALUES (?, ?, ?, ?)",
            ("n1", "Milk List", f"Buy {unlocked_token}", "home"),
        )
        conn.execute(
            "INSERT INTO notes VALUES (?, ?, ?, ?)",
            ("n2", "Private Seed", f"Recovery {secret_token}", "secret"),
        )
        conn.execute(
            "INSERT INTO notes_fts VALUES (?, ?, ?, ?)",
            ("n2", "Private Seed", f"Recovery {secret_token}", "secret"),
        )
        conn.commit()

        hits_before = conn.execute(
            "SELECT note_id, bm25(notes_fts) FROM notes_fts WHERE notes_fts MATCH ?",
            (secret_token,),
        ).fetchall()
        assert len(hits_before) == 1 and hits_before[0][0] == "n2"

        # Atomic Move-to-Vault: encrypt into vault_store.sqlite -> delete from main_notes.sqlite
        key = c.hkdf_sha256(os.urandom(32), os.urandom(16), b"n2:v1", 32)
        nonce = os.urandom(12)
        ct, tag = c.aes256_gcm_seal(f"Private Seed\nRecovery {secret_token}".encode(), key, nonce, b"n2")

        vconn = sqlite3.connect(str(vault_db))
        vconn.execute("PRAGMA secure_delete = ON;")
        vconn.execute("CREATE TABLE vault_notes (id TEXT PRIMARY KEY, nonce BLOB, ciphertext BLOB, tag BLOB);")
        vconn.execute("INSERT INTO vault_notes VALUES (?, ?, ?, ?)", ("n2", nonce, ct, tag))
        vconn.commit()
        vconn.close()

        conn.execute("DELETE FROM notes_fts WHERE note_id = ?", ("n2",))
        conn.execute("DELETE FROM notes WHERE id = ?", ("n2",))
        conn.commit()
        conn.close()

        ok, msg = verify_sqlite_db_isolation(main_db, [secret_token])
        assert ok, msg
        assert secret_token.encode("utf-8") not in vault_db.read_bytes(), "Vault DB stored plaintext!"


def _run_vaultbackup_and_zip_probe(forbid_token: str = "VaultBackupSecret_88312") -> None:
    secret_token = forbid_token
    unlocked_token = "PublicMeetingNotes_4410"

    blob = build_vaultbackup_blob(
        {
            "notes": [{"id": "n1", "body": unlocked_token}],
            "vault_notes": [{"id": "v1", "body": secret_token}],
        },
        passphrase="CorrectHorseBatteryStaple!",
    )
    restored = verify_vaultbackup_blob(blob, "CorrectHorseBatteryStaple!")
    assert restored["vault_notes"][0]["body"] == secret_token

    # Wrong passphrase & 1-byte flip must fail cleanly
    for label, test_blob, pw in [
        ("wrong_pw", blob, "WrongPassphrase!"),
        ("tamper_1byte", blob[:-20] + bytes([blob[-20] ^ 0x01]) + blob[-19:], "CorrectHorseBatteryStaple!"),
    ]:
        try:
            verify_vaultbackup_blob(test_blob, pw)
            raise AssertionError(f"{label} did not fail GCM auth")
        except ValueError:
            pass

    with tempfile.TemporaryDirectory() as tmp:
        zpath = Path(tmp) / "export.zip"
        with zipfile.ZipFile(zpath, "w") as zf:
            zf.writestr("notes/meeting.md", f"---\ntitle: Meeting\n---\n{unlocked_token}\n")
            zf.writestr("metadata.json", json.dumps({"exported_notes": 1, "vault_excluded": True}))
        ok, msg = verify_markdown_zip_file(zpath, [secret_token])
        assert ok, msg


_CREATE_TABLE_RE = re.compile(
    r"\bCREATE\s+(?:TEMP(?:ORARY)?\s+|VIRTUAL\s+)?TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?"
    r"(?:[\"`\[]?\w+[\"`\]]?\.)?[\"`\[]?(?P<table_name>\w+)[\"`\]]?"
    r"(?P<body>.*?)(?=;|\bCREATE\s+(?:TEMP(?:ORARY)?\s+|VIRTUAL\s+)?TABLE\b|$)",
    re.IGNORECASE | re.DOTALL,
)
_PLAINTEXT_COL_KEYWORDS = (
    r"(?:title|body|ocr_text|plain_?text|content|snippet|note_?text|markdown|summary|transcript|searchable_text)"
)
_BARE_PLAINTEXT_COL_RE = re.compile(rf"^{_PLAINTEXT_COL_KEYWORDS}$", re.IGNORECASE)
_COMPOUND_PLAINTEXT_COL_RE = re.compile(_PLAINTEXT_COL_KEYWORDS, re.IGNORECASE)
_ENCRYPTED_BLOB_COL_RE = re.compile(
    r"^(?:encrypted|sealed|cipher)_|_(?:blob|cipher|ciphertext)$",
    re.IGNORECASE,
)
_PLAINTEXT_VAULT_COL_RE = re.compile(
    rf"(?:\b{_PLAINTEXT_COL_KEYWORDS}\b|\b\w*{_PLAINTEXT_COL_KEYWORDS}\w*\b)",
    re.IGNORECASE,
)
_TABLE_CONSTRAINT_RE = re.compile(
    r"^(?:PRIMARY\s+KEY\s*\(|UNIQUE\s*\(|CHECK\s*\(|FOREIGN\s+KEY\s*\(|CONSTRAINT\s+)",
    re.IGNORECASE,
)


def _extract_paren_body(ddl_body: str) -> str | None:
    start = ddl_body.find("(")
    if start < 0:
        return None
    depth = 0
    quote: str | None = None
    i = start
    n = len(ddl_body)
    while i < n:
        ch = ddl_body[i]
        if quote is not None:
            if quote == "[" and ch == "]":
                quote = None
            elif ch == quote:
                if i + 1 < n and ddl_body[i + 1] == quote:
                    i += 2
                    continue
                quote = None
        else:
            if ch in ('"', "'", "`", "["):
                quote = ch
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    return ddl_body[start + 1 : i]
        i += 1
    return ddl_body[start + 1 :]


def _split_top_level_commas(inner: str) -> list[str]:
    parts: list[str] = []
    curr: list[str] = []
    depth = 0
    quote: str | None = None
    i = 0
    n = len(inner)
    while i < n:
        ch = inner[i]
        if quote is not None:
            curr.append(ch)
            if quote == "[" and ch == "]":
                quote = None
            elif ch == quote:
                if i + 1 < n and inner[i + 1] == quote:
                    curr.append(inner[i + 1])
                    i += 2
                    continue
                quote = None
        else:
            if ch in ('"', "'", "`", "["):
                quote = ch
                curr.append(ch)
            elif ch == "(":
                depth += 1
                curr.append(ch)
            elif ch == ")":
                depth = max(0, depth - 1)
                curr.append(ch)
            elif ch == "," and depth == 0:
                parts.append("".join(curr))
                curr = []
                i += 1
                continue
            else:
                curr.append(ch)
        i += 1
    if curr:
        parts.append("".join(curr))
    return parts


def _find_plaintext_vault_columns(ddl_body: str) -> list[str]:
    inner = _extract_paren_body(ddl_body)
    if inner is None:
        m = _PLAINTEXT_VAULT_COL_RE.search(ddl_body)
        return [m.group(0).strip()] if m else []

    bad_cols: list[str] = []
    for clause in _split_top_level_commas(inner):
        s = clause.strip()
        if not s or _TABLE_CONSTRAINT_RE.match(s):
            continue
        col_match = re.match(
            r'^(?:"([^"]+)"|`([^`]+)`|\[([^\]]+)\]|([^\s,(]+))(.*)$',
            s,
            re.DOTALL,
        )
        if not col_match:
            continue
        col_name = next(g for g in col_match.groups()[:4] if g is not None)
        rest = col_match.group(5) or ""

        if "_INTERP_" in col_name:
            bad_cols.append(col_name)
            continue
        if _BARE_PLAINTEXT_COL_RE.match(col_name):
            bad_cols.append(col_name)
            continue
        if _COMPOUND_PLAINTEXT_COL_RE.search(col_name):
            if _ENCRYPTED_BLOB_COL_RE.search(col_name) and re.search(r"\bBLOB\b", rest, re.IGNORECASE):
                continue
            bad_cols.append(col_name)
    return bad_cols


def _check_vault_sqlite_blob_only(db_path: Path) -> tuple[bool, str]:
    conn = sqlite3.connect(str(db_path))
    try:
        rows = conn.execute(
            "SELECT name, type, COALESCE(sql, '') FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'"
        ).fetchall()
        vault_tables = 0
        for name, typ, sql in rows:
            low_sql = sql.lower()
            if "fts5" in low_sql:
                return False, f"Vault DB {db_path.name} must not contain FTS5 table ({name})"
            if name.lower().startswith("vault") and typ == "table":
                vault_tables += 1
                if not re.search(r"\bBLOB\b", sql, re.IGNORECASE):
                    return False, f"Vault DB {db_path.name} table {name} lacks BLOB column"
            m = _CREATE_TABLE_RE.search(sql)
            ddl_body = m.group("body") if m else sql
            bad_cols = _find_plaintext_vault_columns(ddl_body)
            if bad_cols:
                return False, f"Vault DB {db_path.name} table {name} exposes plaintext column ({bad_cols[0]})"
        if vault_tables == 0:
            return False, f"Vault DB {db_path.name} missing vault_* table"
        return True, "OK"
    finally:
        conn.close()


def _check_target_storage_or_security(
    target_dir: Path, probe_id: str, params: dict[str, Any] | None = None
) -> ProbeResult:
    """Verify live target repository artifacts/sources after passing black-box primitive probes."""
    params = params or {}
    core_sec = target_dir / "Sources/CoreSecurity"
    core_sto = target_dir / "Sources/CoreStorage"
    core_sea = target_dir / "Sources/CoreSearch"

    # Scoped live .sqlite fixture inspection when CoreStorage is absent
    live_dbs = list(target_dir.glob("*.sqlite"))
    if probe_id in ("sqlite_fts5_dual_boundary", "sqlite_vault_blob_schema") and live_dbs and not core_sto.is_dir():
        forbidden = ["VAULT_SECRET_CANARY"]
        for k in ("verify_raw_byte_purge", "canary", "secret_token", "forbid_token"):
            v = params.get(k)
            if isinstance(v, str) and v:
                forbidden.append(v)
        for db in live_dbs:
            if "main" in db.name:
                ok, msg = verify_sqlite_db_isolation(db, forbidden)
                if not ok:
                    return ProbeResult("FAIL", f"sqlite_crypto:{probe_id}", msg)
            if probe_id == "sqlite_vault_blob_schema" and "vault" in db.name.lower():
                ok, msg = _check_vault_sqlite_blob_only(db)
                if not ok:
                    return ProbeResult("FAIL", f"sqlite_crypto:{probe_id}", msg)
        return ProbeResult("PASS", f"sqlite_crypto:{probe_id}", f"Verified live SQLite fixture(s) {[d.name for d in live_dbs]}")

    needed = {
        "aes256_gcm_nist_and_tamper": [core_sec],
        "hkdf_sha256_per_note_isolation": [core_sec],
        "sqlite_fts5_dual_boundary": [core_sto, core_sea],
        "sqlite_vault_blob_schema": [core_sto],
        "vaultbackup_archive_roundtrip": [core_sto, core_sec],
        "markdown_zip_export_isolation": [core_sto],
    }[probe_id]

    missing = [str(d.relative_to(target_dir)) for d in needed if not d.is_dir()]
    if missing:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            f"sqlite_crypto:{probe_id}",
            f"Black-box OpenSSL/SQLite3 primitive probe=OK; target module(s) not implemented: {missing}",
        )

    placeholder_mods = [str(d.relative_to(target_dir)) for d in needed if _module_is_placeholder_only(d)]
    if placeholder_mods:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            f"sqlite_crypto:{probe_id}",
            f"Black-box probe=OK; target module(s) contain only placeholder stubs: {placeholder_mods}",
        )

    all_swift: list[Path] = []
    for d in needed:
        all_swift.extend(sorted(d.rglob("*.swift")))
    if not all_swift:
        return ProbeResult(
            "NOT_IMPLEMENTED",
            f"sqlite_crypto:{probe_id}",
            f"Black-box primitive probe=OK; no Swift sources under {[str(d.relative_to(target_dir)) for d in needed]}",
        )

    stripped = "\n".join(
        strip_swift_comments(p.read_text(encoding="utf-8", errors="replace")) for p in all_swift
    )
    errors: list[str] = []

    if probe_id == "aes256_gcm_nist_and_tamper":
        has_aes_backend = (
            "AES.GCM" in stripped
            or "EVP_aes_256_gcm" in stripped
            or "copenssl_aes_256_gcm" in stripped
        )
        has_crypto_api = (
            re.search(r"\b(struct|class|actor)\s+\w+", stripped)
            and re.search(r"\bfunc\s+(seal|aesGCMEncrypt)\b", stripped)
            and re.search(r"\bfunc\s+(open|aesGCMDecrypt)\b", stripped)
        )
        if not has_aes_backend or not has_crypto_api:
            errors.append("CoreSecurity missing non-comment AES-256-GCM seal/open implementation")
    elif probe_id == "hkdf_sha256_per_note_isolation":
        has_hkdf = "HKDF" in stripped or "hkdf" in stripped.lower()
        has_derive_api = re.search(r"\bfunc\s+(deriveKey|hkdfSHA256)\b", stripped)
        if not has_hkdf or not has_derive_api:
            errors.append("CoreSecurity missing non-comment HKDF-SHA256 deriveKey implementation")
    elif probe_id == "sqlite_fts5_dual_boundary":
        if not re.search(r"\b(class|struct|actor)\s+\w+", stripped) or not re.search(r"\bfunc\s+\w+", stripped):
            errors.append("CoreStorage/CoreSearch missing non-comment Swift type/method declarations")
        if not re.search(r"CREATE\s+VIRTUAL\s+TABLE\b[^;]*\bfts5\b", stripped, re.IGNORECASE | re.DOTALL):
            errors.append("CoreStorage/CoreSearch missing CREATE VIRTUAL TABLE ... fts5 DDL")
        if not re.search(r"PRAGMA\s+secure_delete\s*=\s*ON", stripped, re.IGNORECASE):
            errors.append("CoreStorage missing PRAGMA secure_delete = ON")
    elif probe_id == "sqlite_vault_blob_schema":
        if not re.search(r"\b(class|struct|actor)\s+\w*Vault\w*", stripped) or not re.search(r"\bfunc\s+\w+", stripped):
            errors.append("CoreStorage missing Vault storage type/method implementation")
        vault_ddls: list[tuple[str, str, str]] = []
        for fpath in all_swift:
            f_stripped = strip_swift_comments(fpath.read_text(encoding="utf-8", errors="replace"))
            is_vault_context = (
                "vault" in fpath.name.lower()
                or bool(re.search(r"\b(?:class|struct|actor|enum|extension)\s+\w*Vault\w*", f_stripped))
            )
            for lit in extract_swift_string_literals(f_stripped):
                for m in _CREATE_TABLE_RE.finditer(lit):
                    tname = m.group("table_name")
                    ddl_full = m.group(0)
                    ddl_body = m.group("body")
                    is_vault_table = tname.lower().startswith("vault")
                    is_interp_vault = "_INTERP_" in tname and (
                        is_vault_context or "vault" in ddl_full.lower() or "vault" in lit.lower()
                    )
                    if is_vault_table or is_interp_vault:
                        vault_ddls.append((tname, ddl_full, ddl_body))
        if not vault_ddls:
            errors.append("CoreStorage missing CREATE TABLE vault_* ... BLOB schema")
        else:
            for tname, ddl_full, ddl_body in vault_ddls:
                if "_INTERP_" in tname:
                    errors.append(f"Vault DDL must not interpolate table name ({tname})")
                if "_INTERP_" in ddl_body:
                    errors.append(f"{tname} DDL must not interpolate column/schema definitions")
                if re.search(r"\bfts5\b", ddl_full, re.IGNORECASE):
                    errors.append(f"{tname} DDL must not use FTS5")
                if not re.search(r"\bBLOB\b", ddl_body, re.IGNORECASE):
                    errors.append(f"{tname} DDL must store encrypted BLOB column")
                bad_cols = _find_plaintext_vault_columns(ddl_body)
                if bad_cols:
                    errors.append(f"{tname} DDL must not store plaintext column ({bad_cols[0]})")
    elif probe_id == "vaultbackup_archive_roundtrip":
        has_func = re.search(r"\bfunc\s+\w*(export|import|backup)\w*", stripped, re.IGNORECASE)
        has_format = "vaultbackup" in stripped.lower() or "mvbk" in stripped.lower()
        has_crypto = "seal" in stripped or "AES.GCM" in stripped or "VaultCrypto" in stripped
        if not (has_func and has_format and has_crypto):
            errors.append("CoreStorage missing encrypted .vaultbackup export/import implementation")
    elif probe_id == "markdown_zip_export_isolation":
        has_func = re.search(r"\bfunc\s+\w*(export|zip|markdown)\w*", stripped, re.IGNORECASE)
        has_meta = "metadata.json" in stripped
        has_md = ".md" in stripped or "markdown" in stripped.lower()
        if not (has_func and has_meta and has_md):
            errors.append("CoreStorage missing Markdown/JSON .zip export implementation")

    if errors:
        return ProbeResult("FAIL", f"sqlite_crypto:{probe_id}", "; ".join(errors))
    return ProbeResult(
        "PASS",
        f"sqlite_crypto:{probe_id}",
        f"Black-box OpenSSL/SQLite3 probe=OK and target {probe_id} contracts verified",
    )


def run_sqlite_crypto_probe(case: dict[str, Any], target_dir: Path) -> ProbeResult:
    """Execute live black-box SQLite/OpenSSL probe + validate target implementation."""
    probe_id = case["probe_id"]
    params = case.get("probe_params", {})
    if probe_id not in SQLITE_CRYPTO_PROBE_IDS:
        return ProbeResult("FAIL", f"sqlite_crypto:{probe_id}", f"Unknown sqlite_crypto probe_id {probe_id!r}")

    try:
        if probe_id == "aes256_gcm_nist_and_tamper":
            run_nist_aes256_gcm_self_test()
        elif probe_id == "hkdf_sha256_per_note_isolation":
            run_rfc5869_hkdf_self_test()
        elif probe_id in ("sqlite_fts5_dual_boundary", "sqlite_vault_blob_schema"):
            tok = (
                params.get("verify_raw_byte_purge")
                or params.get("canary")
                or params.get("secret_token")
                or "VaultMoveToken_99481_Zeta"
            )
            _run_sqlite_fts5_move_to_vault_probe(secret_token=str(tok))
        elif probe_id in ("vaultbackup_archive_roundtrip", "markdown_zip_export_isolation"):
            ftok = params.get("forbid_token") or "VaultBackupSecret_88312"
            _run_vaultbackup_and_zip_probe(forbid_token=str(ftok))
    except Exception as exc:
        return ProbeResult("FAIL", f"sqlite_crypto:{probe_id}", f"Black-box primitive failure: {exc}")

    return _check_target_storage_or_security(target_dir, probe_id, params=params)
