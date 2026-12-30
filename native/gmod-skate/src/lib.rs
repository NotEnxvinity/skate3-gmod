//! `gmcl_skate3`: the Skate 3 simulation as a Garry's Mod client module,
//! loaded with `require("skate3")` the way G64 loads libsm64.
//!
//! Everything Lua calls returns immediately: map loading and simulation run on
//! a worker thread, and Lua reads back the latest state.

mod audio;
mod audio_map;
mod bsp;
mod input;
mod lua;
mod pin;
mod runtime;
#[cfg(test)]
mod scan;
mod skater;
mod spatial;
mod tools;

use std::ffi::c_int;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use glam::Vec3;
use lua::{Lua, State};
use runtime::{Job, Runtime, Status};

static RUNTIME: Mutex<Option<Runtime>> = Mutex::new(None);

/// Where the setup script writes converted data, relative to the game folder.
const DEFAULT_ASSETS: &str = "garrysmod/data/skate3/assets";

/// Wraps a Lua C function so a panic becomes `nil, message` instead of
/// unwinding into the game.
macro_rules! lua_fn {
    ($name:ident, |$lua:ident| $body:block) => {
        unsafe extern "C" fn $name(state: State) -> c_int {
            let Ok(api) = lua::api() else { return 0 };
            let $lua = Lua { api, state };
            match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> c_int { $body })) {
                Ok(n) => n,
                Err(_) => $lua.fail(concat!(stringify!($name), " panicked")),
            }
        }
    };
}

fn with_runtime<T>(f: impl FnOnce(&Runtime) -> T) -> Option<T> {
    RUNTIME.lock().ok()?.as_ref().map(f)
}

/// The setup script's default output, found from the working directory (the
/// game folder) or, failing that, from the game executable's location.
fn default_assets() -> PathBuf {
    let relative = PathBuf::from(DEFAULT_ASSETS);
    if assets_ready(&relative) {
        return relative;
    }
    std::env::current_exe()
        .ok()
        .and_then(|exe| {
            exe.ancestors()
                .map(|dir| dir.join(DEFAULT_ASSETS))
                .find(|candidate| assets_ready(candidate))
        })
        .unwrap_or(relative)
}

/// Converted assets look like this once the setup script has run.
fn assets_ready(path: &Path) -> bool {
    path.join("private/game.json").is_file()
}

lua_fn!(init, |lua| {
    let path = match lua.string(1).filter(|s| !s.is_empty()) {
        Some(given) => PathBuf::from(given),
        None => default_assets(),
    };
    let path = std::fs::canonicalize(&path).unwrap_or(path);
    if !assets_ready(&path) {
        return lua.fail(&format!(
            "no converted Skate 3 data at {} (run setup/skate3-gmod-setup.sh)",
            path.display()
        ));
    }
    let Ok(mut runtime) = RUNTIME.lock() else {
        return lua.fail("runtime lock poisoned");
    };
    if runtime.is_none() {
        match Runtime::start() {
            Ok(r) => *runtime = Some(r),
            Err(e) => return lua.fail(&e),
        }
    }
    ASSETS.lock().map(|mut a| *a = Some(path.clone())).ok();
    lua.push_str(&path.to_string_lossy());
    1
});

static ASSETS: Mutex<Option<PathBuf>> = Mutex::new(None);

fn live_brushes(flat: Vec<f32>) -> Vec<crate::bsp::Live> {
    flat.chunks_exact(8)
        .filter(|e| e[0] >= 1.)
        .map(|e| crate::bsp::Live {
            model: e[0] as usize,
            solid: e[1] != 0.,
            origin: Vec3::new(e[2], e[3], e[4]),
            angles: Vec3::new(e[5], e[6], e[7]),
        })
        .collect()
}

lua_fn!(load_map, |lua| {
    let Some(bsp) = lua.bytes(1) else {
        return lua.fail("LoadMap expects the map's .bsp contents as a string");
    };
    // Optional flat {x1,y1,z1, x2,y2,z2, ...} of extra triangles, such as props.
    let extra = lua
        .numbers(2)
        .unwrap_or_default()
        .chunks_exact(9)
        .map(|t| {
            [
                Vec3::new(t[0], t[1], t[2]),
                Vec3::new(t[3], t[4], t[5]),
                Vec3::new(t[6], t[7], t[8]),
            ]
        })
        .collect();
    // Optional flat {model, solid (0/1), x, y, z, pitch, yaw, roll, ...}:
    // the map's brush entities as the game has them now.
    let live = live_brushes(lua.numbers(3).unwrap_or_default());
    let Some(assets) = ASSETS.lock().ok().and_then(|a| a.clone()) else {
        return lua.fail("call skate3.Init first");
    };
    let job = Job::Load {
        assets,
        bsp: bsp.to_vec(),
        extra,
        live,
    };
    match with_runtime(|r| r.send(job)) {
        Some(()) => {
            lua.push_bool(true);
            1
        }
        None => lua.fail("call skate3.Init first"),
    }
});

// Objects on top of the map that the board should hit and grind, such as
// spawned props, as a flat {x1,y1,z1, x2,y2,z2, ...} of triangles. Replaces
// the last set; swapped in mid-ride once built.
// skate3.Unlzma(block): unpacks one of Source's LZMA blocks (a compressed
// game lump, such as a Workshop map's static props), or nil and why not.
lua_fn!(unlzma, |lua| {
    let Some(block) = lua.bytes(1) else {
        return lua.fail("Unlzma expects an LZMA block as a string");
    };
    match bsp::unlzma(block) {
        Ok(out) => {
            lua.push_bytes(&out);
            1
        }
        Err(e) => lua.fail(&e),
    }
});

lua_fn!(set_props, |lua| {
    let extra = lua
        .numbers(1)
        .unwrap_or_default()
        .chunks_exact(9)
        .map(|t| {
            [
                Vec3::new(t[0], t[1], t[2]),
                Vec3::new(t[3], t[4], t[5]),
                Vec3::new(t[6], t[7], t[8]),
            ]
        })
        .collect();
    match with_runtime(|r| r.send(Job::Props { extra })) {
        Some(()) => {
            lua.push_bool(true);
            1
        }
        None => lua.fail("call skate3.Init first"),
    }
});

// Where the map's moving brush entities (doors, lifts) stand now, as the flat
// {model, solid (0/1), x, y, z, pitch, yaw, roll, ...} LoadMap takes. Only the
// ones that were handed to LoadMap as live are moved. Replaces the last set;
// swapped in mid-ride once built.
lua_fn!(set_brushes, |lua| {
    let live = live_brushes(lua.numbers(1).unwrap_or_default());
    match with_runtime(|r| r.send(Job::Doors { live })) {
        Some(()) => {
            lua.push_bool(true);
            1
        }
        None => lua.fail("call skate3.Init first"),
    }
});

// The player's surface fixes for this map (the Skate 3 Surface tool), as two
// flat lists: regions {kind (1 flat, 2 smooth, 3 ignore), x, y, z, nx, ny, nz,
// radius, band, ...} and grind rails {points, x, y, z, x, y, z, ..., points, ...},
// then the tallest small step to lay a ramp at (0 = none, the default), then
// ramps laid by profile {axis, lo, hi, base, points, a, z, a, z, ..., axis, ...}.
// Replaces the last set. Send them before LoadMap or any time after; the map's
// collision is built again with them and swapped in.
lua_fn!(set_surfaces, |lua| {
    let regions = lua.numbers(1).unwrap_or_default();
    let rails = lua.numbers(2).unwrap_or_default();
    let lip = lua.number(3).unwrap_or(0.) as f32;
    let ramps = lua.numbers(4).unwrap_or_default();
    match with_runtime(|r| {
        r.send(Job::Surfaces {
            regions,
            rails,
            ramps,
            lip,
        })
    }) {
        Some(()) => {
            lua.push_bool(true);
            1
        }
        None => lua.fail("call skate3.Init first"),
    }
});

// What each surface fix did when the module fitted it, one string apiece.
lua_fn!(surface_notes, |lua| {
    let notes = with_runtime(|r| r.shared.lock().map(|s| s.surface_notes.clone()).unwrap_or_default())
        .unwrap_or_default();
    lua.new_table();
    for (i, note) in notes.iter().enumerate() {
        lua.push_str(note);
        lua.set_index(-2, i as c_int + 1);
    }
    1
});

lua_fn!(status, |lua| {
    lua.new_table();
    let pad = input::poll().ok().and_then(|p| p.name);
    if let Some(Ok(s)) = with_runtime(|r| {
        r.shared
            .lock()
            .map(|s| {
                (
                    s.status.clone(),
                    s.triangles,
                    s.rails.len(),
                    s.active,
                    s.error.clone(),
                    s.revision,
                    s.props,
                    s.movers,
                    s.doors,
                )
            })
            .map_err(|_| ())
    }) {
        let (state, triangles, rails, active, ride_error, revision, props, movers, doors) = s;
        lua.push_number(movers as f64);
        lua.set_field(-2, c"movers");
        lua.push_number(doors as f64);
        lua.set_field(-2, c"doors");
        lua.push_number(revision as f64);
        lua.set_field(-2, c"revision");
        lua.push_number(props as f64);
        lua.set_field(-2, c"props");
        if let Status::Loading(step) = state {
            lua.push_str(step);
            lua.set_field(-2, c"stage");
        }
        let (name, error) = match state {
            Status::Idle => ("idle", None),
            Status::Loading(_) => ("loading", None),
            Status::Ready => ("ready", ride_error),
            Status::Failed(e) => ("failed", Some(e)),
        };
        lua.push_str(name);
        lua.set_field(-2, c"state");
        if let Some(e) = error {
            lua.push_str(&e);
            lua.set_field(-2, c"error");
        }
        lua.push_number(triangles as f64);
        lua.set_field(-2, c"triangles");
        lua.push_number(rails as f64);
        lua.set_field(-2, c"rails");
        lua.push_bool(active);
        lua.set_field(-2, c"active");
    } else {
        lua.push_str("uninitialized");
        lua.set_field(-2, c"state");
    }
    if let Some(name) = pad {
        lua.push_str(&name);
        lua.set_field(-2, c"pad");
    }
    1
});

lua_fn!(activate, |lua| {
    let (Some(x), Some(y), Some(z), Some(yaw)) =
        (lua.number(1), lua.number(2), lua.number(3), lua.number(4))
    else {
        return lua.fail("Activate expects x, y, z, yaw[, aspect[, goofy]]");
    };
    let aspect = lua.number(5).unwrap_or(16. / 9.) as f32;
    let goofy = lua.number(6).unwrap_or(1.) != 0.;
    let ready = with_runtime(|r| {
        r.shared
            .lock()
            .map(|s| matches!(s.status, Status::Ready))
            .unwrap_or(false)
    });
    if ready != Some(true) {
        return lua.fail("the map's skate collision isn't ready yet");
    }
    with_runtime(|r| {
        // A new ride: the last one's error no longer applies.
        if let Ok(mut s) = r.shared.lock() {
            s.error = None;
        }
        r.send(Job::Activate {
            pos: Vec3::new(x as f32, y as f32, z as f32),
            yaw_degrees: yaw as f32,
            aspect,
            goofy,
        })
    });
    lua.push_bool(true);
    1
});

lua_fn!(step, |lua| {
    let dt = lua.number(1).unwrap_or(0.) as f32;
    let aspect = lua.number(2).unwrap_or(16. / 9.) as f32;
    let mut controls = match input::poll() {
        Ok(pad) => pad.controls,
        Err(e) => return lua.fail(&format!("gamepad: {e}")),
    };
    // Buttons Lua presses on the player's behalf, such as Y to step off.
    controls.buttons |= lua.number(3).unwrap_or(0.) as u16;
    // Sticks and triggers from the keyboard and mouse, as { lx, ly, rx, ry,
    // lt, rt } in -1..1 (0..1 for triggers). Each one only wins over the
    // pad's when it is pushed further, so a controller still works alongside.
    if let Some(extra) = lua.numbers(4) {
        controls = input::merge(controls, &extra);
    }
    // Buttons the skater must not see this step (the contextual menu keeps X
    // and Y for itself while it is open).
    controls.buttons &= !(lua.number(5).unwrap_or(0.) as u16);
    with_runtime(|r| {
        r.send(Job::Step {
            dt,
            controls,
            aspect,
        })
    });
    0
});

// Hall of Meat: the engine's own mode switch (1 or 0), which turns on its
// broken-bone camera.
lua_fn!(set_hall_of_meat, |lua| {
    skate_bridge::hall_of_meat::set_enabled(lua.number(1).unwrap_or(0.) != 0.);
    0
});

// A bone just broke: the camera's broken-bone slow motion and shake for the
// given seconds (default 1).
lua_fn!(broken_bone, |lua| {
    let seconds = lua.number(1).unwrap_or(1.).clamp(0., 5.);
    skate_bridge::hall_of_meat::break_bone((seconds * 60.) as u32);
    0
});

// The retail-sound engine: AudioStart([cache folder[, volume]]) opens the cache
// setup prepared and plays it on the default output device. It returns true,
// or nil and why; Lua keeps its own sounds when it fails.
lua_fn!(audio_start, |lua| {
    // No folder given: the one setup makes beside the converted assets.
    let folder = match lua.string(1).filter(|s| !s.is_empty()) {
        Some(given) => PathBuf::from(given),
        None => {
            let assets = ASSETS
                .lock()
                .ok()
                .and_then(|a| a.clone())
                .unwrap_or_else(default_assets);
            assets.parent().unwrap_or(&assets).join("audio-cache")
        }
    };
    for needed in ["manifest.json", "component-tuning.bin", "grain-tuning.bin", "MixMapSK8.mxb"] {
        if !folder.join(needed).is_file() {
            return lua.fail(&format!(
                "the audio cache at {} has no {needed} (run setup with --audio-engine)",
                folder.display()
            ));
        }
    }
    if !audio::start(folder, lua.number(2).unwrap_or(1.) as f32) {
        return lua.fail("couldn't start the audio thread");
    }
    lua.push_bool(true);
    1
});

lua_fn!(audio_stop, |lua| {
    audio::stop();
    let _ = lua;
    0
});

// AudioGround(row): Skate 3's material under the board, from Source's surface
// property; nothing clears it.
lua_fn!(audio_ground, |lua| {
    audio::set_ground(lua.number(1).filter(|r| *r >= 0.).map(|r| r as u32));
    0
});

// AudioEvent(name): plays one of Skate 3's front-end sound events (retail's
// GlobalFEPlaySound, e.g. "cellphone_goto_marker") through the engine, on the
// ride's next tick (after any ride stop asked for before it). False when the
// engine isn't playing.
lua_fn!(audio_event, |lua| {
    let posted = lua.string(1).is_some_and(|name| audio::post_event(&name));
    lua.push_bool(posted);
    1
});

// AudioGrind(row): the material of the rail or ledge being ground; nothing clears it.
lua_fn!(audio_grind, |lua| {
    audio::set_grind(lua.number(1).filter(|r| *r >= 0.).map(|r| r as u32));
    0
});

// AudioSpace(lx,ly,lz, rx,ry,rz, bx,by,bz, sx,sy,sz): where the listener, their
// right ear's direction, the board and the body are, in Source units. No
// arguments turns placement off.
lua_fn!(audio_space, |lua| {
    let mut v = [0f32; 12];
    for (i, slot) in v.iter_mut().enumerate() {
        match lua.number(i as i32 + 1) {
            Some(n) if n.is_finite() => *slot = n as f32,
            _ => {
                audio::set_space(None);
                return 0;
            }
        }
    }
    let m = 1. / 39.37;
    let at = |i: usize| [v[i] * m, v[i + 1] * m, v[i + 2] * m];
    let right = [v[3], v[4], v[5]];
    let len = (right[0] * right[0] + right[1] * right[1] + right[2] * right[2]).sqrt();
    let right = if len > 1e-3 { [right[0] / len, right[1] / len, right[2] / len] } else { [1., 0., 0.] };
    audio::set_space(Some(spatial::Space {
        listener: at(0),
        right,
        emitters: [at(6), at(9)],
    }));
    0
});

// AudioReverb(wet, seconds): how much of the room to mix in and how long it rings.
lua_fn!(audio_reverb, |lua| {
    audio::set_room(lua.number(1).unwrap_or(0.) as f32, lua.number(2).unwrap_or(1.) as f32);
    0
});

lua_fn!(audio_volume, |lua| {
    audio::set_volume(lua.number(1).unwrap_or(1.) as f32);
    0
});

// Whether the engine is loaded and playing, so Lua can keep its own sounds quiet.
lua_fn!(audio_ready, |lua| {
    lua.push_bool(audio::ready());
    1
});

// One line: state, voices, underruns; and what is sounding, per class.
lua_fn!(audio_status, |lua| {
    lua.push_str(&audio::status());
    lua.push_str(&audio::debug_text());
    2
});

// Arms drawn from the animation (1, the default) or from the spring-driven
// body as Skate 3 simulates it (0).
lua_fn!(set_calm_limbs, |lua| {
    let on = lua.number(1).is_none_or(|v| v != 0.);
    runtime::CALM_LIMBS.store(on, std::sync::atomic::Ordering::Relaxed);
    0
});

// The player's D-pad gestures, Skate 3 catalog indices 0..36 for Up, Down,
// Left and Right. No arguments (or any out of range) = the retail default.
lua_fn!(set_gestures, |lua| {
    let picks: Option<Vec<u32>> = (1..=4)
        .map(|i| lua.number(i).filter(|v| (0. ..37.).contains(v)).map(|v| v as u32))
        .collect();
    let picks = picks.map(|p| [p[0], p[1], p[2], p[3]]);
    with_runtime(|r| r.send(Job::Gestures { picks }));
    0
});

lua_fn!(suspend, |lua| {
    // Counted only when the worker will carry it out (audio events wait for it).
    if with_runtime(|r| r.try_send(Job::Suspend)) == Some(true) {
        audio::suspend_asked();
    }
    let _ = lua;
    0
});

lua_fn!(get_pose, |lua| {
    let pose = with_runtime(|r| r.shared.lock().ok().and_then(|s| s.pose.clone())).flatten();
    let Some(p) = pose else {
        lua.push_nil();
        return 1;
    };
    lua.new_table();
    for (name, v) in [
        (c"pos", p.pos),
        (c"forward", p.forward),
        (c"up", p.up),
        (c"velocity", p.velocity),
    ] {
        lua.push_vec(v.to_array());
        lua.set_field(-2, name);
    }
    lua.push_number(f64::from(p.speed));
    lua.set_field(-2, c"speed");
    lua.push_str(&p.state);
    lua.set_field(-2, c"state");
    lua.push_number(f64::from(p.invincible));
    lua.set_field(-2, c"invincible");
    lua.push_str(&p.bail);
    lua.set_field(-2, c"bail");
    lua.push_number(p.tick as f64);
    lua.set_field(-2, c"tick");
    lua.push_number(f64::from(p.period));
    lua.set_field(-2, c"period");
    if let Some((gesture, hands)) = p.gesture {
        lua.push_number(f64::from(gesture));
        lua.set_field(-2, c"gesture");
        lua.push_number(f64::from(hands));
        lua.set_field(-2, c"gesture_hands");
    }
    // Only the bones Lua draws or retargets; the rest are fingers and faces.
    if let Ok(wanted) = WANTED_BONES.lock() {
        lua.new_table();
        for (name, m) in p.bones.iter().filter(|(n, _)| wanted.contains(n)) {
            push_matrix(&lua, m);
            lua.set_field(
                -2,
                &std::ffi::CString::new(name.as_str()).unwrap_or_default(),
            );
        }
        lua.set_field(-2, c"bones");
    }
    let score = &p.score;
    lua.new_table();
    lua.push_str(&score.trick);
    lua.set_field(-2, c"trick");
    for (name, value) in [
        (c"sequence", score.sequence),
        (c"line", score.line),
        (c"banked", score.banked),
        (c"multiplier", score.multiplier),
        (c"timer", score.line_timer),
    ] {
        lua.push_number(f64::from(value));
        lua.set_field(-2, name);
    }
    lua.push_bool(score.active);
    lua.set_field(-2, c"active");
    lua.push_bool(score.fakie);
    lua.set_field(-2, c"fakie");
    lua.push_bool(score.switch);
    lua.set_field(-2, c"switch");
    // The latest jump's spin (half turns, signed by the skater's turning,
    // counter-clockwise from above positive) and how it left the ground,
    // for naming spins the way Skate 3 does.
    for (name, value) in [
        (c"spin", f64::from(score.spin)),
        (c"jump", f64::from(score.jump)),
        (c"tricks", f64::from(score.tricks)),
        // How the latest landing went (1 clean, 2 sketchy, 0 neither) and a
        // counter of landings, for the CLEAN / SKETCHY tags.
        (c"landing", f64::from(score.landing)),
        (c"landings", f64::from(score.landings)),
    ] {
        lua.push_number(value);
        lua.set_field(-2, name);
    }
    for (name, value) in [
        (c"air", score.air),
        (c"takeoff_fakie", score.takeoff_fakie),
        (c"takeoff_switch", score.takeoff_switch),
    ] {
        lua.push_bool(value);
        lua.set_field(-2, name);
    }
    lua.set_field(-2, c"score");
    if let Some(c) = p.camera {
        lua.new_table();
        for (name, v) in [(c"pos", c.pos), (c"forward", c.forward), (c"up", c.up)] {
            lua.push_vec(v.to_array());
            lua.set_field(-2, name);
        }
        lua.push_number(f64::from(c.fov));
        lua.set_field(-2, c"fov");
        lua.set_field(-2, c"camera");
    }
    1
});

/// The skater's bones the playermodel retarget reads.
const BODY_BONES: [&str; 23] = [
    "HIPS",
    "SPINE",
    "SPINE1",
    "SPINE2",
    "SPINE3",
    "NECK",
    "HEAD",
    "LEFTSHOULDER",
    "LEFTARM",
    "LEFTFOREARM",
    "LEFTHAND",
    "RIGHTSHOULDER",
    "RIGHTARM",
    "RIGHTFOREARM",
    "RIGHTHAND",
    "LEFTUPLEG",
    "LEFTLEG",
    "LEFTFOOT",
    "LEFTTOEBASE",
    "RIGHTUPLEG",
    "RIGHTLEG",
    "RIGHTFOOT",
    "RIGHTTOEBASE",
];

/// Bones `GetPose` returns: the body's, plus whichever carry board parts.
static WANTED_BONES: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// A matrix as the 12 numbers of its top three rows, for Lua's `Matrix`.
fn push_matrix(lua: &Lua, m: &glam::Mat4) {
    lua.new_table();
    let rows = m.transpose().to_cols_array();
    for (i, v) in rows[..12].iter().enumerate() {
        lua.push_number(f64::from(*v));
        lua.set_index(-2, i as c_int + 1);
    }
}

/// The path below `garrysmod/data`, which Lua's file and material functions
/// can reach, if `path` is under it.
fn data_relative(path: &Path) -> Option<String> {
    let text = path.to_string_lossy().replace('\\', "/");
    let at = text.to_ascii_lowercase().rfind("garrysmod/data/")?;
    Some(
        text[at + "garrysmod/data/".len()..]
            .trim_end_matches('/')
            .to_owned(),
    )
}

lua_fn!(get_skater, |lua| {
    let Some(assets) = ASSETS.lock().ok().and_then(|a| a.clone()) else {
        return lua.fail("call skate3.Init first");
    };
    let skater = match skater::load(&assets) {
        Ok(s) => s,
        Err(e) => return lua.fail(&e),
    };
    if let Ok(mut wanted) = WANTED_BONES.lock() {
        wanted.clear();
        wanted.extend(BODY_BONES.iter().map(|s| s.to_string()));
        for part in &skater.parts {
            if !wanted.contains(&part.bone) {
                wanted.push(part.bone.clone());
            }
        }
    }
    lua.new_table();
    lua.new_table();
    for (i, part) in skater.parts.iter().enumerate() {
        lua.new_table();
        lua.push_str(&part.bone);
        lua.set_field(-2, c"bone");
        lua.push_str(&part.slot);
        lua.set_field(-2, c"slot");
        lua.new_table();
        for (j, c) in part.tint.iter().enumerate() {
            lua.push_number(f64::from(*c));
            lua.set_index(-2, j as c_int + 1);
        }
        lua.set_field(-2, c"tint");
        lua.new_table();
        for (j, v) in part.vertices.iter().enumerate() {
            lua.push_number(f64::from(*v));
            lua.set_index(-2, j as c_int + 1);
        }
        lua.set_field(-2, c"vertices");
        lua.set_index(-2, i as c_int + 1);
    }
    lua.set_field(-2, c"parts");
    lua.new_table();
    for (name, m) in &skater.bind {
        push_matrix(&lua, m);
        lua.set_field(
            -2,
            &std::ffi::CString::new(name.as_str()).unwrap_or_default(),
        );
    }
    lua.set_field(-2, c"bind");
    // The setup script's per-slot textures, reachable as "../data/<dir>/<slot>_base_color.png".
    if let Some(dir) = data_relative(&assets) {
        lua.push_str(&format!("{dir}/private/default_skater/textures/materials"));
        lua.set_field(-2, c"textures");
    }
    1
});

lua_fn!(get_rails, |lua| {
    let rails = with_runtime(|r| r.shared.lock().map(|s| s.rails.clone()).unwrap_or_default())
        .unwrap_or_default();
    lua.new_table();
    for (i, rail) in rails.iter().enumerate() {
        lua.new_table();
        for (j, p) in rail.iter().enumerate() {
            lua.push_vec(p.to_array());
            lua.set_index(-2, j as c_int + 1);
        }
        lua.set_index(-2, i as c_int + 1);
    }
    1
});

// The pad exactly as the simulation receives it, for checking that a
// controller's buttons get through Steam Input.
lua_fn!(get_input, |lua| {
    let pad = match input::poll() {
        Ok(pad) => pad,
        Err(e) => return lua.fail(&format!("gamepad: {e}")),
    };
    let c = pad.controls;
    lua.new_table();
    for (name, value) in [
        (c"buttons", f64::from(c.buttons)),
        (c"lt", f64::from(c.triggers[0])),
        (c"rt", f64::from(c.triggers[1])),
        (c"lx", f64::from(c.left[0])),
        (c"ly", f64::from(c.left[1])),
        (c"rx", f64::from(c.right[0])),
        (c"ry", f64::from(c.right[1])),
    ] {
        lua.push_number(value);
        lua.set_field(-2, name);
    }
    if let Some(name) = pad.name {
        lua.push_str(&name);
        lua.set_field(-2, c"pad");
    }
    1
});

lua_fn!(version, |lua| {
    let mut version = match option_env!("GITHUB_RUN_NUMBER") {
        Some(run) => format!("{} (build {run})", env!("CARGO_PKG_VERSION")),
        None => env!("CARGO_PKG_VERSION").to_owned(),
    };
    // The game thread's float mode, which the skate thread would inherit.
    if let Some(csr) = skate_bridge::float_mode::current() {
        version += &format!(", game float mode {csr:#06x}");
    }
    lua.push_str(&version);
    1
});

/// The game process's resident memory in MB, for the health line: from
/// /proc on Linux, and through Wine's Z: drive under Proton. Nil elsewhere.
lua_fn!(memory, |lua| {
    match resident_bytes() {
        Some(bytes) => lua.push_number(bytes / (1024. * 1024.)),
        None => lua.push_nil(),
    }
    1
});

/// The game's resident memory. Under Proton this must ask Windows: Wine's
/// view of /proc/self is not the game's.
#[cfg(windows)]
fn resident_bytes() -> Option<f64> {
    #[repr(C)]
    #[derive(Default)]
    struct Counters {
        cb: u32,
        page_fault_count: u32,
        peak_working_set_size: usize,
        working_set_size: usize,
        quota_peak_paged_pool_usage: usize,
        quota_paged_pool_usage: usize,
        quota_peak_non_paged_pool_usage: usize,
        quota_non_paged_pool_usage: usize,
        pagefile_usage: usize,
        peak_pagefile_usage: usize,
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetCurrentProcess() -> isize;
        fn K32GetProcessMemoryInfo(process: isize, counters: *mut Counters, cb: u32) -> i32;
    }
    let mut counters = Counters {
        cb: std::mem::size_of::<Counters>() as u32,
        ..Default::default()
    };
    // SAFETY: the counters are sized as declared in cb.
    let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut counters, counters.cb) };
    (ok != 0).then_some(counters.working_set_size as f64)
}

#[cfg(not(windows))]
fn resident_bytes() -> Option<f64> {
    let statm = std::fs::read_to_string("/proc/self/statm").ok()?;
    let pages = statm.split_whitespace().nth(1)?.parse::<f64>().ok()?;
    Some(pages * 4096.)
}

/// # Safety
/// Called by Garry's Mod with a valid Lua state when the module is required.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn gmod13_open(state: State) -> c_int {
    static PINNED: std::sync::Once = std::sync::Once::new();
    PINNED.call_once(|| {
        pin::pin();
    });
    let Ok(api) = lua::api() else { return 0 };
    let lua = Lua { api, state };
    lua.new_table();
    for (name, f) in [
        (c"Init", init as lua::CFunction),
        (c"LoadMap", load_map),
        (c"SetProps", set_props),
        (c"SetBrushes", set_brushes),
        (c"SetSurfaces", set_surfaces),
        (c"SurfaceNotes", surface_notes),
        (c"Unlzma", unlzma),
        (c"SetHallOfMeat", set_hall_of_meat),
        (c"BrokenBone", broken_bone),
        (c"Status", status),
        (c"Activate", activate),
        (c"Step", step),
        (c"Suspend", suspend),
        (c"SetGestures", set_gestures),
        (c"SetCalmLimbs", set_calm_limbs),
        (c"AudioStart", audio_start),
        (c"AudioStop", audio_stop),
        (c"AudioGround", audio_ground),
        (c"AudioGrind", audio_grind),
        (c"AudioEvent", audio_event),
        (c"AudioSpace", audio_space),
        (c"AudioReverb", audio_reverb),
        (c"AudioVolume", audio_volume),
        (c"AudioReady", audio_ready),
        (c"AudioStatus", audio_status),
        (c"GetPose", get_pose),
        (c"GetRails", get_rails),
        (c"GetInput", get_input),
        (c"GetSkater", get_skater),
        (c"Version", version),
        (c"Memory", memory),
    ] {
        lua.push_function(f);
        lua.set_field(-2, name);
    }
    lua.set_field(lua::GLOBALS, c"skate3");
    0
}

/// # Safety
/// Called by Garry's Mod with a valid Lua state when the Lua state closes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn gmod13_close(state: State) -> c_int {
    // The audio thread runs this library's code too: it ends before unload.
    audio::stop();
    // Dropping the runtime closes its job channel; the worker exits on its own.
    if let Ok(mut runtime) = RUNTIME.lock() {
        *runtime = None;
    }
    if let Ok(api) = lua::api() {
        let lua = Lua { api, state };
        lua.push_nil();
        lua.set_field(lua::GLOBALS, c"skate3");
    }
    0
}

/// Our own DllMain, so the MinGW linker stops taking one from an import
/// library. winapi's XInput import lib lists `DllMain` as an XINPUT1_4.dll
/// export, and the real DLL has none, which would stop Windows loading us.
/// Rust's thread-local cleanup uses TLS callbacks, not DllMain.
#[cfg(windows)]
#[unsafe(no_mangle)]
pub extern "system" fn DllMain(
    _module: *mut std::ffi::c_void,
    _reason: u32,
    _reserved: *mut std::ffi::c_void,
) -> i32 {
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_data_folder_on_linux_and_proton() {
        let linux = Path::new(
            "/home/deck/.local/share/Steam/steamapps/common/GarrysMod/garrysmod/data/skate3/assets",
        );
        assert_eq!(data_relative(linux).as_deref(), Some("skate3/assets"));
        let proton = Path::new(r"\\?\Z:\home\deck\GarrysMod\garrysmod\data\skate3\assets\");
        assert_eq!(data_relative(proton).as_deref(), Some("skate3/assets"));
        assert_eq!(data_relative(Path::new("/elsewhere/assets")), None);
    }
}
