# -*- coding: utf-8 -*-
"""咪咕 CM GamePad 私有帧协议解析（纯标准库，无 Windows / 硬件依赖）。

一帧 12 字节：FF 09 82 | B1 | B2 | LX | LY | RX | RY | BATT | CHK | 55
  B1  0x01 LB  0x02 LT  0x04 UP    0x08 DOWN  0x10 LEFT  0x20 RIGHT  0x40 RB  0x80 RT
  B2  0x01 A   0x02 B   0x04 X     0x08 Y     0x10 咪咕键 0x20 BACK    0x40 START 0x80 POWER
  摇杆 0..255，中位约 128，推上 Y 数值变小。
  BATT <=100 为电量百分比，0xFF 为充电中。

坐标约定（重要）：Linux ABS_X / ABS_Y 与 SDL / Xbox 布局一致，右为正、下为正。
XInput 的 Y 向上为正，所以 Windows 端 ly 取了负号；Linux 这里不取负号（推上 Y 为负 = 向上）。
"""
HEAD = b"\xff\x09\x82"
FRAME_LEN = 12

B1 = {
    0x01: "LB", 0x02: "LT", 0x04: "UP", 0x08: "DOWN",
    0x10: "LEFT", 0x20: "RIGHT", 0x40: "RB", 0x80: "RT",
}
B2 = {
    0x01: "A", 0x02: "B", 0x04: "X", 0x08: "Y",
    0x10: "GUIDE", 0x20: "BACK", 0x40: "START", 0x80: "POWER",
}

# Linux input-event-codes.h 常量
EV_SYN = 0x00
EV_KEY = 0x01
EV_ABS = 0x03
SYN_REPORT = 0x00

ABS_X = 0x00
ABS_Y = 0x01
ABS_Z = 0x02       # LT 扳机轴
ABS_RX = 0x03
ABS_RY = 0x04
ABS_RZ = 0x05      # RT 扳机轴
ABS_HAT0X = 0x10
ABS_HAT0Y = 0x11

ABS_MIN = -32768
ABS_MAX = 32767

# 目标键名 -> Linux 键码（Xbox 360 布局，SDL 标准映射）
NAME_TO_KEY = {
    "A": 0x130,      # BTN_SOUTH
    "B": 0x131,      # BTN_EAST
    "X": 0x132,      # BTN_WEST
    "Y": 0x133,      # BTN_NORTH
    "LB": 0x136,     # BTN_TL
    "RB": 0x137,     # BTN_TR
    "BACK": 0x13A,   # BTN_SELECT
    "START": 0x13B,  # BTN_START
    "L3": 0x13D,     # BTN_THUMBL
    "R3": 0x13E,     # BTN_THUMBR
}

# 目标键名 -> 咪咕原始键名（沿用 Windows 版 MAP_MIGU_DEF：咪咕键->R3，POWER->L3）
DEFAULT_MAP = {
    "A": "A", "B": "B", "X": "X", "Y": "Y",
    "LB": "LB", "RB": "RB", "LT": "LT", "RT": "RT",
    "UP": "UP", "DOWN": "DOWN", "LEFT": "LEFT", "RIGHT": "RIGHT",
    "BACK": "BACK", "START": "START",
    "R3": "GUIDE", "L3": "POWER",
}

UINPUT_ABS_RANGES = (
    (ABS_X, ABS_MIN, ABS_MAX),
    (ABS_Y, ABS_MIN, ABS_MAX),
    (ABS_Z, 0, 255),
    (ABS_RX, ABS_MIN, ABS_MAX),
    (ABS_RY, ABS_MIN, ABS_MAX),
    (ABS_RZ, 0, 255),
    (ABS_HAT0X, -1, 1),
    (ABS_HAT0Y, -1, 1),
)


def frame_ok(f):
    if not f or len(f) != FRAME_LEN:
        return False
    if f[0] != 0xFF or f[1] != 0x09 or f[2] != 0x82 or f[11] != 0x55:
        return False
    return ((0x1000 - (sum(f[2:10]) & 0xFF)) & 0xFF) == f[10]


def make_frame(b1=0, b2=0, lx=128, ly=128, rx=128, ry=128, batt=100):
    """构造一帧（自检与本地模拟用）。"""
    f = bytearray([0xFF, 0x09, 0x82, b1 & 0xFF, b2 & 0xFF,
                   int(lx) & 0xFF, int(ly) & 0xFF, int(rx) & 0xFF, int(ry) & 0xFF,
                   int(batt) & 0xFF, 0, 0x55])
    f[10] = (0x1000 - (sum(f[2:10]) & 0xFF)) & 0xFF
    return bytes(f)


def extract_frames(buf, data):
    """增量字节流组帧。返回 (合法帧列表, 剩余未凑齐字节)。

    校验失败只前进 1 字节重新找 HEAD（Windows 版一次丢 12 字节，错位时会连续丢好帧）。
    """
    if data:
        buf = bytes(buf) + bytes(data)
    if len(buf) > 65536:
        buf = buf[-64:]
    out = []
    while True:
        i = buf.find(HEAD)
        if i < 0:
            # 末尾保留可能是下一帧 HEAD 前缀的片段
            if buf.endswith(HEAD[:2]):
                return out, HEAD[:2]
            if buf.endswith(HEAD[:1]):
                return out, HEAD[:1]
            return out, b""
        if i:
            buf = buf[i:]
        if len(buf) < FRAME_LEN:
            return out, buf
        f = buf[:FRAME_LEN]
        if frame_ok(f):
            out.append(f)
            buf = buf[FRAME_LEN:]
        else:
            buf = buf[1:]


def _axis(v):
    d = (int(v) - 128) / (127.0 if int(v) >= 128 else 128.0)
    return max(-1.0, min(1.0, d))


def _dz(x, dz):
    if abs(x) < dz:
        return 0.0
    if dz >= 1.0:
        return 1.0 if x > 0 else -1.0
    s = (abs(x) - dz) / (1.0 - dz)
    return (1.0 if x > 0 else -1.0) * min(1.0, s)


def _to_abs(x):
    return int(round(max(-1.0, min(1.0, x)) * ABS_MAX))


def neutral_state():
    return {
        "keys": {code: False for code in NAME_TO_KEY.values()},
        "hatx": 0, "haty": 0,
        "lx": 0, "ly": 0, "rx": 0, "ry": 0,
        "lt": 0, "rt": 0,
    }


def decode_frame(f, mapping=None, dz_l=0.12, dz_r=0.12):
    """一帧 -> 虚拟手柄状态（Linux 键码 / 轴值 / 十字 hat）。"""
    raw = set()
    for bit, name in B1.items():
        if f[3] & bit:
            raw.add(name)
    for bit, name in B2.items():
        if f[4] & bit:
            raw.add(name)
    mp = mapping or DEFAULT_MAP
    targets = set(t for t, s in mp.items() if s in raw)

    keys = {code: (name in targets) for name, code in NAME_TO_KEY.items()}
    hatx = (1 if "RIGHT" in targets else 0) - (1 if "LEFT" in targets else 0)
    haty = (1 if "DOWN" in targets else 0) - (1 if "UP" in targets else 0)

    lx = _to_abs(_dz(_axis(f[5]), dz_l))
    ly = _to_abs(_dz(_axis(f[6]), dz_l))
    rx = _to_abs(_dz(_axis(f[7]), dz_r))
    ry = _to_abs(_dz(_axis(f[8]), dz_r))
    lt = 255 if "LT" in targets else 0
    rt = 255 if "RT" in targets else 0
    return {"keys": keys, "hatx": hatx, "haty": haty,
            "lx": lx, "ly": ly, "rx": rx, "ry": ry, "lt": lt, "rt": rt}


def battery_info(f):
    """返回 (percent 或 None, charging bool)。"""
    b = f[9]
    if b == 0xFF:
        return None, True
    if b <= 100:
        return b, False
    return None, False


def is_migu_name(name):
    low = (name or "").lower()
    return any(w in low for w in ("cmgame", "gamepad", "migu", "cm game", "咪咕"))
