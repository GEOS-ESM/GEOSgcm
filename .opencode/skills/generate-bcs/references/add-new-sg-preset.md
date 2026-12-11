# Adding a new Stretched_CS (Schmidt) preset

**First, check this is actually what you need.** This whole 4-file edit set
is only for a genuinely *new stretch family* (a new `SGnnn` with a new
stretch factor and/or target lon/lat that doesn't match any existing
preset). Most new-BCS requests don't need it:

| What you're asked for | What's actually needed |
|---|---|
| A resolution/SG/ocean combination with archived TOPO already in `bcs_shared` | Nothing -- just write a config YAML (`SKILL.md` Step 4) |
| A new resolution *number* under an existing grid family (plain `Cubed-Sphere`, or an existing `SGnnn`), TOPO not generated yet | One line in `make_topo.py`'s `smoothmap` dict (and `alpha` if stretched) -- see `SKILL.md` Step 3. Nothing in `make_bcs_questionary.py`/`make_bcs_cube.py`, since `im`/`jm` there is a formula, not a lookup table |
| A genuinely new stretch factor / target lon-lat (new `SGnnn` family) | This document, all 4 files |

Worked example below: adding `SG003` (stretch factor 4.0, same target lon/lat as
`SG001`: lon -98.35, lat 39.5), resolution `c4230`. Substitute your own
values; the four files and edit shapes stay the same.

**Note:** this example is illustrative, not something currently live in the
tree -- `SG003`/`c4230` were added and then removed again after being used
only to validate this pattern end-to-end. Search for `"choices": ["SG001",
"SG002"]` (not `"SG003"`) to find the right spots to edit.

All four files live under
`GEOSgcm_GridComp/GEOSagcm_GridComp/GEOSphysics_GridComp/GEOSsurface_GridComp/Utils/Raster/`.
After editing, rebuild+reinstall
(`cmake --build <build-dir> --target install`, with `g5_modules.sh` sourced)
to redeploy to `install/bin` before testing.

## 1. `makebcs/make_bcs_questionary.py`

- Add the new preset to the `SG` choices list and its descriptive message
  table (search for `"choices": ["SG001", "SG002"]`).
- Add a new `checkbox` question block for the preset's resolution list,
  copying the `SG002` block and changing `"SG002"` -> `"SG003"` and the
  resolution choice string (e.g. `"c4230 -- 1/30 deg (~3.6 km)"`).

This only affects the *interactive* path; the YAML path
(`yaml_to_config()`) doesn't need changes here since it takes `SG` and
`resolution` directly as plain strings -- but `make_bcs_cube.py` (next) still
needs to know what stretch factor `SG003` means.

## 2. `makebcs/make_bcs_cube.py`

Add a branch in `make_bcs_cube()` next to the existing `SG001`/`SG002`
checks:

```python
if SG == 'SG003' :
   STRETCH  = '-F 4.0 -X -98.35 -Y 39.5'
```

This is the flag string passed to `mkCubeFVRaster.x`/`bin/mkCubeFVRaster.x`
(`-F <stretch_factor> -X <target_lon> -Y <target_lat>`).

Also worth adding the new resolution code to the "too high for interactive
mode" list a few lines below (`if resolution in ['c1080', 'c1536', ...]`) if
it's a large grid -- this only matters if someone tries to run the job
inline inside an interactive SLURM allocation rather than via `sbatch`.

## 3. `preproc/topography/utils_topo/make_topo.py`

Four separate additions here (search for `SG002`/`'C1536'` to find each
spot):

1. `smoothmap` dict: add `'C<IM>': <smoothing_scale>`.
2. `alpha` dict: add `'C<IM>': <alpha>`.
3. The csh template: add `set SG003 = ( <im> )` next to `SG001`/`SG002`, and a
   matching `foreach sg3 ($SG003) ... TARGET_LON/TARGET_LAT/STRETCH_FACTOR ...
   set grid_type = sg003` block.
4. `ask_questions()`: add `"SG003"` to the `resolutions` checkbox choices, a
   new checkbox question for `SG003`'s resolution(s), and the matching
   `if 'SG003' in answers: ...` merge logic at the bottom.

**There is no validated `smoothing_scale`/`alpha` for an unprecedented
stretch factor or resolution.** If you don't have gatekeeper guidance,
extrapolate from the existing SG001/SG002 trend as a starting point, but:
- Say explicitly in your response that the values are unvalidated
  placeholders, not reviewed by the GCM/LDAS gatekeepers.
- Add a code comment next to the dict entries saying the same, so the next
  person (human or agent) doesn't mistake them for validated tuning.

## 4. `preproc/topography/utils_topo/scrip_to_restart_topo.py`

Add a branch so the GWD restart file gets the right global attributes:

```python
elif grid_type == 'sg003':
    ncFidOut.STRETCH_FACTOR = 4.0
    ncFidOut.TARGET_LAT = 39.5
    ncFidOut.TARGET_LON = -98.35
```

(Note: lowercase `sg003`, matching the `grid_type = sg003` csh variable set in
`make_topo.py`'s template, which gets passed as `-g sg003` to this script.)

## After editing

1. `python3 -m py_compile <each edited file>` as a fast syntax check.
2. Rebuild+reinstall.
3. Generate topography for the new preset/resolution with `make_topo.py`
   first (there's no archived TOPO for a brand-new preset).
4. Reorganize the topo output into the `smoothed/` layout (see main
   `SKILL.md`), in a private/scratch location.
5. Run `make_bcs.py -c <config.yaml>` with `SG: SG003`, `resolution: c4230`,
   and `topo_root:` (not `inputdir:`) pointed at that private TOPO location's
   parent (the directory containing `<topo_version>/CF<IM>x6C-SG003/`). See
   `known-gotchas.md` #3 for why `inputdir` itself must NOT be overridden for
   this.
