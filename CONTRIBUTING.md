---
permalink: gsa-recipe/contributing
title: CONTRIBUTING
type: note
---

# Contributing

Contributions should improve a recipe or the `gsa` engine for a clean Arch
checkout. **This set is maintained for AMD laptops** — AMD CPUs with
amdgpu/radeon graphics — and the hardware-support trims follow from that
target: a recipe may drop Intel- and NVIDIA-only firmware, drivers and code
paths, and should name the platform or family it trims against, so a reader can
see what the recipe no longer covers. Non-AMD paths stay when a maintained
feature needs them. Do not submit upstream source clones, generated build
trees, package archives, downloaded signatures, local PGP key caches, or
host-specific logs and profiles.

Explain non-obvious decisions in the recipe. **A comment explains the code, the
kernel option, or the trim decision; it does not inventory the machine it was
written on.** Kernel versions, package versions installed on the author's
machine, CPU thread counts, bootloader command lines and incident narratives
belong in the maintainer's private warehouse, where `AGENTS.md` rule 17 keeps
that boundary.
`linux-cachyos` is the worked example (2026-09-19).

## Recipe changes

1. Work in the recipe base directory under `packages/<id>/`. Name the
   intended outputs for split recipes. GSA targets take precedence over
   official Arch and AUR targets, in that order. Check for unintended
   shadowing when adding recipe or output names.
2. Keep upstream attribution, package-local license files, checksums, and
   source URLs intact.
3. Put necessary local patches, hooks, install files, and desktop assets next
   to the recipe. Explain non-obvious compatibility patches in the recipe.
   **A new local asset must survive two ignore layers.** Some recipes
   default-deny with a bare `*` (or `/*`) plus `!` negations, so a file added
   without a matching negation is silently dropped from the commit while still
   building locally — a clean checkout then fails with "was not found in the
   build directory" (2026-09-16). The ROOT `.gitignore` is the second layer:
   it denies every new subdirectory under a recipe and negates only
   `LICENSES/`, so a recipe that gains a directory of its own needs the
   matching root negation too. Add the negations in the same change and
   confirm with `git check-ignore -v <asset>` (no output = visible). Never let
   a recipe `.gitignore` match itself: an ignore file that hides itself cannot
   be committed, so on a clean checkout the rule is simply absent.
4. Add the recipe under `packages/<id>/` and declare its ID, groups and update
   mode in `gsa.toml`.
5. Declare dependencies in the PKGBUILD. Put any additional GSA requirements,
   providers or bootstrap choices in the same recipe’s `gsa.toml`. Record
   coupled-batch tags there. See `AGENTS.md` rules 13, 14 and 23.
6. Review the executable recipe before evaluating it. From the repository root,
   set `id` to the recipe base and regenerate its metadata. Keep any generator
   and generated files together.

   ```sh
   bash -n "packages/$id/PKGBUILD"
   GIT_CONFIG_COUNT=0 makepkg --printsrcinfo --dir "packages/$id" > "packages/$id/.SRCINFO"
   ```

### Source verification and signing keys

1. Never disable verification with `--skippgpcheck` or remove `#signed` from a
   source to work around a failure. Scope (owner ruling 2026-10-06): a
   *floating* VCS source (`git+URL` with no ref) whose upstream signs only
   tags carries no `?signed` to drop — such recipes use the plain family
   form (AGENTS.md rule 31); `#signed`/`?signed` remains mandatory on every
   pinned release artifact and `#tag=` source.
2. A tag can be signed by a signing **subkey**, while the upstream
   `validpgpkeys` array lists only the **primary** fingerprint. Compare
   `git verify-tag <tag>` (or `gpg --verify`) against the maintainer's
   published key:

   ```sh
   git verify-tag v42            # reports the key that made the signature
   gpg --list-keys --with-subkey-fingerprint <primary-fingerprint>
   ```

3. Confirm the reported fingerprint belongs to a UID and subkey published by
   the maintainer (for example `https://github.com/<maintainer>.gpg`), then add
   that fingerprint to `validpgpkeys` with a comment naming the role. Import
   the verified key locally so the build can check the signature.
4. If a fingerprint cannot be confirmed against a published key, stop and
   report the mismatch instead of trusting it.

### The `?signed` rule (2026-10-28)

`?signed` is mandatory on every `#tag=` source whose upstream signs its tags
with a GPG signature verifiable against the recipe's `validpgpkeys` (the pin
names the actual signer, primary or signing subkey). Documented exceptions:
unsigned-tag, lightweight-tag, and SSH-signed upstreams (fetch attestation =
TLS). A signed tag whose signer is not yet pinned needs the pin fixed first
(CONTRIBUTING #2–4 publisher-material confirmation) — adding `?signed`
alone fails fetch (SIGNATURE NOT FOUND / FAILED invalid public key /
unknown public key).

### Provides discipline

Toolchain `-git` packages carry *versioned* provides
(`provides=("meson=${pkgver}")`): an unversioned provide cannot satisfy a
`>=N` makedepend, and pacman silently falls back to the conflicting repo
package. Every library-shipping package declares *bare* soname provides
(`libfoo.so`); makepkg then auto-versions them from the packaged ELF soname.
Request a capability through its virtual (`java-runtime`, `java-environment`,
`libgl`, …), never through one concrete provider — Arch's OpenJDK packages
are mutually exclusive, so naming `jre-openjdk` can make pacman demand
removal of a package the dependency graph needs. Provides live in
`.PKGINFO`, so a provides change requires a real rebuild (`makepkg -Rf` only
repackages):

```sh
tar -xOf <archive>.pkg.tar.zst .PKGINFO | grep provides
```

## Optimization and trimming standard

The **engine owns the optimization policy**, not the host's `makepkg.conf` and
not the recipe. Every lane is handed a generated `makepkg --config` composite
whose compiler line lives in `/etc/gsa/<family>-makepkg.conf` (the build
user's `~/.config/gsa/` clone overrides it); `makepkg.conf` is never sourced
(engine contract §B.11, `docs/portability.md`).

Rules that follow from that:

- **Never append a baseline flag** — no `-O3`, `-march`, `-mtune`, `-pipe`,
  `-fno-plt`, `-fipa-pta`, `-fprefetch-loop-arrays`, `-fira-hoist-pressure`,
  `-fstack-reuse`, `-fuse-ld=mold`, LTO/RELRO flags. The bodies ship the whole
  set, and a second spelling is a drift waiting to happen. (133 recipes carried
  these appends; they were stripped 2026-11-10.)
- **Append only a package-specific delta**, with the reason in a comment —
  `fftw`'s `-ffast-math` (its code paths assume it), `libjxl`'s `-DNDEBUG`,
  `subversion`'s `-fno-tree-vectorize` (the GCC-snapshot miscompile wall),
  `krb5-git`'s `-fno-strict-aliasing`. "It might be faster" is not a reason.
- **Removing a shipped flag is a substitution**, never a re-assignment:
  `CFLAGS=${CFLAGS/-fno-math-errno/}` (the idiom `xorg-server` already uses to
  drop `-fno-plt` and `-Wl,-z,now`). `CFLAGS="-O2"` discards the rest of the
  line and is refused in review.
- **Name the compiler when the delta is compiler-specific.** `-fipa-pta`
  breaks a clang lane; the GCC-only spelling belongs in a recipe that resolves
  to gcc (a `toolchain=gcc`/`toolchain=clang` topology tag, or a PKGBUILD
  driver marker such as `CC=clang`). The engine REFUSES an ambiguous family
  (`toolchain-ambiguous`) rather than guessing.
- **No native target.** `-march`/`-mtune`/`-C target-cpu` are the engine's;
  `GSA_TARGET_CPU` stays the recipe-selection input the Rust snapshot recipe
  reads, and an explicit target in a recipe must be intentional and documented.

Documented per-package exceptions live in `AGENTS.md` §4 (the optimization
playbook) — the current list: `zen-browser-pgo`'s `--enable-optimize=-O3` (the
PGO-trained Mozilla build) and `gcc-snapshot`'s `STAGE*_CFLAGS=-O2` (a
bootstrap must stay unoptimized).

Trim packaging to the maintained target:

- remove dead documentation, man pages, examples, tests, split packages,
  `depends`, `makedepends`, `_pick` paths, install paths, and check paths
  together;
- keep PGO-training test suites, kmod compressors, the GTK4 Vulkan renderer,
  Rust `profiler=true`, the `clang-opencl-headers` split, and CUPS/printing
  support when they are part of the maintained feature set;
- keep mold, LTO, and PGO phases aligned with the package's documented
  exception (the Meson reconfigure rules and the verification procedure are in
  `docs/build-guide.md`; the failure mechanisms are in `AGENTS.md` §5); a
  recipe that trains with `-fprofile-generate` must call the shared payload
  gate (`lib/pgo.sh`) as the last statement of its package function(s) —
  never copy its implementation; a new PGO family earns a fixture and extends
  the module when its leak shapes are new (the 2026-09-28 C-autotools and Go
  flavors needed no module change) — and the engine's fail-closed payload
  check at the install seam does not make the call optional; a profile is
  only representative of the workload that produced it, so a
  compositor-dependent hot path ships as a `-pgo-<workload>` variant
  (`noctalia-pgo-{umbriel,niri,hyprland}-git`, `wlroots0.20-pgo-umbriel`)
  with versioned `provides` and a `conflicts` entry against the base
  recipe, which itself stays plain LTO; and
- never use invalid `options` such as `!check` or `autodeps` to paper over a
  recipe problem.

After a trim, verify that disabled features have no remaining packaging
paths, removed tools are absent from `makedepends`, and the resulting
`.SRCINFO` matches the recipe. Do not remove a test or feature merely because
it is not installed at runtime if it trains PGO or protects a maintained
capability.

## Validation

**Run the related tests before every commit.** Fix failures and rerun after
the last edit. Record the commands and results in the handoff. A skipped,
unavailable or failing required check blocks the commit.

1. For a recipe change, verify the affected phase in a disposable copy.
   For a preparation fix, use `GIT_CONFIG_COUNT=0 makepkg --nobuild` with an
   isolated `BUILDDIR`. Use a focused fixture for the failure when possible.
2. Stage all recipe inputs, including added and removed assets. Regenerate
   and stage the [catalog](#staging-a-recipe-catalog) for any change to
   bundled files, recipe membership, metadata or shared policy. A PKGBUILD-only
   change still changes the bundle SHA-256.
3. From the checkout root, run the following checks for recipe changes.
   Use the development workspace with no explicit catalog URL. Read the audit
   findings even on exit zero. Repeat the plan for affected groups and split
   outputs. For a removal, check surviving consumers.

   ```sh
   gsa -Sl
   gsa -Ma
   gsa -S --dry-run --leaf "$id"
   bash tests/run-all.sh
   ```

4. The full suite is compulsory for recipe, topology, shared policy, catalog
   and test infrastructure changes. It includes `recipe-sources.sh`,
   `recipe-catalog.sh` and `recipe-manifest.sh`. Use
   `bash tests/run-all.sh recipe` for a focused iteration. For documentation
   alone, check affected commands, links and any related fixtures.
5. Review `git diff --cached` and run `git diff --cached --check`. The exporter
   reads tracked paths from the index and contents from disk. Confirm
   `git diff --exit-code -- packages config lib manifest.json` so the tested
   inputs match the commit. Use a clean worktree for partial changes.

The fixture runner discovers shell fixtures automatically. Keep each fixture
isolated under `$TMPDIR` and safe to run in parallel. Engine changes belong
in `ZhangDM-520/gentoo-style-arch`.

Install behaviour has a dedicated entry point: the hidden
`gsa --install-decide <checked|force> <archive…>` seam prints the install
decision rows (`install`/`skip`/`refuse`/`noop`/`parked`) and exits 0 for an
executable plan, 1 for a refusal, 2 for bad usage — fixtures assert those rows
and statuses, never rendered output.

`gsa -Ma` also reports installed files under a PGO recipe that still carry a
baked `.gcda` path, and names PGO recipes that are not installed at all, so it
is the quickest way to spot a stale install that predates a recipe fix.

Do not use a full real rebuild as a syntax check. For changes to scheduling,
installation, cleanup, source sharing, or signals, add or run a focused
fixture with fake build/install commands and verify exit status, logs, and
child-process cleanup.

## Topology and ABI coupling

Keep ABI-coupled packages in the same documented batch. LLVM consumers,
Rust, Qt private-API modules, ROCm, and the system replacement packages are
not ordinary independent leaf updates. Batch membership is declared in the
`tags` field of the recipe's `gsa.toml`
(`abi=must` / `abi=should`); the batch itself is derived from the edge graph.
Record the reason for a new edge in the maintainer's private warehouse and
update the maintainer rules in `AGENTS.md` when the operational contract
changes.

## Adding recipe-local topology

Scaffold a new recipe after reviewing the
PKGBUILD and generating its committed `.SRCINFO`:

```sh
python3 tools/recipe-metadata.py scaffold packages/foo --group stable
```

Scaffolding defaults to stable updates. Pass `--update-mode devel` or
`--update-mode weekly-snapshot` where appropriate.

Put additional GSA-only requirements and capabilities in the recipe's
`gsa.toml` under `depends` and `provides`. The exporter copies those declarations
into the generated catalog. Set `checks = true` when the recipe's
build enables makepkg checks so that check dependencies participate in
scheduling. To investigate a built archive, run
`python3 tools/recipe-metadata.py evidence <recipe-dir> <archive>`. The
tool compares declarations with `.PKGINFO` and lists ELF dependencies and
sonames without running recipe code or packaged binaries.

## Staging a recipe catalog

GSA selects bundles by the SHA-256 values in the published root
`manifest.json`. Each recipe's `source_tree` records the Git tree ID of
its staged `packages/<id>` directory, including symlinks and executable bits.
Recipes with symlinks also carry a `source_links` map from recipe-relative
paths to original link text. Each link must use the canonical relative path
directly to a tracked regular file in the same recipe. The archive contains
a copy of that file.
A source push without a matching manifest can block clients that check the
source tree or leave older clients on the previous recipe.
Keep the recipe and matching manifest together in the candidate for `main`.

### Before committing

Use a clean release worktree with the reviewed changes staged. Choose an
unused release tag in advance, for example `catalog-YYYY-MM-DD-N`. Set
`tag` to that value. The tag must be independent of the pending commit hash.

```sh
stage=$(mktemp -d)
base="https://github.com/ZhangDM-520/gsa-recipe/releases/download/$tag"
python3 tools/recipe-catalog.py --output "$stage/bundles" --bundle-base-url "$base"
```

The exporter rejects tracked inputs that differ from the staged files.
It checks local sources, install scripts and changelogs declared
in `.SRCINFO`, honors `FETCHED-ONLY`, copies in-recipe links to tracked files,
and runs `gsa --check-recipe-catalog`. Use `--gsa` for a candidate binary.

For a full release, copy `$stage/bundles/manifest.json` to the repository
root. For an incremental release, start with that generated manifest and
retain the previous bundle URL for each matching recipe ID and unchanged
SHA-256. Keep the generated metadata and shared policy. Stage the result.

```sh
git add manifest.json
bash tests/recipe-manifest.sh
```

This offline check regenerates all bundles and compares their digests,
digest filenames, metadata, membership and policy with the root manifest.
It permits multiple release tags. Complete [validation](#validation) before
committing. Keep staged bundles outside the checkout for publication.

### Publishing and verifying

1. Obtain explicit publication approval. Upload every newly referenced
   digest-named tarball to the chosen GitHub release. Keep earlier releases
   available for existing URLs and cached manifests. GitHub allows up to
   [1,000 assets per release](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases).
2. **Before pushing the manifest to main**, download each new bundle from
   its exact manifest URL and compare its SHA-256 with the manifest. Stop
   on missing assets or mismatches. A local catalog check cannot establish
   that a remote asset exists. With a current `origin/main`, run this from
   the release commit in Bash with `jq` installed.

   ```bash
   (
     set -euo pipefail
     git show origin/main:manifest.json > "$stage/previous.json"
     git show HEAD:manifest.json > "$stage/candidate.json"
     jq -r --slurpfile old "$stage/previous.json" '
       ([.recipes[].bundle] - [$old[0].recipes[].bundle])[]
       | [.sha256, .url] | @tsv
     ' "$stage/candidate.json" > "$stage/changed.tsv"
     while IFS=$'\t' read -r digest url; do
       curl -fsSL --proto '=https' "$url" -o "$stage/download"
       printf '%s  %s\n' "$digest" "$stage/download" | sha256sum -c -
     done < "$stage/changed.tsv"
   )
   ```

3. After pushing, compare the production response with the committed bytes.

   ```sh
   endpoint=https://raw.githubusercontent.com/ZhangDM-520/gsa-recipe/main/manifest.json
   curl -fsSL "$endpoint" -o "$stage/live.json"
   git show HEAD:manifest.json | cmp - "$stage/live.json"
   ```

4. From outside any checkout, run `gsa -S --dry-run --leaf "$id"` for each
   changed target using production defaults without a replay pin. Verify
   the cached catalog SHA-256 matches the live response. Report publication
   only after both checks pass. A dry run verifies selection without installing.

   ```sh
   (cd "$stage" && env -u GSA_RECIPE_CATALOG_SHA256 gsa -S --dry-run --leaf "$id")
   key=$(printf %s "$endpoint" | sha256sum | cut -d' ' -f1)
   cmp "$stage/live.json" "${XDG_CACHE_HOME:-$HOME/.cache}/gsa/catalogs/$key.json"
   ```
