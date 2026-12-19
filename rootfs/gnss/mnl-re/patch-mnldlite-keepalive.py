#!/usr/bin/env python3
"""mnld-lite: do not stop at FIX_READY, and report a *real* fix.

Why
---
MTK_GPS_MSG_FIX_READY only says the DSP finished coming up: it fires indoors
with zero satellites, together with 25 NMEA lines that carry the default
position.  The harness used to `break` as soon as FIX_READY && nmea_lines, so
an outdoor cold-start run ended about one second after it started.

What it does
------------
* inserts mnld-lite-keepalive-helper.c (scan_for_fix(): a GGA with a non-zero
  quality field is a real fix; prints `REAL_FIX quality=<n> at t=<secs>` once),
* replaces the early exit with mnld-lite-keepalive-exit.c, so the harness runs
  for the whole runtime unless MNL_EXIT_ON_FIX=1 is set,
* reports `real_fix=<0|1>` in the RESULT/STATE lines.

The two C snippets live in their own files and are inserted verbatim: embedding
C escapes in Python string literals kept getting mangled.

usage: patch-mnldlite-keepalive.py <path/to/mnld-lite.c> [snippet-dir]
"""
import os
import shutil
import sys

path = sys.argv[1]
here = sys.argv[2] if len(sys.argv) > 2 else os.path.dirname(os.path.abspath(__file__))
with open(path, encoding='utf-8', errors='surrogateescape') as fh:
    src = fh.read()
orig = src

TAB = chr(9)
NL = chr(10)
BS = chr(92)


def sub1(old, new, what):
    global src
    n = src.count(old)
    assert n == 1, "%s: expected 1 occurrence, found %d" % (what, n)
    src = src.replace(old, new, 1)


def read(name):
    with open(os.path.join(here, name), encoding='utf-8') as fh:
        return fh.read()


helper = read('mnld-lite-keepalive-helper.c')
exitsnip = read('mnld-lite-keepalive-exit.c')
indented_exit = ''.join(TAB * 3 + line + NL for line in exitsnip.rstrip(NL).split(NL))

# 1) globals + scan_for_fix() right after g_fix_ready
sub1('static unsigned g_fix_ready;' + NL,
     'static unsigned g_fix_ready;' + NL + helper,
     'g_fix_ready declaration')

# 2) call it from the NMEA output callback
anchor = TAB * 2 + "line[length] = '" + BS + "0';" + NL
sub1(anchor, anchor + TAB * 2 + 'scan_for_fix(line);' + NL, 'NMEA callback')

# 3) ... and from the NMEA-PORT read loop
anchor = TAB * 4 + "buf[n] = '" + BS + "0';" + NL
sub1(anchor, anchor + TAB * 4 + 'scan_for_fix(buf);' + NL, 'NMEA-PORT read loop')

# 4) the early exit becomes opt-in
sub1(TAB * 3 + 'if (g_fix_ready && g_nmea_lines)' + NL + TAB * 4 + 'break;' + NL,
     indented_exit, 'early exit')

# 5) remember the run start for REAL_FIX timestamps
anchor = TAB * 2 + 'double t_start = now_s();' + NL
sub1(anchor, anchor + NL + TAB * 2 + 'g_t0 = t_start;' + NL, 't_start')

# 6) report the real fix
sub1(TAB + 'printf("RESULT nmea_bytes=%u nmea_lines=%u fix_ready=%u' + BS + 'n",' + NL
     + TAB + '       g_nmea_bytes, g_nmea_lines, g_fix_ready);',
     TAB + 'printf("RESULT nmea_bytes=%u nmea_lines=%u fix_ready=%u real_fix=%u' + BS + 'n",' + NL
     + TAB + '       g_nmea_bytes, g_nmea_lines, g_fix_ready, g_real_fix);',
     'RESULT print')

sub1(TAB + 'printf("STATE=mnld-lite-done nmea_lines=%u bytes=%u fix=%u' + BS + 'n",' + NL
     + TAB + '       g_nmea_lines, g_nmea_bytes, g_fix_ready);',
     TAB + 'printf("STATE=mnld-lite-done nmea_lines=%u bytes=%u fix=%u real_fix=%u' + BS + 'n",' + NL
     + TAB + '       g_nmea_lines, g_nmea_bytes, g_fix_ready, g_real_fix);',
     'STATE print')

assert src != orig
assert 'REAL_FIX quality=%c at t=%.0fs' + BS + 'n' in src, 'helper text missing'
shutil.copyfile(path, path + '.bak-keepalive')
with open(path, 'w', encoding='utf-8', errors='surrogateescape') as fh:
    fh.write(src)
print('patched %s (%d -> %d bytes); backup %s.bak-keepalive'
      % (path, len(orig), len(src), path))
