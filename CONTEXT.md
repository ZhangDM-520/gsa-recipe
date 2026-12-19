---
permalink: gsa-recipe/context
title: CONTEXT
type: note
---

# gentoo-style-arch

A curated Arch Linux package set (recipes + declarative topology) built and
installed by `gsa`, a native Rust engine that lives in its own repository
(`ZhangDM-520/gentoo-style-arch`, where `docs/gsa-contract.md` is the
authoritative interface). This glossary names the project's own concepts as
they appear in this repository; `AGENTS.md` carries the rules, and the action
history lives in the maintainer's private warehouse.

## Language

### Topology

**Recipe**:
A package base under `packages/<id>/` with a `PKGBUILD`, committed
`.SRCINFO`, `gsa.toml`, and local assets and licences. A split recipe can
produce several individually selectable package outputs.
_Avoid_: spec, formula

**Topology record**:
The recipe-local metadata GSA uses to derive the build graph.
`.SRCINFO` describes outputs and package dependencies. `gsa.toml` describes
GSA policy such as groups, extra requirements and coupled-batch tags.

**Version-sync opt-in**:
The validated `version-sync=nvchecker` topology tag that selects a recipe's
build-time provider from its `.nvchecker.toml`; the file's presence alone is
not an opt-in.
_Avoid_: tracker presence means auto-sync

**Group**:
A logical scheduling class (git, stable, core, misc, app, build-tools) with
scheduling semantics such as core-runs-alone, the build-tools dispatch band,
and the app multi-select prompt. Recipes can declare multiple groups in
`gsa.toml`.

**build-tools group**:
The dispatch-priority class: within a run its members are dispatched before
all other ready packages, but the band never overrides build-order edges and
the plan, `gsa -Sl`, run-record and range order stay topological build order.
Membership is always dual `core,build-tools`.
_Avoid_: toolchain dependency (that is a build-order edge; build-tools is
scheduling, not dependency)

**Build-order edge**:
The fact "this package must build after that one". Not a package dependency.
_Avoid_: dependency (pacman dependencies are a different concept)

**Consumer expansion**:
A selection can include transitive consumers recorded as GSA-managed in
the live installed package database. The planner also resolves required
prerequisites for the requested outputs.
_Avoid_: dependency chain, downstream deps

**Coupled batch**:
A set of packages whose ABIs must move in the same rebuild pass, declared as
tags in each recipe’s `gsa.toml` with `must`/`should` severity.
_Avoid_: ABI group, batch prose

**Recipe catalog**:
The published manifest of available recipes and their digest-bound bundles.
Outside a development workspace, GSA reads the catalog and fetches selected
bundles on demand. Installed GSA ownership comes from receipts matched
against pacman’s local database.

### Interface

**Action family**:
One of the five pacman-shaped verb clusters `gsa` accepts — `-Q` query, `-S`
build+install, `-B` build-only, `-U` install archives, `-M` maintain — each
with its own letter cluster of action and modifier letters.
_Avoid_: subcommand, verb (word verbs are retired)

**`@` target**:
A selection reference naming a group or user set (`@git`); groups and sets
share one `@` namespace. Recipe group membership comes from `gsa.toml`.
_Avoid_: group flag, second selection grammar

**Leaf-only mode** (`--leaf`):
A selection modifier that suppresses consumer expansion. Official Arch
and AUR builds can still add required source lanes.
_Avoid_: no-deps mode, dependency pruning ("dependency" is pacman's)

**Pruning strengths**:
The three maintain wipes, weakest first: `-Mc` (the selection's build trees
and archives), `-Mcc` (every built archive in the workspace plus its
VCS-revision sidecar), `-Mccc` (additionally pulled sources; prints its
targets and stops for confirmation).
_Avoid_: clean/cleanup/nuclear (the retired spellings)

### Build run

**Lane**:
An isolated engine child process group that builds one package at a time
(exec'ing the makepkg supervisor) under a shared CPU/memory budget.
_Avoid_: worker, thread

**Run record**:
One engine run's plan and outcome as data: selection, order, budgets,
per-package status, and the continuation. Prose, dashboard, and machine output
are renderings of it.
_Avoid_: summary (that is one rendering)

**Continuation**:
The restated invocation that resumes or re-runs an unfinished build, derived
from the run record and one flag-rule table.
_Avoid_: resume command (one rendering of a continuation)

**Deferral**:
A lane outcome that parks a package (e.g. anchor sums unavailable) without
being a failure: dependents wait, dispatch continues, the run still exits
non-zero.
_Avoid_: failure, skip

**Intensity profile**:
The resource-budget policy (low…max) derived from host CPU threads and free
memory; overridable but never predicted by hand.
_Avoid_: preset, level

**Install plan**:
The decision data for one install transaction: which archives install, which
skip as already-current, which are refused and why. Execution is separate; the
data is emitted as decision rows.
_Avoid_: install policy (that names the rules; the plan is their output)

**Decision row**:
One typed install-decision line, `<pkgbase> <decision> <reason…>`, drawn from
`install`/`skip`/`refuse`/`noop`/`parked`; computed once, then rendered and
executed without re-deciding.
_Avoid_: log line, message, plan prose

**State root**:
The engine-owned state directory — `/var/lib/gsa` by default, overridable via
`--state-dir`/`GSA_STATE_DIR` — holding the binpkg index, run history, logs,
locks, world and sets.
_Avoid_: `.state` (the pre-gsa layout), workspace state

**Build cache**:
The build user's makepkg working state — build trees (`BUILDDIR`), staging
(`PKGDIR`) and finished archives (`PKGDEST`) — under `~/.cache/gsa` by
default (`GSA_BUILD_DIR` overrides). Defined against the recipe directory,
which holds only the recipe and its committed assets.
_Avoid_: recipe-dir output, in-tree builds

### Verification

**PGO gate**:
The recipe-side verification that no profile instrumentation survives into
shipped binaries: one shared implementation, called per recipe before makepkg
strips. Its symbol predicate is only reachable at this seam.
_Avoid_: per-recipe verify copy (the pre-2026-09-26 recurrence engine)

**Payload verification**:
The engine-side, fail-closed check at the install seam that an archive from an
instrumented recipe carries no baked profiling destination. Whole-set,
post-strip, strings-only.
_Avoid_: central gate (ambiguous)

**Audit lint**:
A read-only drift check run via `gsa -Ma` over recipes, topology, or host
state, reported with the offender named. Report-only by contract; gating
happens in fixtures.
_Avoid_: check, linter

**Fetched-only pattern**:
A recipe's own `FETCHED-ONLY` file: source-basename globs that are fetched at
build time and excused from the local-asset checks.
_Avoid_: carve-out, exception

### Fixtures

**Fixture**:
A non-mutating bash test under `tests/` that synthesizes a scratch workspace
under `$TMPDIR` and asserts on exit status, logs, and output.
_Avoid_: test case (fixtures carry specific conventions)

**Stub**:
A fixture-side fake of a host tool (makepkg, sudo, pacman) whose behaviour the
fixture drives through `GSA_FAKE_*` variables.
_Avoid_: mock

**Frozen oracle**:
A committed reference implementation kept under `tests/assets/` (today the
retired fish engine) for differential testing against its rewrite.
_Avoid_: golden file
