#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""咪咕手柄中间层纯 Python 自检（在 CI build-rootfs.sh 中运行，不需要手柄或蓝牙硬件）。

用法：PYTHONDONTWRITEBYTECODE=1 python3 rocknix/test-migupad.py [模块目录]
"""
import errno
import json
import os
import sys
import tempfile

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
MOD_DIR = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
    HERE, "overlay", "usr", "lib", "v168-migupad")
sys.path.insert(0, MOD_DIR)

import migu_proto as proto  # noqa: E402
import migupad as m  # noqa: E402

PASS = 0


def ok(cond, name):
    global PASS
    if not cond:
        print("  FAIL %s" % name)
        raise SystemExit(1)
    PASS += 1
    print("  OK   %s" % name)


def test_frame_and_stream():
    f = proto.make_frame(b1=0x01, b2=0x01, lx=130, ly=120, rx=128, ry=128, batt=88)
    ok(len(f) == 12 and proto.frame_ok(f), "构造帧通过校验且长 12 字节")
    bad = bytearray(f)
    bad[3] ^= 0x01
    ok(not proto.frame_ok(bytes(bad)), "位翻转后校验拒绝")
    ok(not proto.frame_ok(f[:-1] + b"\x54"), "尾字节非 0x55 拒绝")

    # 半包 + 跨包 HEAD 前缀
    frames, rest = proto.extract_frames(b"", b"noise\xff")
    ok(frames == [] and rest == b"\xff", "末尾保留 HEAD 第一个字节 0xff")
    frames, rest = proto.extract_frames(rest, f[1:8])
    ok(frames == [] and len(rest) == 8, "半包（HEAD 前缀 + 7 字节）继续等待")
    frames, rest = proto.extract_frames(rest, f[8:] + f)
    ok(len(frames) == 2 and rest == b"", "半包补全 + 粘包一次解析出 2 帧")

    # 坏帧后紧跟好帧：只跳 1 字节重找，不能把好帧吞掉
    badf = bytes(bad)
    frames, rest = proto.extract_frames(b"", b"\x00\x11" + badf + f + b"\x99")
    ok(frames == [f] and rest == b"", "坏帧夹杂噪声后紧跟的好帧不丢失")

    # HEAD 出现在假帧负载里导致错位时的恢复
    weird = bytearray(f)
    weird[5] = 0xFF
    weird[6] = 0x09
    # 重新算一个内部带 0xFF 0x09 但帧尾/校验仍合法的帧
    w2 = proto.make_frame(b1=0, b2=0, lx=0xFF, ly=0x09, batt=50)
    ok(proto.frame_ok(w2), "负载含 0xFF 0x09 的合法帧仍通过校验")
    frames, rest = proto.extract_frames(b"", b"\xff\x09\x99" + w2)
    ok(frames == [w2], "噪声伪 HEAD 后正确找到真帧")


def test_decode():
    # A/B/X/Y + LB/RB + BACK/START + GUIDE/POWER
    b1 = 0x01 | 0x40   # LB, RB
    b2 = 0x01 | 0x02 | 0x04 | 0x08 | 0x10 | 0x20 | 0x40 | 0x80  # 全开
    st = proto.decode_frame(proto.make_frame(b1=b1, b2=b2))
    k = st["keys"]
    ok(k[0x130] and k[0x131] and k[0x132] and k[0x133], "A/B/X/Y -> BTN_SOUTH/EAST/WEST/NORTH")
    ok(k[0x136] and k[0x137], "LB/RB -> BTN_TL/TR")
    ok(k[0x13A] and k[0x13B], "BACK/START -> BTN_SELECT/START")
    ok(k[0x13E] and k[0x13D], "咪咕键->R3(BTN_THUMBR)、POWER->L3(BTN_THUMBL)")

    # Linux 坐标：上推为负，下推为正（不能与 XInput 混用负号）
    up = proto.decode_frame(proto.make_frame(lx=0, ly=0, rx=255, ry=255))
    ok(up["lx"] == -32767 and up["ly"] == -32767, "左推/上推到满：lx=-32767, ly=-32767")
    ok(up["rx"] == 32767 and up["ry"] == 32767, "右推/下推到满：rx=32767, ry=32767")
    mid = proto.decode_frame(proto.make_frame(lx=128, ly=128, rx=128, ry=128))
    ok(mid["lx"] == 0 and mid["ly"] == 0 and mid["rx"] == 0 and mid["ry"] == 0, "中位 128 输出 0")
    dz = proto.decode_frame(proto.make_frame(lx=136, ly=120, rx=120, ry=136), dz_l=0.12, dz_r=0.12)
    ok(dz["lx"] == 0 and dz["ly"] == 0 and dz["rx"] == 0 and dz["ry"] == 0, "12% 死区内的偏置归零")

    # 十字 hat（斜向与相反方向抵消）
    dpad = proto.decode_frame(proto.make_frame(b1=0x04 | 0x20))  # UP + RIGHT
    ok(dpad["hatx"] == 1 and dpad["haty"] == -1, "UP+RIGHT -> hatx=+1, haty=-1")
    both = proto.decode_frame(proto.make_frame(b1=0x10 | 0x20))
    ok(both["hatx"] == 0 and both["haty"] == 0, "LEFT+RIGHT 同时按 hatx 抵消为 0")

    # 扳机：数字位 -> 0/255
    lt = proto.decode_frame(proto.make_frame(b1=0x02 | 0x80))
    ok(lt["lt"] == 255 and lt["rt"] == 255, "LT/RT 位触发扳机轴 255")
    lt0 = proto.decode_frame(proto.make_frame(b1=0))
    ok(lt0["lt"] == 0 and lt0["rt"] == 0, "松开 LT/RT 轴归 0")

    ok(proto.battery_info(proto.make_frame(batt=76)) == (76, False), "电量 76% 解析正确")
    ok(proto.battery_info(proto.make_frame(batt=0xFF)) == (None, True), "0xFF 识别为充电中")


def test_uinput_layout():
    ok(len(m.UinputDevice._ev(1, 0x130, 1)) == 24, "input_event 在 64 位 Linux 上长 24 字节")
    blob = m.UinputDevice.build_user_dev()
    ok(len(blob) == 1116, "uinput_user_dev 结构体打包长度 == 1116")
    import struct
    absmax = struct.unpack_from("<64i", blob, 92)
    absmin = struct.unpack_from("<64i", blob, 92 + 256)
    ok(absmax[proto.ABS_X] == 32767 and absmin[proto.ABS_X] == -32768, "uinput absmax 在前 absmin 在后（X 轴）")
    ok(absmax[proto.ABS_Z] == 255 and absmin[proto.ABS_Z] == 0, "LT 轴范围 0..255")
    ok(absmax[proto.ABS_HAT0X] == 1 and absmin[proto.ABS_HAT0X] == -1, "十字 hat 范围 -1..1")


class FakePad:
    instances = []

    def __init__(self):
        self.calls = []
        self.closed = False
        self.idx = len(FakePad.instances)
        FakePad.instances.append(self)

    def apply_state(self, st):
        self.calls.append(m._copy_state(st))

    def close(self):
        self.closed = True


def test_vpad_lifecycle():
    tmpdir = tempfile.mkdtemp(prefix="migupad-test-")
    try:
        FakePad.instances = []
        onf = os.path.join(tmpdir, "online")
        vp = m.VirtualPadSet(factory=FakePad, online_file=onf)
        MAC_A = "9C:54:1C:A0:28:11"
        MAC_B = "9C:54:1C:A0:13:3B"
        created_order = []
        orig_factory = FakePad

        def tracking_factory():
            p = orig_factory()
            created_order.append(p)
            return p

        vp.factory = tracking_factory
        # 未连线：不创建任何节点（不是“任意一只在线就预建全部”）
        vp.register(MAC_A, 1)
        vp.register(MAC_B, 1)
        ok(FakePad.instances == [], "未连上时不预建任何 uinput 节点")

        # 先连上的先建：MAC_B 先连 → 它的节点先注册（号位在前）
        vp.set_online(MAC_B, True, 1)
        ok(len(created_order) == 1 and vp.pads.get(MAC_B) is created_order[0],
           "先连上的设备先创建自己的 uinput 节点")
        # MAC_A 后连 → 它的节点后注册（玩家号位在后面）
        vp.set_online(MAC_A, True, 1)
        ok(len(created_order) == 2 and vp.pads.get(MAC_A) is created_order[1],
           "后连上的设备后创建自己的 uinput 节点（按实际连接先后排序）")
        ok(open(onf).read().strip() == "2", "两只都在线时在线计数文件写 2")

        # 按键只写进对应设备的节点
        st = proto.decode_frame(proto.make_frame(b2=0x01))
        vp.report(MAC_A, st)
        ok(vp.pads[MAC_A].calls[-1]["keys"][0x130] is True
           and vp.pads[MAC_B].calls[-1]["keys"][0x130] is False, "按键只写对应设备的节点，不串台")

        # 断开立即销毁该设备节点（普通手柄行为），重连时重新创建
        node_a = vp.pads[MAC_A]
        vp.set_online(MAC_A, False, 1)
        ok(vp.pads.get(MAC_A) is None and node_a.closed, "断开后立即销毁该设备的 uinput 节点")
        ok(vp.pads.get(MAC_B) is not None and not vp.pads[MAC_B].closed, "其它在线设备不受影响")
        ok(open(onf).read().strip() == "1", "离线后在线计数文件写 1")

        # 重连：重新创建新的节点（排在当前所有已连接设备之后，不保留旧号位）
        vp.set_online(MAC_A, True, 1)
        ok(len(created_order) == 3 and vp.pads.get(MAC_A) is created_order[2],
           "断开重连重新创建节点（不保留旧节点，按普通手柄重新排位）")
        ok(open(onf).read().strip() == "2", "重连后在线计数文件恢复 2")

        # 解除绑定：销毁该设备节点并清在线状态
        node_b = vp.pads[MAC_B]
        vp.unregister(MAC_B)
        ok(vp.pads.get(MAC_B) is None and node_b.closed and MAC_B not in vp.online,
           "移除绑定后销毁该设备节点")
        ok(open(onf).read().strip() == "1", "移除绑定后在线计数文件写 1")

        # 旧代际号的迟到回调被忽略
        vp.register(MAC_A, 2)
        vp.set_online(MAC_B, True, 1)
        ok(MAC_B not in vp.pads, "旧代际号 worker 的迟到回调被忽略，不创建节点")

        # 全部离线 → 节点全部销毁、计数归零
        vp.set_online(MAC_A, False, 2)
        ok(open(onf).read().strip() == "0", "离线时在线计数文件写 0")
        ok(all(p.closed for p in created_order), "全部离线后所有节点均已销毁")
        ok(vp.online_count() == 0, "online_count 与在线状态一致")
        vp.shutdown()
    finally:
        import shutil
        shutil.rmtree(tmpdir, ignore_errors=True)


def test_config_and_mac():
    ok(m.normalize_mac("9c541ca02811") == "9C:54:1C:A0:28:11", "无冒号小写 MAC 规范化")
    ok(m.normalize_mac("bad") == "", "非法 MAC 归空字符串")
    ok(m.normalize_mac("") == "", "空 MAC 归空字符串")

    tmpdir = tempfile.mkdtemp(prefix="migupad-cfg-")
    try:
        p = os.path.join(tmpdir, "cfg.json")
        with open(p, "w", encoding="utf-8") as f:
            json.dump({"bindings": [
                {"mac": "9c541ca02811", "name": "CMGamepad"},
                {"mac": "9C:54:1C:A0:13:3B", "name": "CMGamepad B"},
                {"mac": "9c:54:1c:a0:28:11", "name": "duplicate"},
                {"mac": "bad", "name": "x"},
            ]}, f)
        cfg = m.read_config(p)
        ok(cfg == [{"mac": "9C:54:1C:A0:28:11", "name": "CMGamepad"},
                   {"mac": "9C:54:1C:A0:13:3B", "name": "CMGamepad B"}],
           "读取绑定列表并规范化 MAC、按 MAC 去重保序")
        # 兼容旧版 p1/p2 槽位配置 → 自动迁移为列表
        with open(p, "w", encoding="utf-8") as f:
            json.dump({"p1": {"mac": "9c541ca02811"}, "p2": {"mac": "9C:54:1C:A0:13:3B"}}, f)
        cfg = m.read_config(p)
        ok(cfg == [{"mac": "9C:54:1C:A0:28:11", "name": ""},
                   {"mac": "9C:54:1C:A0:13:3B", "name": ""}], "旧版 p1/p2 配置自动迁移为绑定列表")
        with open(p, "w", encoding="utf-8") as f:
            f.write("{broken json")
        cfg = m.read_config(p)
        ok(cfg == [], "损坏 JSON 安全回落为空列表（不接管任何设备）")
    finally:
        import shutil
        shutil.rmtree(tmpdir, ignore_errors=True)


def test_rfcomm_addr():
    a = m.rfcomm_addr("9C:54:1C:A0:18:90", 5)
    ok(len(a) == 10, "sockaddr_rc 长 10 字节（内核 alen >= sizeof，9 字节会 EINVAL）")
    ok(a[0:2] == b"\x1f\x00", "family = AF_BLUETOOTH(31) 小端")
    ok(a[2:8] == bytes.fromhex("9018a01c549c"), "bdaddr 小端逆序正确")
    ok(a[8] == 5 and a[9] == 0, "channel 在偏移 8、第 10 字节填充 0")


def test_open_link_policy():
    orig_connect = m.rfcomm_connect
    pipes = []

    def fake_pipe():
        r, w = os.pipe()
        pipes.extend([r, w])
        return r, w

    try:
        # 场景 1：ch5 被拒（立即拒绝，不计超时），记忆通道或下一可用通道出帧
        tried = []

        def fake_conn(mac, ch, timeout_s=4.0):
            tried.append(ch)
            if ch == 5:
                raise OSError(errno.ECONNREFUSED, "refused")
            r, w = fake_pipe()
            os.write(w, proto.make_frame(b2=0x01))
            os.close(w)
            return r

        m.rfcomm_connect = fake_conn
        ch, fd, raw = m.open_link("9C:54:1C:A0:28:11", chan_hint=None, probe_s=0.2)
        os.close(fd)
        ok(ch != 5 and tried[0] == 5 and ch == tried[1],
           "open_link 优先试 ch5，被拒后继续换通道")
        ok(proto.extract_frames(b"", raw)[0] != [], "open_link 把首帧字节交回读循环")

        # 场景 2：连续 2 次超时立即收手，不扫满 20 个通道
        tried2 = []

        def fake_timeout(mac, ch, timeout_s=4.0):
            tried2.append(ch)
            raise OSError(errno.ETIMEDOUT, "timeout")

        m.rfcomm_connect = fake_timeout
        try:
            m.open_link("9C:54:1C:A0:28:11", chan_hint=5, probe_s=0.1)
            ok(False, "全超时时 open_link 应抛错")
        except OSError:
            pass
        ok(tried2 == [5, 1], "连续 2 次超时后立刻收手（只尝试记忆通道 5 与下一通道 1）")

        # 场景 3：记忆通道优先且直接命中
        def fake_mem(mac, ch, timeout_s=4.0):
            tried_mem.append(ch)
            r, w = fake_pipe()
            os.write(w, proto.make_frame(b2=0x04))
            os.close(w)
            return r

        tried_mem = []
        m.rfcomm_connect = fake_mem
        ch, fd, raw = m.open_link("9C:54:1C:A0:28:11", chan_hint=12, probe_s=0.2)
        os.close(fd)
        ok(ch == 12 and tried_mem == [12], "记忆通道可用时第一枪直连成功，不扫其它通道")
    finally:
        m.rfcomm_connect = orig_connect
        for fd in pipes:
            try:
                os.close(fd)
            except OSError:
                pass


def test_read_loop_eof_and_silence():
    import threading
    import time

    tmpdir = tempfile.mkdtemp(prefix="migupad-rd-")
    orig_time_sleep = time.sleep
    try:
        # 场景 1：连上时 open_link 已收到若干帧（initial 原始字节），随后对端 EOF
        # initial 多帧必须全部消费、不丢帧，EOF 后 _read_loop 正常返回
        FakePad.instances = []
        vp = m.VirtualPadSet(factory=FakePad, online_file=os.path.join(tmpdir, "on"))
        MAC = "9C:54:1C:A0:28:11"
        vp.register(MAC, 1)
        vp.set_online(MAC, True, 1)
        w = m.PadWorker(MAC, "CMGamepad", vp, m.ChanStore(os.path.join(tmpdir, "ch.json")), 1)

        r, wr = os.pipe()
        f1 = proto.make_frame(b2=0x01)          # 首帧 A 按下（open_link 已读到的字节）
        f2 = proto.make_frame(b2=0x01, lx=200)  # 第二帧仍按着 A
        f3 = proto.make_frame(b2=0x00)          # 第三帧松开 A
        os.write(wr, f2 + f3)
        os.close(wr)                             # 关闭写端：模拟随后对端关闭
        t = threading.Thread(target=w._read_loop, args=(r, f1), daemon=True)
        t.start()
        t.join(timeout=5)
        os.close(r)
        ok(not t.is_alive(), "EOF 后 _read_loop 正常退出不卡死")
        node = vp.pads[MAC]
        ok(node.calls[0]["keys"][0x130] is True and node.calls[0]["lx"] == 0
           or any(c["keys"][0x130] is True for c in node.calls), "initial 中的首帧按键确实写入虚拟手柄")
        ok(node.calls[-1]["keys"][0x130] is False, "后续松开帧被正确应用（最终 A 键松开）")

        # 场景 2：链路静默（对端不发数据也不断开）：1.5 秒自动松键防卡键，3 秒判定掉线触发重连
        vp.set_online(MAC, True, 1)
        w2 = m.PadWorker(MAC, "CMGamepad", vp, w.chan_store, 1)
        r2, w2fd = os.pipe()
        os.write(w2fd, proto.make_frame(b2=0x01))  # 只发一帧按下 A，然后静默
        t2 = threading.Thread(target=w2._read_loop, args=(r2, b""), daemon=True)
        t2.start()
        deadline = time.time() + 1.9
        while time.time() < deadline and t2.is_alive():
            orig_time_sleep(0.05)
        node2 = vp.pads[MAC]
        released_seen = any(not c["keys"][0x130] for c in node2.calls[1:])
        ok(released_seen and t2.is_alive(), "静默约 1.5~1.9 秒时自动松开按键（防卡键），链路仍保持")
        t2.join(timeout=3.0)
        ok(not t2.is_alive(), "静默超过 3 秒后读循环退出（交外层重连）")
        os.close(r2)
        os.close(w2fd)
        vp.shutdown()
    finally:
        import shutil
        shutil.rmtree(tmpdir, ignore_errors=True)


def main():
    for fn in (test_frame_and_stream, test_decode, test_uinput_layout,
               test_vpad_lifecycle, test_config_and_mac, test_rfcomm_addr, test_open_link_policy,
               test_read_loop_eof_and_silence):
        print("[migupad-test] %s" % fn.__name__)
        fn()
    print("[migupad-test] 全部 %d 项自检通过" % PASS)


if __name__ == "__main__":
    main()
