"""Builds tiny uncompressed RAR 5 files for the tests, from the public format description
(https://www.rarlab.com/technote.htm). Not an archiver: files are only ever stored."""
import hashlib, os, struct, subprocess, zlib

SIGNATURE = b"Rar!\x1a\x07\x01\x00"
KDF = 4  # log2 of the PBKDF2 rounds; real archives use 15


def vint(n):
    out = bytearray()
    while True:
        out.append((n & 0x7F) | (0x80 if n > 0x7F else 0))
        n >>= 7
        if not n:
            return bytes(out)


def aes(key, iv, data):
    data += b"\0" * (-len(data) % 16)
    return subprocess.run(["/usr/bin/openssl", "enc", "-aes-256-cbc", "-nopad", "-K", key.hex(), "-iv", iv.hex()],
                          input=data, capture_output=True, check=True).stdout


def derive(password, salt):
    rounds = 1 << KDF
    kdf = lambda extra: hashlib.pbkdf2_hmac("sha256", password.encode(), salt, rounds + extra)
    check = bytearray(8)
    for i, b in enumerate(kdf(32)):
        check[i % 8] ^= b
    return kdf(0), bytes(check) + hashlib.sha256(check).digest()[:4]


def block(kind, fields, data=b"", extra=b"", flags=0):
    flags |= (1 if extra else 0) | (2 if data else 0)
    body = vint(kind) + vint(flags)
    if extra:
        body += vint(len(extra))
    if data:
        body += vint(len(data))
    body += fields + extra
    body = vint(len(body)) + body
    return struct.pack("<I", zlib.crc32(body)) + body


def build(entries, password=None, hide_names=False, volume=None, last=True):
    """entries: (name, bytes | None for a directory[, options]); options: flags, size, crc, mode, link."""
    out = SIGNATURE
    key = None
    if hide_names:
        salt = os.urandom(16)
        key, check = derive(password, salt)
        out += block(4, vint(0) + vint(1) + bytes([KDF]) + salt + check)

    def add(header, data=b""):
        nonlocal out
        if key:
            iv = os.urandom(16)
            header = iv + aes(key, iv, header)
        out += header + data

    if volume is None:
        add(block(1, vint(0)))
    else:
        add(block(1, vint(1 | (2 if volume else 0)) + (vint(volume) if volume else b"")))
    for name, data, *rest in entries:
        o = rest[0] if rest else {}
        is_dir = data is None
        data = data or b""
        mode = o.get("mode", 0o40755 if is_dir else 0o100644)
        size, crc = o.get("size", len(data)), o.get("crc", zlib.crc32(data))
        extra = b""
        if password and data:
            salt, iv = os.urandom(16), os.urandom(16)
            file_key, check = derive(password, salt)
            record = vint(1) + vint(0) + vint(1) + bytes([KDF]) + salt + iv + check
            extra += vint(len(record)) + record
            data = aes(file_key, iv, data)
        if "link" in o:
            target = o["link"].encode()
            record = vint(5) + vint(1) + vint(0) + vint(len(target)) + target
            extra += vint(len(record)) + record
        raw = name.encode()
        fields = vint(1 if is_dir else 4) + vint(size) + vint(mode)
        if not is_dir:
            fields += struct.pack("<I", crc)
        fields += vint(0) + vint(1) + vint(len(raw)) + raw
        add(block(2, fields, data, extra, o.get("flags", 0)), data)
    add(block(5, vint(0 if last else 1)))
    return out
