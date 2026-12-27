#!/usr/bin/env python3
"""Deterministic, sample-free DieCloud logo sound design. Python + numpy + scipy.

Only noise, inharmonic resonators and a single non-pitched impact are used.
No music, sample libraries, synthesis presets or network access.
"""
from pathlib import Path
import argparse
import wave
import numpy as np
from scipy.signal import butter, sosfilt

SR = 48000
SECONDS = 5.4
N = round(SR*SECONDS)
T = np.arange(N, dtype=np.float64) / SR
RNG = np.random.default_rng(20261227)


def smoothstep(start, end):
    x = np.clip((T - start)/(end-start), 0, 1)
    return x*x*(3-2*x)


def band(lo, hi):
    data = sosfilt(butter(2, (lo, hi), btype="bandpass", fs=SR, output="sos"), RNG.normal(size=N+1024))[1024:]
    return data / np.sqrt(np.mean(data**2))


def pan(signal, position=0):
    # Constant-power stereo pan. 0 is centre, +/-1 is hard L/R.
    theta = (np.clip(position, -1, 1) + 1) * np.pi/4
    return np.column_stack((signal*np.cos(theta), signal*np.sin(theta)))


def thump(t, low, high, decay):
    age = np.maximum(0, T-t)
    phase = 2*np.pi*(low*age + (high-low)*decay*(-np.expm1(-age/decay)))
    env = smoothstep(t, t+0.034)*np.exp(-age/0.18)
    return np.sin(phase)*env


def ring(t, partials):
    age = np.maximum(T-t, 0)
    out = np.zeros((N, 2))
    attack = smoothstep(t, t+0.025)
    for f, decay, gain, position in partials:
        # Nonharmonic partials are approximate metal mode frequencies, not notes.
        phase = RNG.uniform(0, 2*np.pi)
        resonator = gain*np.sin(2*np.pi*f*age+phase)*attack*np.exp(-age/decay)
        out += pan(resonator, position)
    return out


def render():
    mix = np.zeros((N, 2))
    # 0.1–2.8: soft camera-entry breeze, slowly crossing the stereo field.
    breeze = smoothstep(.10, 1.68)*(1-smoothstep(2.35, 3.20))
    sweep = -.65 + 1.30*smoothstep(.35, 2.4)
    mix += pan((.010*band(100, 550)+.0065*band(650, 3100))*breeze, sweep)
    mix += pan(.0035*band(1750, 5200)*breeze, -.5*sweep)

    # 0.8–3.35: pressure and friction as light rakes the bevel.
    lift = smoothstep(.75, 3.13)*(1-smoothstep(3.20, 3.60))
    mix += pan(.022*band(43, 110)*lift, 0)
    mix += pan(.012*band(125, 450)*lift, -.12)
    high = smoothstep(1.50, 3.23)*(1-smoothstep(3.25, 3.57))
    for k in range(5):
        collision = band(580+440*k, 1100+620*k)
        motion = smoothstep(1.40+.21*k, 3.16+.025*k)
        mix += pan(.0048*collision*high*motion, -.4+.2*k)

    # 2.10: brief polished edge reflection, not a notification or a melody.
    glint = smoothstep(1.88, 2.14)*(1-smoothstep(2.16, 2.59))
    mix += pan(.012*band(2300, 6800)*glint, -.65+1.15*smoothstep(1.96, 2.43))

    # 3.36: definitive reveal. Controlled rounded low hit and a warm mid-band
    # pressure burst; no hard click, no aggressive sub bass.
    hit = 3.36
    mix += pan(.155*thump(hit, 45, 98, .055), 0)
    age = np.maximum(T-hit, 0)
    body = smoothstep(hit, hit+.022)*np.exp(-age/.125)
    mix += pan(.039*band(90, 430)*body, 0)
    mix += pan(.016*band(1100, 3100)*body, .16)

    # Single strike of fictitious metal: inharmonic damped overtones and
    # a diffuse reflection which dissolves with the hold.
    mix += ring(hit+.045, [
        (629, .29, .017, -.24),
        (947, .47, .014, .26),
        (1387, .52, .020, -.34),
        (1709, .30, .012, .40),
        (2341, .34, .010, -.55),
        (3109, .22, .0070, .54),
        (4187, .18, .0045, -.60),
    ])
    tail = smoothstep(hit+.04, hit+.22)*np.exp(-age/.63)
    mix += pan(.012*band(420, 1600)*tail, -.52)
    mix += pan(.011*band(530, 1920)*tail, .52)

    # Gently filter infra-sound and excess sharp air; guarantee silent ends.
    mix = sosfilt(butter(2, (34, 9000), btype="bandpass", fs=SR, output="sos"), mix, axis=0)
    mix *= (smoothstep(0, .07)*(1-smoothstep(4.79, 5.395)))[:,None]
    target_peak = 10**(-8/20)
    mix *= target_peak/np.max(np.abs(mix))
    assert np.max(np.abs(mix)) <= .399
    return mix


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    mix = render()
    stereo = np.round(mix*32767).astype('<i2')
    with wave.open(str(args.output), 'wb') as wav:
        wav.setnchannels(2)
        wav.setsampwidth(2)
        wav.setframerate(SR)
        wav.writeframes(stereo.tobytes())
    assert stereo.shape == (259200,2)
    assert np.all(stereo[[0,-1]] == 0)
    print(f"{N} frames, {N/SR:.2f} s, peak {20*np.log10(np.max(np.abs(mix))):.2f} dBFS")


if __name__ == '__main__':
    main()
