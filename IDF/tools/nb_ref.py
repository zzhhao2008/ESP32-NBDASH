#!/usr/bin/env python3
# Copyright (c) 2026 ESP32-NBDASH contributors
# SPDX-License-Identifier: GPL-3.0-only
"""
ESP32-NBDASH 参考实现 / 抓包工具（纯标准库，无第三方依赖）

用法
    python tools/nb_ref.py vectors
        打印算法自检向量（SHA-1 / AES-128 / KDF）。

    python tools/nb_ref.py decode --name 广播名 --frame 5AA5....   [--ap HEX] [--key HEX] [--serial N]
        解码一条抓到的帧。明文帧（serial==0）只需 --name；
        加密帧需要 --key（32B 或 16B）与 --ap（16B authParam）。

    python tools/nb_ref.py mock --name 广播名 [--ap HEX] [--key HEX]
        生成一段"车机侧"应答帧序列（0x5B 响应 / 0x5D 响应 / 若干读回包），
        每行一个十六进制帧，可直接灌给固件或逻辑分析仪做离线联调。

    python tools/nb_ref.py regs
        打印寄存器表。

示例
    python tools/nb_ref.py mock --name N2GZ1234ABCD5678
    python tools/nb_ref.py decode --name N2GZ1234ABCD5678 --frame 5AA50C...
"""

from __future__ import annotations

import argparse
import hashlib
import sys

# ---------------------------------------------------------------------------
# 常量
# ---------------------------------------------------------------------------

APP_BOARD = 0x3E          # App 自身板地址
SEED = bytes([
    0x97, 0xCF, 0xB8, 0x02, 0x84, 0x41, 0x43, 0xDE,
    0x56, 0x00, 0x2B, 0x3B, 0x34, 0x78, 0x0A, 0x5D,
])
SYNC = b"\x5A\xA5"
OVERHEAD = 13             # 2 sync + 1 len + body + 6 tail

# ---------------------------------------------------------------------------
# AES-128（仅加密，用于 CTR 与 CBC-MAC）
# ---------------------------------------------------------------------------

SBOX = [
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b,
    0xfe, 0xd7, 0xab, 0x76, 0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0,
    0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0, 0xb7, 0xfd, 0x93, 0x26,
    0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2,
    0xeb, 0x27, 0xb2, 0x75, 0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0,
    0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84, 0x53, 0xd1, 0x00, 0xed,
    0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f,
    0x50, 0x3c, 0x9f, 0xa8, 0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5,
    0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2, 0xcd, 0x0c, 0x13, 0xec,
    0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14,
    0xde, 0x5e, 0x0b, 0xdb, 0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c,
    0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79, 0xe7, 0xc8, 0x37, 0x6d,
    0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f,
    0x4b, 0xbd, 0x8b, 0x8a, 0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e,
    0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e, 0xe1, 0xf8, 0x98, 0x11,
    0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f,
    0xb0, 0x54, 0xbb, 0x16,
]


def _xtime(a: int) -> int:
    a <<= 1
    return (a ^ 0x1B) & 0xFF if a & 0x100 else a & 0xFF


def _expand_key(key: bytes):
    assert len(key) == 16
    w = [list(key[i * 4:i * 4 + 4]) for i in range(4)]
    rcon = 1
    for i in range(4, 44):
        t = list(w[i - 1])
        if i % 4 == 0:
            t = t[1:] + t[:1]
            t = [SBOX[b] for b in t]
            t[0] ^= rcon
            rcon = _xtime(rcon)
        w.append([w[i - 4][j] ^ t[j] for j in range(4)])
    return w


def aes128_encrypt_block(key: bytes, block: bytes) -> bytes:
    w = _expand_key(key)
    s = [[block[r + 4 * c] for c in range(4)] for r in range(4)]

    for r in range(4):
        for c in range(4):
            s[r][c] ^= w[c][r]

    for rnd in range(1, 11):
        # SubBytes + ShiftRows
        s = [[SBOX[s[r][(c + r) % 4]] for c in range(4)] for r in range(4)]
        if rnd != 10:
            # MixColumns
            for c in range(4):
                a = [s[r][c] for r in range(4)]
                s[0][c] = _xtime(a[0]) ^ (_xtime(a[1]) ^ a[1]) ^ a[2] ^ a[3]
                s[1][c] = a[0] ^ _xtime(a[1]) ^ (_xtime(a[2]) ^ a[2]) ^ a[3]
                s[2][c] = a[0] ^ a[1] ^ _xtime(a[2]) ^ (_xtime(a[3]) ^ a[3])
                s[3][c] = (_xtime(a[0]) ^ a[0]) ^ a[1] ^ a[2] ^ _xtime(a[3])
        for r in range(4):
            for c in range(4):
                s[r][c] ^= w[4 * rnd + c][r]

    return bytes(s[r][c] for c in range(4) for r in range(4))


# ---------------------------------------------------------------------------
# KDF / 帧编解码
# ---------------------------------------------------------------------------

def pad16(x: bytes) -> bytes:
    return (x[:16] + b"\x00" * 16)[:16]


def derive_key(a: bytes, b: bytes | None) -> bytes:
    """K = SHA1(pad16(a) || pad16(b))[0..16]；b 为 None 时用固定种子。"""
    return hashlib.sha1(pad16(a) + pad16(SEED if b is None else b)).digest()[:16]


def name_key16(name: str) -> bytes:
    """取广播名 UTF-8 的后 16 字节并零填充。"""
    raw = name.encode("utf-8")
    return pad16(raw[-16:] if len(raw) > 16 else raw)


def _nonce(serial: int, ap8: bytes) -> bytes:
    return serial.to_bytes(4, "big") + ap8[:8]


def _ctr(key: bytes, nonce: bytes, data: bytes) -> bytes:
    out = bytearray(data)
    idx = 1
    off = 0
    while off < len(out):
        cb = b"\x01" + nonce + b"\x00\x00" + bytes([idx & 0xFF])
        ks = aes128_encrypt_block(key, cb)
        chunk = min(16, len(out) - off)
        for j in range(chunk):
            out[off + j] ^= ks[j]
        off += chunk
        idx += 1
    return bytes(out)


def _mac4(key: bytes, nonce: bytes, hdr: bytes, body: bytes) -> bytes:
    b0 = b"\x59" + nonce + b"\x00\x00" + bytes([len(body) & 0xFF])
    x = aes128_encrypt_block(key, b0)

    aad = hdr[:3] + b"\x00" * 13
    x = aes128_encrypt_block(key, bytes(p ^ q for p, q in zip(x, aad)))

    off = 0
    while off < len(body):
        chunk = body[off:off + 16]
        x = aes128_encrypt_block(
            key, bytes(p ^ q for p, q in zip(x, chunk + b"\x00" * (16 - len(chunk)))))
        off += 16

    s0 = aes128_encrypt_block(key, b"\x01" + nonce + b"\x00\x00\x00")
    return bytes(x[i] ^ s0[i] for i in range(4))


def _inv_sum16(body: bytes) -> int:
    return (~sum(body)) & 0xFFFF


def build_frame(key: bytes, ap8: bytes, serial: int, src: int, dst: int,
                cmd: int, idx: int, payload: bytes = b"") -> bytes:
    """构造一帧。serial==0 走明文（XOR 掩码 + 反码和），否则走 AES-CTR + CBC-MAC。"""
    body = bytes([src, dst, cmd, idx]) + payload
    hdr = SYNC + bytes([len(payload)])

    if serial == 0:
        mask = aes128_encrypt_block(key, SEED)
        enc = bytes(b ^ mask[i % 16] for i, b in enumerate(body))
        s = _inv_sum16(body)
        tail = b"\x00\x00" + s.to_bytes(2, "little") + b"\x00\x00"
        return hdr + enc + tail

    nonce = _nonce(serial, ap8)
    enc = _ctr(key, nonce, body)
    mac = _mac4(key, nonce, hdr, body)
    return hdr + enc + mac + bytes([(serial >> 8) & 0xFF, serial & 0xFF])


def parse_frame(key: bytes, ap8: bytes, raw: bytes) -> dict:
    """解析一帧，返回 dict（含 plain/serial/cmd/idx/payload）。失败抛 ValueError。"""
    if len(raw) < OVERHEAD:
        raise ValueError("帧太短")
    if raw[:2] != SYNC:
        raise ValueError("同步头错误")
    plen = raw[2]
    if len(raw) != plen + OVERHEAD:
        raise ValueError(f"长度不符：LEN={plen} 实际={len(raw)}")
    tail = len(raw) - 6
    body_enc = raw[3:tail]
    serial = (raw[tail + 4] << 8) | raw[tail + 5]

    if serial == 0:
        mask = aes128_encrypt_block(key, SEED)
        body = bytes(b ^ mask[i % 16] for i, b in enumerate(body_enc))
        s = raw[tail + 2] | (raw[tail + 3] << 8)
        if _inv_sum16(body) != s:
            raise ValueError("明文校验和错误")
        plain = True
    else:
        nonce = _nonce(serial, ap8)
        body = _ctr(key, nonce, body_enc)
        mac = _mac4(key, nonce, raw[:3], body)
        if mac != raw[tail:tail + 4]:
            raise ValueError("MAC 校验失败（密钥或 authParam 不对）")
        plain = False

    return {
        "serial": serial,
        "plain": plain,
        "src": body[0],
        "dst": body[1],
        "cmd": body[2],
        "idx": body[3],
        "payload": body[4:],
    }


# ---------------------------------------------------------------------------
# 寄存器表
# ---------------------------------------------------------------------------

REGS = [
    ("speed",       0x01, 0x26, 2, "车速 km/h ×0.1"),
    ("power",       0x01, 0xBD, 2, "功率 W（i16，负=回收）"),
    ("battery",     0x01, 0xB5, 1, "电量 %"),
    ("voltage",     0x01, 0x33, 2, "电压 V ×0.01"),
    ("dis_status",  0x01, 0xB2, 1, "仪表状态（bit1=锁车）"),
    ("main_power",  0x09, 0x03, 1, "VCU 主电源"),
    ("range_rem",   0x01, 0x25, 2, "剩余续航 km ×0.1"),
    ("range_est",   0x01, 0xAF, 2, "预估续航 km ×0.1"),
    ("trip_dist",   0x01, 0xB9, 4, "单次里程"),
    ("trip_time",   0x01, 0xBA, 2, "运行时长 s"),
    ("trip_max",    0x01, 0x24, 2, "本次极速 km/h ×0.1"),
    ("trip_avg",    0x01, 0x27, 2, "本次均速 km/h ×0.1"),
    ("gear",        0x01, 0x09, 1, "档位"),
    ("nos",         0x01, 0x5E, 1, "NOS"),
    ("tire",        0x04, 0x8A, 10, "胎压胎温（前 b3/50,后 b2/50；温度 -40）"),
]


def cmd_regs(_args) -> int:
    print(f"{'字段':<12}{'板':<6}{'寄存器':<10}{'长度':<6}说明")
    for name, board, reg, ln, desc in REGS:
        print(f"{name:<12}0x{board:02X}  0x{reg:02X}      {ln:<6}{desc}")
    return 0


# ---------------------------------------------------------------------------
# 子命令
# ---------------------------------------------------------------------------

def _hex(s: str) -> bytes:
    return bytes.fromhex(s.replace(" ", "").replace(":", "").replace(",", ""))


def cmd_vectors(_args) -> int:
    ok = True

    def chk(label, got, want):
        nonlocal ok
        good = got == want
        ok = ok and good
        print(f"  {'OK  ' if good else 'FAIL'} {label}: {got.hex().upper()}"
              + ("" if good else f"  期望 {want.hex().upper()}"))

    print("[SHA-1]")
    chk("abc", hashlib.sha1(b"abc").digest(),
        bytes.fromhex("A9993E364706816ABA3E25717850C26C9CD0D89D"))

    print("[AES-128 ECB · FIPS-197 C.1]")
    chk("000102..0F / 001122..FF",
        aes128_encrypt_block(bytes(range(16)), bytes.fromhex(
            "00112233445566778899AABBCCDDEEFF")),
        bytes.fromhex("69C4E0D86A7B0430D8CDB78070B4C55A"))

    print("[AES-128 ECB · 全零]")
    chk("zero/zero", aes128_encrypt_block(bytes(16), bytes(16)),
        bytes.fromhex("66E94BD4EF8A2C3B884CFA59CA342B2E"))

    print("[KDF]")
    n16 = name_key16("N2GZ1234ABCD5678")
    chk("name_key16(16B)", n16, b"N2GZ1234ABCD5678")
    chk("name_key16(后16B)", name_key16("XXN2GZ1234ABCD5678"), b"N2GZ1234ABCD5678")
    print(f"  ...  derive_key(name16, seed) = "
          f"{derive_key(n16, None).hex().upper()}")

    print("\n" + ("全部通过" if ok else "存在失败项"))
    return 0 if ok else 1


def cmd_decode(args) -> int:
    raw = _hex(args.frame)
    name = args.name

    key = _hex(args.key) if args.key else None
    ap = pad16(_hex(args.ap)) if args.ap else bytes(16)

    serial = 0 if len(raw) < 6 else (raw[-2] << 8) | raw[-1]

    if key is None:
        if serial == 0:
            key = derive_key(name_key16(name), None) if name else bytes(16)
        else:
            print("加密帧需要 --key 与 --ap（会话密钥须由 32B 密钥与 authParam 派生）",
                  file=sys.stderr)
            return 2
    elif serial != 0 and len(key) != 16:
        # 与固件一致：会话密钥 = SHA1(pad16(key) || pad16(ap))[0..16]
        key = derive_key(key, ap)

    try:
        r = parse_frame(key, ap, raw)
    except ValueError as exc:
        print(f"解析失败：{exc}")
        return 1

    print(f"serial = {r['serial']}  ({'明文' if r['plain'] else '加密'})")
    print(f"src=0x{r['src']:02X}  dst=0x{r['dst']:02X}  "
          f"cmd=0x{r['cmd']:02X}  idx=0x{r['idx']:02X}")
    print(f"payload({len(r['payload'])}) = {r['payload'].hex().upper()}")

    pl = r["payload"]
    for nm, board, reg, ln, desc in REGS:
        if board == r["src"] and reg == r["idx"]:
            print(f"\n字段：{nm} — {desc}")
            if nm == "speed" and len(pl) >= 2:
                print(f"  车速 = {int.from_bytes(pl[:2], 'little') * 0.1:.1f} km/h")
            elif nm == "power" and len(pl) >= 2:
                print(f"  功率 = {int.from_bytes(pl[:2], 'little', signed=True)} W")
            elif nm == "voltage" and len(pl) >= 2:
                print(f"  电压 = {int.from_bytes(pl[:2], 'little') * 0.01:.2f} V")
            elif nm == "tire" and len(pl) >= 6:
                print(f"  前胎压 = {pl[3] / 50:.2f} bar   后胎压 = {pl[2] / 50:.2f} bar")
                print(f"  前胎温 = {pl[5] - 40} ℃      后胎温 = {pl[4] - 40} ℃")
            break
    return 0


def cmd_mock(args) -> int:
    """生成车机侧应答序列，用于离线调试帧重组与解析。"""
    name = args.name
    ap = _hex(args.ap) if args.ap else bytes(range(0x10, 0x20))
    key = _hex(args.key) if args.key else bytes([0x5A] * 32)
    sn = args.sn.encode()

    # 阶段一：0x5B 明文档（车机 → App），idx=1 表示已配对
    pre = derive_key(name_key16(name), None)
    f = build_frame(pre, bytes(8), 0, 0x04, APP_BOARD, 0x5B, 1, ap + sn)
    print(f.hex().upper())
    print("# 0x5B 预通信响应（明文）", file=sys.stderr)

    # 阶段二：会话密钥从 serial=1 起，App 发的 0x5D 用 2，车机回包用 3
    sess = derive_key(key, ap)
    serial = 3
    f = build_frame(sess, ap[:8], serial, 0x04, APP_BOARD, 0x5D, 1, b"")
    print(f.hex().upper())
    print("# 0x5D 认证通过", file=sys.stderr)

    # 阶段三：若干读回包
    samples = {
        (0x01, 0x26): (300).to_bytes(2, "little"),      # 30.0 km/h
        (0x01, 0xBD): (450).to_bytes(2, "little", signed=True),
        (0x01, 0xB5): bytes([87]),
        (0x01, 0x33): (6120).to_bytes(2, "little"),     # 61.20 V
        (0x01, 0xB2): bytes([0x02]),
        (0x01, 0x25): (420).to_bytes(2, "little"),      # 42.0 km
        (0x01, 0xB9): (137).to_bytes(2, "little"),      # 13.7 km
        (0x01, 0xBA): (1024).to_bytes(2, "little"),
        (0x01, 0x24): (412).to_bytes(2, "little"),
        (0x01, 0x27): (186).to_bytes(2, "little"),
        (0x01, 0x09): bytes([2]),
        (0x09, 0x03): bytes([1]),
    }
    for (board, reg), payload in samples.items():
        serial += 1
        print(build_frame(sess, ap[:8], serial, board, APP_BOARD, 0x04, reg,
                         payload).hex().upper())

    # 胎压：10 字节，前 b3/50 后 b2/50，温度 -40
    tire = bytes([0, 0, 250, 240, 65, 68, 0, 0, 0, 0])
    serial += 1
    print(build_frame(sess, ap[:8], serial, 0x04, APP_BOARD, 0x04, 0x8A,
                     tire).hex().upper())

    print(f"# 共 {serial - 2} 帧；会话密钥 = {sess.hex().upper()}", file=sys.stderr)
    return 0


# ---------------------------------------------------------------------------

def main(argv=None) -> int:
    p = argparse.ArgumentParser(
        description="ESP32-NBDASH 参考实现（九号 BLE 遥测协议）")
    sub = p.add_subparsers(dest="cmd", required=True)

    sp = sub.add_parser("vectors", help="打印算法自检向量")
    sp.set_defaults(func=cmd_vectors)

    sp = sub.add_parser("regs", help="打印寄存器表")
    sp.set_defaults(func=cmd_regs)

    sp = sub.add_parser("decode", help="解码一条抓到的帧")
    sp.add_argument("--frame", required=True, help="十六进制帧")
    sp.add_argument("--name", help="车机广播名")
    sp.add_argument("--key", help="32 字节密钥（十六进制）")
    sp.add_argument("--ap", help="16 字节 authParam（十六进制）")
    sp.set_defaults(func=cmd_decode)

    sp = sub.add_parser("mock", help="生成车机侧应答帧序列")
    sp.add_argument("--name", required=True, help="车机广播名")
    sp.add_argument("--sn", default="SN123456", help="车辆 SN（默认 SN123456）")
    sp.add_argument("--key", help="32 字节密钥（十六进制）")
    sp.add_argument("--ap", help="16 字节 authParam（十六进制）")
    sp.set_defaults(func=cmd_mock)

    args = p.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
