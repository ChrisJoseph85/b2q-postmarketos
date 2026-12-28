# CI: `build-permissive` fix

## Symptom

The `build-permissive` job of the b2q kernel CI (`ChrisJoseph85/b2q-linux`)
failed on every run at its patch/config step, while the standard `build` job
succeeded.

- Failing run: <https://github.com/ChrisJoseph85/b2q-linux/actions/runs/50486454195>
  (branch `ci/permissive-kernel`, commit `c9f20c7`)

## Root cause

Step ordering in `.github/workflows/build.yml`. In `build-permissive`, the
"Apply b2q patch and permissive config" step ran:

```sh
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig
```

**before** the "Install toolchain" step. `olddefconfig` probes the C compiler,
and `aarch64-linux-gnu-gcc` was not installed yet, so the step died:

```
make[1]: aarch64-linux-gnu-gcc: No such file or directory
scripts/Kconfig.include:60: C compiler 'aarch64-linux-gnu-gcc' not found
make[2]: *** [scripts/kconfig/Makefile:85: olddefconfig] Error 1
make[1]: *** [.../src/Makefile:773: olddefconfig] Error 2
make: *** [Makefile:248: __sub-make] Error 2
##[error]Process completed with exit code 2.
```

The standard `build` job never calls `olddefconfig`, so it was unaffected. The
permissive fragment itself (`config/arm64-b2q-permissive.fragment`) was not at
fault: it has 156 unique settings with no duplicates, and the settings absent
from the base config are resolved normally by `olddefconfig`.

## Fix

Moved the "Install toolchain" step ahead of the patch/`olddefconfig` step in
`build-permissive` (commit `654f5b8`, branch `ci/permissive-fix`). The job still
applies the b2q patch, merges the permissive fragment and builds a real
permissive kernel - nothing was disabled or stubbed out.

## Verification

Green run (both `build` and `build-permissive` succeeded):
<https://github.com/ChrisJoseph85/b2q-linux/actions/runs/50622944100>

Log evidence: `Install toolchain` ✓ then `Apply b2q patch and permissive config`
✓, followed by a successful permissive Image/DTB/modules build and artifact
upload.
