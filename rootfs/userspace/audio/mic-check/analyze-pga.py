#!/usr/bin/env python3
"""Per-PGA-step level analysis of a v168 mic recording.
usage: analyze-pga.py <wav> <marks-file>      (marks: T0=<epoch> then PGA=<n> t=<epoch>)
T0 is logged 0.30 s after arecord starts, so wav_t0 = T0 - 0.30."""
import math, struct, sys, wave

wav_path, marks_path = sys.argv[1], sys.argv[2]
T0 = None
marks = []
for line in open(marks_path):
    k, _, v = line.strip().partition('=')
    if k == 'T0':
        T0 = float(v)
    elif k == 'PGA':
        n, t = v.split()
        marks.append((int(n), float(t.split('=')[1])))
wav_t0 = T0 - 0.30
segs = []
for i, (n, t) in enumerate(marks):
    start = t - wav_t0
    end = (marks[i + 1][1] - wav_t0) if i + 1 < len(marks) else None
    segs.append((n, start, end))

w = wave.open(wav_path, 'rb')
nch, sr, nframes = w.getnchannels(), w.getframerate(), w.getnframes()
samples = struct.unpack('<%dh' % (nframes * nch), w.readframes(nframes))
print(f"{wav_path}: ch={nch} rate={sr} dur={nframes/sr:.2f}s  wav_t0={wav_t0:.3f}")

FS = 32768.0
def db(x):
    return 20 * math.log10(x / FS) if x > 0 else float('-inf')

ref = None
for n, start, end in segs:
    s = int(max(0.0, start + 0.6) * sr)
    e = int((end - 0.6) * sr) if end else nframes
    s, e = max(0, s), min(nframes, e)
    row = []
    for c in range(nch):
        xs = samples[s * nch + c:e * nch + c:nch]
        rms = math.sqrt(sum(float(v) * v for v in xs) / len(xs)) if xs else 0.0
        pk = max((abs(v) for v in xs), default=0)
        row.append((rms, pk))
    L, R = row[0], row[1]
    step = f"{db(L[0]) - db(ref):+6.2f} dB" if ref else "   ref  "
    print(f"PGA={n}  wav {s/sr:5.2f}..{e/sr:5.2f}s  L: rms={L[0]:9.1f} peak={L[1]:6d} = {db(L[0]):7.2f} dBFS  vs-ref={step}"
          f"   R: rms={R[0]:6.1f} peak={R[1]:5d}")
    if ref is None:
        ref = L[0]
