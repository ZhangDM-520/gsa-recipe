# Copilot instructions — the `gsa` recipe repository

Curated Arch Linux recipes for **AMD laptops** (AMD CPU, amdgpu/radeon) plus a declarative build topology. **Data only**: the `gsa` engine lives in `ZhangDM-520/gentoo-style-arch` and runs as `/usr/bin/gsa` (`packages/gsa-pm` packages it, self-tracking). Never vendor or patch engine code here; `docs/gsa-contract.md` in the engine repository is authoritative.

## Commands

```sh
bash tests/run-all.sh [filter|--serial|-j N]     # the battery; tests the installed /usr/bin/gsa
bash -n packages/<pkg>/PKGBUILD            # recipe syntax
GIT_CONFIG_COUNT=0 makepkg --printsrcinfo --dir packages/<pkg> > packages/<pkg>/.SRCINFO
gsa -Qg | -Qt | -Qi <ref> | -Sl @git | -Qr | -Qu | -Ma
gsa --qa-check <declared-deps|abi-closure|abi-exposure|provides-versioning|purged-tools|stale-ignorepkg|swap-drift>
sudo gsa -S --dry-run @git     # repeat per group; plan only
sudo gsa -S --leaf <pkg>       # suppress consumer expansion
GIT_CONFIG_COUNT=0 makepkg -f --dir packages/gsa-pm     # engine bootstrap
```

- `gsa -Ma` is report-only and **always exits 0** — read the report.
- Never use a real rebuild as a syntax check, and never run two heavy builds concurrently (OOM risk). Use a disposable copy for direct makepkg builds. GSA stages selected recipes.
- For source mirroring, read [the mirror contract](../docs/source-sharing.md) and inspect the plan before confirming.

## Change checklist

1. Recipe lives in `packages/<id>/` with `PKGBUILD`, committed `.SRCINFO`, `gsa.toml`, and any local patch, asset or licence; a generator pair (`PKGBUILD.in` + `update.PKGBUILD`) stays in lockstep with `PKGBUILD`.
2. A new local asset must survive **two** ignore layers — the recipe's own `.gitignore` (`*` plus `!` negations) and the root `.gitignore` (which acknowledges only `LICENSES/`). Confirm with `git check-ignore -v <asset>` (no output = visible). Never let a recipe `.gitignore` match itself.
3. Declare groups, update mode, tags and any GSA-specific dependency policy in the recipe’s `gsa.toml`. Verify dependency choices against `.SRCINFO` and package metadata.
4. Regenerate `.SRCINFO` from the same edit; `provides=` goes after `pkgver=`.
5. Run related tests before every commit. For recipe, topology, policy, catalog or test infrastructure changes, require a passing full suite including `tests/recipe-manifest.sh`. Follow `CONTRIBUTING.md` for staged manifest checks, release asset verification and live catalog verification. Validate in this order: `bash -n` → `.SRCINFO` → `gsa -Sl` → `gsa -Ma` (read it) → `gsa -S --dry-run` → `bash tests/run-all.sh`. Any topology edit needs the battery, not just the matching fixture.

## Refused in review

- Baseline compiler flags in a recipe (`-O3`, `-march`, `-mtune`, `-pipe`, `-fno-plt`, `-fuse-ld=mold`, LTO/RELRO). The engine injects them; a recipe keeps a reasoned delta or a substitution (`CFLAGS=${CFLAGS/-fno-math-errno/}`).
- Real-hand `b2sums` growth per knob (`b2sums+=()`); keep the flat list and add a parse-time guard instead.
- `--skippgpcheck`, dropping `?signed`, or `SKIP`ping a pinned `#commit=`/patch sum to get past a failure.
- `!check`/`autodeps` as `options` (invalid under pacman 7.x), or dropping a PGO-training or capability-protecting test.
- Unversioned provides for a NAME capability, hand-versioned soname provides, or a concrete provider where a virtual exists.
- Host facts in a recipe comment (thread counts, installed versions, incident narrative).
- Weakening an ABI/fail-closed gate, or writing `/var/lib/gsa` from a recipe.

## PGO seam

`source "$startdir/../../lib/pgo.sh"` at top level and put `verify_no_profile_instrumentation "$pkgdir"` as the **last** statement of every `package*()` (fatal `exit 1`). Thresholds are per-recipe `local` variables, never a module knob. Phase 2 re-runs the configure, not only the build.

A profile is only valid for the workload it was trained on. A compositor-dependent hot path gets a compositor-scoped variant (`pgo_train_noctalia_compositor`, `pgo_train_umbriel`) named `-pgo-<workload>`, with versioned `provides` and `conflicts` against the base recipe; the base recipe builds plain LTO.

## Fixtures

`tests/*.sh` are discovered (a new one needs no runner edit), `$TMPDIR`-scoped, non-mutating and parallel-safe with fixture-local state and tool stubs where needed. Assert on builder output and decision rows (`--install-decide`), never rendered prose. A stub must scan argv rather than match option positions, and a fixture must never hardcode a value the recipe already owns.

Stage and validate a clean candidate using [CONTRIBUTING.md](../CONTRIBUTING.md). Publication requires separate authorization.

## Commits

Every commit ends with `Assisted-by: LLM (human-reviewed)` then `Signed-off-by` matching the configured git identity; no `Co-authored-by`. Never commit or push unprompted — a green battery is evidence, not consent.
