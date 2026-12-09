// soundscape.rhai — Float's sound, played through on the game clock (#18).
//
// A playtest mixes its sound with no sound card, a frame of game time at a
// time (Flint #2070), and a test script can ask what played and how loud
// (#2068, #2080, #2101). So instead of sitting through a day and a night with
// headphones on, this run fires each of the game's own switches in turn and
// checks what the mixer did with it:
//
//    0.3 s  the title cues the birds' flyby          a chirp, from the flock
//    1 s    the title is put away (day 0 runs out at ~34 s, day 1 begins)
//    3 s    raft_visitor.trigger_visit               ~90 s later: its laps and creaks
//    6 s    weather.strike_now                       thunder after the light, at dist/340 s
//   20 s    weather storm, snapped                   rain + howl up, the music to a fifth
//   30 s    weather back to scattered, snapped       the music returns
//   34 s    seat.force_submerge_s, six times         dunk in, the wind falls; dunk out, a drip
//  ~56 s    dead_calm.trigger_calm, after the dunks  the beds and the washes fall away
//  +24 s    dead_calm.end_now
//  ~125 s   day 1's dusk                             the whale's breach_splash
//  160 s    the end                                  the 13 sources, and nothing else looping
//
// The run also needs the report clean: run it with --strict, and a sound a
// script names that is no file fails it (the backtick names
// `audio/dunk_in_${n}.ogg` included, which tools/package.py can't read).
// package.bat runs this before it zips.
//
//   flint playtest scenes/float.scene.toml --strict --test-script playtests/soundscape.rhai --timeout 170
//
// No --render and no input script. Headless, no model loads, so the body's
// `bone_probe` reads unit and seat_camera.rhai takes its legacy eye path
// (equal to the bone's at bind pose); the scene runs without its models. The
// title is put away by its own `enabled` switch rather than a key.
//
// Fixture choices, each a field only one script reads:
//   - music.ebb_seconds = 0: the score's swell/ebb gate is a random timer; held
//     open, the storm's duck is the only thing moving the beds.
//   - weather forced to state 1 (scattered, where the scene starts; not
//     snapped, so the opening sea builds as in play), so the Markov drift
//     can't bring a storm mid-check. The storm and the clear after it ARE
//     snapped: a storm's sea takes minutes to come and go.
//   - title.enabled = false at 1 s, in place of the first key.
//   - whale window_start/end are left alone: day 1's dusk is the natural one.
//
// Counts that random timers drive (laps, chirps, slaps) are asserted as "at
// least one within N seconds of the switch", never exact.

let t_strike = 6.0;
let t_storm = 20.0;
let t_clear = 30.0;
let t_dunk0 = 34.0;
let dunk_every = 3.5;     // at the soonest; each waits for a dry eye
let dunks = 6;
let t_calm = -1.0;        // set when the dunks are done
let calm_hold = 24.0;
let t_end = 160.0;

let fired = #{};          // which switches have been thrown
let seen = #{};           // handles already counted: "name#handle"
let first_at = #{};       // first game time a sound family started, by family

// thunder
let flash_at = -1.0;
let thunder_at = -1.0;
let thunder_count = 0;

// storm
let music_before = -1.0;
let music_storm = -1.0;
let music_after = -1.0;
let rain_before = -1.0;
let rain_storm = -1.0;
let howl_before = -1.0;
let howl_storm = -1.0;

// dunks
let dunk_at = [];         // when each was forced
let dry_since = 0.0;      // the eye has been out of the water since
let last_dunk_sound = -10.0;
let dunk_in_at = [];
let dunk_out_at = [];
let drip_at = [];
let wind_before = [];
let wind_under = [];

// calm
let beds_before = -1.0;
let beds_calm = -1.0;
let washes_before = -1.0;
let washes_calm = -1.0;
let calm_peak = 0.0;

// wildlife
let bird_at = -1.0;
let visitor_at = -1.0;
let visitor_sounds = 0;
let whale_at = -1.0;

fn vol(name) {
    let e = get_entity(name);
    if e < 0 { return -1.0; }
    audio_volume(e)
}

fn music_sum() {
    vol("music_day") + vol("music_dusk") + vol("music_night") + vol("music_deep")
}

fn washes_sum() {
    vol("wash_front") + vol("wash_back") + vol("wash_left") + vol("wash_right")
}

// The first time in a list inside [a, b], or -1.
fn first_in(times, a, b) {
    for x in times { if x >= a && x <= b { return x; } }
    -1.0
}

// "audio/dunk_in_2.ogg" -> "dunk_in"
fn family(name) {
    let n = name;
    let slash = n.index_of('/');
    while slash >= 0 { n = n.sub_string(slash + 1); slash = n.index_of('/'); }
    if n.ends_with(".ogg") { n = n.sub_string(0, n.len() - 4); }
    let us = n.len() - 1;
    while us > 0 && n[us] >= '0' && n[us] <= '9' { us -= 1; }
    if us < n.len() - 1 && n[us] == '_' { n = n.sub_string(0, us); }
    n
}

fn on_update() {
    let t = total_time();
    let wx = get_entity("weather_controller");
    let seat = get_entity("seat_camera");
    let calm = get_entity("dead_calm_controller");
    let visitor = get_entity("raft_visitor");
    let whale = get_entity("whale");
    let flock = get_entity("bird_flock");

    // ── Every sound a script started, by family, the first frame it plays ──
    for s in playing_sounds() {
        let key = `${s.name}#${s.handle}`;
        if seen.contains(key) { continue; }
        seen[key] = true;
        let f = family(s.name);
        if !first_at.contains(f) { first_at[f] = t; }
        if f == "thunder_crack" || f == "thunder_mid" || f == "thunder_far" {
            thunder_count += 1;
            if thunder_at < 0.0 && t >= t_strike { thunder_at = t; }
        }
        if f == "dunk_in" { dunk_in_at.push(t); last_dunk_sound = t; }
        if f == "dunk_out" { dunk_out_at.push(t); last_dunk_sound = t; }
        if f == "drip" && s.owner == get_entity("water_ambience") { drip_at.push(t); }
        if f == "bird_chirp" && s.owner == flock && bird_at < 0.0 { bird_at = t; }
        if (f == "lap" || f == "creak") && s.owner == visitor {
            visitor_sounds += 1;
            if visitor_at < 0.0 { visitor_at = t; }
        }
        if f == "breach_splash" && s.owner == whale && whale_at < 0.0 { whale_at = t; }
    }

    // ── The switches ─────────────────────────────────────────────────────
    if t >= 0.5 && !fired.contains("setup") {
        fired.setup = true;
        set_field(get_entity("music_controller"), "music", "ebb_seconds", 0.0);
        // Held where the scene starts, not snapped: the opening sea still
        // builds from the scene's calmer `sea` as it does in play.
        set_field(wx, "weather", "forced_state", 1.0);
    }
    if t >= 1.0 && !fired.contains("title") {
        fired.title = true;
        set_field(get_entity("title_controller"), "title", "enabled", false);
    }
    if t >= 3.0 && !fired.contains("visit") {
        fired.visit = true;
        set_field(visitor, "raft_visitor", "trigger_visit", 1.0);
    }

    // Thunder: a near strike is 150-400 m off, so its boom is due 0.44-1.18 s
    // after the light. The flash is published the frame the strike lands.
    if t >= t_strike && !fired.contains("strike") {
        fired.strike = true;
        set_field(wx, "weather", "strike_now", true);
    }
    if fired.contains("strike") && flash_at < 0.0 && get_field(wx, "weather", "flash") > 0.0 {
        flash_at = t;
    }

    // Storm: steady beds a moment before, then five seconds into it.
    if t >= t_storm - 0.5 && music_before < 0.0 {
        music_before = music_sum();
        rain_before = vol("rain_ambience");
        howl_before = vol("storm_howl");
    }
    if t >= t_storm && !fired.contains("storm") {
        fired.storm = true;
        set_field(wx, "weather", "forced_state", 4.0);
        set_field(wx, "weather", "snap", true);
    }
    if t >= t_storm + 5.0 && music_storm < 0.0 {
        music_storm = music_sum();
        rain_storm = vol("rain_ambience");
        howl_storm = vol("storm_howl");
    }
    if t >= t_clear && !fired.contains("clear") {
        fired.clear = true;
        set_field(wx, "weather", "forced_state", 1.0);
        set_field(wx, "weather", "snap", true);
    }
    if t >= t_clear + 2.0 && music_after < 0.0 { music_after = music_sum(); }

    // Dunks: the sea buries the eye on its own now and then (about ten
    // times in this run), so each forced dunk waits for a dry eye: out of
    // the water a full second, and past water_ambience's 0.8 s refractory.
    // Then 1 s forced under, and let go. The wind is read as it is forced
    // and at the bottom of the dunk.
    let sub = get_field(seat, "seat", "submerged");
    if sub != () && sub > 0.01 { dry_since = t; }
    let i = dunk_at.len();
    if i < dunks && t >= t_dunk0 + dunk_every * i && t - dry_since >= 1.0
        && t - last_dunk_sound >= 1.0 {
        dunk_at.push(t);
        wind_before.push(vol("wind_ambience"));
        wind_under.push(-1.0);
        set_field(seat, "seat", "force_submerge_s", 1.0);
    }
    let j = dunk_at.len() - 1;
    if j >= 0 && wind_under[j] < 0.0 && t >= dunk_at[j] + 0.6 {
        wind_under[j] = vol("wind_ambience");
    }

    // Dead calm, once the dunks are done
    if dunk_at.len() == dunks && t >= dunk_at[dunks - 1] + 3.0 && !fired.contains("calm") {
        fired.calm = true;
        t_calm = t;
        beds_before = vol("ocean_ambience") + vol("wind_ambience");
        washes_before = washes_sum();
        set_field(calm, "dead_calm", "trigger_calm", 1.0);
    }
    let c = get_field(calm, "dead_calm", "calm");
    if c != () && c > calm_peak { calm_peak = c; }
    if fired.contains("calm") && t >= t_calm + 15.0 && beds_calm < 0.0 {
        beds_calm = vol("ocean_ambience") + vol("wind_ambience");
        washes_calm = washes_sum();
    }
    if fired.contains("calm") && t >= t_calm + calm_hold && !fired.contains("calm_end") {
        fired.calm_end = true;
        set_field(calm, "dead_calm", "end_now", true);
    }

    if t < t_end { return; }

    // ── The verdict ──────────────────────────────────────────────────────
    let tod = get_entity("tod");
    test_log("day_at_end", get_field(tod, "time_of_day", "day"));
    test_log("hours_at_end", get_field(tod, "time_of_day", "time_hours"));
    test_log("families_started", first_at);

    // Birds: the title's flyby is the flock's, from the first seconds.
    test_log("bird_chirp_first_s", bird_at);
    test_assert(bird_at > 0.0 && bird_at < 30.0,
        `the title flyby's birds chirp in the first 30 s (first chirp from the flock: ${bird_at} s)`);

    // Thunder follows its flash by the distance's delay.
    test_log("flash_at_s", flash_at);
    test_log("thunder_at_s", thunder_at);
    let delay = thunder_at - flash_at;
    test_log("thunder_delay_s", delay);
    test_assert(flash_at >= t_strike && flash_at < t_strike + 0.1,
        `weather.strike_now lights a flash at once (flash at ${flash_at} s, struck at ${t_strike} s)`);
    test_assert(thunder_at > 0.0,
        "the strike's thunder starts at all (no thunder_* ever started after strike_now)");
    test_assert(delay >= 150.0 / 340.0 - 0.02 && delay <= 400.0 / 340.0 + 0.05,
        `a near strike's thunder lands 0.44-1.18 s after its flash, at 150-400 m / 340 m/s (it came ${delay} s after)`);

    // Storm: the weather's beds come up, the score steps back to a fifth.
    test_log("music_before", music_before);
    test_log("music_storm", music_storm);
    test_log("music_after", music_after);
    test_log("rain_before", rain_before);
    test_log("rain_storm", rain_storm);
    test_log("howl_before", howl_before);
    test_log("howl_storm", howl_storm);
    test_assert(music_before > 0.05,
        `the day bed is playing before the storm (the four music beds sum to ${music_before})`);
    let ratio = if music_before > 0.0 { music_storm / music_before } else { -1.0 };
    test_log("music_storm_ratio", ratio);
    test_assert(ratio > 0.18 && ratio < 0.22,
        `in a storm the music falls to a fifth of what it was (${music_before} -> ${music_storm}, x${ratio})`);
    test_assert(abs(music_after - music_before) < 0.01,
        `the music comes back when the storm is let go (${music_before} before, ${music_after} after)`);
    test_assert(rain_storm > rain_before + 0.3,
        `the rain bed rises in a storm (${rain_before} -> ${rain_storm})`);
    test_assert(howl_storm > howl_before + 0.2,
        `the storm howl rises in a storm (${howl_before} -> ${howl_storm})`);

    // Dunks: in, the wind ducked, out, then a drip, every time.
    test_log("dunk_in_s", dunk_in_at);
    test_log("dunk_out_s", dunk_out_at);
    test_log("drip_s", drip_at);
    test_log("wind_before", wind_before);
    test_log("wind_under", wind_under);
    test_log("dunk_in_1", sounds_started("audio/dunk_in_1.ogg"));
    test_log("dunk_in_2", sounds_started("audio/dunk_in_2.ogg"));
    test_log("dunk_out_1", sounds_started("audio/dunk_out_1.ogg"));
    test_log("dunk_out_2", sounds_started("audio/dunk_out_2.ogg"));
    test_log("dunks_forced_s", dunk_at);
    test_assert(dunk_at.len() == dunks,
        `all ${dunks} dunks were forced (${dunk_at.len()} found a dry eye: ${dunk_at})`);
    for k in 0..dunk_at.len() {
        let at = dunk_at[k];
        // in: the frame the forced depth lands, give or take the deferred write
        let din = first_in(dunk_in_at, at, at + 0.3);
        test_assert(din >= 0.0,
            `dunk ${k + 1} (forced at ${at} s) starts a dunk_in_* within 0.3 s (dunk_ins at ${dunk_in_at})`);
        // out: 1 s forced, then submerge_release_s
        let dout = first_in(dunk_out_at, at + 0.9, at + 1.8);
        test_assert(dout >= 0.0,
            `dunk ${k + 1} (forced at ${at} s) ends with a dunk_out_* 0.9-1.8 s later (dunk_outs at ${dunk_out_at})`);
        if dout >= 0.0 {
            let drip = first_in(drip_at, dout + 0.2, dout + 0.6);
            test_assert(drip >= 0.0,
                `dunk ${k + 1}'s dunk_out at ${dout} s has its drip tail just after (drips at ${drip_at})`);
        }
        test_assert(wind_under[k] >= 0.0 && wind_under[k] < 0.3 * wind_before[k],
            `dunk ${k + 1} ducks the wind (${wind_before[k]} -> ${wind_under[k]})`);
    }

    // Dead calm: the beds and the washes fall away.
    test_log("calm_peak", calm_peak);
    test_log("beds_before", beds_before);
    test_log("beds_calm", beds_calm);
    test_log("washes_before", washes_before);
    test_log("washes_calm", washes_calm);
    test_assert(calm_peak > 0.95, `dead_calm.trigger_calm brings the calm in (it peaked at ${calm_peak})`);
    test_assert(beds_calm >= 0.0 && beds_calm < 0.25 * beds_before,
        `the ocean and wind beds fall away in a dead calm (${beds_before} -> ${beds_calm})`);
    test_assert(washes_before > 0.02 && washes_calm >= 0.0 && washes_calm < 0.25 * washes_before,
        `the four washes fall away in a dead calm (${washes_before} -> ${washes_calm})`);

    // The visitor and the whale.
    test_log("visitor_first_s", visitor_at);
    test_log("visitor_sounds", visitor_sounds);
    test_assert(visitor_at > 3.0,
        `the visiting raft is heard once it is near (no lap_* or creak_* from it by ${t} s)`);
    test_log("whale_splash_s", whale_at);
    test_assert(whale_at > 0.0,
        `the whale breaches at day 1's dusk and its splash is heard (none by ${t} s, hour ${get_field(tod, "time_of_day", "time_hours")})`);

    // At the end: the thirteen beds and loops the scene places, and no loop a
    // script started and lost.
    let sources = [];
    for s in playing_sounds(#{ kind: "source" }) { sources.push(s.name); }
    sources.sort();
    let stray = [];
    for s in playing_sounds(#{ kind: "all", looping: true }) {
        if s.kind != "source" { stray.push(`${s.kind} ${s.name}`); }
    }
    test_log("sources_at_end", sources);
    test_log("stray_loops", stray);
    test_assert(sources.len() == 13,
        `the 13 audio_sources are all still playing at the end (${sources.len()}: ${sources})`);
    test_assert(stray.len() == 0, `no sound but the sources is looping at the end (${stray})`);
    test_log("sounds_started", sounds_started());
    test_pass();
}
