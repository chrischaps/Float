"""Float showcase capture: the real game, frame by frame.

    python tools/showcase/cap.py SHOT [SHOT ...] [--preview] [--out DIR] [-j N]

Each shot runs flint-player on a patched copy of scenes/float.scene.toml:
  * `set` entries override scene fields (time of day, forced weather, event
    one-shots like dead_calm.trigger_calm or reality.trigger_mode);
  * the title card is off unless the shot asks for it;
  * with a `camera`, tools/showcase/showcase_camera.rhai takes the view and a
    temp copy of seat_camera.rhai stops writing the camera (the seat script
    still runs: body.rhai reads what it publishes). Without one, the shot is
    the real first-person seat, steered by `input` (gamepad sticks, keys);
  * the seat copy never captures the mouse, so captures can run in the
    background while the machine is in use;
  * `--frame-step 1/fps` advances the game exactly one frame per frame and
    every frame between t0 and t1 is written, so the footage is smooth however
    slow the capture runs and every run of a shot plays out identically
    (the scripts' random draws are seeded under --frame-step, Flint #635);
  * a filmed take keeps its sound: --frame-step mixes on the game clock with
    no device (Flint #2067) and --sound-out writes that mix as
    <out>/<shot>/sound.wav, game time 0 to the exit, heard from the camera
    (the seat's eye, or showcase_camera.rhai's for an external view). It is
    the same every run. sound.json beside it holds the filmed span's peak and
    RMS, and the gain (if any) that keeps the peak at or under -1 dB
    (tools/showcase/sound.py). The music bus is held at 0 for the whole run
    (--music-volume, Flint #2071) while audio/music_*.ogg are placeholders;
    --music films the beds too. A time-lapse shot (step != 1/fps) and a shot
    with sound=False are muted, as are previews and stills (--mute).

--preview: 640x360, a frame every 0.5 s, stitched into <out>/<shot>_sheet.jpg.
Default (final): 1920x1080 at 30 fps into <out>/<shot>/f_NNNN.png + sound.wav,
then <out>/<shot>.mp4 (x264 CRF 14 + AAC 256 kb/s master; the site encodes are
made from the frames and the WAV, tools/showcase/encode.py).

Shots live in tools/showcase/shots.py. Temp scenes/scripts are named _cap_*
and removed afterwards.
"""

import argparse
import concurrent.futures as cf
import glob
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
HERE = os.path.dirname(os.path.abspath(__file__))
PLAYER = os.path.join(ROOT, "engine", "target", "release", "flint-player.exe")
# The sfx bus's level for every filmed take (--sfx-volume, held the whole run).
# It sits under every volume a script sets, so the mix keeps its balance and
# only its level moves, before kira clamps the output at full scale.
FILM_SFX = 1.0
sys.path.insert(0, HERE)
from shots import SHOTS  # noqa: E402
import sound  # noqa: E402


def rhai_value(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, str):
        return '"%s"' % v
    if isinstance(v, int):
        return str(v)
    return repr(float(v))


def toml_value(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, str):
        return '"%s"' % v
    if isinstance(v, (list, tuple)):
        return "[" + ", ".join(toml_value(x) for x in v) + "]"
    return repr(float(v)) if isinstance(v, float) else str(v)


def camera_script(params):
    src = open(os.path.join(HERE, "showcase_camera.rhai"), encoding="utf-8").read()
    m = re.search(r"// >>> PARAMS\n(.*?)// <<< PARAMS", src, flags=re.S)
    defaults = dict(re.findall(r"let (\w+) = (.*?);", m.group(1)))
    for k, v in params.items():
        if k not in defaults:
            raise ValueError("unknown camera param %s" % k)
        defaults[k] = rhai_value(v)
    block = "".join("let %s = %s;\n" % kv for kv in defaults.items())
    return src[:m.start(1)] + block + src[m.end(1):]


def seat_script(external):
    """seat_camera.rhai without the mouse grab (and, for external cameras,
    without the camera writes and the underwater mode)."""
    src = open(os.path.join(ROOT, "scripts", "seat_camera.rhai"), encoding="utf-8").read()
    src, n = re.subn(r"set_cursor_captured\(true\);", "// (cap) no mouse grab", src)
    assert n >= 2, "seat_camera.rhai: cursor capture calls moved"
    if external:
        src, n = re.subn(r"^(\s*)(set_camera_(position|target)\()", r"\1// (cap) \2", src, flags=re.M)
        assert n == 2, "seat_camera.rhai: camera writes moved"
        src, n = re.subn(r"if uw_mix > 0\.001 \{", "if false && uw_mix > 0.001 {", src)
        assert n == 1, "seat_camera.rhai: underwater block moved"
        # The ears are the camera's, and the camera isn't under: without this
        # a dunk of the (unseen) seat eye would muffle the whole mix to 400 Hz
        # and play the plunge one-shots over a dry picture.
        src, n = re.subn(r"let sub_now = clamp\(d / full_m, 0\.0, 1\.0\);",
                         "let sub_now = 0.0; // (cap) external view: the ears are dry", src)
        assert n == 1, "seat_camera.rhai: submerged publish moved"
    return src


def set_field(text, table, field, value):
    """Set `field = value` inside [table], or add it if the table lacks it."""
    v = toml_value(value)
    pat = re.compile(r"(^\[" + re.escape(table) + r"\]\s*$(?:(?!^\[).)*?^)" + re.escape(field)
                     + r"\s*=[^\n#]*", re.M | re.S)
    new, n = pat.subn(lambda m: m.group(1) + "%s = %s " % (field, v), text, count=1)
    if n:
        return new
    head = re.compile(r"^\[" + re.escape(table) + r"\]\s*$", re.M)
    m = head.search(text)
    if not m:
        raise ValueError("no table [%s]" % table)
    return text[:m.end()] + "\n%s = %s" % (field, v) + text[m.end():]


def build_variant(name, shot):
    text = open(os.path.join(ROOT, "scenes", "float.scene.toml"), encoding="utf-8").read()
    tag = "_cap_" + name
    temps = []
    external = "camera" in shot

    sets = [("entities.title_controller.title", "enabled", False)] if not shot.get("title") else []
    sets += shot.get("set", [])
    for (table, field, value) in sets:
        text = set_field(text, table, field, value)

    seat_file = tag + "_seat.rhai"
    text = set_field(text, "entities.seat_camera.script", "source", seat_file)
    p = os.path.join(ROOT, "scripts", seat_file)
    with open(p, "w", encoding="utf-8") as f:
        f.write(seat_script(external))
    temps.append(p)

    text += "\n\n# --- showcase capture (tools/showcase/cap.py) ---\n" + shot.get("append", "")
    if external:
        cam_file = tag + "_camera.rhai"
        text += ('\n[entities.showcase_camera]\n[entities.showcase_camera.script]\nsource = "%s"\n'
                 % cam_file)
        p = os.path.join(ROOT, "scripts", cam_file)
        with open(p, "w", encoding="utf-8") as f:
            f.write(camera_script(shot["camera"]))
        temps.append(p)

    scene_out = os.path.join(ROOT, "scenes", tag + ".scene.toml")
    with open(scene_out, "w", encoding="utf-8") as f:
        f.write(text)
    temps.append(scene_out)
    inp = os.path.join(ROOT, "scenes", tag + ".input.txt")
    with open(inp, "w", encoding="utf-8") as f:
        f.write(shot.get("input", "").replace(";", "\n") + "\n")
    temps.append(inp)
    return scene_out, inp, temps


def audio_flags(shot, preview, step, fps, frames_dir, music):
    """The player's sound flags, and whether the take writes a sound.wav."""
    filmed = (not preview and shot.get("sound", True)
              and abs(step * fps - 1.0) < 1e-9)
    if not filmed:
        return ["--mute"], False
    words = ["--sound-out", os.path.join(frames_dir, "sound.wav"),
             "--sfx-volume", repr(float(shot.get("sfx_volume", FILM_SFX)))]
    if not music:
        words += ["--music-volume", "0"]
    return words, True


def run_shot(name, out, preview, keep=False, music=False):
    shot = SHOTS[name]
    scene, inp, temps = build_variant(name, shot)
    fps = shot.get("fps", 30)
    step = shot.get("step", 1.0 / fps)        # game seconds per frame (> 1/fps = time-lapse)
    t0, t1 = shot["t"]
    if shot.get("still"):
        return run_still(name, shot, scene, inp, temps, out, t0, preview)
    if preview:
        w, h = 640, 360
        every = shot.get("preview_every", 0.5) * step * fps
        frames_dir = os.path.join(out, "_prev_" + name)
    else:
        w, h = shot.get("size", (1920, 1080))
        every, frames_dir = step, os.path.join(out, name)
    shutil.rmtree(frames_dir, ignore_errors=True)
    os.makedirs(frames_dir)
    frames_dir = os.path.abspath(frames_dir)   # the player's cwd is ROOT
    audio, heard = audio_flags(shot, preview, step, fps, frames_dir, music)
    cmd = [PLAYER, scene, "--schemas", "engine/schemas", "--schemas", "schemas",
           "--width", str(w), "--height", str(h)] + audio + [
           "--frame-step", repr(step), "--input-script", inp,
           "--screenshot", os.path.join(frames_dir, "f.png"), "--screenshot-at", repr(t0),
           "--screenshot-every", repr(every), "--exit-after", repr(t1)]
    if not preview:
        cmd += ["--msaa", "4"]
    env = dict(os.environ, FLINT_VSYNC="0", RUST_LOG="warn,script=info,report=info")
    try:
        r = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True,
                           encoding="utf-8", errors="replace")
    finally:
        if not keep:
            for p in temps:
                try:
                    os.remove(p)
                except OSError:
                    pass
    log = r.stdout + r.stderr
    with open(os.path.join(out, name + "_log.txt"), "w", encoding="utf-8") as f:
        f.write(log)
    errs = [l for l in log.splitlines() if ("rror" in l or "panic" in l) and "atlas" not in l
            and "no errors" not in l]
    frames = sorted(glob.glob(os.path.join(frames_dir, "f_*.png")))
    info = None
    if heard and frames:
        wav = os.path.join(frames_dir, "sound.wav")
        if os.path.exists(wav):
            info = sound.measure(wav, t0, len(frames), fps)
            info.update(shot=name, fps=fps, frames=len(frames), music=music,
                        sfx_volume=float(shot.get("sfx_volume", FILM_SFX)))
            sound.write_sidecar(frames_dir, info)
        else:
            errs.append("no sound.wav written")
    msg = "%s: %d frames, %s%s" % (name, len(frames), sound.line(info),
                                   ("; " + " | ".join(errs[:4])) if errs else "")
    if preview:
        sheet(frames, os.path.join(out, name + "_sheet.jpg"), t0, every)
    elif frames:
        mp4 = os.path.join(out, name + ".mp4")
        cmd = ["ffmpeg", "-y", "-loglevel", "error", "-framerate", str(fps), "-i",
               os.path.join(frames_dir, "f_%04d.png")]
        if info:
            # f_0001 is game time t0, and so is this sample of the WAV (the
            # last frame has none under it: the run ends as it begins)
            cmd += sound.input_args(frames_dir, t0, info["seconds"])
            cmd += ["-map", "0:v:0", "-map", "1:a:0", "-af", sound.gain_filter(info),
                    "-c:a", "aac", "-b:a", "256k"]
        cmd += ["-c:v", "libx264", "-crf", "14", "-preset", "slow", "-pix_fmt", "yuv420p", mp4]
        subprocess.run(cmd, check=True)
    return msg


def run_still(name, shot, scene, inp, temps, out, t0, preview):
    """One frame at game time t0 -> <out>/<name>.png."""
    w, h = (960, 540) if preview else shot.get("size", (2560, 1440))
    png = os.path.join(out, name + ".png")
    cmd = [PLAYER, scene, "--schemas", "engine/schemas", "--schemas", "schemas",
           "--width", str(w), "--height", str(h), "--mute",
           "--frame-step", repr(1.0 / shot.get("fps", 30)), "--input-script", inp,
           "--screenshot", png, "--screenshot-at", repr(t0), "--exit-after", repr(t0 + 0.2)]
    if not preview:
        cmd += ["--msaa", "4"]
    try:
        r = subprocess.run(cmd, cwd=ROOT, env=dict(os.environ, FLINT_VSYNC="0"),
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
    finally:
        for p in temps:
            try:
                os.remove(p)
            except OSError:
                pass
    return "%s: %s" % (name, "ok" if os.path.exists(png) else "NO FRAME " + r.stderr[-300:])


def sheet(frames, path, t0, every, per_page=16):
    """Contact sheets, 4x4 per page: <path>, <path stem>_2.jpg, ..."""
    from PIL import Image, ImageDraw
    cols, tw, th = 4, 400, 225
    for page in range(0, len(frames), per_page):
        chunk = frames[page:page + per_page]
        rows = (len(chunk) + cols - 1) // cols
        S = Image.new("RGB", (cols * tw, rows * th), (0, 0, 0))
        d = ImageDraw.Draw(S)
        for i, f in enumerate(chunk):
            im = Image.open(f).convert("RGB").resize((tw, th))
            x, y = (i % cols) * tw, (i // cols) * th
            S.paste(im, (x, y))
            d.text((x + 4, y + 4), "t=%.1f" % (t0 + (page + i) * every), fill=(255, 255, 0))
        n = page // per_page + 1
        S.save(path if n == 1 else path.replace(".jpg", "_%d.jpg" % n), quality=80)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("shots", nargs="+")
    ap.add_argument("--preview", action="store_true")
    ap.add_argument("--keep", action="store_true", help="leave the _cap_ temp files")
    ap.add_argument("--out", default=os.path.join(ROOT, "renders", "showcase"))
    ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--music", action="store_true",
                    help="film the music beds too (they are placeholders until the real tracks)")
    a = ap.parse_args()
    names = list(SHOTS) if a.shots == ["all"] else a.shots
    os.makedirs(a.out, exist_ok=True)
    with cf.ThreadPoolExecutor(a.j) as ex:
        for msg in ex.map(lambda n: run_shot(n, a.out, a.preview, a.keep, a.music), names):
            print(msg, flush=True)


if __name__ == "__main__":
    main()
