#!/usr/bin/env python3
"""sweep.py -- run the FIFO sandbox over a set of MNL_* values and report which
ones let MTK's library get past the DSP handshake.

A run "advances" when any of these happens:
  * the notification MTK_GPS_MSG_MNL_START (EVENT 9) appears,
  * NMEA ($G..., $PMTK) reaches the NMEA callback,
  * the library sends a frame that is neither 12 bytes (COMD4) nor 116
    (the boot announce), i.e. it started downloading DSP code fragments.

usage: sweep.py KNOB v1 v2 v3 ...
"""
import re
import subprocess
import sys
from collections import Counter

DSP_FIFO = "/root/dsp-fifo.py"


def run(knob, val, secs=12):
    env = dict(__import__('os').environ)
    if knob:
        env[knob] = str(val)
    try:
        p = subprocess.run(['python3', DSP_FIFO, '--runtime', str(secs)],
        extra = __import__('os').environ.get('SWEEP_EXTRA', '').split()
        p = subprocess.run(['python3', DSP_FIFO, '--runtime', str(secs)] + extra,
                           capture_output=True, text=True, env=env,
                           timeout=secs + 30)
        o = e.stdout or ''
        out = o.decode() if isinstance(o, bytes) else o
    txs = re.findall(r'DSP<-HOST (\w+)\s+(\d+):', out)
    c = Counter((t, int(l)) for t, l in txs)
    ev = re.findall(r'EVENT (\d+)', out)
    nmea = len(re.findall(r'PMTK|\$G[A-Z]', out))
    seq = ''.join({'boot': 'B', 'poll': 'P'}.get(t, '?') for t, _ in txs)
    newlens = sorted({int(l) for _, l in txs} - {12, 116})
    return dict(counts=dict(c), ev=ev, nmea=nmea, seq=seq[:48], newlens=newlens)


def main():
    knob = sys.argv[1]
    vals = sys.argv[2:]
    print("knob=%s values=%s" % (knob, vals), flush=True)
    for v in vals:
        r = run(knob, v)
        adv = ""
        if '9' in r['ev'] or r['nmea'] or r['newlens']:
            adv = "   <<<< ADVANCED"
        print("%-14s seq=%-40s frames=%-28s events=%-6s nmea=%d newlens=%s%s"
              % ("%s=%s" % (knob, v), r['seq'],
                 str({k[0] + str(k[1]): n for k, n in r['counts'].items()}),
                 ",".join(r['ev']), r['nmea'], r['newlens'], adv), flush=True)


if __name__ == '__main__':
    main()
