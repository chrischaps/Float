// volume.rhai — the player's own volume (#21): no menu, three keys.
//
//   - / =  (or the numpad's - / +)   the whole game down / up, in ten steps
//   M                                 the music off / on
//
// Both are the PLAYER's volumes (set_user_bus_volume), not the game's: they
// sit under every fade music.rhai, water_ambience.rhai and weather.rhai
// make, so no script's mix overwrites them, and the engine keeps them
// between runs in <config>/float/audio.toml (flint.toml's project id;
// localStorage on the web). Holding a volume key repeats it.
//
// What is shown is one quiet line in the title card's type, low on the
// screen: it fades in on the key, holds two seconds and goes. A quiet the
// player left behind last time is said once as the title's prompt comes up
// (master below full, or the music off), so a game that starts silent says
// why and which key brings it back.
//
// The line's pieces are sprites from tools/generate_title.py (hud_*.png),
// drawn at the prompt's scale and cropped to one band so they line up at one height; the *_W consts below
// are each one's width over that height and LINE_H_FRAC the band's height
// as a fraction of the screen's width. The generator checks them.
//
// title.rhai leaves the card up for these three keys: turning the sound
// down is not "I'm here".

const STEPS = 10;            // master in tenths of the slider...
                             // ...heard at (step/10)^2: step 5 is -12 dB, so
                             // each press sounds about as big as the last
const FADE_IN_S = 0.25;
const HOLD_S = 2.0;
const FADE_OUT_S = 0.9;
const REPEAT_DELAY_S = 0.45; // a held volume key starts repeating after...
const REPEAT_EVERY_S = 0.12; // ...and then steps this often
const REMIND_AT_S = 2.6;     // as PRESS ANY KEY comes up (title sub_delay 1.6 s + a beat)
const REMIND_HOLD_S = 4.0;

const LINE_Y = 0.80;         // the volume line's centre, of screen height
const MUSIC_DROP = 1.7;      // the music line sits this many line heights below
const GAP = 1.3;             // between a word and the gauge, in line heights
const TICK_PITCH = 0.55;     // the gauge's bars, in line heights apart
const INK = 0.80;            // the words' and the bars' alpha (the prompt's 0.78)
const HINT = 0.45;           // the key names

const LINE_H_FRAC = 0.01460; // hud_*.png height / screen width (the prompt's scale)
const VOLUME_W = 6.3636;     // hud_volume.png width / height
const MUSIC_ON_W = 7.8939;
const MUSIC_OFF_W = 8.5303;
const KEY_VOLUME_W = 2.2273;
const KEY_MUSIC_W = 1.2121;
const TICK_W = 0.5303;       // hud_tick.png and hud_tick_low.png alike

let t = 0.0;
let step = -1;          // master in steps; read from the engine on the first frame
let vol_age = -1.0;     // seconds since the volume line was asked for; < 0 = hidden
let vol_hold = HOLD_S;
let mus_age = -1.0;     // the same for the music line
let mus_hold = HOLD_S;
let held = 0.0;         // seconds a volume key has been down
let repeat_t = 0.0;
let reminded = false;

fn sstep(x) {
    let c = clamp(x, 0.0, 1.0);
    c * c * (3.0 - 2.0 * c)
}

// The helpers are PURE: a function the callbacks call sees none of the
// script's consts or lets (Float's scope gotcha), so each takes what it uses.

// The slider's step (0..steps) for a player volume, and back.
fn step_of(v, steps) {
    let s = (sqrt(clamp(v, 0.0, 1.0)) * steps.to_float()).round().to_int();
    if s < 0 { 0 } else if s > steps { steps } else { s }
}

fn level_of(s, steps) {
    let f = s.to_float() / steps.to_float();
    f * f
}

// A line's alpha `age` seconds after it was asked for: in over `fin`, held
// for `hold`, out over `fout`; 0 while hidden (age < 0).
fn envelope(age, fin, hold, fout) {
    if age < 0.0 { return 0.0; }
    if age < fin { return sstep(age / fin); }
    if age < fin + hold { return 1.0; }
    1.0 - sstep((age - fin - hold) / fout)
}

// The line's age a step on; -1 once it has gone.
fn tick_age(age, dt, fin, hold, fout) {
    if age < 0.0 { return age; }
    let a = age + dt;
    if a > fin + hold + fout { -1.0 } else { a }
}

fn on_update() {
    let dt = delta_time();
    t += dt;
    if step < 0 {
        step = step_of(user_bus_volume("master"), STEPS);
    }

    if !reminded && t >= REMIND_AT_S {
        reminded = true;
        if step < STEPS {
            vol_age = 0.0;
            vol_hold = REMIND_HOLD_S;
        }
        if user_bus_volume("music") <= 0.0 {
            mus_age = 0.0;
            mus_hold = REMIND_HOLD_S;
        }
    }

    // Volume: one step a press, and on from there while held.
    let dir = 0;
    if is_action_just_pressed("volume_down") {
        dir = -1;
        held = 0.0;
        repeat_t = 0.0;
    } else if is_action_just_pressed("volume_up") {
        dir = 1;
        held = 0.0;
        repeat_t = 0.0;
    } else {
        let hd = if is_action_pressed("volume_down") { -1 }
                 else if is_action_pressed("volume_up") { 1 }
                 else { 0 };
        if hd == 0 {
            held = 0.0;
        } else {
            held += dt;
            if held >= REPEAT_DELAY_S {
                repeat_t += dt;
                if repeat_t >= REPEAT_EVERY_S {
                    repeat_t -= REPEAT_EVERY_S;
                    dir = hd;
                }
            }
        }
    }
    if dir != 0 {
        let s = step + dir;
        if s < 0 { s = 0; }
        if s > STEPS { s = STEPS; }
        if s != step {
            step = s;
            set_user_bus_volume("master", level_of(s, STEPS));
        }
        // At the end of the range the line still shows: the press is
        // answered with where it stands. Asked again, a line restarts from
        // where its alpha stands, so a press while it fades brings it back
        // without a jump, and one while it holds holds anew.
        vol_age = FADE_IN_S * envelope(vol_age, FADE_IN_S, vol_hold, FADE_OUT_S);
        vol_hold = HOLD_S;
    }

    // Music: the one key turns it off and back on.
    if is_action_just_pressed("music_toggle") {
        let on = user_bus_volume("music") > 0.0;
        set_user_bus_volume("music", if on { 0.0 } else { 1.0 });
        mus_age = FADE_IN_S * envelope(mus_age, FADE_IN_S, mus_hold, FADE_OUT_S);
        mus_hold = HOLD_S;
    }

    vol_age = tick_age(vol_age, dt, FADE_IN_S, vol_hold, FADE_OUT_S);
    mus_age = tick_age(mus_age, dt, FADE_IN_S, mus_hold, FADE_OUT_S);
}

fn on_draw_ui() {
    let va = envelope(vol_age, FADE_IN_S, vol_hold, FADE_OUT_S);
    let ma = envelope(mus_age, FADE_IN_S, mus_hold, FADE_OUT_S);
    if va <= 0.0 && ma <= 0.0 { return; }

    let scr_w = screen_width();
    let scr_h = screen_height();
    if scr_w <= 0.0 || scr_h <= 0.0 { return; }

    let h = scr_w * LINE_H_FRAC;
    let ink = [1.0, 0.99, 0.96];    // the title card's warm white

    if va > 0.0 {
        let gauge_w = TICK_PITCH * h * (STEPS - 1).to_float() + TICK_W * h;
        let total = VOLUME_W * h + GAP * h + gauge_w + GAP * h + KEY_VOLUME_W * h;
        let x = (scr_w - total) * 0.5;
        let y = floor(scr_h * LINE_Y - h * 0.5 + 0.5);
        draw_sprite(x, y, VOLUME_W * h, h, "hud_volume.png", #{
            color: [ink[0], ink[1], ink[2], INK * va], layer: 11 });
        x += VOLUME_W * h + GAP * h;
        // Lit steps stand cap-tall, unlit ones are stubs on the baseline:
        // told apart by shape, which reads on noon water and at night alike
        // (alpha didn't: a dim bar showed as its own dark shadow by day).
        // Each bar on a whole pixel, so ten hairlines keep one even pitch.
        for i in 0..STEPS {
            let sprite = if i < step { "hud_tick.png" } else { "hud_tick_low.png" };
            let bx = floor(x + TICK_PITCH * h * i.to_float() + 0.5);
            draw_sprite(bx, y, TICK_W * h, h, sprite, #{
                color: [ink[0], ink[1], ink[2], INK * va], layer: 11 });
        }
        x += gauge_w + GAP * h;
        draw_sprite(x, y, KEY_VOLUME_W * h, h, "hud_key_volume.png", #{
            color: [ink[0], ink[1], ink[2], HINT * va], layer: 11 });
    }

    if ma > 0.0 {
        let on = user_bus_volume("music") > 0.0;
        let word_w = if on { MUSIC_ON_W } else { MUSIC_OFF_W };
        let word = if on { "hud_music_on.png" } else { "hud_music_off.png" };
        let total = word_w * h + GAP * h + KEY_MUSIC_W * h;
        let x = (scr_w - total) * 0.5;
        let y = floor(scr_h * LINE_Y + MUSIC_DROP * h - h * 0.5 + 0.5);
        draw_sprite(x, y, word_w * h, h, word, #{
            color: [ink[0], ink[1], ink[2], INK * ma], layer: 11 });
        draw_sprite(x + word_w * h + GAP * h, y, KEY_MUSIC_W * h, h, "hud_key_music.png", #{
            color: [ink[0], ink[1], ink[2], HINT * ma], layer: 11 });
    }
}
