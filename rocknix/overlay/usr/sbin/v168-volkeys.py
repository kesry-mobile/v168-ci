#!/usr/bin/env python3
# V168 物理音量加减键监听（非独占读取 input 事件，不抢占其它程序按键）：
#   115 (KEY_VOLUMEUP)   在 mtk-pmic-keys
#   114 (KEY_VOLUMEDOWN) 在 mtk-kpd-mt6735
# 每次按动调默认 Pulse/PipeWire sink 音量 5%，限制在 0%..80%。
import glob, os, re, select, struct, subprocess, time

ENV = dict(os.environ, XDG_RUNTIME_DIR="/var/run/0-runtime-dir", HOME="/storage")

def cur_vol():
    try:
        out = subprocess.run(["pactl", "get-sink-volume", "@DEFAULT_SINK@"],
                             env=ENV, capture_output=True, text=True, timeout=2).stdout
        m = re.search(r"/\s*(\d+)%", out)
        if m:
            return int(m.group(1))
    except Exception:
        pass
    return 30

def adjust(delta):
    v = max(0, min(80, cur_vol() + delta))
    try:
        subprocess.run(["pactl", "set-sink-volume", "@DEFAULT_SINK@", f"{v}%"],
                       env=ENV, capture_output=True, timeout=2)
    except Exception:
        pass
    with open("/run/v168-volkeys.last", "w") as f:
        f.write(f"{v}%\n")

def open_fds():
    fds = {}
    for p in glob.glob("/dev/input/event*"):
        try:
            name = open(f"/sys/class/input/{os.path.basename(p)}/device/name").read().strip()
            if name in ("mtk-pmic-keys", "mtk-kpd-mt6735"):
                f = open(p, "rb", buffering=0)
                fds[f.fileno()] = f
        except Exception:
            pass
    return fds

def main():
    while True:
        fds = open_fds()
        if not fds:
            time.sleep(3)
            continue
        while True:
            try:
                r, _, _ = select.select(list(fds.keys()), [], [], 10.0)
            except Exception:
                break
            for fd in r:
                try:
                    data = os.read(fd, 24 * 16)
                except OSError:
                    r = []
                    break
                for i in range(0, len(data) - 23, 24):
                    _, _, typ, code, val = struct.unpack("qqHHi", data[i:i+24])
                    if typ == 1 and val == 1:
                        if code == 115:
                            adjust(+5)
                        elif code == 114:
                            adjust(-5)

if __name__ == "__main__":
    main()
