#!/usr/bin/env python3
"""Emit a stationary, 3-D-fix NMEA stream at 1 Hz.

Test fixture only: it proves the GeoClue side of the stack (socket -> position)
independently of the sky.  The real receiver's own fix and gpsd's mode:3 came
from the actual chip (see round91-evidence/window-fix-r91.log and
gpsd-mode3-and-wifi-powersave.log); this file is here so the desktop plumbing can
be checked indoors, at any time, deterministically.
"""
import sys
import time

LAT, NS = "3223.9609", "N"
LON, EW = "11924.5009", "E"


def sentence(body):
    chk = 0
    for ch in body:
        chk ^= ord(ch)
    return "${}*{:02X}\r\n".format(body, chk)


def main():
    while True:
        t = time.strftime("%H%M%S", time.gmtime())
        out = [
            "GNGGA,{t}.00,{lat},{ns},{lon},{ew},1,06,0.9,35.0,M,6.1,M,,".format(
                t=t, lat=LAT, ns=NS, lon=LON, ew=EW),
            "GNRMC,{t}.00,A,{lat},{ns},{lon},{ew},0.0,0.0,171026,,,A".format(
                t=t, lat=LAT, ns=NS, lon=LON, ew=EW),
            "GNGSA,A,3,04,31,29,28,22,17,,,,,,1.5,0.9,1.2",
            "GPGSV,2,1,06,04,16,319,13,31,62,011,40,29,27,058,33,28,48,062,38",
            "GPGSV,2,2,06,22,32,069,32,17,57,337,41",
        ]
        for body in out:
            sys.stdout.write(sentence(body))
        sys.stdout.flush()
        time.sleep(1.0)


if __name__ == "__main__":
    try:
        main()
    except (BrokenPipeError, KeyboardInterrupt):
        pass
