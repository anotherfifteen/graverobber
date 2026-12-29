#!/usr/bin/env python3
"""Records and recognizes 2.4 GHz signals with a board running ESP-SDR.

  graverobber_signals.py selftest
  graverobber_signals.py record PORT LABEL [--count 200] [--mhz 2442]
  graverobber_signals.py check

Only spectrograms are saved: how strong each frequency was over time, in steps
of 3.2 us. The raw samples are thrown away, so nothing that was sent can be read
back. Record your own devices, close to the antenna.

This is the plain-rule version. A neural network is only worth adding if it
beats the score that "check" prints.
"""
import argparse, os, secrets, sys, time, zlib
from pathlib import Path
import numpy as np

RATE = 80e6         # samples a second; the full 80 MHz view
FFT = 256           # 312.5 kHz per bin, 3.2 us per row
SAMPLES = 16380     # longest burst the ESP32-S3 can capture: 205 us
DATA = Path(__file__).parent / "data"
KINDS = ["wifi", "bluetooth", "microwave", "nothing", "unknown"]


def spectrogram(iq):
    rows = len(iq) // FFT
    x = iq[:rows * FFT].reshape(rows, FFT) * np.hanning(FFT)
    p = np.abs(np.fft.fftshift(np.fft.fft(x, axis=1), axes=1)) ** 2
    mid = FFT // 2                                  # the receiver's own spike
    p[:, mid - 1:mid + 2] = (p[:, mid - 2] + p[:, mid + 2])[:, None] / 2
    return 10 * np.log10(p + 1e-3)


def features(db):
    """Width in MHz, share of the burst that is on air, and drift in MHz."""
    floor = np.median(np.percentile(db, 25, axis=0))
    hot = db > floor + 10
    # Neighboring rows are joined so that noise does not break up a signal.
    k = np.ones(3) / 3
    smooth = np.apply_along_axis(np.convolve, 0, 10 ** ((db - floor) / 10), k, mode="same")
    level = 10 * np.log10(smooth + 1e-9)
    on = level.max(axis=1) > 13
    if on.sum() < 5:
        return dict(width=0.0, duty=0.0, drift=0.0, snr=float(level.max()))
    rows = level[on]
    peak = rows.max(axis=1, keepdims=True)
    inside = rows > np.maximum(peak - 12, 9)
    mhz = RATE / FFT / 1e6
    width = float(np.median(inside.sum(axis=1)) * mhz)
    centers = (inside * np.arange(FFT)).sum(axis=1) / inside.sum(axis=1)
    lo, hi = np.percentile(centers, [10, 90])
    return dict(width=width, duty=float(on.mean()), drift=float((hi - lo) * mhz), snr=float(level.max()))


def recognize(db):
    f = features(db)
    if f["duty"] == 0:
        return "nothing", f
    if f["width"] >= 12:
        return "wifi", f
    if f["width"] <= 3.5 and f["drift"] < 0.7:
        return "bluetooth", f
    if f["duty"] > 0.9 and f["drift"] >= 0.7:
        return "microwave", f       # a magnetron stays on and wanders
    return "unknown", f


class Board:
    def __init__(self, port):
        import serial
        self.s = serial.Serial(port, 2_000_000, timeout=2)
        time.sleep(1.5)             # opening the port can reset the board
        nonce = secrets.token_hex(4)
        self.s.reset_input_buffer()
        self.s.write(f"SYNC {nonce}\n".encode())
        end = time.time() + 5
        while time.time() < end:
            if self.s.readline().strip().endswith(f"SYNC {nonce}".encode()):
                return
        raise SystemExit("No answer. Is ESP-SDR on the board, and is this its port?")

    def ask(self, text):
        self.s.write((text + "\n").encode())
        line = self.s.readline().decode("ascii", "replace").strip()
        if not line or line.startswith("ERR"):
            raise SystemExit(f"The board answered {line!r} to {text!r}")
        return line

    def capture(self):
        head = self.ask(f"CAP16 {SAMPLES} 0").split()
        if head[0] != "DATA":
            raise SystemExit(f"Unexpected answer: {head}")
        size = int(head[1]) * 2
        raw = self.s.read(size)
        if len(raw) != size or zlib.crc32(raw) != int(head[2], 16):
            return None             # damaged on the way; skip it
        v = np.frombuffer(raw, np.int8).astype(np.float32)
        return v[0::2] - 1j * v[1::2]       # the board sends I and -Q


def record(a):
    b = Board(a.port)
    print(b.ask("INFO"))
    b.ask(f"FREQ {a.mhz}")
    b.ask(f"GAIN MANUAL {a.gain}")          # automatic gain fakes signals
    kept, tried = [], 0
    limit = a.count * 40
    while len(kept) < a.count and tried < limit:
        tried += 1
        iq = b.capture()
        if iq is None:
            continue
        db = spectrogram(iq)
        busy = features(db)["duty"] > 0
        if busy == (a.label != "nothing"):
            kept.append(db.astype(np.float16))
        if tried % 25 == 0:
            print(f"\r{len(kept)} of {a.count} kept, {tried} captured", end="", flush=True)
    print()
    if not kept:
        raise SystemExit("Nothing kept. Move the device closer, make it send, or raise --gain.")
    DATA.mkdir(exist_ok=True)
    out = DATA / f"{a.label}-{time.strftime('%Y%m%d-%H%M%S')}.npz"
    np.savez_compressed(out, db=np.stack(kept), label=a.label, mhz=a.mhz, gain=a.gain)
    print("saved", out)


def score(sets):
    seen = [k for k in KINDS if k in sets]
    print("true \\ said".ljust(12) + "".join(k.rjust(11) for k in KINDS))
    right = []
    for k in seen:
        said = [recognize(d.astype(np.float32))[0] for d in sets[k]]
        right.append(said.count(k) / len(said))
        print(k.ljust(12) + "".join(str(said.count(j)).rjust(11) for j in KINDS))
    print(f"average correct per kind: {100 * np.mean(right):.0f}%")
    return np.mean(right)


def check(_):
    sets = {}
    for p in sorted(DATA.glob("*.npz")):
        z = np.load(p)
        sets.setdefault(str(z["label"]), []).extend(z["db"])
    if not sets:
        raise SystemExit("No recordings yet.")
    score(sets)
    print("Bursts recorded as one kind can contain another, because the band is shared.")


def fake(kind, g):
    n, t = SAMPLES, np.arange(SAMPLES) / RATE
    noise = (g.normal(size=n) + 1j * g.normal(size=n)) * 1.5
    if kind == "nothing":
        return noise
    amp = 10 ** (g.uniform(1.0, 1.6))
    f0 = g.uniform(-28e6, 28e6)
    if kind == "wifi":              # 52 carriers, 312.5 kHz apart, 4 us symbols
        x = np.zeros(n, complex)
        for s in range(0, n, 320):
            carriers = np.r_[-26:0, 1:27]
            sym = np.exp(2j * np.pi * g.integers(0, 4, 52) / 4)
            m = min(320, n - s)
            x[s:s + m] = np.exp(2j * np.pi * np.outer(np.arange(m) / 256, carriers)) @ sym
        x *= amp / np.sqrt(52) * 1.6
        f0 = g.choice([-20e6, -10e6, 0, 15e6])
        a = int(g.uniform(0, 0.5) * n)
        gate = (np.arange(n) >= a) & (np.arange(n) < a + int(g.uniform(0.3, 1) * n))
    elif kind == "bluetooth":       # 1 Mbit/s frequency shift keying
        bits = np.repeat(g.choice([-1.0, 1.0], n // 80 + 1), 80)[:n]
        bits = np.convolve(bits, np.hanning(80) / np.hanning(80).sum(), "same")
        x = amp * np.exp(2j * np.pi * np.cumsum(bits * g.uniform(150e3, 250e3)) / RATE)
        a = int(g.uniform(0, 0.4) * n)
        gate = (np.arange(n) >= a) & (np.arange(n) < a + int(g.uniform(0.3, 1) * n))
    else:                           # a tone that wanders by a few MHz
        path = g.uniform(1e6, 4e6) * np.sin(2 * np.pi * g.uniform(3e3, 9e3) * t + g.uniform(0, 6.28))
        x = amp * np.exp(2j * np.pi * np.cumsum(path) / RATE)
        gate = np.ones(n, bool)
    return np.clip(np.round((x * np.exp(2j * np.pi * f0 * t) * gate + noise).view(float)), -128, 127).view(complex)


def selftest(_):
    g = np.random.default_rng(5)
    sets = {k: [spectrogram(fake(k, g)) for _ in range(150)] for k in KINDS[:4]}
    assert score(sets) > 0.9
    print("Passed on made-up signals. Real ones are messier.")


p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
s = p.add_subparsers(required=True)
r = s.add_parser("record")
r.add_argument("port")
r.add_argument("label", choices=KINDS[:4])
r.add_argument("--count", type=int, default=200)
r.add_argument("--mhz", type=int, default=2442)
r.add_argument("--gain", type=int, default=30)
r.set_defaults(run=record)
s.add_parser("check").set_defaults(run=check)
s.add_parser("selftest").set_defaults(run=selftest)
if __name__ == "__main__":
    a = p.parse_args()
    a.run(a)
