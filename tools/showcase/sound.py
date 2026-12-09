"""A filmed take's sound: the WAV flint-player writes with --sound-out.

Under --frame-step the player mixes its sound on the game clock (Flint #2067),
so <frames>/sound.wav starts at game time 0, is as long as the run and is the
same every run. Frame f_0001 is the first frame at or after the shot's t0, so
the sound under frame n starts at t0 + (n - 1) / fps: an excerpt is cut with
`-ss <game seconds>` on the WAV. The mix is heard from the camera. The WAV
ends where the LAST frame begins (the run exits on it), so that one frame has
no sound under it: `frames_heard` is the take's frames that do.

The WAV is 32-bit float, but the mix in it has already been clamped to full
scale by kira's renderer (as the speakers' is in play), so a take whose mix
goes over is CLIPPED, flat-topped at exactly 1.0, and no gain afterwards
mends it: `measure` counts those samples, and the cure is to film the shot
with less on the sfx bus (shots.py `sfx_volume`). It also picks a gain that
holds the filmed span's peak to HEADROOM_DB, written to sound.json beside the
WAV; the master mux and encode.py apply it.
"""

import json
import math
import os
import struct

import numpy as np

HEADROOM_DB = -1.0     # no take's peak above this (issue #17)
SAFETY_DB = 0.3        # aim this far under it: AAC overshoots a little


def read_wav(path):
    """(sample_rate, samples[frames, channels] float32) of a PCM or float WAV."""
    with open(path, "rb") as f:
        data = f.read()
    if data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise ValueError("%s: not a WAV" % path)
    pos, fmt, pcm = 12, None, None
    while pos + 8 <= len(data):
        cid, size = data[pos:pos + 4], struct.unpack("<I", data[pos + 4:pos + 8])[0]
        body = data[pos + 8:pos + 8 + size]
        if cid == b"fmt ":
            fmt = struct.unpack("<HHIIHH", body[:16])
        elif cid == b"data":
            pcm = body
        pos += 8 + size + (size & 1)
    if fmt is None or pcm is None:
        raise ValueError("%s: no fmt or data chunk" % path)
    tag, channels, rate, _, _, bits = fmt
    if tag == 3 and bits == 32:
        s = np.frombuffer(pcm, dtype="<f4")
    elif tag == 1 and bits == 16:
        s = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768.0
    else:
        raise ValueError("%s: format %d/%d bits not read" % (path, tag, bits))
    return rate, s.reshape(-1, channels)


def db(x):
    return 20.0 * math.log10(x) if x > 0 else -math.inf


def measure(wav, t0, frames, fps):
    """Peak, RMS and the gain for the take's filmed span, from t0 over the
    frames that have sound under them."""
    rate, s = read_wav(wav)
    heard = min(frames, int(round((len(s) / rate - t0) * fps)))
    seconds = heard / fps
    a, b = int(round(t0 * rate)), int(round((t0 + seconds) * rate))
    span = s[a:b]
    whole_peak = float(np.abs(s).max()) if len(s) else 0.0
    peak = float(np.abs(span).max()) if len(span) else 0.0
    rms = float(np.sqrt(np.mean(span.astype(np.float64) ** 2))) if len(span) else 0.0
    clipped = int((np.abs(span) >= 1.0).sum())
    gain_db = 0.0
    if db(peak) > HEADROOM_DB - SAFETY_DB:
        gain_db = (HEADROOM_DB - SAFETY_DB) - db(peak)
    return dict(rate=rate, wav_seconds=len(s) / rate, t0=t0, seconds=seconds,
                frames_heard=heard,
                peak_db=round(db(peak), 2), rms_db=round(db(rms), 2),
                whole_peak_db=round(db(whole_peak), 2), gain_db=round(gain_db, 2),
                clipped=clipped, silent=peak < 1e-6)


def sidecar(frames_dir):
    """sound.json beside a take's frames, or None when the take has no sound."""
    p = os.path.join(frames_dir, "sound.json")
    if not os.path.exists(p) or not os.path.exists(os.path.join(frames_dir, "sound.wav")):
        return None
    with open(p, encoding="utf-8") as f:
        return json.load(f)


def write_sidecar(frames_dir, info):
    with open(os.path.join(frames_dir, "sound.json"), "w", encoding="utf-8") as f:
        json.dump(info, f, indent=2)


def line(info):
    """The take's sound, in a few words."""
    if info is None:
        return "no sound"
    if info["silent"]:
        return "sound SILENT"
    g = ", gain %+.1f dB" % info["gain_db"] if info["gain_db"] else ""
    c = (", CLIPPED %d samples at the mixer (lower the shot's sfx_volume)" % info["clipped"]
         if info.get("clipped") else "")
    return "sound %.1f s, peak %.1f dB, RMS %.1f dB%s%s" % (
        info["seconds"], info["peak_db"], info["rms_db"], g, c)


def input_args(frames_dir, start, seconds):
    """ffmpeg input words for the take's sound from game time `start`."""
    return ["-ss", "%.6f" % start, "-t", "%.6f" % seconds, "-i",
            os.path.join(frames_dir, "sound.wav")]


def gain_filter(info):
    return "volume=%.2fdB" % info["gain_db"] if info and info["gain_db"] else "anull"
