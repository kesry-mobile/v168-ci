#!/usr/bin/env python3
"""mnld-lite: add the `serve` daemon mode (NMEA -> Unix socket + pty for gpsd).

Why
---
The bring-up itself is done (Round 86/87): libmnl.so runs on mainline, the DSP
boots, and the library hands NMEA to cb_nmea_output_to_app().  For a real
desktop the bytes have to leave the process in a form the location stack
understands:

  * GeoClue2 reads a NMEA stream from a Unix socket when geoclue.conf says
        [network-nmea]
        enable=true
        nmea-socket=/run/v168-gnss.sock
    (the same shape pmOS uses with gnss-share),
  * gpsd reads NMEA from a serial-like device, so the daemon also creates a pty
    and points a stable symlink (/dev/ttyGNSS0) at its slave.

What it does
------------
* inserts mnld-lite-serve-helpers.c (socket + pty fan-out, SIGTERM handling,
  status line every 60 s) before the pty helpers,
* declares `serve_on` with the NMEA counters and gives serve_publish() a
  prototype there, because the NMEA callback sits above the helper block,
* replaces the echo tail of cb_nmea_output_to_app() with
  mnld-lite-serve-nmea.c (publish always, print only outside serve mode),
* adds `serve [socket] [tty]` argument handling in main(), which forces the
  DSP device back to /dev/gnss0, turns stdout chatter off (g_verbose = 0) and
  keeps the daemon alive until SIGTERM,
* makes the run loop serve-aware (accept readers, skip the heartbeat print).

Order: run this **after** patch-mnldlite-keepalive.py (its anchors are the ones
that patch leaves behind, e.g. the run-loop header and the heartbeat block).

usage: patch-mnldlite-serve.py <path/to/mnld-lite.c> [snippet-dir]
"""
import os
import shutil
import sys

path = sys.argv[1]
here = sys.argv[2] if len(sys.argv) > 2 else os.path.dirname(os.path.abspath(__file__))
with open(path, encoding='utf-8', errors='surrogateescape') as fh:
    src = fh.read()


def read_snippet(name):
    with open(os.path.join(here, name), encoding='utf-8',
              errors='surrogateescape') as fh:
        return fh.read()


helpers = read_snippet('mnld-lite-serve-helpers.c')
nmea_tail = read_snippet('mnld-lite-serve-nmea.c')

if 'serve_publish' in src or 'DEFAULT_SERVE_SOCK' in src:
    sys.exit('already patched (serve mode present)')


def sub(old, new, what, count=1):
    global src
    found = src.count(old)
    if found != count:
        sys.exit('FAILED: %s: expected %d occurrence(s), found %d' %
                 (what, count, found))
    src = src.replace(old, new, count)


# --- 1. includes ----------------------------------------------------------
sub('#include <unistd.h>\n',
    '#include <unistd.h>\n'
    '#include <grp.h>\n'
    '#include <signal.h>\n'
    '#include <sys/socket.h>\n'
    '#include <sys/un.h>\n',
    'includes')

# --- 2. serve_on next to the NMEA counters (the callback uses it above the
#        helper block) -----------------------------------------------------
sub('static unsigned g_fix_ready;\n',
    'static unsigned g_fix_ready;\n'
    '\n'
    'static int serve_on;\t\t/* daemon mode: publish NMEA instead of printing */\n'
    'static int g_mnl_start;\t\t/* the library announced MNL_START (DSP is up) */\n'
    'static void serve_publish(const char *buf, size_t len);\n',
    'serve_on declaration')

# --- 3. the helper block, right before the pty helpers --------------------
sub('/* ------------------------------------------------------------ pty helpers */\n',
    helpers + '\n/* ------------------------------------------------------------ pty helpers */\n',
    'serve helpers')

# --- 4. NMEA callback: publish always, echo only in test modes ------------
# Located structurally: the keepalive patch inserts scan_for_fix(line) inside
# this block (changing its text) and other callbacks share the same tail, so
# find the callback head first, then the first tail marker after it.
cb_head = ('static INT32 cb_nmea_output_to_app(const char *buffer, UINT32 length)\n'
           '{\n')
tail_marker = '\tfflush(stdout);\n\treturn MTK_GPS_SUCCESS;\n}\n'
if src.count(cb_head) != 1:
    sys.exit('FAILED: cb_nmea_output_to_app head found %d times' %
             src.count(cb_head))
cb_start = src.index(cb_head)
tail_end = src.index(tail_marker, cb_start)
tail_start = src.rindex('\tif (length < sizeof(line)) {', cb_start, tail_end)
src = src[:tail_start] + nmea_tail + src[tail_end + len(tail_marker):]

# --- 5. usage text (cosmetic: never block the build over a help string) ---
try:
    sub('\t\t"  clock-type  0xff = TCXO (default), 0xfe = co-clock\\n"\n',
        '\t\t"  clock-type  0xff = TCXO (default), 0xfe = co-clock\\n"\n'
        '\t\t"  serve       daemon mode: NMEA on a socket and a pty\\n"\n'
        '\t\t"              usage: %s serve [socket] [tty]\\n",\n',
        'usage text')
except SystemExit as exc:
    print('warning: %s (continuing)' % exc)

# --- 5b. remember MNL_START: the one unambiguous "the DSP is up" signal ----
sub('\tif (msg == MTK_GPS_MSG_FIX_READY)\n\t\tg_fix_ready = 1;\n',
    '\tif (msg == MTK_GPS_MSG_FIX_READY)\n'
    '\t\tg_fix_ready = 1;\n'
    '\tif (msg == MTK_GPS_MSG_MNL_START)\n'
    '\t\tg_mnl_start = 1;\n',
    'MNL_START flag')

# --- 6. argument handling in main() --------------------------------------
sub('\tgnssop = getenv("MNL_GNSSOP") ? atoi(getenv("MNL_GNSSOP")) : 2;\n',
    '\tgnssop = getenv("MNL_GNSSOP") ? atoi(getenv("MNL_GNSSOP")) : 2;\n'
    '\n'
    '\tif (!strcmp(dsp_arg, "serve")) {\n'
    '\t\tserve_on = 1;\n'
    '\t\tg_verbose = 0;\t\t/* stdout belongs to the journal, not to gpsd */\n'
    '\t\tfreopen("/dev/null", "w", stdout);\t/* the library floods stdout; our log is stderr */\n'
    '\t\t/* argv[1] is "serve", so argv[2]/argv[3] hold the socket and tty\n'
    '\t\t * paths: the clock type must come from the environment instead\n'
    '\t\t * (0xfe = co-clock, the value this phone boots with; 0 makes the\n'
    '\t\t * library crash during DSP bring-up).  dsp_arg deliberately stays\n'
    '\t\t * "serve" so the DSP-port branch reuses the proven proxy path. */\n'
    '\t\tclock_type = (unsigned)env_ul("MNL_CLOCKTYPE", 0xFE);\n'
    '\t\truntime = 24 * 60 * 60;\n'
    '\t\tsnprintf(serve_sock_path, sizeof(serve_sock_path), "%s",\n'
    '\t\t\t argc > 2 ? argv[2] : DEFAULT_SERVE_SOCK);\n'
    '\t\tsnprintf(serve_tty_path, sizeof(serve_tty_path), "%s",\n'
    '\t\t\t argc > 3 ? argv[3] : "/dev/ttyGNSS0");\n'
    '\t\tif (serve_setup() < 0)\n'
    '\t\t\treturn 1;\n'
    '\t}\n',
    'serve argument handling')

# --- 7. run loop: serve-aware condition, accept readers, quiet heartbeat ---
sub('\t\twhile (now_s() - t_start < runtime) {\n',
    '\t\twhile (serve_running &&\n'
    '\t\t       (serve_on || now_s() - t_start < runtime)) {\n'
    '\t\t\tif (serve_on) {\n'
    '\t\t\t\tserve_service();\n'
    '\t\t\t\tserve_check_bringup(t_start);\n'
    '\t\t\t}\n',
    'run loop header')

sub('\t\t\tif (now_s() >= t_next) {\n',
    '\t\t\tif (!serve_on && now_s() >= t_next) {\n',
    'heartbeat guard')

sub('} else if (!strcmp(dsp_arg, "proxy")) {',
    '} else if (!strcmp(dsp_arg, "proxy") || !strcmp(dsp_arg, "serve")) {',
    'serve reuses the proxy DSP path')
sub('\tclose(nmea_master);\n\tclose(nmeain_master);\n',
    '\tserve_shutdown();\n\tclose(nmea_master);\n\tclose(nmeain_master);\n',
    'exit path')

sub('\t_exit(g_nmea_lines ? 0 : 2);\n',
    '\t_exit(serve_on ? 0 : (g_nmea_lines ? 0 : 2));\n',
    'exit code')

# --- 8. the DSP proxy child -------------------------------------------------
# It gives up when either read() returns <= 0, and in serve mode its stdout is
# /dev/null, so the *reason* disappears with it -- while its death is what makes
# the MTK library tear the whole daemon down (observed 2026-10-16, reproduced by
# killing the child: the parent exits 0 about 5 s later, with no cleanup of
# ours, i.e. the library calls _exit()).  So: retry a read that only failed
# because a signal interrupted it, and report the real reason on stderr.
sub('\t\t\tn = read(realfd, buf, sizeof(buf));\n'
    '\t\t\tif (n <= 0) {',
    '\t\t\tn = read(realfd, buf, sizeof(buf));\n'
    '\t\t\tif (n < 0 && (errno == EINTR || errno == EAGAIN))\n'
    '\t\t\t\tcontinue;\n'
    '\t\t\tif (n <= 0) {',
    'proxy: device-side read retry')

sub('printf("PROXY: dev closed (%d)\\n", n);',
    'fprintf(stderr, "gnssd: dev side gone (%d, %s)\\n", n,\n'
    '\t\t\t\t\tn < 0 ? strerror(errno) : "EOF");',
    'proxy: device-side message')

sub('\t\t\tn = read(fd, buf, sizeof(buf));\n'
    '\t\t\tif (n <= 0) {',
    '\t\t\tn = read(fd, buf, sizeof(buf));\n'
    '\t\t\tif (n < 0 && (errno == EINTR || errno == EAGAIN))\n'
    '\t\t\t\tcontinue;\n'
    '\t\t\tif (n <= 0) {',
    'proxy: library-side read retry')

sub('printf("PROXY: library end closed (%d)\\n", n);',
    'fprintf(stderr, "gnssd: library side gone (%d, %s)\\n", n,\n'
    '\t\t\t\t\tn < 0 ? strerror(errno) : "EOF");',
    'proxy: library-side message')

shutil.copy2(path, path + '.bak-serve')
with open(path, 'w', encoding='utf-8', errors='surrogateescape') as fh:
    fh.write(src)

for needle in ('serve_publish(buffer, length);', 'serve_setup() < 0',
               'serve_service();', 'serve_shutdown();',
               'static int serve_on;'):
    if needle not in src:
        sys.exit('FAILED: post-check: %s missing' % needle)

print('== OK: serve mode added (%d lines) ==' % src.count('\n'))
print('   daemon usage: mnld-lite serve [/run/v168-gnss.sock] [/dev/ttyGNSS0]')
