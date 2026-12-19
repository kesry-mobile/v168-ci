#!/usr/bin/env python3
"""Per-cue-window speech loudness using high percentiles of the active windows."""
import math, struct, sys, wave
path = sys.argv[1]
w = wave.open(path, 'rb')
nch, sr, n = w.getnchannels(), w.getframerate(), w.getnframes()
L = struct.unpack('<%dh' % (n * nch), w.readframes(n))[0::nch]
FS = 32768.0
def db(x): return 20 * math.log10(x / FS) if x > 0 else -999.0
W = sr // 20                                  # 50 ms
rms, ts = [], []
for s in range(0, n - W, W):
    xs = L[s:s + W]
    rms.append(math.sqrt(sum(v * v for v in xs) / len(xs)))
    ts.append(s / sr)
BEEP = 10 ** (-32 / 20) * FS
runs, cur = [], None
for t, r in zip(ts, rms):
    if r > BEEP: cur = [t, t] if cur is None else [cur[0], t]
    else:
        if cur and cur[1]-cur[0] >= 0.35: runs.append(tuple(cur))
        cur = None
if cur and cur[1]-cur[0] >= 0.35: runs.append(tuple(cur))
merged = []
for a, b in runs:
    if merged and a - merged[-1][1] < 0.4: merged[-1] = (merged[-1][0], b)
    else: merged.append((a, b))
cues = [a for a, b in merged if b - a >= 0.6]
print(f"{path}: cues={[round(c,2) for c in cues]}")
for i, c in enumerate(cues):
    a = c + 1.5
    b = (cues[i+1] - 0.8) if i + 1 < len(cues) else n / sr
    vals = sorted((r for t, r in zip(ts, rms) if a <= t <= b), reverse=True)
    if not vals: continue
    active = [v for v in vals if db(v) > -52]
    def pct(k):
        return db(vals[max(0, int(len(vals)*k) - 1)])
    top = db(sum(active[:max(1, len(active)//5)]) / max(1, len(active)//5)) if active else -999
    print(f"  win{i+1} {a:6.2f}..{b:6.2f}s  active={len(active):4d}/{len(vals)}  p95={pct(0.05):7.1f}  p90={pct(0.10):7.1f}  "
          f"p75={pct(0.25):7.1f}  median={pct(0.5):7.1f}  top20%_mean={top:7.1f} dBFS")
