#!/usr/bin/env python3
"""Cut a speech window and normalise it to a target RMS (robust to single bumps)."""
import math, struct, sys, wave

src, out, t0, t1, target_rms_db = sys.argv[1], sys.argv[2], float(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5])
w = wave.open(src, 'rb')
nch, sr, n = w.getnchannels(), w.getframerate(), w.getnframes()
L = struct.unpack('<%dh' % (n * nch), w.readframes(n))[0::nch]
seg = L[int(t0 * sr):min(int(t1 * sr), n)]
active = [v for v in seg if abs(v) > 30]
rms = math.sqrt(sum(v * v for v in seg) / len(seg)) or 1
target = 10 ** (target_rms_db / 20) * 32768
gain = min(target / rms, 10 ** (36 / 20))
clipped = 0
o = []
for v in seg:
    x = int(v * gain)
    if x > 32767: x, clipped = 32767, clipped + 1
    if x < -32768: x, clipped = -32768, clipped + 1
    o.append(x)
ow = wave.open(out, 'wb'); ow.setnchannels(2); ow.setsampwidth(2); ow.setframerate(sr)
ow.writeframes(b''.join(struct.pack('<hh', s, s) for s in o)); ow.close()
r2 = math.sqrt(sum(v * v for v in o) / len(o))
print(f"{out}: {t0}..{t1}s gain={20*math.log10(gain):+.1f} dB out_rms={20*math.log10(r2/32768):.1f} dBFS "
      f"out_peak={max(abs(v) for v in o)} clipped_samples={clipped} dur={len(o)/sr:.1f}s")
