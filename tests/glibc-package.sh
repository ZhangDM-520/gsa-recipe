#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root" || exit 1

recipe=packages/glibc-git

fail() {
    printf 'glibc package fixture: %s\n' "$1" >&2
    exit 1
}

[[ -f $recipe/PKGBUILD ]] || fail "missing $recipe/PKGBUILD"
[[ -f $recipe/.SRCINFO ]] || fail "missing $recipe/.SRCINFO"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/gsa-glibc-package.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

# ─── The engine under test: the INSTALLED binary (contract §L.10 — smoke
# test what the user runs — never a nested target/ build).
# GSA_STATE_DIR stays in scratch too — this is a
# read-only real-tree fixture (migration §4 row, 2026-10-14). ────────────────
if [ -z "${GSA_TEST_GSA_BIN:-}" ]; then
    GSA_TEST_GSA_BIN=$(command -v gsa) || {
        printf 'contract §L.10: no installed gsa on PATH — install gsa-pm, or set GSA_TEST_GSA_BIN explicitly\n' >&2
        exit 1
    }
fi
[ -x "$GSA_TEST_GSA_BIN" ] || fail "the engine under test is not executable: $GSA_TEST_GSA_BIN"
export GSA_TEST_GSA_BIN
export GSA_STATE_DIR="$tmp/state"

# `order:` scalar of the format: 2 run record (contract §H.2): recipe ids in
# build order, space-separated. Reading the machine block replaces the retired
# numbered-listing prose parsing (migration §4 row).
run_order() {
    sed -n 's/^order: //p' <<<"$1"
}

makepkg --printsrcinfo --dir "$recipe" >"$tmp/.SRCINFO" ||
    fail 'makepkg --printsrcinfo failed'
cmp -s "$tmp/.SRCINFO" "$recipe/.SRCINFO" ||
    fail 'committed .SRCINFO differs from PKGBUILD metadata'

pkgver=$(sed -n 's/^[[:space:]]*pkgver = //p' "$tmp/.SRCINFO" | head -n1)
[[ -n $pkgver ]] || fail 'pkgver is missing from .SRCINFO'
[[ $(vercmp "$pkgver" 2.40) -ge 0 ]] ||
    fail "glibc version $pkgver does not satisfy the workspace >=2.40 floor"

for pkgname in glibc-git lib32-glibc-git glibc-locales-git; do
    grep -Fqx "pkgname = $pkgname" "$tmp/.SRCINFO" ||
        fail "missing split output $pkgname"
done

for provide in "glibc=$pkgver" "lib32-glibc=$pkgver" "glibc-locales=$pkgver"; do
    grep -Fqx "$(printf '\tprovides = %s' "$provide")" "$tmp/.SRCINFO" ||
        fail "missing versioned provide $provide"
done

exact_dep=$(printf '\tdepends = glibc-git=%s' "$pkgver")
[[ $(grep -Fxc "$exact_dep" "$tmp/.SRCINFO") -eq 2 ]] ||
    fail 'lib32 and locales outputs must depend on the matching glibc-git version'

# The engine locates the workspace from the cwd upward (contract §B.8
# amendment G11); the fixture already runs from $root.
topology=$("$GSA_TEST_GSA_BIN" -Qt) || fail 'gsa -Qt failed'
grep -Fqx 'glibc-git|packages/glibc-git|core|linux-api-headers|' \
    <<<"$topology" || fail 'glibc-git topology row or linux-api-headers edge is missing'
gcc_row=$(awk -F'|' '$1 == "gcc-snapshot"' <<<"$topology")
IFS='|' read -r id path groups edges tags <<<"$gcc_row"
[[ $path == packages/gcc-snapshot && $groups == core,build-tools && -z $tags ]] ||
    fail "gcc-snapshot topology path, groups, or tags are wrong"
[[ $(tr ',' '\n' <<<"$edges" | sort | paste -sd,) == binutils,git-git,glibc-git,python,zstd-git ]] ||
    fail "gcc-snapshot topology edges are wrong"

# Leaf suppresses consumers. Source prerequisites still precede the producer.
canonical=$("$GSA_TEST_GSA_BIN" -S --dry-run --leaf glibc-git 2>&1) ||
    fail "gsa rejected glibc-git: $canonical"
expected=$(run_order "$canonical")
[[ ${expected##* } == glibc-git && " $expected " != *" gcc-snapshot "* ]] ||
    fail "unexpected leaf plan: $expected"
for pkgname in lib32-glibc-git glibc-locales-git; do
    output=$("$GSA_TEST_GSA_BIN" -S --dry-run --leaf "$pkgname" 2>&1) ||
        fail "gsa rejected split output $pkgname: $output"
    order=$(run_order "$output")
    [[ $order == "$expected" ]] ||
        fail "$pkgname should resolve to the glibc-git plan ($expected), got: $order"
done

# Name each lane so the order is independent of the host's ownership ledger.
output=$("$GSA_TEST_GSA_BIN" -S --dry-run --leaf gcc-snapshot glibc-git linux-api-headers 2>&1) ||
    fail "gsa could not dry-run the glibc toolchain chain: $output"
order=$(run_order "$output")
rows=$(tr ' ' '\n' <<<"$order")
awk '
    $0 == "linux-api-headers" { headers = NR }
    $0 == "glibc-git" { glibc = NR }
    $0 == "gcc-snapshot" { gcc = NR }
    END { exit !(headers > 0 && headers < glibc && glibc < gcc) }
' <<<"$rows" || fail "expected linux-api-headers, glibc-git, gcc-snapshot order; got: $rows"

printf 'glibc package fixture: PASS (split metadata, topology, aliases, and consumer order)\n'
