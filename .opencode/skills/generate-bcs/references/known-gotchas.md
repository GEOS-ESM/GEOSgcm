# Known gotchas in the BCS generation pipeline

These are things that will silently fail or waste a queued job if you don't
know about them. Fixed where noted; check `git log`/`git blame` on the
mentioned files if a fix seems to be missing again after an upstream merge.

## 1. SLURM `--constraint` could be invalid for the cluster (fixed)

`get_script_head()` in `make_bcs_shared.py` and `get_script_topo()` in
`make_topo.py` used to hardcode `--constraint="[mil|cas]"` /
`--constraint="[mil]"`. On at least one cluster, the feature `cas` does not
exist on any node (confirmed via `sinfo -o "%N %f"`), so `sbatch` rejected the
job immediately with `Invalid feature specification` -- without ever running
anything.

Both now just use `--constraint="mil"`. If you hit "Invalid feature
specification" again (e.g. on a different cluster where `mil` isn't a valid
feature either), check `sinfo -o "%N %f"` for the actual available features
before resubmitting, and prefer fixing the template over patching individual
generated job scripts with `sed`.

## 2. `make_bcs.py -c config.yaml` used to be unimplemented (fixed)

`yaml_to_config()` was called in `make_bcs.py`'s `main()` but never defined
anywhere in the codebase, so the only working path was the interactive
`questionary` TUI. It has since been implemented in `make_bcs_shared.py`,
built on top of `build_grid_config()` (which both the interactive path and
`yaml_to_config()` now call, so they can't drift apart). Use `-c` for any
scripted/agentic use; don't fall back to hand-building a `config` dict and
calling `make_bcs_cube()`/`make_bcs_ease()`/`make_bcs_latlon()` directly
unless `yaml_to_config()` is missing something you need -- in that case, fix
`yaml_to_config()`'s schema/validation instead of writing a one-off driver
script.

## 3. `inputdir` is a single shared root for dozens of unrelated Fortran lookups -- don't override it wholesale for TOPO

`get_configs_from_answers()`/`build_grid_config()` used to hardcode the
shared production `make_bcs_inputs` path based on hostname, with no way to
override it. The fix (`inputdir`/`bcs_dir` overrides in `yaml_to_config()`)
solved the "no way to point it elsewhere" problem, but overriding `inputdir`
wholesale to a private directory is itself a trap: `inputdir` becomes the
`MAKE_BCS_INPUT_DIR` env var, which is read directly inside compiled Fortran
executables (`mkCatchParam.x`, `mkLandRaster.x`, `mk_runofftbl.x`, ...) for
dozens of things that have nothing to do with TOPO -- the land/ocean mask,
soil/vegetation/albedo data, route outlets, ocean bathymetry, CO2
climatology. Point it at a directory that only has your new TOPO and all of
that silently breaks: `mkCatchParam.x` fails to read the mask file, produces
a degenerate near-empty tile space (e.g. "1 unique tile" instead of hundreds
of thousands), and the job still reports `COMPLETED` at the SLURM level,
because the generated csh script doesn't check every command's exit status.
This happened on a real attempt and produced a BCS set that looked fine in
`sacct` but had almost no actual land parameter files.

**The actual fix: use `topo_root` instead.** No Fortran executable in this
pipeline ever reads anything under `atmosphere/TOPO` -- the only consumer is
the generated job's single `ln -s` of the TOPO directory (search the `.F90`
files for `atmosphere/TOPO` yourself if you want to confirm this before
trusting it). `build_grid_config()`/`yaml_to_config()` accept a `topo_root`
field, independent of `inputdir`, used only for that one symlink step and the
pre-flight existence check in `make_bcs_cube.py`. Leave `inputdir` at its
default (the real shared tree) and set only `topo_root` to your private
TOPO location. See `SKILL.md`'s "Where to point the new TOPO" section.

## 4. Install step must run with `g5_modules.sh` sourced

Running `cmake --build <build-dir> --target install` without first sourcing
`g5_modules.sh` can pick up the wrong system Python/cmake module environment,
and the configure step fails with a wall of unhelpful
`CMake Error ... configure_file: No such file or directory` messages that
look like missing template files but are actually an environment problem.
Always:

```bash
source @env/g5_modules.sh   # from the repo root, or install/bin/g5_modules.sh
cmake --build <build-dir> --target install -j8
```

## 5. `bcs_shared` is not writable by most users

`/discover/nobackup/projects/gmao/bcs_shared/` (and its `make_bcs_inputs`
subtree) is owned by group `bcsgen`. Check `groups` before assuming you can
write there -- most users can't. Treat it as read-only reference data; write
all generated output to your own scratch space.

## 6. A new Stretched_CS preset needs edits in (at least) four files

See `add-new-sg-preset.md`. Missing one of the four means either the
questionnaire won't offer the resolution, `make_bcs_cube.py` won't know the
stretch factor to pass to `mkCubeFVRaster.x`, `make_topo.py` won't know the
smoothing/alpha tuning or target lon/lat, or the GWD restart file won't get
annotated with the right `STRETCH_FACTOR`/`TARGET_LAT`/`TARGET_LON`. Note
this is the exception, not the rule -- see `add-new-sg-preset.md`'s summary
table for when far less (often nothing) is actually required.

## 7. Stretch factor > 3.0 is undocumented territory

`README_topo.md` states the stretch factor must be less than 3.0 (3.0 is the
documented max). If a user asks for a higher factor, implement it if asked,
but clearly flag that the pipeline's Laplacian smoother/GWD tuning hasn't
been validated beyond that range, and that any `smoothing_scale`/`alpha`
values you pick are placeholder estimates, not gatekeeper-reviewed values.

## 8. `make_topo.py`'s generated job always requests `--nodes=1 --time=1:00:00`

`get_script_topo()` hardcodes these regardless of which resolution(s) you
pick. Counterintuitively, **coarser/lower resolutions are often the slowest**
to generate topography for (more raw 30-arcsec GMTED points get averaged per
output cell), not the fastest. Submitting a resolution outside the 1-node/1h
class with the defaults produces a job that looks hung -- the SLURM job
runs for the full requested walltime with near-zero reported CPU utilization
(a single-threaded program's time share diluted across however many CPUs
SLURM allocated to the node, not evidence of a real deadlock) -- and then
gets killed by the time limit with no useful error, right in the middle of
`cube_to_target.x`. This happened on a real attempt with a non-standard
coarse resolution (c60) before the resources were corrected.

Before submitting, check `README_topo.md`'s own runtime table and edit the
generated job's `--nodes`/`--time` to match:

| Resolution class | Nodes | Time |
|---|---|---|
| c180...c2880, c1536, c1120, c2160 | 1 | ~1h |
| c5760, c540, c270, c48 (and similar coarse/non-standard resolutions) | 2 | ~4h |
| c90 | 1 | ~3h |
| c24 | 2 | ~8h |
| c12 | 2 | ~19h (`qos=long`) |

If a job in the "1 node/1h" class is still progressing but hasn't finished
near the end of its window, check its log for forward progress (e.g. a
percent-complete counter advancing, or a new pipeline stage name appearing)
before assuming something is wrong -- some stages (ridge-painting several
GWD sub-grid fields) legitimately take several minutes each in sequence.

## 9. A `COMPLETED` SLURM job is not the same as a correct one

See gotcha #3 for a concrete case. The generated csh job scripts are a long
sequence of individual commands without `set -e`-style failure propagation,
so a failure partway through (missing input file, a tool that silently wrote
nothing) does not necessarily make the overall script, and therefore the
SLURM job, exit non-zero. Always inspect the actual output after a job
reports `COMPLETED`: file presence (does `land/<GRIDNAME>/clsm/` have the
full expected set, not just two or three files), and sanity-check a number
from the log (e.g. `mkCatchParam.log`'s reported tile count should be a large
real number for a real grid, not "1 unique tile").

## 10. Don't poll the user, poll in the background instead

See `SKILL.md`'s "Monitoring jobs without polling the user" and
`scripts/poll_slurm_job.sh`. Launch one backgrounded shell command that
internally loops on `sacct` with a `sleep` between checks and only returns
once the job reaches a terminal state; rely on the harness's automatic
background-completion notification rather than repeatedly calling
`squeue`/`sacct` yourself or making the user ask for a status update.
