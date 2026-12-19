#!/bin/sh
# List APs seen by mt6625_0 with their security type.
# busybox awk does not understand \t inside a regex literal, so patterns
# below are deliberately unanchored.
IW=${IW:-/tmp/iw}
IF=${IF:-mt6625_0}
$IW dev "$IF" scan 2>/dev/null | awk '
/^BSS /        { if (n) printf "%-6s %-28s %-5s %s\n", sec, ssid, freq, sig;
                 n=1; bss=$2; sub(/\(.*/,"",bss); ssid="(hidden)"; sec="OPEN"; freq="-"; sig="-"; next }
/SSID:/        { ssid=substr($0, index($0,"SSID:")+5); next }
/capability:/  { if (index($0,"Privacy")) sec="PRIV"; next }
/RSN:/         { sec="WPA2"; next }
/^[ \t]*WPA:/  { sec="WPA"; next }
/freq:/        { freq=substr($0, index($0,"freq:")+5)+0; next }
/signal:/      { sig=substr($0, index($0,"signal:")+7)+0; next }
END { if (n) printf "%-6s %-28s %-5s %s\n", sec, ssid, freq, sig }
'
