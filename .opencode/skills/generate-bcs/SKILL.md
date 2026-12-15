---
name: Generate GEOS Boundary Conditions
description: Use when asked to create, duplicate, regenerate, or test a new set of GEOS surface boundary conditions (BCS) / tile space for GEOSgcm or GEOSldas, including adding a brand-new atmospheric resolution or stretched-grid (Schmidt) preset. Covers both make_bcs.py (tiles/geometry/land) and make_topo.py (topography/GWD).
---

# Generating GEOS Boundary Conditions (BCS)

This is the GEOSgcm-specific workflow for generating a set of surface boundary
conditions (tile space, land parameters, topography) with `make_bcs.py` and
`make_topo.py`. It captures what we learned building and fixing this pipeline,
not just what the upstream wiki documents.

Background reading (fetch if you need more context than this file gives):
- https://github.com/GEOS-ESM/GEOSgcm_GridComp/wiki/Surface-Boundary-Conditions-and-Tile-Spaces-(make_bcs.py)
- `GEOSagcm_GridComp/GEOSphysics_GridComp/GEOSsurface_GridComp/Utils/Raster/preproc/topography/README_topo.md`
- https://github.com/GEOS-ESM/GEOS_Util/wiki/remap_restarts-package (unrelated tool, see "What this is NOT" below)

## Mental model

A BCS set = (land `bcs_version`) × (atmosphere resolution/grid) × (ocean
resolution). Two separate tools, both installed to `install/bin` after a
normal GEOSgcm build:

- **`make_topo.py`** — generates topography/GWD input (only needed for
  Cubed-Sphere / Stretched_CS atmosphere grids). Prerequisite for `make_bcs.py`
  on those grid types.
- **`make_bcs.py`** — generates tile files (`.til`/`.rst`), geometry, and land
  parameters (via `mkCatchParam.x`), for a given (land version, atm
  resolution, ocean resolution).

Both live in:
`GEOSgcm_GridComp/GEOSagcm_GridComp/GEOSphysics_GridComp/GEOSsurface_GridComp/Utils/Raster/`
(`makebcs/` and `preproc/topography/utils_topo/`).

**Assume you're already in (or can `cd` into) the GEOSgcm repository root.**
All paths in this skill are relative to it. Locate files with `find .`,
`glob`, or `grep` scoped to this repo (or to `install/bin` specifically) —
never an unscoped, filesystem-wide search like `find /`, which is slow and
unnecessary here: the repo is a large but bounded, known location. Keep the
two relevant roots straight: the **source repo** (where `.opencode/skills/`
and the `.F90`/`.py` source files live, under `src/Components/@GEOSgcm_GridComp/...`)
vs. **`install/bin`** (where the built/deployed tools actually run from —
this is what you `cd` into for Step 1 below). If `install/bin` doesn't have
`make_bcs.py`/`make_topo.py` yet, that means the project needs building, not
that you should go searching elsewhere on the filesystem for them.

## Step 0: confirm parameters with the user before doing anything else

**Never infer or silently default `bcs_version`, `grid_type`, `resolution`,
`SG`/stretch factor, target lon-lat, or `ocean` from context, naming
conventions, or "what seems reasonable."** If the user's request doesn't
spell all of these out explicitly, ask. This applies even when you are not
in Plan mode and are otherwise free to proceed on your own — confirming
these parameters is a hard stop before any job gets submitted, not just a
planning-stage nicety.

Before writing the config YAML or running anything, restate your intended
values back to the user and wait for confirmation, e.g.:

> I'm going to generate BCS with: `bcs_version=NL4`, `grid_type=Stretched_CS`,
> `resolution=c2160`, `SG=SG001` (stretch factor 2.5, target lon -98.35 /
> lat 39.5), `ocean=CS`, output to `<path>`. Confirm or correct before I
> proceed.

Do this even for values that seem like an obvious default (e.g. don't assume
`SG001`/stretch factor 2.5 just because it's the most common preset, and
don't assume a particular `bcs_version` just because it was used earlier in
the conversation for a different grid) — mismatched assumptions here are
expensive to discover only after a multi-hour SLURM job finishes.

## Step 1: environment

```bash
cd <install-path>/bin
source g5_modules.sh     # bash/zsh; use g5_modules for csh
```

If `make_bcs.py`, `make_topo.py`, `g5_modules`, or the `mkCatchParam.x`/
`cube_to_target.x` executables are missing from `install/bin`, the project
hasn't been installed yet — run `cmake --build <build-dir> --target install`
(with `g5_modules.sh` sourced first, otherwise the wrong system Python/cmake
get picked up and the configure step fails with unrelated-looking
`configure_file: No such file or directory` errors).

## Step 2: decide if the target grid already has BCS/TOPO

Before generating anything, check what already exists:

1. Archived BCS: `/discover/nobackup/projects/gmao/bcs_shared/fvInput/ExtData/esm/tiles/`
2. Archived TOPO (for Cubed-Sphere/Stretched_CS grids):
   `/discover/nobackup/projects/gmao/bcs_shared/make_bcs_inputs/atmosphere/TOPO/<version>/CF<IM>x6C[-<SGNAME>]/`
   — check `.../TOPO/readme` to see which TOPO version (`v1`, `v2`, ...) goes
   with the `bcs_version` you're targeting. `make_bcs_shared.py`'s
   `_VERSION_MATRIX` encodes this mapping in code (`topo_version_for_bcs()`).
3. If TOPO already exists for the grid you want: skip straight to Step 4 and
   let `make_bcs_cube.py` find and symlink it automatically (don't regenerate).
4. If it doesn't exist (new resolution or new stretch preset): do Step 3 first.

`/discover/nobackup/projects/gmao/bcs_shared/` is owned by group `bcsgen`.
Most users (check with `groups`) cannot write there. Treat anything you
generate as **private/test output** living under your own scratch space
(e.g. `/discover/nobackup/$USER/BCS_TEST/...`) unless a gatekeeper has
explicitly granted write access and reviewed the inputs. See "Promoting to
shared storage" below.

**Code changes are needed far less often than it looks at first.** The `im`/
`jm` for any Cubed-Sphere/Stretched_CS resolution is computed by a plain
formula (`int(resolution[1:])`, `jm = 6*im`), not a lookup table, so a brand
new resolution number under an *existing* grid family (plain `Cubed-Sphere`,
or an existing stretch preset) needs **zero** `make_bcs.py`-side edits. See
the table at the end of `references/add-new-sg-preset.md` for exactly which
case needs what.

## Step 3: generate topography (only if it doesn't already exist)

Run `make_topo.py` interactively, or see `references/add-new-sg-preset.md` if
you need a stretch factor/resolution that isn't already one of its choices
(`C12`..`C5760`, `SG001`, `SG002`). If the resolution has never had
topography generated before (not in the archived tree, and nobody generated
it privately either), `make_topo.py`'s `smoothmap` dict needs a new entry
first (one line; see `references/add-new-sg-preset.md`) — there's no formula
for `smoothing_scale`, it's an empirically tuned per-resolution value.

```bash
./make_topo.py
# answers: bin_dir, out_dir, path_latlon (gmted source), resolutions
```

**The generated job always hardcodes `--nodes=1 --time=1:00:00`, regardless
of resolution** — this under-resources anything outside the 1-node/1h class
and the job will simply time out partway through `cube_to_target.x` with
near-zero CPU usage logged (looks like a hang; it isn't one — see
`references/known-gotchas.md`). Edit `--nodes`/`--time` in the generated job
script *before* submitting, using `README_topo.md`'s runtime table:

| Resolution class | Nodes | Time |
|---|---|---|
| c180...c2880, c1536, c1120, c2160 | 1 | ~1h |
| c5760, c540, c270, **c48** (and similar coarse/non-standard resolutions like c60) | 2 | ~4h |
| c90 | 1 | ~3h |
| c24 | 2 | ~8h |
| c12 | 2 | ~19h (`qos=long`) |

Then submit and monitor per "Monitoring jobs without polling the user" below.

Output lands in `<out_dir>/output_<IM>/` as flat `gmted_{DYN,GWD,TRB}_*.{data,nc4}`
files plus `gwd_internal_rst` and the `PE*.nc` descriptor.

### Reorganize TOPO output into the layout `make_bcs_cube.py` expects

The model's `linkbcs.tmpl` (read at run time, not during BCS generation) reads
`<...>/<topo_version>/<grid>/smoothed/topo_{DYN,GWD,TRB}_var_<IM>x<JM>.data`.
So replicate the real archived layout in your own private directory (this
does **not** need to be anywhere near the real shared TOPO tree — see
"Where to point the new TOPO" below):

```
<topo_root>/<topo_version>/CF<IM>x6C[-<SGNAME>]/
└── smoothed/
    ├── gmted_DYN_ave_<IM>x<JM>.data   (+ .nc4)
    ├── gmted_GWD_var_<IM>x<JM>.data   (+ .nc4)
    ├── gmted_TRB_var_<IM>x<JM>.data   (+ .nc4)
    ├── topo_DYN_ave_<IM>x<JM>.data -> gmted_DYN_ave_<IM>x<JM>.data   (symlink)
    ├── topo_GWD_var_<IM>x<JM>.data -> gmted_GWD_var_<IM>x<JM>.data   (symlink)
    └── topo_TRB_var_<IM>x<JM>.data -> gmted_TRB_var_<IM>x<JM>.data   (symlink)
```

Symlinking the large files (rather than copying) from the topo `output_<IM>/`
directory is fine and saves space/time; only the three `topo_*` names need to
be actual (relative) symlinks pointing at the `gmted_*` files beside them.

### Where to point the new TOPO: use `topo_root`, not `inputdir`

**Do not point the YAML's `inputdir` at a private directory to make a
freshly-generated TOPO visible.** `inputdir` (env var `MAKE_BCS_INPUT_DIR` in
the generated job) is read directly by several compiled Fortran executables
(`mkCatchParam.x`, `mkLandRaster.x`, `mk_runofftbl.x`, ...) for dozens of
unrelated things: the land/ocean mask, soil/vegetation/albedo data, route
outlets, ocean bathymetry, CO2 climatology, and more. Overriding it wholesale
to a directory that only contains your new TOPO silently breaks all of that
— `mkCatchParam.x` will fail to read the mask file, produce a degenerate
near-empty tile space (e.g. "1 unique tile"), and the job will still report
`COMPLETED` at the SLURM level because the generated csh script doesn't check
every command's exit status. **This produced a BCS set that looked fine in
`squeue`/`sacct` but was actually unusable** the first time this was tried —
always check the actual output files, not just the job's exit code.

Instead, use the dedicated `topo_root` field (see schema below). No Fortran
executable in this pipeline ever reads anything under `atmosphere/TOPO` —
the only consumer is the generated job's single `ln -s` of the TOPO
directory — so `topo_root` can point anywhere, independently of `inputdir`,
while `inputdir` keeps defaulting to the real shared tree for everything
else. Build the private TOPO directory as described above, then set:

```yaml
topo_root: /discover/nobackup/$USER/BCS_TEST/<name>/topo_root   # contains <version>/CF<IM>x6C[-<SGNAME>]/
```

and leave `inputdir` unset.

## Step 4: generate BCS with `make_bcs.py -c <config.yaml>`

**Use the YAML config path, not a bespoke Python driver script.** The `-c`
option used to be broken (`yaml_to_config` was referenced but never defined);
it has since been implemented in `make_bcs_shared.py`. There should be no need
to hand-build a `config` dict and call `make_bcs_cube()` directly anymore —
if you find yourself doing that, something is probably missing from
`yaml_to_config()` and should be fixed there instead (see
`references/known-gotchas.md`).

Copy `scripts/bcs_config_template.yaml`, fill it in, then:

```bash
cd install/bin && source g5_modules.sh
./make_bcs.py -c my_config.yaml
```

This builds the job script and submits it via `sbatch` directly (no further
interaction needed).

### Schema (see `scripts/bcs_config_template.yaml` for a commented copy)

```yaml
bcs_version: NL4            # NL3|NL4|NL5|v11|v12|v13|v14|ICA|GM4|F25
grid_type: Stretched_CS      # Cubed-Sphere | Stretched_CS | Lat-Lon | EASEv1 | EASEv2
SG: SG001                    # required only for Stretched_CS (SG001|SG002|... -- see references/add-new-sg-preset.md to add a new one)
resolution: c2160            # atm resolution code: cNNNN (cube/stretched), b/c/d/e (Lat-Lon), M01/M03/M09/M25/M36 (EASE)
ocean: CS                     # O1|O2|O3|T2|T3|T4|T1MOM6|T3MOM6|T4MOM6|T5MOM6|T8MOM6|CS
skipland: false               # true to skip mkCatchParam.x (only valid when land params are unchanged, non-tripolar ocean)
out_path: /discover/nobackup/$USER/BCS_TEST/<name>/
inputdir: null                 # optional override of make_bcs_inputs location (rarely needed -- see "Where to point the new TOPO" above; do NOT use this for a private/unarchived TOPO)
bcs_dir: null                  # optional: override the archived tiles location
topo_root: null                 # optional: where atmosphere/TOPO is read from, independent of inputdir. Use this (not inputdir) for a freshly generated, not-yet-archived TOPO.
ncpus: 16                      # optional, default 16
```

`yaml_to_config()` validates required fields, rejects unknown `grid_type`
values, and requires `SG` when `grid_type: Stretched_CS`.

## Monitoring jobs without polling the user

**Don't make the user repeatedly ask "is it done yet?".** After `sbatch`
(either from `make_topo.py` or `make_bcs.py -c`), immediately launch a single
backgrounded shell command that polls internally and only returns once the
job reaches a terminal state. Use `scripts/poll_slurm_job.sh`:

```bash
bash scripts/poll_slurm_job.sh <jobid> [poll_interval_seconds]
```

Run this via the `shell` tool with `background: true` and a `timeout` set
comfortably above the job's own `--time` limit (e.g. the job's walltime plus
30-60 minutes of buffer, so the wrapper isn't killed before a legitimately
long-running job finishes or itself times out). The harness automatically
notifies the session when a backgrounded command completes — that
notification *is* the "job finished" signal; there is no need to separately
call `squeue`/`sacct` in the meantime. Do not poll manually in a loop of your
own `shell` tool calls; one backgrounded invocation of the script below does
that internally and reports back once.

When the notification arrives, check the script's reported final state:
- `COMPLETED` at the SLURM level is **necessary but not sufficient** — the
  csh job scripts don't check every command's exit status, so a job can
  report `COMPLETED` while having silently failed partway through (this
  happened with the `inputdir`-override mistake described above). Always
  verify the actual output files exist and look reasonable (e.g. `land/
  <GRIDNAME>/clsm/catch_params.nc4` exists and the tile count in
  `mkCatchParam.log` is a large real number, not a degenerate "1 unique
  tile").
- `TIMEOUT`, `FAILED`, `CANCELLED`, `OUT_OF_MEMORY`, `NODE_FAIL` need
  diagnosis from the job's `.log`/`.err` files before resubmitting.

Output for Cubed-Sphere/Stretched_CS grids lands under
`<out_path>/geometry/<GRIDNAME>/`, `<out_path>/land/<GRIDNAME>/`, and (for
land BCS) a resolution-specific README under `.../clsm/`.

## Adding a brand-new stretch preset (e.g. a new Schmidt stretch factor)

See `references/add-new-sg-preset.md` for the exact files/edits (there are
four: `make_bcs_questionary.py`, `make_bcs_cube.py`, `make_topo.py`,
`scrip_to_restart_topo.py`). **This is only needed for a genuinely new
stretch family (new `SGnnn`, new stretch factor/target lon-lat) — a new
resolution number under an existing grid family needs at most a one-line
`smoothmap` addition in `make_topo.py` (see Step 3), and nothing at all if
TOPO already exists for it.** After editing source, re-run
`cmake --build <build-dir> --target install` (with `g5_modules.sh` sourced)
to redeploy to `install/bin` before testing.

Flag clearly to the user if the requested stretch factor exceeds the
documented max of 3.0 in `README_topo.md`, and that any `smoothing_scale`/
`alpha` values you add for a brand-new preset are placeholder estimates
needing review by the GCM/LDAS gatekeepers — don't present them as validated.

## Known gotchas

See `references/known-gotchas.md` for the full list, including: an invalid
hardcoded SLURM `--constraint` (check valid features with
`sinfo -o "%N %f"`), `make_topo.py` always requesting `--nodes=1 --time=1:00:00`
regardless of resolution, and why a blanket `inputdir` override is unsafe
(use `topo_root` instead, see Step 3).

## Promoting output to shared storage

`bcs_shared` is governed, documented, provenance-tracked storage (see
`atmosphere/TOPO/readme` for an example of the provenance format expected).
Generating BCS/TOPO under your own scratch space is always fine for testing;
copying it into `bcs_shared` requires `bcsgen` group write access and should
go through whoever gatekeeps that storage, with a matching readme entry
documenting the code version, inputs, and any caveats (e.g. unvalidated
tuning parameters). Don't present scratch output as production-ready.

## What this is NOT

`remap_restarts.py` (a separate `GEOS_Util` tool) is unrelated to generating
BCS. It regrids existing model **restart files** onto an **already-existing**
BCS set, so a user can start a new run from realistic initial conditions
instead of cold-starting. It plays no role in creating a new BCS set itself.
