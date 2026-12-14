#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
生成 luadb/lock.png —— 锁车画面左侧的白色小锁(34x44, RGBA 透明底)

为什么用位图而不是 lv_arc 现拼:
  实机反馈"锁的上部显示不全"。lv_arc 的半径按对象外框推导, 5px 描边会顶到
  外框边缘被裁掉一圈圆弧; 而锁梁是细笔画, 被裁 2px 就明显少一段。
  位图一次画准, 也不再依赖 arc 的半径/裁剪行为。

用法(在 nbdash/uidesign 下):
  python previews/_gen_lock.py            # 写 car 同目录的 lock.png
"""
import struct, zlib, math, os

W, H = 40, 52
SS = 8                              # 每像素 8x8 超采样抗锯齿
FILL = (0xE8, 0xF1, 0xF6)           # 与主题 text 同色(看起来就是白)

# 几何(单位: 屏幕像素, 原点在图标左上角)
BODY = (3.0, 22.0, 37.0, 48.0)      # 锁体圆角矩形 x1,y1,x2,y2
BODY_R = 8.0
SH_CX, SH_CY = 20.0, 17.0           # 锁梁圆心
SH_RO, SH_RI = 13.0, 6.5            # 锁梁外/内半径(6.5px 笔画, 1x 下也看得清)
LEG_TOP = 16.0                      # 锁梁腿顶部(与半圆相接)
LEG_BOT = 26.0                      # 锁梁腿插进锁体的深度
KEYHOLE = (17.5, 29.0, 22.5, 41.0)  # 钥匙孔(从锁体里挖掉) x1,y1,x2,y2
KEYHOLE_R = 2.5


def rrect(x, y, box, r):
    """矩形内部 + 圆角: 返回是否在圆角矩形内"""
    x1, y1, x2, y2 = box
    cx = min(max(x, x1 + r), x2 - r)
    cy = min(max(y, y1 + r), y2 - r)
    if x1 <= x <= x2 and y1 + r <= y <= y2 - r:
        return True
    if x1 + r <= x <= x2 - r and y1 <= y <= y2:
        return True
    return (x - cx) ** 2 + (y - cy) ** 2 <= r * r


def inside(x, y):
    # 锁体
    if rrect(x, y, BODY, BODY_R):
        # 钥匙孔(挖空)
        if rrect(x, y, KEYHOLE, KEYHOLE_R):
            return False
        return True
    # 锁梁: 上半圆环 + 两条腿
    if y <= SH_CY:                                # 上半圆(圆心以上)
        d = math.hypot(x - SH_CX, y - SH_CY)
        if SH_RI <= d <= SH_RO:
            return True
    if SH_CY <= y <= LEG_BOT:                     # 两条直腿(插进锁体)
        if (SH_CX - SH_RO <= x <= SH_CX - SH_RI) or (SH_CX + SH_RI <= x <= SH_CX + SH_RO):
            return True
    return False


def render():
    rows = []
    for py in range(H):
        row = bytearray()
        row.append(0)  # filter type 0
        for px in range(W):
            hit = 0
            for sy in range(SS):
                for sx in range(SS):
                    x = px + (sx + 0.5) / SS
                    y = py + (sy + 0.5) / SS
                    if inside(x, y):
                        hit += 1
            a = int(round(255 * hit / (SS * SS)))
            row += bytes((FILL[0], FILL[1], FILL[2], a))
        rows.append(bytes(row))
    return b"".join(rows)


def chunk(tag, data):
    return (struct.pack(">I", len(data)) + tag + data +
            struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))


def main():
    raw = render()
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9))
    png += chunk(b"IEND", b"")
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lock.png")
    out = os.path.normpath(out)
    with open(out, "wb") as f:
        f.write(png)
    print("written", out, len(png), "bytes", W, "x", H)


if __name__ == "__main__":
    main()
