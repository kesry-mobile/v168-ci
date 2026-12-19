#!/usr/bin/env python3
"""Which MTK_GPS_INIT_CFG field controls which announce byte?

Runs the fake-firmware sandbox once per candidate env override, grabs the
116-byte announce the library emits and diffs it against the baseline, so the
bytes that differ between our frame and Android's real one can be attributed
to a field we are leaving at zero.
"""
import os, re, subprocess

MNL = "/root/mnld-lite/mnld-lite-fake"
ENVBASE = dict(os.environ)
ENVBASE.update({"MNL_WORKDIR": "/root/gpswd",
                "LD_LIBRARY_PATH": "/root/armhf:/root/mnld-lite",
                "LD_PRELOAD": "/root/libbionicthr.so:/root/libbionicshim.so"})

def announce(extra):
    env = dict(ENVBASE)
    env.update(extra)
    cmd = ["timeout", "25", "qemu-armhf", "-L", "/root/armhf"]
    for k in ("LD_LIBRARY_PATH", "LD_PRELOAD"):
        cmd += ["-E", "%s=%s" % (k, env[k])]
    cmd += [MNL, "fake", "4", "0xfe"]
    try:
        out = subprocess.run(cmd, env=env, capture_output=True, text=True,
                             cwd="/root/mnld-lite", timeout=35).stdout
    except Exception as e:
        return None, str(e)
    m = re.search(r"FAKEFW: RX 116: ((?:[0-9a-f]{2} ?)+)", out)
    if not m:
        return None, "no announce seen"
    h = m.group(1).replace(" ", "")
    return bytes.fromhex(h[:232] if len(h) >= 232 else h), ""

base, err = announce({})
print("baseline announce", base.hex() if base else err)
if not base:
    raise SystemExit(1)

CAND = [("MNL_IFTYPE", "1"), ("MNL_IFTYPE", "4"), ("MNL_PPSMODE", "1"),
        ("MNL_PPSDUTY", "200"), ("MNL_LINKSPD", "921600"), ("MNL_DATUM", "1"),
        ("MNL_DGPSMODE", "1"), ("MNL_FIXINT", "200"), ("MNL_CLKFREQ", "16368000"),
        ("MNL_DRIFT", "500"), ("MNL_LNA", "1"), ("MNL_COC0", "0xdeadbeef"),
        ("MNL_COC1", "0xdeadbeef"), ("MNL_INITU", "0xdeadbeef"),
        ("MNL_LASTU", "0xdeadbeef"), ("MNL_ACCURACY_SNR", "2"),
        ("MNL_VERMODE", "0"), ("MNL_CHIPKEY", "0x11223344"),
        ("MNL_CHIPVER", "0x55"), ("MNL_BEE", "0")]
for k, v in CAND:
    a, err = announce({k: v})
    if not a:
        print("%-14s = %-12s  FAILED %s" % (k, v, err))
        continue
    d = [(i, base[i], a[i]) for i in range(min(len(base), len(a), 116)) if base[i] != a[i]]
    print("%-14s = %-12s  byte changes: %s" % (k, v, d if d else "none"))
