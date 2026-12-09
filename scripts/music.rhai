// music.rhai — the score follows the sky, and comes and goes like weather.
//
// Four looping tracks (day / dusk / night / deep-water) sit in the scene
// with autoplay = false. A swell STARTS its bed from the top of the file
// (`play_audio`, Flint #2069) and the ebb STOPS it (`stop_audio`), so each
// episode opens with the music's opening instead of resuming mid-phrase
// where the last one was left. A bed whose hours open during a swell
// starts from its top as it crossfades in; a bed whose weight reaches 0
// is stopped.
//
// Two layers, two owners of time:
//   * the SOURCES carry only master_volume x their time-of-day weight
//     (trapezoid windows, 1 h crossfade edges, midnight-wrap aware,
//     slewed over fade_seconds), written as they move;
//   * the MUSIC BUS carries the swell/ebb gate times the ducks (the storm
//     and the dead calm). It is set ONCE per change with a fade the mixer
//     runs (`set_bus_volume(bus, v, secs)`, Flint #2074), evenly in
//     decibels, so a 15 s swell rises through its whole length instead of
//     arriving at once and creeping. Since Flint #2071 the player's
//     --music-volume scales under it for the whole run, so
//     play_sfx_only.bat stays silent of music.
// The gate's low is FLOOR (-30 dB), not 0: a dB-even fade to 0 runs to
// -60 dB and is silent for its last third. The beds stop at the floor, so
// between swells nothing plays and the bus just waits there.
// Set ebb_seconds = 0 for continuous music.
//
// Config lives on this entity's `music` component (schemas/components/
// music.toml); tracks + windows are the TRACKS table below.
//
// Intro stretch: the day-length ramp compresses the opening days, which
// would churn all four beds inside the first real minute. The music
// instead runs on its own stretched clock: its hour lerps from the
// scene's start hour to intro_sync_hour across days 0..intro_sync_day,
// so the day bed holds through day 0 and day 1's daytime and the FIRST
// dusk cue lands on day 1's evening — exactly where the music clock
// rejoins the world clock (continuous by construction, no drift to
// unwind). While the title card loops day 0, day progress wraps back
// below the anchor each cycle, so the stretched hour sawtooths within
// the day-bed window — the hold survives an arbitrarily long title.
// Scenes without a day counter, or intro_sync_day <= 0, skip the
// stretch.

// [entity_name, window_start_hour, window_end_hour] — end > 24 wraps past
// midnight. Adjacent windows share an edge so they crossfade, not gap.
const TRACKS = [
    ["music_day",    5.5, 17.0],   // fades in over sunrise
    ["music_dusk",  17.0, 20.5],   // golden hour into sunset
    ["music_night", 20.5, 26.0],   // starfield, wraps to 2:00
    ["music_deep",   2.0,  5.5],   // pre-dawn deep-water unease
];

const BUS = "music";
const FLOOR = 0.03;          // the closed gate's bus level (-30 dB)
const STOP_FADE = 1.0;       // s — a bed stopping at the floor or at weight 0
const DUCK_FADE = 0.5;       // s — a duck change outside a swell's fade
const DUCK_STEP = 1.03;      // resend the bus once the duck has moved ~0.25 dB

let cur_w = [0.0, 0.0, 0.0, 0.0];      // slewed track weights
let bed_on = [false, false, false, false]; // started and not yet stopped
let last_written = [-1.0, -1.0, -1.0, -1.0];
let in_swell = true;                    // in a swell (music) phase?
let phase_left = -1.0;                  // seconds left in phase (<0 = init)
let gate_open = false;                  // the bus's gate, as last sent
let gate_left = 0.0;                    // seconds of the gate's fade still running
let sent_duck = -1.0;                   // the duck in the last bus send
let prev_duck = -1.0;                   // last frame's duck (settled = unchanged)
let bus_ready = false;                  // bus snapped to the floor at start
let anchor_p = -1.0;                    // intro-stretch anchor: day progress
let anchor_h = 0.0;                     //   and music hour at scene start

fn sstep(t) {
    let c = clamp(t, 0.0, 1.0);
    c * c * (3.0 - 2.0 * c)
}

// Trapezoid weight of hour h in window [a, b]; edges are 1h wide (±0.5h).
fn window_weight(h, a, b) {
    if b > 24.0 && h < a - 0.5 { h += 24.0; }
    let rise = sstep((h - (a - 0.5)) / 1.0);
    let fall = 1.0 - sstep((h - (b - 0.5)) / 1.0);
    rise * fall
}

// Move cur toward target by at most step, without overshooting.
fn toward(cur, target, step) {
    let d = clamp(target - cur, -step, step);
    cur + d
}

// How far apart two positive gains are, as a ratio >= 1 (1.06 ≈ 0.5 dB).
fn gain_ratio(a, b) {
    let r = max(a, 0.0001) / max(b, 0.0001);
    if r < 1.0 { r = 1.0 / r; }
    r
}

fn on_update() {
    let dt = delta_time();
    if dt <= 0.0 { return; }
    let me = self_entity();

    let enabled = get_field(me, "music", "enabled");
    let master = get_field(me, "music", "master_volume");
    // ── Ducks (on the bus, times the gate) ─────────────────────────
    // The score recedes as weather builds past overcast — in a storm the
    // storm is the music. (state 2.5 → full, 3.5+ → 20%.)
    let duck = 1.0;
    let wxe = get_entity("weather_controller");
    if wxe >= 0 {
        let ws = get_field(wxe, "weather", "state");
        if ws != () {
            duck *= 1.0 - 0.8 * clamp(ws - 2.5, 0.0, 1.0);
        }
    }
    // ...and in a dead calm the silence is the music. The event's own
    // envelope shapes the fade.
    let dce = get_entity("dead_calm_controller");
    if dce >= 0 {
        let cf = get_field(dce, "dead_calm", "calm");
        if cf != () && cf > 0.0 {
            duck *= 1.0 - 0.85 * clamp(cf, 0.0, 1.0);
        }
    }

    // The bus starts at unity: put it on the floor first, a frame before
    // any fade (a snap and a fade sent in one frame would reach the mixer
    // together, and the fade would start from unity).
    if !bus_ready {
        set_bus_volume(global::BUS, global::FLOOR * duck, 0.0);
        sent_duck = duck;
        bus_ready = true;
        return;
    }

    let fade_s = get_field(me, "music", "fade_seconds");
    let swell_s = get_field(me, "music", "swell_seconds");
    let ebb_s = get_field(me, "music", "ebb_seconds");
    let swell_fade_s = get_field(me, "music", "swell_fade_seconds");
    if fade_s < 0.1 { fade_s = 0.1; }
    if swell_fade_s < 0.1 { swell_fade_s = 0.1; }

    let tod = get_entity("tod");
    if tod < 0 { return; }
    let hours = get_field(tod, "time_of_day", "time_hours");
    if hours == () { return; }          // set_field is deferred; first frames

    // ── Intro stretch: music hour lerps start → intro_sync_hour over
    //    the opening days, rejoining the world clock at the sync point ─
    let mh = hours;
    let day = get_field(tod, "time_of_day", "day");
    let sync_day = get_field(me, "music", "intro_sync_day");
    let sync_hour = get_field(me, "music", "intro_sync_hour");
    if day != () && sync_day != () && sync_hour != () && sync_day > 0.0 {
        let p = day + hours / 24.0;               // continuous day progress
        let p1 = sync_day + sync_hour / 24.0;
        if anchor_p < 0.0 { anchor_p = p; anchor_h = hours; }
        if p < p1 && anchor_p < p1 {
            let t = clamp((p - anchor_p) / (p1 - anchor_p), 0.0, 1.0);
            mh = anchor_h + (sync_hour - anchor_h) * t;
        }
    }

    // ── Swell/ebb: music for ~swell_s, ocean alone for ~ebb_s ───────
    if ebb_s <= 0.01 {
        in_swell = true;                // continuous mode
        phase_left = -1.0;              // re-jitter if ebb is turned back on
    } else {
        if phase_left < 0.0 { phase_left = random_range(0.7, 1.3) * swell_s; }
        phase_left -= dt;
        if phase_left <= 0.0 {
            in_swell = !in_swell;
            let base = ebb_s;
            if in_swell { base = swell_s; }
            phase_left = random_range(0.7, 1.3) * base;
        }
    }

    // ── Time-of-day weights (the sources' only job) ─────────────────
    let wstep = dt / fade_s;
    let target = [0.0, 0.0, 0.0, 0.0];
    for i in 0..4 {
        let trk = global::TRACKS[i];
        target[i] = window_weight(mh, trk[1], trk[2]);
        cur_w[i] = toward(cur_w[i], target[i], wstep);
    }

    // ── The gate: one bus fade per change ────────────────────────────
    let want_open = enabled && in_swell;
    gate_left = max(gate_left - dt, 0.0);
    let resend = false;
    let secs = global::DUCK_FADE;
    if want_open != gate_open {
        gate_open = want_open;
        gate_left = swell_fade_s;
        resend = true;
        secs = swell_fade_s;
    } else if gain_ratio(duck, sent_duck) > global::DUCK_STEP
           || (duck == prev_duck && duck != sent_duck) {
        // A duck change: every DUCK_STEP while it moves, and once more
        // where it settles. Inside a swell's fade it rides the fade's
        // remaining time, so the swell still lands when it would.
        resend = true;
        if gate_left > 0.0 { secs = max(gate_left, 0.1); }
    }

    // A swell opening starts every bed whose hours are open, from its top.
    // The bus sits on the floor here, so each starts at -30 dB and rises.
    if gate_open {
        for i in 0..4 {
            if !bed_on[i] && target[i] > 0.0 {
                let e = get_entity(global::TRACKS[i][0]);
                if e >= 0 {
                    // Source volume first, so the bed starts at its weight.
                    let vol = master * cur_w[i];
                    set_field(e, "audio_source", "volume", vol);
                    last_written[i] = vol;
                    play_audio(e);
                    bed_on[i] = true;
                }
            }
        }
    }

    if resend {
        let level = global::FLOOR;
        if gate_open { level = 1.0; }
        set_bus_volume(global::BUS, level * duck, secs);
        sent_duck = duck;
    }
    prev_duck = duck;

    // ── Sources: write weights, stop the beds that have gone ────────
    for i in 0..4 {
        let e = get_entity(global::TRACKS[i][0]);
        if e < 0 { continue; }
        let vol = master * cur_w[i];
        let moved = abs(vol - last_written[i]) > 0.002
                 || (vol == 0.0 && last_written[i] != 0.0);
        if moved {
            set_field(e, "audio_source", "volume", vol);
            last_written[i] = vol;
        }
        if bed_on[i] {
            // The ebb's fade has reached the floor, or this bed's hours
            // have closed and its crossfade out is done.
            let ebbed = !gate_open && gate_left <= 0.0;
            let gone = target[i] <= 0.0 && cur_w[i] <= 0.0;
            if ebbed || gone {
                stop_audio(e, global::STOP_FADE);
                bed_on[i] = false;
            }
        }
    }
}
