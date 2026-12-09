# Float

**SET + DRIFT**

![The ocean at mid-morning](docs/hero.png)

You are adrift. The raft is small and honest — logs you lashed yourself — and
the ocean is enormous and indifferent. Nothing is asked of you. You can look at
your feet in the water, watch the light change, listen.

A contemplative first-person experience built on the [Flint](https://github.com/chrischaps/Flint)
engine, included here as a git subtree at `engine/`.

**Project page:** [chaps.dev/projects/float](https://chaps.dev/projects/float/) has the ocean in motion, from dead calm to weather to the whale, and a Windows download.

## Pillars

- **The ocean is the protagonist.** Wave motion has to be believable — real
  dispersion, real steepness — because your body reads the deck's hesitation
  before it follows a swell. Everything else can be a drawing. The physics
  cannot.
- **Stylized, not photoreal.** Flat bold blues, hard-edged graphic foam, pastel
  skies. Cel bands, not gradients. The water is a woodblock print that moves
  like the sea.
- **Time is the drama.** Sunrise, noon glare, red sunset, violet dusk,
  starscape — one continuous parameter, no cuts. A day takes about ten minutes
  and nothing else "happens."
- **Quiet interactivity.** Look around. Scoot along the edge. The absence of
  goals is the point.

## Running it

```
build.bat                 # cargo build --release in engine/
play.bat [scene]          # run scenes/float.scene.toml (default)
play_sfx_only.bat [scene] # same, music bus muted
render.bat [quick]        # headless PNG snapshots into snapshots/
package.bat [version]     # build + assemble dist/Float-<version>-win64.zip
```

Mouse or right stick to look. `A`/`D` or left stick to scoot around the raft's
edge. `-` and `=` (or the numpad's `-` and `+`) turn the whole game down and up,
`M` turns the music off and on; both are remembered between runs. `F3` opens the
debug panels. `Escape` releases the cursor.

Schemas layer engine-first, game-second:
`--schemas engine\schemas --schemas schemas`.

## Layout

| Path | |
|------|---|
| `engine/` | Flint as a git subtree (remote `engine`, branch `main`) |
| `scenes/` | `float.scene.toml` is the game; `snap_*.scene.toml` are headless render fixtures |
| `scripts/` | Rhai — buoyancy, camera, weather, wildlife, world events |
| `schemas/` | Game component schemas, layered over `engine/schemas` |
| `models/` `audio/` `sprites/` `textures/` | All generated — see `tools/` |
| `tools/` | Python generators (trimesh + pygltflib models, numpy audio, PIL textures) |
| `specs/` | Design notes |

Assets are **generated, not authored**. `models/body.glb` comes out of
`tools/generate_body.py`; the audio out of `tools/generate_audio.py`. Don't
hand-edit the outputs — change the generator.

## Shipping it

`package.bat` (or `python tools/package.py`) assembles a standalone Windows
build into `dist/Float/` and zips it for itch.io — ~38 MB staged, ~18 MB
zipped. Only what the main scene reaches goes in: the player binary, both
schema layers, the scripts, and the six models the scene names. Fixtures,
`tools/`, `specs/` and the engine source stay home.

The package mirrors this repo's directory shape under `data/` for a reason —
the engine resolves assets relative to the **scene**, searching `scene_dir`
then its parent. Flattening the layout breaks it.

Before zipping, the script re-reads the packaged scene and scripts and checks
that every asset they name is actually present, including the prefix families
scripts build by hand (`"audio/lap_" + n`). That check earns its keep: a
one-shot whose file is missing plays nothing. The engine does name it, in the
`[sound]` lines that close every run's log, but the packaged game's log goes
to `%TEMP%\float_log.txt`, where no player will read it, so a dropped `.ogg`
would otherwise ship as a hole in the soundscape.

## What happens out there

Nothing, mostly. That's the design. But the ocean is a system rather than a
backdrop, so the nothing has texture:

- **Weather** drifts on its own — a Markov walk across clear, scattered,
  overcast, rain and storm, with a physical lag cascade behind it. State moves
  the wind over ~20 s; wind builds the sea over ~2 min and lets it down over
  ~4, so a storm leaves a dying swell long after the clouds have gone.
- **A whale breaches** once at dusk, toward the sunset band, and you hear it a
  beat late because the sound had to cross the distance.
- **Seabirds** pass in loose Vs, densest near dawn, dealt fresh each time.
- **Dead calm** — rare, pre-dawn. Over eight unnatural seconds the sea
  collapses to glass and holds for four hours while the water mirrors the
  stars.
- **Another raft** drifts up out of the haze around noon of day 1, holds
  station ~18 m off, and leaves on a different bearing.
- **Reality tears** — the world's skin splits and another view bleeds through:
  waves as falling code, a blood sea at dusk, a drunken lean, a cyan
  wire-world. Under a minute. Never explained.
- **Underwater moments** — when a swell buries the eye, the frame goes
  genuinely under, and the soundscape drops behind a low-pass until you
  surface.

## Notes for anyone reading the code

- `flint-core/src/ocean.rs` is the single source of truth for wave math. The
  GPU only sums the array uploaded from there. That parity is what lets
  `ocean_height()` and the rendered surface be the same surface — which is what
  makes buoyancy work at all.
- **Script update order is a hash map.** "Declared after X" does not mean "runs
  after X". Nothing here reads another script's state and writes it back;
  systems publish factors and the one script that owns a field applies them.
- `flint render` runs **no scripts**, so headless captures of script-driven
  state need a baked `snap_*.scene.toml`. Skinned meshes render at bind pose.
- Schema defaults do **not** materialize component fields. Every field a script
  reads must be listed in the scene block, or the read returns unit.

`CLAUDE.md` is the long-form version of all of this.

## Engine changes

Engine work happens here, in `engine/`, tested against Float, then pushed
upstream:

```
git subtree push --prefix=engine engine feature/ocean-pipeline
git subtree pull --prefix=engine engine main --squash
```

Docs: [docs.chaps.dev/flint](https://docs.chaps.dev/flint)

## License

MIT — see [LICENSE](LICENSE).
