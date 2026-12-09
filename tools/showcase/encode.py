"""Site media for the chaps.dev Float page, from cap.py's frame folders.

    python tools/showcase/encode.py [--dest DIR]

Hero: the `day` shot as a seamless loop (its first two seconds are crossfaded
under its last two, and playback starts just after them, so frame 0 is clean).
Clips: trimmed shots, plus the reality tears cut together with crossfades.
Posters and stills: single frames as JPEG.

Sound: each take's sound.wav (cap.py; game time 0 is its first sample, so a
clip from game time `start` cuts the WAV at `start`), with sound.json's gain,
as AAC 128 kb/s. Every `xfade` of the pictures has an `acrossfade` of the same
length and place under it (equal power: the takes are unrelated sound, which a
linear fade would dip in the middle). The hero's loop point is the one place
the picture runs on unbroken (its end is the frame before its start), so its
sound does too; the other clips fade in and out at their ends (FADE_IN,
FADE_OUT) so a hard cut into the mix doesn't click. A take with no sound.wav
(filmed before the kit kept sound, or sound=False) encodes silent and says so.

Level: by default a clip keeps the game's own level (the takes' gains only
hold peaks to -1 dB), so the storm is as much louder than the seat as it is
on the raft (about -34 LUFS for most, -18 for the storm). --lufs L instead
brings each clip to L LUFS integrated, up or down, each by its own gain and
never past -1 dB peak (a clip whose peak stops it falls short and says so):
for a page where each clip is heard alone, at whatever volume the viewer's
device is at. The read-back at the end prints each clip's peak and loudness.
"""

import argparse
import os
import subprocess

from PIL import Image

import sound

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SRC = os.path.join(ROOT, "renders", "showcase")
FPS = 30
SIZE = "1280:720"

# name -> (shot, capture t0, start s, end s)
CLIPS = {
    "where-you-sit": ("seat", 1.0, 1.0, 17.0),
    "the-deck-hesitates": ("swell", 2.0, 2.0, 12.0),
    "weather": ("storm", 1.5, 1.5, 19.5),
    "dead-calm": ("calm", 1.0, 1.0, 19.0),
    "the-whale": ("whale", 0.5, 0.5, 9.5),
    "the-visitor": ("visitor", 92.0, 92.0, 104.0),
}
TEARS = [("tear_matrix", 0.3, 0.3, 3.8), ("tear_blood", 0.3, 0.6, 5.4),
         ("tear_tron", 0.3, 0.6, 5.4)]
XFADE = 0.5
FADE_IN, FADE_OUT = 0.25, 0.6

# poster/still name -> (shot, frame number)
STILLS = {
    "poster-day": ("day", 765),
    "poster-where-you-sit": ("seat", 345),
    "poster-the-deck-hesitates": ("swell", 75),
    "poster-weather": ("storm", 165),
    "poster-dead-calm": ("calm", 400),
    "poster-the-whale": ("whale", 90),
    "poster-the-visitor": ("visitor", 120),
    "poster-reality-tears": ("tear_tron", 111),
    "sunrise": ("day", 60),
    "noon": ("day", 450),
    "the-whale-at-dusk": ("day", 930),
    "night": ("day", 1110),
    "whale-breach": ("whale", 90),
    "dead-calm": ("calm", 400),
    "storm": ("storm", 360),
    "lightning": ("storm", 165),
    "the-swell": ("swell", 75),
    "feet-in-the-water": ("seat", 345),
    "the-visitor": ("visitor", 120),
    "tear-matrix": ("tear_matrix", 30),
    "tear-blood": ("tear_blood", 111),
    "tear-tron": ("tear_tron", 111),
}

X264 = ["-c:v", "libx264", "-preset", "slow", "-pix_fmt", "yuv420p", "-movflags", "+faststart"]
AAC = ["-c:a", "aac", "-b:a", "128k", "-ar", "48000"]
# equal power under the picture's fades
ACROSS = "acrossfade=d=%g:c1=qsin:c2=qsin"


def frames(shot):
    return os.path.join(SRC, shot, "f_%04d.png")


LUFS = None   # --lufs: a loudness to lift each clip toward (None = the game's level)


def heard(shot, start=None, seconds=None):
    """The take's sound.json, or None (and a warning) for a silent take.
    With --lufs, its gain is the one that takes this excerpt toward LUFS."""
    info = sound.sidecar(os.path.join(SRC, shot))
    if info is None:
        print("  %s: no sound.wav, so its clip is silent" % shot)
        return None
    if LUFS is not None and start is not None:
        lufs, peak = loudness(shot, start, seconds)
        lift = min(LUFS - lufs, (sound.HEADROOM_DB - sound.SAFETY_DB) - peak)
        info = dict(info, gain_db=round(lift, 2))
        print("  %s: %.1f LUFS, peak %.1f dB -> gain %+.1f dB" % (shot, lufs, peak, lift))
    return info


def loudness(shot, start, seconds):
    """(integrated LUFS, peak dB) of a take's sound over an excerpt."""
    import re
    r = subprocess.run(["ffmpeg", "-hide_banner"] + sound_in(shot, start, seconds)
                       + ["-af", "ebur128=peak=sample", "-f", "null", "-"],
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    lufs = float(re.findall(r"I:\s+(-?[\d.]+) LUFS", r.stderr)[-1])
    peak = float(re.findall(r"Peak:\s+(-?[\d.inf]+) dBFS", r.stderr)[-1])
    return lufs, peak


def sound_in(shot, start, seconds):
    return sound.input_args(os.path.join(SRC, shot), start, seconds)


def first(t0, start):
    return int(round((start - t0) * FPS)) + 1


def ff(args):
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error"] + args, check=True)


def hero(dest, crf):
    n = len([f for f in os.listdir(os.path.join(SRC, "day")) if f.endswith(".png")])
    info = sound.sidecar(os.path.join(SRC, "day"))
    if info:
        # Only the frames with sound under them (all but the last), so the
        # loop point is unbroken in sound as it is in picture
        n = min(n, info["frames_heard"])
    blend = 2 * FPS
    body_s = (n - blend) / FPS
    args = ["-framerate", str(FPS), "-i", frames("day")]
    chain = ("[0]trim=end_frame=%d,setpts=PTS-STARTPTS,split[a][b];"
             "[a]trim=start_frame=%d,setpts=PTS-STARTPTS[body];"
             "[b]trim=end_frame=%d,setpts=PTS-STARTPTS[head];"
             "[body][head]xfade=transition=fade:duration=%g:offset=%g,scale=%s:flags=lanczos[v]"
             % (n, blend, blend, blend / FPS, body_s - blend / FPS, SIZE))
    maps = ["-map", "[v]"]
    info = heard("day", info["t0"], n / FPS) if info else heard("day")
    if info:
        # The same cut in sound: the body (from frame `blend` on) with the
        # head (its first `blend` frames) faded in under its last two seconds
        args += sound_in("day", info["t0"], n / FPS)
        chain += (";[1]%s,asplit[sa][sb];[sa]atrim=start=%g,asetpts=PTS-STARTPTS[sbody];"
                  "[sb]atrim=end=%g,asetpts=PTS-STARTPTS[shead];[sbody][shead]%s[s]"
                  % (sound.gain_filter(info), blend / FPS, blend / FPS, ACROSS % (blend / FPS)))
        maps += ["-map", "[s]"] + AAC
    ff(args + ["-filter_complex", chain] + maps + ["-crf", str(crf)] + X264
       + [os.path.join(dest, "a-day-at-sea.mp4")])


def clip(dest, name, shot, t0, start, end, crf):
    secs = int(round((end - start) * FPS)) / FPS
    args = ["-framerate", str(FPS), "-start_number", str(first(t0, start)), "-i", frames(shot)]
    out = ["-frames:v", str(int(round(secs * FPS))), "-vf", "scale=%s:flags=lanczos" % SIZE]
    info = heard(shot, start, secs)
    if info:
        args += sound_in(shot, start, secs)
        out += ["-map", "0:v:0", "-map", "1:a:0", "-af",
                "%s,afade=t=in:d=%g,afade=t=out:st=%g:d=%g"
                % (sound.gain_filter(info), FADE_IN, secs - FADE_OUT, FADE_OUT)] + AAC
    ff(args + out + ["-crf", str(crf)] + X264 + [os.path.join(dest, name + ".mp4")])


def tears(dest, crf):
    args, chain, offset = [], "", 0.0
    for i, (shot, t0, start, end) in enumerate(TEARS):
        args += ["-framerate", str(FPS), "-start_number", str(first(t0, start)),
                 "-t", "%g" % (end - start), "-i", frames(shot)]
    infos = [heard(shot, start, end - start) for (shot, _, start, end) in TEARS]
    with_sound = all(infos)
    if with_sound:
        for (shot, _, start, end) in TEARS:
            args += sound_in(shot, start, end - start)
    durs = [e - s for (_, _, s, e) in TEARS]
    k = len(TEARS)
    prev, sprev = "[0]", "[%d]" % k
    if with_sound:
        chain += "[%d]%s[s0];" % (k, sound.gain_filter(infos[0]))
        sprev = "[s0]"
    for i in range(1, k):
        offset += durs[i - 1] - XFADE
        out = "[x%d]" % i
        chain += "%s[%d]xfade=transition=fade:duration=%g:offset=%g%s;" % (prev, i, XFADE, offset, out)
        prev = out
        if with_sound:
            # acrossfade overlaps the last XFADE of one with the first of the
            # next: the same seconds the pictures share
            chain += "[%d]%s[g%d];%s[g%d]%s[a%d];" % (
                k + i, sound.gain_filter(infos[i]), i, sprev, i, ACROSS % XFADE, i)
            sprev = "[a%d]" % i
    chain += "%sscale=%s:flags=lanczos[v]" % (prev, SIZE)
    maps = ["-map", "[v]"]
    if with_sound:
        total = sum(durs) - XFADE * (k - 1)
        chain += ";%safade=t=in:d=%g,afade=t=out:st=%g:d=%g[s]" % (
            sprev, FADE_IN, total - FADE_OUT, FADE_OUT)
        maps += ["-map", "[s]"] + AAC
    ff(args + ["-filter_complex", chain] + maps + ["-crf", str(crf)] + X264
       + [os.path.join(dest, "reality-tears.mp4")])


def peaks(dest):
    """Each encoded clip's sound, as ffmpeg's astats reads it back."""
    import re
    for f in sorted(os.listdir(dest)):
        if not f.endswith(".mp4"):
            continue
        r = subprocess.run(["ffmpeg", "-hide_banner", "-i", os.path.join(dest, f), "-af",
                            "astats=measure_perchannel=none,ebur128=peak=sample", "-f", "null",
                            "-"],
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
        pk = re.findall(r"Peak level dB: ([-\d.inf]+)", r.stderr)
        rms = re.findall(r"RMS level dB: ([-\d.inf]+)", r.stderr)
        lufs = re.findall(r"I:\s+(-?[\d.]+) LUFS", r.stderr)
        print("  %-28s %s" % (f, ("peak %s dB, RMS %s dB, %s LUFS" % (pk[-1], rms[-1], lufs[-1]))
                               if pk else "no sound"))


def stills(dest):
    for name, (shot, n) in STILLS.items():
        im = Image.open(os.path.join(SRC, shot, "f_%04d.png" % n)).convert("RGB")
        im.save(os.path.join(dest, name + ".jpg"), quality=88, optimize=True)
    im = Image.open(os.path.join(SRC, "under_still.png")).convert("RGB")
    im.save(os.path.join(dest, "underwater.jpg"), quality=88, optimize=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dest", default=os.path.join(ROOT, "renders", "showcase", "site"))
    ap.add_argument("--crf", type=int, default=28)
    ap.add_argument("--lufs", type=float, help="lift each clip toward this loudness")
    a = ap.parse_args()
    global LUFS
    LUFS = a.lufs
    os.makedirs(a.dest, exist_ok=True)
    hero(a.dest, a.crf + 1)
    for name, spec in CLIPS.items():
        clip(a.dest, name, *spec, a.crf)
    tears(a.dest, a.crf + 3)
    stills(a.dest)
    for f in sorted(os.listdir(a.dest)):
        print("%-34s %6.0f KB" % (f, os.path.getsize(os.path.join(a.dest, f)) / 1024))
    print("sound, read back from the encodes:")
    peaks(a.dest)


if __name__ == "__main__":
    main()
