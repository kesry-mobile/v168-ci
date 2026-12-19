#!/usr/bin/env python3
"""Read a mnld-lite F5 log and report TTFF, satellites and the fix.

usage: analyze-f5-log.py <f5.log>

The harness prints
  HEARTBEAT t=<secs> nmea_lines=<n> nmea_bytes=<n> fix=<0|1>   every 5 s
  REAL_FIX quality=<n> at t=<secs>                              once, on a GGA with quality>0
  NMEA/$G.. lines (GGA quality 0 = no fix, just the default position)

TTFF is read from the last HEARTBEAT whose nmea_lines had not yet grown enough
for a real fix, i.e. the heartbeat before the first GGA with quality >= 1.
"""
import re
import sys

path = sys.argv[1]
hb = []           # (t, nmea_lines, fix)
gga = []          # (gps_time, quality, sats_used, lat, lon, hdop)
gsv_sats = 0
real_fix = None
lines = 0

hb_re = re.compile(r'HEARTBEAT t=(\d+)s nmea_lines=(\d+) nmea_bytes=(\d+) fix=(\d)')
gga_re = re.compile(r'\$G[PNL]GGA,(\d{6}\.\d+),(\d+\.\d+),([NS]),(\d+\.\d+),([EW]),(\d),(\d+),([\d.]*),')
gsv_re = re.compile(r'\$G[PNL]GSV,(\d),(\d),(\d+)')
fix_re = re.compile(r'REAL_FIX quality=(\d) at t=(\d+)s')

with open(path, encoding='utf-8', errors='surrogateescape') as fh:
    for line in fh:
        lines += 1
        m = hb_re.search(line)
        if m:
            hb.append((int(m.group(1)), int(m.group(2)), int(m.group(4))))
            continue
        m = fix_re.search(line)
        if m:
            real_fix = (int(m.group(1)), int(m.group(2)))
            continue
        m = gga_re.search(line)
        if m:
            gga.append((m.group(1), int(m.group(6)), int(m.group(7)),
                        m.group(2) + m.group(3), m.group(4) + m.group(5), m.group(8)))
            continue
        m = gsv_re.search(line)
        if m:
            gsv_sats = max(gsv_sats, int(m.group(3)))

print(f"log {path}: {lines} lines, {len(gga)} GGA, {len(hb)} HEARTBEAT")
if real_fix:
    print(f"REAL_FIX: quality={real_fix[0]} at t={real_fix[1]}s  <-- TTFF (harness clock)")
q_ok = [g for g in gga if g[1] > 0]
print(f"GGA with quality>0: {len(q_ok)} of {len(gga)}")
if q_ok:
    first = q_ok[0]
    before = [h for h in hb if h[1] and h[0] <= (real_fix[1] if real_fix else 1 << 30)]
    ttff = (real_fix[1] if real_fix else (before[-1][0] if before else -1))
    print(f"  first fix  : gps_time={first[0]} quality={first[1]} sats_used={first[2]} "
          f"lat={first[3]} lon={first[4]} hdop={first[5]}")
    print(f"  TTFF       : {ttff}s after the harness started")
    last = q_ok[-1]
    print(f"  last fix   : gps_time={last[0]} quality={last[1]} sats_used={last[2]} "
          f"lat={last[3]} lon={last[4]} hdop={last[5]}")
    print(f"  satellites in view (max GSV count): {gsv_sats}")
else:
    print("  no fix: all GGA lines carry quality 0")
    if hb:
        print(f"  harness ran {hb[-1][0]}s; NMEA lines went {hb[0][1]} -> {hb[-1][1]} "
              f"(frozen count = the library stopped producing output)")
if hb:
    stalled = None
    for a, b in zip(hb, hb[1:]):
        if a[1] == b[1] and b[0] - a[0] >= 30:
            stalled = (a[0], b[0])
            break
    if stalled:
        print(f"  NMEA count frozen between t={stalled[0]}s and t={stalled[1]}s")
