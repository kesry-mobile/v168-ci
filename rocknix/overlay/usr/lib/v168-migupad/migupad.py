#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""V168 咪咕手柄中间层守护进程（仅 Linux 标准库）。

设计边界（与用户约定）：
  - 只接管 /storage/.config/v168-migupad.json 里 1P / 2P 明确绑定的 MAC。
    槽位 MAC 为空 = 该槽位完全不碰（不扫描、不配对、不连接、不建虚拟手柄）。
  - 不自动识别附近手柄、不自动顶替：连不上只针对该 MAC 低频重试。
  - 配对仅在本守护针对绑定 MAC 调用 pair 时临时注册 bluetoothctl agent，配对完退出进程释放，
    绝不常驻 default-agent 影响系统里其它蓝牙设备配对。
  - 虚拟手柄（uinput）只在至少一只已绑定咪咕在线时按 1P -> 2P 顺序创建已绑定槽位的节点，
    全部离线超过 5 秒后销毁 —— 不在无咪咕手柄时触发 RetroArch 隐藏屏幕触摸手柄。
  - 在线槽位数写 /run/v168-migupad-online，供软休眠唤醒脚本与普通蓝牙手柄回连一起计数唤醒。
"""
import ctypes
import errno
import fcntl
import json
import os
import queue
import re
import select
import signal
import struct
import subprocess
import sys
import threading
import time

sys.dont_write_bytecode = True

import migu_proto as proto  # noqa: E402

CFG_PATH = os.environ.get("MIGUPAD_CFG", "/storage/.config/v168-migupad.json")
STATUS_PATH = os.environ.get("MIGUPAD_STATUS", "/run/v168-migupad-status.json")
ONLINE_FILE = os.environ.get("MIGUPAD_ONLINE_FILE", "/run/v168-migupad-online")
SCAN_REQ = os.environ.get("MIGUPAD_SCAN_REQ", "/run/v168-migupad-scan-req")
SCAN_RES = os.environ.get("MIGUPAD_SCAN_RES", "/run/v168-migupad-scan.json")
CHAN_MEM_PATH = os.environ.get("MIGUPAD_CHAN_MEM", "/storage/.config/v168-migupad-channels.json")
SLEEP_FLAG = os.environ.get("MIGUPAD_SLEEP_FLAG", "/tmp/v168-sleep-on")
UINPUT_PATH = os.environ.get("MIGUPAD_UINPUT", "")

CONN_LOCK = threading.Lock()   # 仅串行化“建立链路”，不包已连接后的读数据
PAIR_LOCK = threading.Lock()   # 蓝牙认证配对全局串行

# ioctl（linux/uinput.h）
UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_SET_ABSBIT = 0x40045567
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502

EV_KEY = 0x01
EV_ABS = 0x03
EV_SYN = 0x00

_MAC_LINE_RE = re.compile(r"Device\s+([0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5})\s*(.*)")


def log(msg):
    print("[migupad] %s %s" % (time.strftime("%H:%M:%S"), msg), flush=True)


def normalize_mac(s):
    if not s:
        return ""
    h = "".join(c for c in str(s) if c.isalnum()).upper()
    if len(h) != 12:
        return ""
    try:
        int(h, 16)
    except ValueError:
        return ""
    return ":".join(h[i:i + 2] for i in range(0, 12, 2))


def read_config(path=None):
    path = path or CFG_PATH
    try:
        with open(path, "r", encoding="utf-8") as f:
            d = json.load(f)
    except Exception:
        d = {}
    if not isinstance(d, dict):
        d = {}
    out = {}
    for slot in ("p1", "p2"):
        sub = d.get(slot)
        mac = normalize_mac(sub.get("mac")) if isinstance(sub, dict) else ""
        out[slot] = {"mac": mac}
    return out


def atomic_write(path, text):
    d = os.path.dirname(path)
    if d:
        os.makedirs(d, exist_ok=True)
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)


# ---------------------------------------------------------------- uinput 虚拟手柄
class UinputDevice:
    """一只 Xbox 360 布局的 uinput 手柄。"""

    NAME = b"Xbox 360 Controller"

    def __init__(self, path=None):
        self.fd = None
        self.sent = None
        p = path or find_uinput()
        if not p:
            raise OSError(2, "找不到 /dev/uinput")
        fd = os.open(p, os.O_WRONLY | os.O_NONBLOCK)
        try:
            self._setup(fd)
            os.write(fd, self.build_user_dev())
            fcntl.ioctl(fd, UI_DEV_CREATE)
        except Exception:
            os.close(fd)
            raise
        self.fd = fd
        time.sleep(0.05)
        self.apply_state(proto.neutral_state())

    @staticmethod
    def build_user_dev():
        absmax = [0] * 64
        absmin = [0] * 64
        for code, lo, hi in proto.UINPUT_ABS_RANGES:
            absmin[code] = lo
            absmax[code] = hi
        hdr = struct.pack("80sHHHHI", UinputDevice.NAME, 0x03, 0x045E, 0x028E, 0x0114, 0)
        arr = struct.pack("<256i", *(absmax + absmin + [0] * 64 + [0] * 64))
        blob = hdr + arr
        assert len(blob) == 1116, len(blob)
        return blob

    def _setup(self, fd):
        for ev in (EV_KEY, EV_ABS):
            fcntl.ioctl(fd, UI_SET_EVBIT, ev)
        for code in proto.NAME_TO_KEY.values():
            fcntl.ioctl(fd, UI_SET_KEYBIT, code)
        for code, _lo, _hi in proto.UINPUT_ABS_RANGES:
            fcntl.ioctl(fd, UI_SET_ABSBIT, code)

    @staticmethod
    def _ev(ev_type, code, value):
        # arm64/x86_64 的 timeval 两个 long 都是 8 字节，总 24 字节
        return struct.pack("qqHHi", 0, 0, ev_type, code, int(value))

    def apply_state(self, st):
        if self.fd is None:
            return
        prev = self.sent
        out = bytearray()
        for code, down in st["keys"].items():
            if prev is None or prev["keys"].get(code) != down:
                out += self._ev(EV_KEY, code, 1 if down else 0)
        for key, code in (("hatx", proto.ABS_HAT0X), ("haty", proto.ABS_HAT0Y),
                          ("lx", proto.ABS_X), ("ly", proto.ABS_Y),
                          ("rx", proto.ABS_RX), ("ry", proto.ABS_RY),
                          ("lt", proto.ABS_Z), ("rt", proto.ABS_RZ)):
            if prev is None or prev[key] != st[key]:
                out += self._ev(EV_ABS, code, st[key])
        if prev is None or out:
            out += self._ev(EV_SYN, proto.SYN_REPORT, 0)
            try:
                os.write(self.fd, bytes(out))
            except OSError:
                pass
            self.sent = _copy_state(st)

    def close(self):
        if self.fd is None:
            return
        try:
            self.apply_state(proto.neutral_state())
        except Exception:
            pass
        try:
            fcntl.ioctl(self.fd, UI_DEV_DESTROY)
        except Exception:
            pass
        try:
            os.close(self.fd)
        except Exception:
            pass
        self.fd = None


def find_uinput():
    if UINPUT_PATH:
        return UINPUT_PATH
    for p in ("/dev/uinput", "/dev/input/uinput"):
        if os.path.exists(p):
            return p
    return None


def _copy_state(st):
    d = {k: st[k] for k in ("hatx", "haty", "lx", "ly", "rx", "ry", "lt", "rt")}
    d["keys"] = dict(st["keys"])
    return d


class VirtualPadSet:
    """按需、固定顺序（1P->2P）维护 uinput 节点；并维护软休眠唤醒用的在线计数文件。"""

    def __init__(self, factory=None, online_file=None, clock=None, grace_s=5.0):
        self.factory = factory or UinputDevice
        self.online_file = online_file or ONLINE_FILE
        self.clock = clock or time.monotonic
        self.grace_s = grace_s
        self.lock = threading.RLock()
        self.gen = {"p1": 0, "p2": 0}   # 代际号：旧 worker 晚退时不许改新 worker 的在线状态
        self.bound = {"p1": False, "p2": False}
        self.online = {"p1": False, "p2": False}
        self.states = {"p1": proto.neutral_state(), "p2": proto.neutral_state()}
        self.pads = {"p1": None, "p2": None}
        self.last_on_ts = self.clock()
        self._write_online_count()

    def set_bound(self, slot, bound, new_gen=None):
        with self.lock:
            if new_gen is not None:
                self.gen[slot] = new_gen
            self.bound[slot] = bool(bound)
            self._reconcile_locked()

    def set_online(self, slot, on, gen=None):
        with self.lock:
            if gen is not None and gen != self.gen[slot]:
                return
            was = self.online[slot]
            self.online[slot] = bool(on)
            if not on:
                self.states[slot] = proto.neutral_state()
                if self.pads[slot] is not None:
                    self.pads[slot].apply_state(self.states[slot])
            self._reconcile_locked()
            if was != self.online[slot]:
                self._write_online_count()

    def report(self, slot, st):
        with self.lock:
            if not self.online[slot]:
                return
            self.states[slot] = st
            if self.pads[slot] is not None:
                self.pads[slot].apply_state(st)

    def online_count(self):
        with self.lock:
            return sum(1 for s in ("p1", "p2") if self.bound[s] and self.online[s])

    def _write_online_count(self):
        n = sum(1 for s in ("p1", "p2") if self.bound[s] and self.online[s])
        try:
            atomic_write(self.online_file, "%d\n" % n)
        except OSError:
            pass

    def _reconcile_locked(self):
        now = self.clock()
        any_on = self.online["p1"] or self.online["p2"]
        if any_on:
            self.last_on_ts = now
            for s in ("p1", "p2"):
                if self.bound[s] and self.pads[s] is None:
                    try:
                        self.pads[s] = self.factory()
                        self.pads[s].apply_state(self.states[s])
                    except OSError as e:
                        self.pads[s] = None
                        log("创建 %s uinput 失败：%s" % (s, e))
                elif not self.bound[s] and self.pads[s] is not None:
                    self._destroy_slot(s)
            # 已绑定但离线的槽位保持中立空状态
            for s in ("p1", "p2"):
                if self.pads[s] is not None and not self.online[s]:
                    self.pads[s].apply_state(proto.neutral_state())
        else:
            if any(self.pads.values()) and now - self.last_on_ts >= self.grace_s:
                for s in ("p1", "p2"):
                    self._destroy_slot(s)

    def _destroy_slot(self, s):
        try:
            self.pads[s].close()
        except Exception:
            pass
        self.pads[s] = None

    def shutdown(self):
        with self.lock:
            for s in ("p1", "p2"):
                self._destroy_slot(s)
            try:
                atomic_write(self.online_file, "0\n")
            except OSError:
                pass


# ---------------------------------------------------------------- 蓝牙配对（临时 agent）
def bt_power_on():
    try:
        subprocess.run(["bluetoothctl", "power", "on"], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=6, check=False)
    except Exception:
        pass


def bluetooth_ready():
    if not os.path.isdir("/sys/class/bluetooth/hci0"):
        return False
    try:
        r = subprocess.run(["bluetoothctl", "show"], capture_output=True,
                           text=True, timeout=6, check=False)
        return r.returncode == 0 and "Controller" in (r.stdout or "")
    except Exception:
        return False


def is_paired(mac):
    try:
        r = subprocess.run(["bluetoothctl", "info", mac], capture_output=True,
                           text=True, timeout=8, check=False)
        return "Paired: yes" in (r.stdout or "")
    except Exception:
        return False


def _spawn_bluetoothctl():
    return subprocess.Popen(["bluetoothctl"], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, bufsize=1)


def _writer(proc):
    def send(s):
        try:
            proc.stdin.write(s)
            proc.stdin.flush()
            return True
        except Exception:
            return False
    return send


def _line_reader(proc, q):
    try:
        for line in proc.stdout:
            q.put(line.rstrip("\r\n"))
    except Exception:
        pass
    finally:
        try:
            q.put(None)
        except Exception:
            pass


def pair_device(mac, stop_event, timeout_s=45.0):
    """只对 mac 做 PIN 0000 配对；临时 bluetoothctl agent 用完即退出释放，不影响其它设备。"""
    bt_power_on()
    proc = _spawn_bluetoothctl()
    q = queue.Queue()
    th = threading.Thread(target=_line_reader, args=(proc, q), daemon=True)
    th.start()
    send = _writer(proc)
    ok = False
    t0 = time.time()
    try:
        send("power on\n")
        send("agent KeyboardDisplay\n")
        send("default-agent\n")
        send("scan on\n")
        deadline = t0 + timeout_s
        paired_sent = False
        while time.time() < deadline and not stop_event.is_set():
            now = time.time()
            if not paired_sent and (now - t0 >= 6.0):
                send("scan off\n")
                send("pair %s\n" % mac)
                paired_sent = True
            try:
                line = q.get(timeout=0.4)
            except queue.Empty:
                continue
            if line is None:
                break
            if mac.lower() in line.lower() and not paired_sent:
                send("scan off\n")
                send("pair %s\n" % mac)
                paired_sent = True
            if "Enter PIN code" in line or "Enter passkey" in line:
                send("0000\n")
            elif ("Confirm passkey" in line or "Accept pairing" in line
                  or "Authorize service" in line):
                send("yes\n")
            if "Pairing successful" in line:
                ok = True
                break
            if ("Failed to pair" in line or "Pairing rejected" in line
                    or "AuthenticationFailed" in line or "AuthenticationCanceled" in line):
                ok = False
                break
        if not ok and is_paired(mac):
            ok = True
        return ok
    finally:
        send("quit\n")
        try:
            proc.stdin.close()
        except Exception:
            pass
        try:
            proc.wait(timeout=3)
        except Exception:
            proc.kill()
            try:
                proc.wait(timeout=2)
            except Exception:
                pass


# ---------------------------------------------------------------- 非阻塞 RFCOMM socket
_LIBC = ctypes.CDLL(None, use_errno=True)
_LIBC.socket.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_int]
_LIBC.socket.restype = ctypes.c_int
_LIBC.connect.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint]
_LIBC.connect.restype = ctypes.c_int
_LIBC.getsockopt.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_int,
                            ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint)]
_LIBC.getsockopt.restype = ctypes.c_int

AF_BLUETOOTH = 31
BTPROTO_RFCOMM = 3
SOCK_STREAM = 1


def rfcomm_connect(mac_str, channel, timeout_s=4.0):
    """非阻塞 AF_BLUETOOTH/BTPROTO_RFCOMM connect + select 超时，返回非阻塞 fd（失败抛 OSError）。"""
    h = mac_str.replace(":", "")
    bdaddr_le = bytes.fromhex(h)[::-1]
    addr = struct.pack("<H6sB", AF_BLUETOOTH, bdaddr_le, int(channel))
    assert len(addr) == 9
    fd = _LIBC.socket(AF_BLUETOOTH, SOCK_STREAM, BTPROTO_RFCOMM)
    if fd < 0:
        en = ctypes.get_errno()
        raise OSError(en, os.strerror(en))
    try:
        os.set_blocking(fd, False)
        buf = ctypes.create_string_buffer(addr, len(addr))
        rc = _LIBC.connect(fd, buf, len(addr))
        if rc != 0:
            en = ctypes.get_errno()
            if en not in (errno.EINPROGRESS, errno.EWOULDBLOCK, errno.EAGAIN):
                raise OSError(en, os.strerror(en))
            _r, w, _x = select.select([], [fd], [], timeout_s)
            if not w:
                raise OSError(errno.ETIMEDOUT, "RFCOMM connect 超时（手柄未应答/在休眠）")
            err = ctypes.c_int(0)
            ln = ctypes.c_uint(4)
            if _LIBC.getsockopt(fd, 1, 0, ctypes.byref(err), ctypes.byref(ln)) != 0:  # SOL_SOCKET, SO_ERROR
                en = ctypes.get_errno()
                raise OSError(en, os.strerror(en))
            if err.value != 0:
                raise OSError(err.value, os.strerror(err.value))
        return fd
    except Exception:
        try:
            os.close(fd)
        except OSError:
            pass
        raise


def chan_candidates(hint):
    seq = []
    for c in ([hint] if hint else []) + [5] + list(range(1, 21)):
        c = int(c)
        if c > 0 and c not in seq:
            seq.append(c)
    return seq


def open_link(mac, chan_hint=None, budget=15.0, chan_timeout=4.0, probe_s=0.9, logfn=log):
    """连接并验证通道真的吐合法咪咕帧。返回 (ch, fd, 剩余字节)。失败抛 OSError。"""
    chans = chan_candidates(chan_hint)
    deadline = time.time() + budget
    timeouts = 0
    refused = 0
    last_en = errno.ETIMEDOUT
    for ch in chans:
        rem_t = deadline - time.time()
        if rem_t <= 0.5 or timeouts >= 2:
            break
        to = min(chan_timeout, max(0.5, rem_t))
        try:
            fd = rfcomm_connect(mac, ch, timeout_s=to)
        except OSError as e:
            en = e.errno or errno.ETIMEDOUT
            last_en = en
            if en in (errno.ETIMEDOUT, errno.EHOSTUNREACH, errno.ENETUNREACH, errno.ECONNABORTED):
                timeouts += 1
                logfn("%s ch%d 超时/不可达（errno=%d）" % (mac, ch, en))
                if timeouts >= 2:
                    logfn("%s 连续超时 %d 次（多半休眠/未开机），收手退避" % (mac, timeouts))
                    break
            else:
                refused += 1
            continue
        # connect 成功，验证有咪咕帧（raw 保留全部已收原始字节，交回读循环统一消费，不丢首帧）
        raw = b""
        t0 = time.time()
        got_valid = False
        while time.time() - t0 < probe_s:
            _r, _w, _x = select.select([fd], [], [], max(0.05, probe_s - (time.time() - t0)))
            if not _r:
                break
            try:
                d = os.read(fd, 4096)
            except OSError:
                break
            if not d:
                break
            raw += d
            if len(raw) > 65536:
                raw = raw[-64:]
            frames, _rest = proto.extract_frames(b"", raw)
            if frames:
                got_valid = True
                break
        if got_valid:
            return ch, fd, raw
        try:
            os.close(fd)
        except OSError:
            pass
        logfn("%s ch%d 已连接但 %.1fs 内无咪咕帧，跳过" % (mac, ch, probe_s))
    raise OSError(last_en, "未找到 %s 的数据流（超时 %d，被拒/无数据通道累计 %d）" % (mac, timeouts, refused))


# ---------------------------------------------------------------- 单槽位工作线程
class SlotWorker(threading.Thread):
    def __init__(self, slot, mac, vpad, chan_store, gen=0):
        super().__init__(name="migu-" + slot, daemon=True)
        self.slot = slot
        self.gen = gen
        self.label = "1P" if slot == "p1" else "2P"
        self.mac = mac
        self.vpad = vpad
        self.chan_store = chan_store   # dict mac->ch，带锁由调用方保证只本模块改
        self.stop_event = threading.Event()
        self.st = {"mac": mac, "state": "off", "text": "未连接", "channel": 0,
                   "batt": None, "charging": False, "fps": 0}

    def snapshot(self):
        d = dict(self.st)
        return d

    def _set(self, state, text, **kw):
        self.st.update(kw)
        self.st["state"] = state
        self.st["text"] = text

    def stop(self):
        self.stop_event.set()

    def run(self):
        try:
            self._run()
        except Exception as e:      # 兜底不让守护整体崩掉
            log("%s 线程异常退出：%r" % (self.label, e))
            self.vpad.set_online(self.slot, False, self.gen)
            self._set("error", "异常：" + str(e)[:24])
        finally:
            self.vpad.set_online(self.slot, False, self.gen)

    def _run(self):
        backoff = 1.0
        reconn = 0
        while not self.stop_event.is_set():
            if not bluetooth_ready():
                self._set("wait_bt", "等待蓝牙…")
                self.stop_event.wait(3.0)
                continue
            bt_power_on()
            if not is_paired(self.mac):
                self._set("pairing", "配对中…")
                log("%s 目标 %s 未配对，开始 PIN 0000 配对" % (self.label, self.mac))
                got_pair = False
                if PAIR_LOCK.acquire(timeout=5):
                    try:
                        if not is_paired(self.mac) and not self.stop_event.is_set():
                            got_pair = pair_device(self.mac, self.stop_event, timeout_s=45.0)
                        else:
                            got_pair = is_paired(self.mac)
                    finally:
                        PAIR_LOCK.release()
                if self.stop_event.is_set():
                    break
                if not got_pair:
                    self._set("pair_fail", "配对失败，重试中")
                    log("%s %s 配对未成功，8 秒后重试" % (self.label, self.mac))
                    self.stop_event.wait(8.0)
                    continue
                log("%s %s 配对完成" % (self.label, self.mac))

            hint = self.chan_store.get(self.mac)
            self._set("connecting", "连接中…")
            link = None
            err_msg = ""
            with CONN_LOCK:
                if not self.stop_event.is_set():
                    try:
                        link = open_link(self.mac, chan_hint=hint,
                                         logfn=lambda m: log("%s %s" % (self.label, m)))
                    except OSError as e:
                        link = None
                        err_msg = str(e)
            if self.stop_event.is_set():
                if link:
                    try:
                        os.close(link[1])
                    except OSError:
                        pass
                break
            if link is None:
                reconn += 1
                sleeping = os.path.exists(SLEEP_FLAG)
                limit = 6.0 if sleeping else 4.0
                backoff = min(limit, max(1.0, backoff * 1.5))
                self._set("wait_pad", "等待手柄（回连 %d）" % reconn)
                log("%s 暂未连上 %s（%s），%.1fs 后重试" % (self.label, self.mac, err_msg[:40], backoff))
                self.stop_event.wait(backoff)
                continue

            ch, fd, buf = link
            backoff = 1.0
            self.chan_store[self.mac] = ch
            self.chan_store.save()
            self.vpad.set_online(self.slot, True, self.gen)
            self._set("on", "已连接", channel=ch)
            log("%s 已连接 %s ch%d（第 %d 次尝试后）" % (self.label, self.mac, ch, reconn + 1))
            self._read_loop(fd, buf)
            try:
                os.close(fd)
            except OSError:
                pass
            self.vpad.set_online(self.slot, False, self.gen)
            if not self.stop_event.is_set():
                self._set("connecting", "回连中…")
                self.stop_event.wait(0.4)
        self._set("off", "未连接")

    def _read_loop(self, fd, buf):
        last_rx = time.time()
        released = False
        fps_cnt = 0
        fps_t = last_rx
        batt, charging = None, False
        initial = buf or b""
        while not self.stop_event.is_set():
            if initial:
                frames, buf = proto.extract_frames(b"", initial)
                initial = b""
                for f in frames:
                    self.vpad.report(self.slot, proto.decode_frame(f))
                    released = False
                    last_rx = time.time()
                    fps_cnt += 1
                    batt, charging = proto.battery_info(f)
            now = time.time()
            silent = now - last_rx
            if silent > 3.0:
                log("%s 超过 3 秒无数据，重连" % self.label)
                return
            if silent > 1.5 and not released:
                self.vpad.report(self.slot, proto.neutral_state())
                released = True
            _r, _w, _x = select.select([fd], [], [], 0.1)
            if not _r:
                continue
            try:
                d = os.read(fd, 4096)
            except OSError as e:
                log("%s 读取断开：%s" % (self.label, e.strerror or e))
                return
            if not d:
                log("%s 对端关闭连接" % self.label)
                return
            frames, buf = proto.extract_frames(buf, d)
            for f in frames:
                st = proto.decode_frame(f)
                self.vpad.report(self.slot, st)
                released = False
                last_rx = time.time()
                fps_cnt += 1
                batt, charging = proto.battery_info(f)
            now = time.time()
            if now - fps_t >= 1.0:
                fps = round(fps_cnt / max(0.001, now - fps_t), 1)
                fps_cnt = 0
                fps_t = now
                self.st["fps"] = fps
                self.st["batt"] = batt
                self.st["charging"] = charging


# ---------------------------------------------------------------- 扫描与通道记忆
class ChanStore(dict):
    def __init__(self, path):
        super().__init__()
        self.path = path
        try:
            with open(path, "r", encoding="utf-8") as f:
                d = json.load(f)
            if isinstance(d, dict):
                for k, v in d.items():
                    mk = normalize_mac(k)
                    if mk and isinstance(v, int) and 1 <= v <= 30:
                        self[mk] = v
        except Exception:
            pass

    def save(self):
        try:
            atomic_write(self.path, json.dumps(dict(self), ensure_ascii=False))
        except Exception:
            pass


def do_scan(req_token, timeout_s=8.0):
    """做一次临时 inquiry（只在用户在设置里点搜索时调用）。返回设备列表。"""
    bt_power_on()
    found = {}
    try:
        proc = _spawn_bluetoothctl()
        q = queue.Queue()
        th = threading.Thread(target=_line_reader, args=(proc, q), daemon=True)
        th.start()
        send = _writer(proc)
        send("scan on\n")
        t0 = time.time()
        while time.time() - t0 < timeout_s:
            try:
                line = q.get(timeout=0.3)
            except queue.Empty:
                continue
            if line is None:
                break
            m = _MAC_LINE_RE.search(line)
            if m:
                mac = normalize_mac(m.group(1))
                name = m.group(2).strip()
                if name in ("(null)", "unknown", "Unknown"):
                    name = ""
                if mac and name:
                    found[mac] = name
                elif mac and mac not in found:
                    found[mac] = ""
        send("scan off\n")
        send("quit\n")
        try:
            proc.wait(timeout=3)
        except Exception:
            proc.kill()
            try:
                proc.wait(timeout=2)
            except Exception:
                pass
    except Exception as e:
        log("扫描异常：%r" % e)

    # 用 bluetoothctl devices 补全更完整设备名
    try:
        r = subprocess.run(["bluetoothctl", "devices"], capture_output=True,
                           text=True, timeout=6, check=False)
        for line in (r.stdout or "").splitlines():
            m = _MAC_LINE_RE.search(line)
            if m:
                mac = normalize_mac(m.group(1))
                name = m.group(2).strip()
                if mac in found and name and name not in ("(null)",):
                    found[mac] = name
    except Exception:
        pass

    paired = set()
    try:
        r = subprocess.run(["bluetoothctl", "devices", "Paired"], capture_output=True,
                           text=True, timeout=6, check=False)
        for line in (r.stdout or "").splitlines():
            m = _MAC_LINE_RE.search(line)
            if m:
                paired.add(normalize_mac(m.group(1)))
    except Exception:
        pass

    # 只列名字像咪咕手柄的设备，避免用户在列表里误选蓝牙耳机/音箱/普通手柄
    devs = []
    for mac, name in found.items():
        if not mac or not proto.is_migu_name(name):
            continue
        devs.append({"mac": mac, "name": name,
                     "migu": True,
                     "paired": mac in paired})
    devs.sort(key=lambda d: (d["name"].lower(), d["mac"]))
    devs = devs[:20]
    atomic_write(SCAN_RES, json.dumps({"req": req_token, "ts": time.time(), "devices": devs},
                                      ensure_ascii=False))
    log("扫描完成，发现 %d 个设备" % len(devs))
    return devs


# ---------------------------------------------------------------- 主守护
class Daemon:
    def __init__(self, vpad=None):
        self.vpad = vpad or VirtualPadSet()
        self.workers = {}            # slot -> SlotWorker（当前运行）
        self.retired = []            # 已请求停止、正在收尾的旧线程
        self.cur_effective = {"p1": None, "p2": None}
        self.conflict_p2 = False
        self._gens = {"p1": 0, "p2": 0}
        self.chan_store = ChanStore(CHAN_MEM_PATH)
        self.cfg_mtime = object()    # 哨兵：首轮必定触发 apply_config
        self.stop = threading.Event()
        self.scan_thread = None
        self.last_scanned_token = None
        self.last_status_text = ""
        self.last_status_t = 0.0

    @staticmethod
    def _targets():
        cfg = read_config()
        p1, p2 = cfg["p1"]["mac"], cfg["p2"]["mac"]
        conflict_p2 = bool(p1 and p2 and p1 == p2)
        eff = {"p1": p1, "p2": ("" if conflict_p2 else p2)}
        return eff, conflict_p2

    def apply_config(self, force=False):
        eff, conflict_p2 = self._targets()
        for slot in ("p1", "p2"):
            want = eff[slot]
            cur = self.workers.get(slot)
            changed = force or (self.cur_effective.get(slot) != want)
            if cur is not None and (changed or cur.mac != want):
                cur.stop()
                self.retired.append(cur)
                del self.workers[slot]
            if changed:
                for w in list(self.retired):
                    if w.slot == slot and w.is_alive():
                        w.join(timeout=6)

                self._gens[slot] += 1
                self.vpad.set_bound(slot, bool(want), self._gens[slot])
                if want:
                    nw = SlotWorker(slot, want, self.vpad, self.chan_store, self._gens[slot])
                    self.workers[slot] = nw
                    nw.start()
        self.retired = [w for w in self.retired if w.is_alive()]
        self.cur_effective = dict(eff)
        self.conflict_p2 = conflict_p2

    def _run_scan(self, token):
        try:
            do_scan(token)
        except Exception as e:
            log("扫描失败：%r" % e)
            try:
                atomic_write(SCAN_RES, json.dumps({"req": token, "ts": time.time(), "devices": []}))
            except Exception:
                pass

    def _status_dict(self):
        out = {}
        for slot in ("p1", "p2"):
            w = self.workers.get(slot)
            if w is not None:
                out[slot] = w.snapshot()
            elif slot == "p2" and self.conflict_p2:
                out[slot] = {"mac": self.cur_effective["p1"], "state": "conflict",
                             "text": "与 1P 绑定同一设备", "channel": 0,
                             "batt": None, "charging": False, "fps": 0}
            else:
                out[slot] = {"mac": "", "state": "unbound", "text": "未绑定", "channel": 0,
                             "batt": None, "charging": False, "fps": 0}
        return out

    def write_status(self, force=False):
        txt = json.dumps(self._status_dict(), ensure_ascii=False, separators=(",", ":"))
        now = time.time()
        if force or txt != self.last_status_text or now - self.last_status_t >= 2.0:
            try:
                atomic_write(STATUS_PATH, txt)
                self.last_status_text = txt
                self.last_status_t = now
            except OSError as e:
                log("写状态文件失败：%s" % e)

    def run_forever(self):
        self.apply_config(force=True)
        self.write_status(force=True)
        while not self.stop.is_set():
            try:
                mt = os.stat(CFG_PATH).st_mtime_ns
            except OSError:
                mt = None
            if mt != self.cfg_mtime:
                self.cfg_mtime = mt
                self.apply_config()

            if os.path.exists(SCAN_REQ):
                token = ""
                try:
                    with open(SCAN_REQ, "r", encoding="utf-8") as f:
                        token = f.read().strip()
                    os.remove(SCAN_REQ)
                except OSError:
                    pass
                token = token or str(time.time())
                busy = self.scan_thread is not None and self.scan_thread.is_alive()
                if not busy and token != self.last_scanned_token:
                    self.last_scanned_token = token
                    self.scan_thread = threading.Thread(target=self._run_scan,
                                                        args=(token,), daemon=True)
                    self.scan_thread.start()

            self.write_status()
            self.stop.wait(0.3)
        self.shutdown()

    def shutdown(self):
        self.stop.set()
        ws = list(self.workers.values()) + list(self.retired)
        for w in ws:
            w.stop()
        for w in ws:
            w.join(timeout=5)
        self.vpad.shutdown()
        self.write_status(force=True)


def main():
    log("V168 咪咕手柄中间层启动（配置 %s）" % CFG_PATH)
    d = Daemon()
    signal.signal(signal.SIGTERM, lambda *_: d.stop.set())
    signal.signal(signal.SIGINT, lambda *_: d.stop.set())
    try:
        d.run_forever()
    finally:
        d.vpad.shutdown()


if __name__ == "__main__":
    main()
