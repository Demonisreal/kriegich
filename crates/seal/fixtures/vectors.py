#!/usr/bin/env python3
"""Berechnet vectors.json ohne die Rust-Crate, nur mit der Standardbibliothek."""

import base64
import hashlib
import hmac
import json
import pathlib
import struct
import uuid

CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
MASTER = hashlib.sha256(b"schritt vectors").digest()


def mac(key, text):
    return hmac.new(key, text, hashlib.sha256).digest()


def hkdf(info):
    prk = mac(bytes(32), MASTER)
    return mac(prk, info.encode() + b"\x01")


SEAL, INDEX, CHECK = (hkdf(f"schritt/{name}/v1") for name in ("seal", "index", "check"))


def table_tag(table):
    return "~" + base64.urlsafe_b64encode(mac(INDEX, b"tbl|" + table.encode())[:12]).decode()


def key_id(table, parts):
    raw = bytearray(mac(INDEX, f"id|{table}|".encode() + b"\x1f".join(p.encode() for p in parts))[:16])
    raw[6] = raw[6] & 0x0F | 0x80
    raw[8] = raw[8] & 0x3F | 0x80
    return str(uuid.UUID(bytes=bytes(raw)))


def rotl(x, n):
    return (x << n | x >> (32 - n)) & 0xFFFFFFFF


def rounds(state):
    s = list(state)

    def quarter(a, b, c, d):
        for x, y, z, n in ((a, b, d, 16), (c, d, b, 12), (a, b, d, 8), (c, d, b, 7)):
            s[x] = (s[x] + s[y]) & 0xFFFFFFFF
            s[z] = rotl(s[z] ^ s[x], n)

    for _ in range(10):
        for i in range(4):
            quarter(i, 4 + i, 8 + i, 12 + i)
        for i in range(4):
            quarter(i, 4 + (i + 1) % 4, 8 + (i + 2) % 4, 12 + (i + 3) % 4)
    return s


SIGMA = struct.unpack("<4I", b"expand 32-byte k")


def chacha20(key, nonce, counter, text):
    out = bytearray()
    for i in range(0, len(text), 64):
        state = (*SIGMA, *struct.unpack("<8I", key), counter + i // 64, *struct.unpack("<3I", nonce))
        block = struct.pack("<16I", *((a + b) & 0xFFFFFFFF for a, b in zip(state, rounds(state))))
        out += bytes(a ^ b for a, b in zip(text[i : i + 64], block))
    return bytes(out)


def poly1305(key, text):
    r = int.from_bytes(key[:16], "little") & 0x0FFFFFFC0FFFFFFC0FFFFFFC0FFFFFFF
    acc = 0
    for i in range(0, len(text), 16):
        acc = (acc + int.from_bytes(text[i : i + 16] + b"\x01", "little")) * r % (2**130 - 5)
    return ((acc + int.from_bytes(key[16:], "little")) % 2**128).to_bytes(16, "little")


def xchacha20poly1305(key, nonce, aad, text):
    s = rounds((*SIGMA, *struct.unpack("<8I", key), *struct.unpack("<4I", nonce[:16])))
    subkey = struct.pack("<8I", *s[:4], *s[12:])
    short = bytes(4) + nonce[16:]
    cipher = chacha20(subkey, short, 1, text)
    padded = b"".join(part + bytes(-len(part) % 16) for part in (aad, cipher))
    return cipher + poly1305(chacha20(subkey, short, 0, bytes(32)), padded + struct.pack("<2Q", len(aad), len(cipher)))


def seal(table, row, deleted, nonce, body):
    aad = f"schritt/v1|{table}|{row}|d{int(deleted)}".encode()
    padded = body.encode()
    padded += b" " * (-len(padded) % 256)
    envelope = b"\x01" + nonce + xchacha20poly1305(SEAL, nonce, aad, padded)
    return {
        "table": table,
        "id": row,
        "deleted": deleted,
        "nonce": nonce.hex(),
        "body": body,
        "envelope": base64.b64encode(envelope).decode(),
    }


def recovery():
    bits = int.from_bytes(MASTER, "big") << 4
    check = int.from_bytes(hashlib.sha256(MASTER).digest()[:3], "big") >> 4
    bits = bits << 20 | check
    chars = "".join(CROCKFORD[bits >> 5 * i & 31] for i in reversed(range(56)))
    return "-".join(chars[i : i + 4] for i in range(0, 56, 4))


def other(char):
    return CROCKFORD[(CROCKFORD.index(char) + 1) % 32]


text = recovery()
first = next(i for i in range(4) if text[i] != text[i + 1] and "-" not in text[i : i + 2])
typos = [
    (other(text[0]) + text[1:], "typo"),
    (text[:first] + text[first + 1] + text[first] + text[first + 2 :], "typo"),
    (text[:-1] + other(text[-1]), "typo"),
    # 52. Zeichen: die letzten 4 Bit müssen null sein
    (text[:63] + other(text[63]) + text[64:], "typo"),
    (text[:-1], "format"),
    (text + "0", "format"),
    ("U" + text[1:], "format"),
    ("", "format"),
]

TASK = "01976f2e-5b10-7c3d-a1b2-c3d4e5f60718"

KEYS = [
    ("completions", [TASK, "2026-12-09"]),
    ("intakes", ["01976f2e-5b11-7f00-8abc-0123456789ab", "2026-12-09", "480"]),
    ("milestones", ["100"]),
    ("moods", ["2026-12-09"]),
    ("sleep", ["2026-12-09"]),
    ("settings", []),
    # Ohne natürlichen Schlüssel zählt die ID der Zeile
    ("tasks", [TASK]),
]

vectors = {
    "master": MASTER.hex(),
    "hkdf": {"seal": SEAL.hex(), "index": INDEX.hex(), "check": CHECK.hex()},
    "key_check": base64.b64encode(mac(CHECK, b"schritt")).decode(),
    "table_tag": [{"table": t, "tag": table_tag(t)} for t in ("tasks", "anxiety_log", "settings")],
    "key_id": [{"table": t, "parts": p, "id": key_id(t, p)} for t, p in KEYS],
    "seal": [
        seal(
            "tasks",
            key_id("tasks", [TASK]),
            False,
            bytes(range(24)),
            f'{{"id":"{TASK}","title":"Wäsche","created_at":"2026-12-09T08:00:00.000Z"}}',
        ),
        seal(
            "tasks",
            key_id("tasks", [TASK]),
            True,
            bytes(range(24, 48)),
            f'{{"id":"{TASK}","title":"Wäsche","deleted_at":"2026-12-09T09:00:00.000Z"}}',
        ),
        seal("settings", key_id("settings", []), False, bytes(range(100, 124)), "{}"),
        seal("moods", key_id("moods", ["2026-12-09"]), False, bytes(range(200, 224)), '{"note":"' + "müde " * 50 + '"}'),
    ],
    "recovery": {"text": text, "typos": [{"text": t, "error": e} for t, e in typos]},
}

path = pathlib.Path(__file__).with_name("vectors.json")
path.write_text(json.dumps(vectors, indent=2, ensure_ascii=False) + "\n")
