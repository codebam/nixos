"""Minimal pure-Python AES-128-CBC decryption.

Only used to decrypt Chromium/Chrome cookie values (OSCrypt v10).
"""
from __future__ import annotations


def _xtime(a: int) -> int:
    a <<= 1
    if a & 0x100:
        a ^= 0x11B
    return a & 0xFF


def _mul(a: int, b: int) -> int:
    r = 0
    while b:
        if b & 1:
            r ^= a
        a = _xtime(a)
        b >>= 1
    return r


def _gf_pow(a: int, n: int) -> int:
    r = 1
    while n:
        if n & 1:
            r = _mul(r, a)
        a = _mul(a, a)
        n >>= 1
    return r


def _make_sbox() -> list[int]:
    sbox = [0] * 256
    for i in range(256):
        inv = 0 if i == 0 else _gf_pow(i, 254)
        s = inv
        s ^= ((inv << 1) | (inv >> 7)) & 0xFF
        s ^= ((inv << 2) | (inv >> 6)) & 0xFF
        s ^= ((inv << 3) | (inv >> 5)) & 0xFF
        s ^= ((inv << 4) | (inv >> 4)) & 0xFF
        sbox[i] = s ^ 0x63
    return sbox


SBOX = _make_sbox()
INV_SBOX = [0] * 256
for _i, _v in enumerate(SBOX):
    INV_SBOX[_v] = _i

_MUL9 = [_mul(i, 9) for i in range(256)]
_MUL11 = [_mul(i, 11) for i in range(256)]
_MUL13 = [_mul(i, 13) for i in range(256)]
_MUL14 = [_mul(i, 14) for i in range(256)]


def _expand_key(key: bytes) -> list[list[int]]:
    if len(key) != 16:
        raise ValueError("AES-128 key must be 16 bytes")
    w = [list(key[i:i + 4]) for i in range(0, 16, 4)]
    rcon = 1
    for i in range(4, 44):
        temp = w[i - 1][:]
        if i % 4 == 0:
            temp = temp[1:] + temp[:1]
            temp = [SBOX[b] for b in temp]
            temp[0] ^= rcon
            rcon = _xtime(rcon)
        w.append([w[i - 4][j] ^ temp[j] for j in range(4)])
    return w


def _add_round_key(state: list[int], round_key: list[list[int]]) -> None:
    for c in range(4):
        for r in range(4):
            state[4 * c + r] ^= round_key[4 * c + r] if len(round_key) == 16 else round_key[4 * c + r]


def _decrypt_block(round_keys: list[list[int]], block: bytes) -> bytes:
    state = list(block)

    def add_round_key(rk_words: list[list[int]]) -> None:
        for c in range(4):
            for r in range(4):
                state[4 * c + r] ^= rk_words[c][r]

    def inv_shift_rows() -> None:
        old = state[:]
        for c in range(4):
            for r in range(4):
                state[4 * c + r] = old[4 * ((c - r) % 4) + r]

    def inv_sub_bytes() -> None:
        for i in range(16):
            state[i] = INV_SBOX[state[i]]

    def inv_mix_columns() -> None:
        for c in range(4):
            a0, a1, a2, a3 = state[4 * c:4 * c + 4]
            state[4 * c] = _MUL14[a0] ^ _MUL11[a1] ^ _MUL13[a2] ^ _MUL9[a3]
            state[4 * c + 1] = _MUL9[a0] ^ _MUL14[a1] ^ _MUL11[a2] ^ _MUL13[a3]
            state[4 * c + 2] = _MUL13[a0] ^ _MUL9[a1] ^ _MUL14[a2] ^ _MUL11[a3]
            state[4 * c + 3] = _MUL11[a0] ^ _MUL13[a1] ^ _MUL9[a2] ^ _MUL14[a3]

    add_round_key(round_keys[40:44])
    for rnd in range(9, 0, -1):
        inv_shift_rows()
        inv_sub_bytes()
        add_round_key(round_keys[4 * rnd:4 * rnd + 4])
        inv_mix_columns()
    inv_shift_rows()
    inv_sub_bytes()
    add_round_key(round_keys[0:4])
    return bytes(state)


def decrypt_ecb_block(key: bytes, block: bytes) -> bytes:
    if len(block) != 16:
        raise ValueError("AES block must be 16 bytes")
    return _decrypt_block(_expand_key(key), block)


def decrypt_cbc(key: bytes, iv: bytes, data: bytes, unpad: bool = True) -> bytes:
    if len(iv) != 16:
        raise ValueError("AES-CBC IV must be 16 bytes")
    if len(data) == 0 or len(data) % 16:
        raise ValueError("AES-CBC ciphertext must be a non-zero multiple of 16 bytes")
    round_keys = _expand_key(key)
    prev = iv
    out = bytearray()
    for i in range(0, len(data), 16):
        block = bytes(data[i:i + 16])
        plain = _decrypt_block(round_keys, block)
        out.extend(bytes(x ^ y for x, y in zip(plain, prev)))
        prev = block
    if unpad:
        pad = out[-1]
        if 1 <= pad <= 16 and out[-pad:] == bytes([pad]) * pad:
            del out[-pad:]
    return bytes(out)
