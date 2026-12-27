import math, struct, sys, wave

# Ersatzton für den Wecker: 880/660 Hz im Wechsel, zwei Sekunden, läuft in Schleife
RATE = 22050

def beep(hz, sec):
    n = int(RATE * sec)
    fade = int(RATE * 0.005)
    out = []
    for i in range(n):
        amp = min(1.0, i / fade, (n - i) / fade)
        out.append(int(0.6 * 32767 * amp * math.sin(2 * math.pi * hz * i / RATE)))
    return out

def pause(sec):
    return [0] * int(RATE * sec)

samples = []
for _ in range(2):
    samples += beep(880, 0.3) + pause(0.1) + beep(660, 0.3) + pause(0.1)
samples += [0] * (2 * RATE - len(samples))

with wave.open(sys.argv[1], "wb") as w:
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(RATE)
    w.writeframes(struct.pack(f"<{len(samples)}h", *samples))
