#!/usr/bin/env bash
set -euo pipefail

# Pin the compositor-scoped PGO contract (2026-12-09):
#
#  * noctalia-git ships a plain LTO build. Its old sway-trained profile
#    misweighted every other compositor's hot path, so the profile moved to
#    transparent, conflicting per-compositor variants.
#  * noctalia-pgo-{umbriel,niri,hyprland}-git each train under the compositor
#    named in the package, conflict with noctalia-git and each other, and fail
#    closed when the profile is thin (never a mislabeled cold build).
#  * wlroots0.20-pgo-umbriel trains by running Umbriel against the freshly
#    built library; the base wlroots0.20 stays LTO-only.
#  * The topology carries one valid record per new recipe.
#
# Static inspection only — this never runs a build.

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fail() {
    printf 'noctalia-pgo: %s\n' "$1" >&2
    exit 1
}

read_version() {
    local pkgbuild=$1
    bash -c '
        startdir=$(dirname "$1")
        source "$1" >/dev/null || exit 1
        printf "%s %s\n" "$pkgver" "$pkgrel"
    ' _ "$pkgbuild"
}

check_srcinfo() {
    local recipe=$1 pkgbuild=$2 srcinfo=$3 pkgver_src pkgrel_src pkgver_info pkgrel_info
    test -f "$pkgbuild" || fail "missing PKGBUILD: $recipe/PKGBUILD"
    test -f "$srcinfo" || fail "missing .SRCINFO: $recipe/.SRCINFO"
    read -r pkgver_src pkgrel_src < <(read_version "$pkgbuild") ||
        fail "cannot source $recipe/PKGBUILD"
    pkgver_info=$(sed -n 's/^[[:space:]]*pkgver = //p' "$srcinfo" | head -1)
    pkgrel_info=$(sed -n 's/^[[:space:]]*pkgrel = //p' "$srcinfo" | head -1)
    [[ $pkgver_src == "$pkgver_info" ]] ||
        fail "$recipe pkgver out of sync: PKGBUILD=$pkgver_src .SRCINFO=$pkgver_info"
    [[ $pkgrel_src == "$pkgrel_info" ]] ||
        fail "$recipe pkgrel out of sync: PKGBUILD=$pkgrel_src .SRCINFO=$pkgrel_info"
}

last_package_statement() {
    awk '
        /^package\(\) \{/ { inpkg = 1; next }
        inpkg && /^}/ { exit }
        inpkg && NF { last = $0 }
        END { print last }
    ' "$1"
}

# ─── noctalia-git: plain LTO, no PGO payload ────────────────────────────────
recipe=packages/git/noctalia-git
pkgbuild=$root/$recipe/PKGBUILD
check_srcinfo "$recipe" "$pkgbuild" "$root/$recipe/.SRCINFO"

grep -Fq 'source "$startdir/../../../lib/pgo.sh"' "$pkgbuild" &&
    fail "noctalia-git still sources the PGO gate"
grep -Fq '_pgo_train' "$pkgbuild" &&
    fail "noctalia-git still carries a training workload"
grep -Fq -- '-Db_pgo' "$pkgbuild" &&
    fail "noctalia-git still configures meson PGO"
grep -Fq 'verify_no_profile_instrumentation' "$pkgbuild" &&
    fail "noctalia-git still calls the PGO payload gate"
grep -Eq "^[[:space:]]*'(sway|dbus)'" "$pkgbuild" &&
    fail "noctalia-git still declares a training-only compositor/bus makedepend"
grep -Fq -- '-Db_lto=true' "$pkgbuild" ||
    fail "noctalia-git does not enable LTO"

# ─── noctalia-pgo-{umbriel,niri,hyprland}-git ───────────────────────────────
declare -A compositor_binary=(
    [umbriel]=umbriel
    [niri]=niri
    [hyprland]=Hyprland
)
declare -A compositor_pkg=(
    [umbriel]=umbriel-git
    [niri]=niri-spicy-git
    [hyprland]=hyprland
)
declare -A sibling
sibling[umbriel]='noctalia-pgo-niri-git noctalia-pgo-hyprland-git'
sibling[niri]='noctalia-pgo-umbriel-git noctalia-pgo-hyprland-git'
sibling[hyprland]='noctalia-pgo-umbriel-git noctalia-pgo-niri-git'

for name in umbriel niri hyprland; do
    recipe=packages/git/noctalia-pgo-$name-git
    pkgbuild=$root/$recipe/PKGBUILD
    srcinfo=$root/$recipe/.SRCINFO
    check_srcinfo "$recipe" "$pkgbuild" "$srcinfo"

    test -f "$root/$recipe/0001-dock-configurable-auto-hide-trigger.patch" ||
        fail "$name variant is missing the carried dock patch"

    grep -Fq 'source "$startdir/../../../lib/pgo.sh"' "$pkgbuild" ||
        fail "$name variant does not source the shared PGO module"
    grep -Fq "_pgo_compositor=$name" "$pkgbuild" ||
        fail "$name variant does not name its training compositor"
    grep -Fq 'pgo_train_noctalia_compositor "$_pgo_compositor"' "$pkgbuild" ||
        fail "$name variant does not call the compositor-scoped workload"
    grep -Fq "command -v ${compositor_binary[$name]}" "$pkgbuild" ||
        fail "$name variant does not require its compositor at build time"
    grep -Fq -- '-fprofile-generate=$_pgo_dir' "$pkgbuild" ||
        fail "$name variant has no instrumented generate phase"
    # Purge before EVERY configure: meson setup no-ops on a configured dir, so
    # a reused build tree silently reuses the other phase's cache.
    grep -B1 -Fq 'arch-meson "${_pkgname}" build-release' "$pkgbuild" ||
        fail "$name variant does not configure the build dir"
    awk '/rm -rf build-release/ { seen = 1 } /arch-meson "\$\{_pkgname\}" build-release/ { if (!seen) exit 1; found = 1; seen = 0 } END { exit !found }' "$pkgbuild" ||
        fail "$name variant does not purge build-release before each phase"
    grep -Fq -- '-fprofile-use=$_pgo_dir' "$pkgbuild" ||
        fail "$name variant does not rebuild with the profile"
    grep -Fq "refusing to ship noctalia-pgo-$name-git" "$pkgbuild" ||
        fail "$name variant has no fail-closed thin-profile guard"
    grep -Fq "conflicts=('noctalia' 'noctalia-bin' 'noctalia-git'" "$pkgbuild" ||
        fail "$name variant does not conflict with noctalia-git"
    for other in ${sibling[$name]}; do
        grep -Fq "'$other'" "$pkgbuild" ||
            fail "$name variant does not conflict with $other"
    done
    grep -Fq '"noctalia=${pkgver}"' "$pkgbuild" ||
        fail "$name variant does not provide the noctalia capability"
    grep -Fq "\"noctalia-pgo-$name=\${pkgver}\"" "$pkgbuild" ||
        fail "$name variant does not provide its stock counterpart"

    last=$(last_package_statement "$pkgbuild")
    [[ $last == *'verify_no_profile_instrumentation "$pkgdir" "$srcdir/pgo-profiles"'* ]] ||
        fail "$name variant's final package statement is not the PGO payload gate"

    grep -Fq "makedepends = ${compositor_pkg[$name]}" "$srcinfo" ||
        fail "$name variant .SRCINFO omits ${compositor_pkg[$name]}"
    if [[ $name == niri ]]; then
        grep -Fq 'makedepends = umbriel-git' "$srcinfo" ||
            fail "niri variant .SRCINFO omits the Umbriel host"
    fi
done

# ─── wlroots0.20-pgo-umbriel ────────────────────────────────────────────────
recipe=packages/stable/wlroots0.20-pgo-umbriel
pkgbuild=$root/$recipe/PKGBUILD
srcinfo=$root/$recipe/.SRCINFO
check_srcinfo "$recipe" "$pkgbuild" "$srcinfo"

test -f "$root/$recipe/libinput-switch-compat.patch" ||
    fail "wlroots variant is missing the carried libinput patch"
grep -Fq 'source "$startdir/../../../lib/pgo.sh"' "$pkgbuild" ||
    fail "wlroots variant does not source the shared PGO module"
grep -Fq "provides=('libwlroots-0.20.so' \"wlroots0.20=\$pkgver\")" "$pkgbuild" ||
    fail "wlroots variant does not provide the stock package and soname"
grep -Fq "conflicts=('wlroots0.20')" "$pkgbuild" ||
    fail "wlroots variant does not conflict with wlroots0.20"
grep -Fq 'pgo_train_umbriel' "$pkgbuild" ||
    fail "wlroots variant does not train under Umbriel"
grep -Fq 'LD_LIBRARY_PATH="$srcdir/build' "$pkgbuild" ||
    fail "wlroots variant does not load the freshly built library"
grep -Fq -- '-fprofile-generate=$_pgo_dir' "$pkgbuild" ||
    fail "wlroots variant has no generate phase"
grep -Fq -- '-fprofile-use=$_pgo_dir' "$pkgbuild" ||
    fail "wlroots variant has no use phase"
grep -Fq -- '-Dbackends=drm,libinput,x11' "$pkgbuild" ||
    fail "wlroots variant does not keep the release backends"
grep -Fq -- '-Drenderers=gles2,vulkan' "$pkgbuild" ||
    fail "wlroots variant does not keep the release renderers"
grep -Fq 'refusing to ship wlroots0.20-pgo-umbriel' "$pkgbuild" ||
    fail "wlroots variant has no fail-closed thin-profile guard"

last=$(last_package_statement "$pkgbuild")
[[ $last == *'verify_no_profile_instrumentation "$pkgdir" "$srcdir/pgo-profiles"'* ]] ||
    fail "wlroots variant's final package statement is not the PGO payload gate"

# ─── topology ───────────────────────────────────────────────────────────────
topology=$root/config/topology.conf
grep -Fq 'noctalia-pgo-umbriel-git|packages/git/noctalia-pgo-umbriel-git|app|' "$topology" ||
    fail "topology has no noctalia-pgo-umbriel-git record"
grep -Fq 'noctalia-pgo-niri-git|packages/git/noctalia-pgo-niri-git|app|' "$topology" ||
    fail "topology has no noctalia-pgo-niri-git record"
grep -Fq 'noctalia-pgo-hyprland-git|packages/git/noctalia-pgo-hyprland-git|app|' "$topology" ||
    fail "topology has no noctalia-pgo-hyprland-git record"
grep -Fq 'wlroots0.20-pgo-umbriel|packages/stable/wlroots0.20-pgo-umbriel|stable|' "$topology" ||
    fail "topology has no wlroots0.20-pgo-umbriel record"
grep -Eq '^noctalia-git\|.*\|app\|.*,sway(,|\|)' "$topology" &&
    fail "noctalia-git still has a sway build-order edge"
grep -Eq '^noctalia-git\|.*\|app\|.*,dbus(,|\|)' "$topology" &&
    fail "noctalia-git still has a dbus build-order edge"

printf 'noctalia-pgo fixture: PASS\n'
