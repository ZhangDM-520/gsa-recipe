# lib/pgo.sh — the one PGO payload-verification gate.
#
# Sourced by each PGO recipe's PKGBUILD:
#
#     source "$startdir/../../../lib/pgo.sh"
#
# and called as the LAST statement of every package function, against that
# function's own staged payload (a split recipe gates each `package_*`
# function's `$pkgdir`):
#
#     verify_no_profile_instrumentation "$pkgdir" [extra-literal...]
#
# One implementation on purpose. The seven per-recipe copies had already
# drifted (mold-git carried stricter predicates than the rest) and mandated
# copy-paste was itself the recurrence engine of the 2026-09-20
# instrumented-archive incident. A new PGO family extends THIS module and
# earns a fixture (tests/pgo-lib.sh pins the behaviour here); recipes only
# ever call it. A missing file fails loudly at PKGBUILD parse time — desired:
# a clean checkout must never build a PGO recipe without the gate.
#
# Fatal gate, deliberately: any hit prints the offending binary plus the
# predicate that matched, then calls `exit 1`, which kills makepkg's function
# subshell and fails the build. The `|| return 1` convention this replaces was
# unenforceable: bash returns the status of a function's LAST command, so a
# bare mid-body call whose failure a later command overwrote was silently
# discarded — the mechanism behind "guards" that never guarded anything.
# `exit` cannot be discarded.
#
# Call it at the END of the package function: nothing may be added to the
# payload after the gate runs, and the symbol predicate is only meaningful
# before makepkg strips.
#
# Two predicates per candidate file, because they cover different artifacts:
#   * `readelf -sW` — `__gcov_*` / `__llvm_profile*` instrumentation symbols.
#     Sound only pre-strip.
#   * `strings -a` — absolute `.gcda`/`.profraw` destinations baked into
#     .rodata. The only evidence that survives stripping, so an installed
#     binary stays auditable (measured 2026-09-19: readelf reported clean on
#     a stripped Xwayland while strings found all 348 baked paths).
# Extra literal arguments (e.g. mold-git's `pgo-data` profile work directory)
# are matched verbatim with `strings`, for destinations that carry no suffix.

_pgo_fail() {
  if declare -F error >/dev/null 2>&1; then
    error "$*"
  else
    printf 'ERROR: %s\n' "$*" >&2
  fi
  exit 1
}

# ---------------------------------------------------------------------------
# Training bound — the second shared PGO seam (added 2026-10-03 after the
# gtk4-git training run OOM-killed a whole build unit: 583 spawn/crash cycles
# in 26 s, one systemd-coredump spawn per crash, zero profile written).
#
#     pgo_train_meson [--display-suite] <builddir> <budget-seconds> [meson test args...]
#
# Recipes call this instead of a hand-rolled `timeout … meson test … || true`
# line (eight near-identical copies existed; copy-paste is the recurrence
# engine this module exists to kill). The call is failure-guarded by
# construction: a training run may never fail the build — a thin profile is
# the recipe's floor guard problem, not a build error.
#
# The bounds, and what each one measured to be load-bearing:
#   * wall budget via `timeout -k 5 <budget>` — bounds the run's duration;
#   * `--num-processes 4` — caps CONCURRENT test processes (meson's default
#     is nproc-driven and instantiated ~24 GTK processes at once in the
#     incident). Measured per abort cycle: ~43 MB RSS, 269 major faults,
#     ~35k file-input blocks (~17 MB read) — the marginal cost is churn rate
#     and fault/IO pressure, not per-cycle footprint;
#   * `ulimit -c 0` in the subtree — each SIGABRT otherwise enters the
#     kernel core pipeline and spawns systemd-coredump (measured: exactly
#     one handler per crash, 24/24 at repro scale). A crash-churning suite
#     turns that into hundreds of handler spawns per minute;
#   * `--no-rebuild` — training never triggers surprise compiles inside the
#     budget (house precedent: systemd, util-linux, wayland, libinput).
#
# `--display-suite`: when the host exposes no display but ships xvfb-run, the
# suite runs under `xvfb-run -a -s '-nolisten local'` (the display-suite
# convention of packages/stable/libnotify and zen-browser-pgo) so
# display-dependent tests actually execute and write profiles instead of
# aborting at gtk_init with zero output. Without either, the run stays
# bounded; the recipe's floor guard decides the profile's fate.
pgo_display_available() {
  test -n "${DISPLAY:-}" || test -n "${WAYLAND_DISPLAY:-}" ||
    command -v xvfb-run >/dev/null 2>&1
}

pgo_train_meson() {
  local _display_suite=0
  if test "${1:-}" = --display-suite; then
    _display_suite=1
    shift
  fi
  local _dir="$1" _budget="$2"
  shift 2
  (
    ulimit -c 0 2>/dev/null || true
    local _run=(timeout -k 5 "$_budget" meson test -C "$_dir"
      --num-processes 4 --no-rebuild --print-errorlogs "$@")
    if test "$_display_suite" = 1 && test -z "${DISPLAY:-}" &&
      test -z "${WAYLAND_DISPLAY:-}" && command -v xvfb-run >/dev/null 2>&1; then
      _run=(xvfb-run -a -s '-nolisten local' "${_run[@]}")
    fi
    "${_run[@]}"
  ) || true
  return 0
}

verify_no_profile_instrumentation() {
  local _root="$1"
  shift
  local _binary _extra
  local _who="${pkgbase:-${pkgname[0]:-package}}"
  while IFS= read -r -d '' _binary; do
    if readelf -sW "$_binary" 2>/dev/null | grep -Eq '__gcov_|__llvm_profile'; then
      _pgo_fail "$_who: final payload still contains profile instrumentation ($_binary; readelf symbol predicate)"
    fi
    # The char class excludes `/` and `*` for a reason: ctest legitimately
    # ships the glob literal `/*.gcda` in its own GCOV support, and a glob is
    # not a baked destination. Without the exclusion a correctly rebuilt
    # cmake-git fails its own guard.
    if strings -a "$_binary" 2>/dev/null | grep -qE '^/[^[:space:]/*][^[:space:]]*\.(gcda|profraw)'; then
      _pgo_fail "$_who: final payload still carries baked profile destinations ($_binary; strings path predicate)"
    fi
    for _extra in "$@"; do
      if strings -a "$_binary" 2>/dev/null | grep -qF "$_extra"; then
        _pgo_fail "$_who: final payload still carries the PGO work directory literal '$_extra' ($_binary; strings literal predicate)"
      fi
    done
  done < <(find "$_root" -type f \( -name '*.so' -o -name '*.so.*' -o -perm -u+x \) -print0)
}

# ---------------------------------------------------------------------------
# Compositor-scoped training (2026-12-09)
#
# A profile is only representative of the compositor it was trained under:
# layer-shell, seat and frame-callback traffic differ enough between Umbriel,
# niri and Hyprland that one workload misweights the others. These helpers
# launch the named compositor headless and run the instrumented client against
# it. They are shared by the noctalia-pgo-*-git family and by
# wlroots0.20-pgo-umbriel (which trains by running Umbriel itself against the
# freshly built library).
#
# Every helper:
#   * owns a short /tmp XDG_RUNTIME_DIR (the 108-byte sun_path bound from the
#     2026-09-23 incident) and sandboxed XDG config/cache/data/state;
#   * starts a private session bus, so the client sees a real bus;
#   * launches each process tree via setsid and tears it down with a bounded
#     TERM -> KILL group sweep;
#   * fails when the compositor never publishes a Wayland socket (a silently
#     skipped workload would ship a cold profile).

_pgo_group_stop() {
  local pgid=$1 leader=$2 i
  kill -TERM -- "-$pgid" 2>/dev/null || true
  for i in $(seq 1 50); do
    ps -eo pgid=,stat= | awk -v g="$pgid" \
      '$1 == g && $2 !~ /^Z/ { alive = 1 } END { exit !alive }' || break
    sleep 0.1
  done
  if ps -eo pgid=,stat= | awk -v g="$pgid" \
      '$1 == g && $2 !~ /^Z/ { alive = 1 } END { exit !alive }'; then
    kill -KILL -- "-$pgid" 2>/dev/null || true
  fi
  wait "$leader" 2>/dev/null || true
}

_pgo_wait_socket() {
  local rt=$1 exclude=${2:-} _i _candidate
  for _i in $(seq 1 150); do
    while IFS= read -r -d '' _candidate; do
      if [[ -z $exclude || $_candidate != "$exclude" ]]; then
        printf '%s\n' "$_candidate"
        return 0
      fi
    done < <(find "$rt" -maxdepth 1 -type s -name 'wayland-*' -print0 2>/dev/null)
    sleep 0.1
  done
  return 1
}

_pgo_session_bus_start() {
  local _out
  _out=$(dbus-daemon --session --fork --print-address=1 --print-pid=1) ||
    return 1
  DBUS_SESSION_BUS_ADDRESS=${_out%%$'\n'*}
  _PGO_DBUS_PID=${_out#*$'\n'}
  export DBUS_SESSION_BUS_ADDRESS
}

_pgo_xdg_prepare() {
  local work=$1
  _PGO_RT=$(mktemp -d /tmp/pgo-rt.XXXXXX) || return 1
  chmod 700 "$_PGO_RT"
  export XDG_RUNTIME_DIR="$_PGO_RT"
  export XDG_CONFIG_HOME="$work/config"
  export XDG_CACHE_HOME="$work/cache"
  export XDG_DATA_HOME="$work/data"
  export XDG_STATE_HOME="$work/state"
  export XDG_SESSION_TYPE=wayland
  mkdir -p -m 700 "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME" \
    "$XDG_STATE_HOME"
}

_pgo_umbriel_start() {
  local log=$1
  setsid env WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
    umbriel -c /usr/share/umbriel/config.toml >"$log" 2>&1 &
  _PGO_UMBRIEL_PID=$!
}

_pgo_niri_start() {
  local log=$1
  setsid niri -c /usr/share/doc/niri/default-config.kdl >"$log" 2>&1 &
  _PGO_NIRI_PID=$!
}

_pgo_hyprland_config() {
  cat >"$1" <<'HYPR'
monitor=,preferred,auto,1
misc:disable_hyprland_logo = true
misc:disable_splash_rendering = true
cursor:no_hardware_cursors = true
HYPR
}

_pgo_hyprland_start() {
  local log=$1 config=$2
  setsid env HYPRLAND_NO_CRASHREPORTER=1 HYPRLAND_NO_SD_NOTIFY=1 \
    AQ_DRM_DEVICES=/nonexistent Hyprland --config "$config" >"$log" 2>&1 &
  _PGO_HYPRLAND_PID=$!
}

# pgo_train_noctalia_compositor <umbriel|niri|hyprland> <binary> <workdir> <assets-dir>
#
# Every target runs inside a headless Umbriel host: Umbriel is the host when it
# is the target, otherwise it supplies a nested Wayland session. Nesting keeps
# the DRM backend away from the live seat — a compositor started without a
# Wayland host would try to take a real output, which must never happen inside
# a build.
pgo_train_noctalia_compositor() {
  local compositor=$1 bin=$2 work=$3 assets=$4
  (
    set +e
    local bus_pid="" host_pid="" host_socket="" comp_pid="" socket=""
    trap '
      if [[ -n ${comp_pid:-} && ${comp_pid:-} != ${host_pid:-} ]]; then
        _pgo_group_stop "$comp_pid" "$comp_pid"
      fi
      if [[ -n ${host_pid:-} ]]; then _pgo_group_stop "$host_pid" "$host_pid"; fi
      if [[ -n ${bus_pid:-} ]]; then kill "$bus_pid" 2>/dev/null || true; fi
      if [[ -n ${_PGO_RT:-} ]]; then rm -rf "$_PGO_RT"; fi
    ' EXIT

    _pgo_session_bus_start || {
      error "could not start a private session bus"
      return 1
    }
    bus_pid=$_PGO_DBUS_PID
    _pgo_xdg_prepare "$work" || {
      error "could not prepare the sandboxed XDG state under $work"
      return 1
    }

    export NOCTALIA_ASSETS_DIR="$assets"
    export NOCTALIA_CONFIG_HOME="$work/noctalia-config"
    mkdir -p -m 700 "$NOCTALIA_CONFIG_HOME"
    unset WAYLAND_DISPLAY DISPLAY

    export XDG_CURRENT_DESKTOP=umbriel
    _pgo_umbriel_start "$work/umbriel.log"
    host_pid=$_PGO_UMBRIEL_PID
    host_socket=$(_pgo_wait_socket "$_PGO_RT") || {
      warning "the headless Umbriel host never published a Wayland socket (see $work/umbriel.log)"
      return 1
    }

    if [[ $compositor == umbriel ]]; then
      socket=$host_socket
    else
      export WAYLAND_DISPLAY=${host_socket##*/}
      sleep 1
      case "$compositor" in
        niri)
          export XDG_CURRENT_DESKTOP=niri
          _pgo_niri_start "$work/niri.log"
          comp_pid=$_PGO_NIRI_PID
          socket=$(_pgo_wait_socket "$_PGO_RT" "$host_socket") || {
            warning "niri never published a Wayland socket (see $work/niri.log)"
            return 1
          }
          ;;
        hyprland)
          export XDG_CURRENT_DESKTOP=Hyprland
          _pgo_hyprland_config "$work/hyprland.conf"
          _pgo_hyprland_start "$work/hyprland.log" "$work/hyprland.conf"
          comp_pid=$_PGO_HYPRLAND_PID
          socket=$(_pgo_wait_socket "$_PGO_RT" "$host_socket") || {
            warning "Hyprland never published a Wayland socket (see $work/hyprland.log)"
            return 1
          }
          # The mandatory headless backend creates its fallback output 2 s
          # after the event loop is ready; give it that window before the
          # client maps a layer surface.
          sleep 3
          ;;
        *)
          error "unknown compositor '$compositor'"
          return 1
          ;;
      esac
    fi

    export WAYLAND_DISPLAY=${socket##*/}
    msg2 "training noctalia under $compositor (WAYLAND_DISPLAY=$WAYLAND_DISPLAY)"
    timeout -s INT -k 5 30 "$bin" >/dev/null 2>&1 || true
    sleep 1

    # CLI paths exit through main(), so they flush profiles even when the GUI
    # run was aborted. WAYLAND_DISPLAY is unset so they take the CLI path
    # instead of probing the (now dead) training socket.
    env -u WAYLAND_DISPLAY "$bin" --help >/dev/null 2>&1 || true
    env -u WAYLAND_DISPLAY "$bin" --version >/dev/null 2>&1 || true
    for sub in msg config theme ipc; do
      env -u WAYLAND_DISPLAY "$bin" "$sub" --help >/dev/null 2>&1 || true
    done
    for sh in bash zsh fish; do
      env -u WAYLAND_DISPLAY "$bin" completions "$sh" >/dev/null 2>&1 || true
    done
    return 0
  )
}

# pgo_train_umbriel <workdir>
# Runs the installed Umbriel against the library selected by LD_LIBRARY_PATH
# (the caller exports it), then drives output creation/destruction and the IPC
# paths so the profile covers more than compositor startup.
pgo_train_umbriel() {
  local work=$1
  (
    set +e
    local bus_pid="" pid="" socket=""
    trap '
      if [[ -n ${pid:-} ]]; then _pgo_group_stop "$pid" "$pid"; fi
      if [[ -n ${bus_pid:-} ]]; then kill "$bus_pid" 2>/dev/null || true; fi
      if [[ -n ${_PGO_RT:-} ]]; then rm -rf "$_PGO_RT"; fi
    ' EXIT

    _pgo_session_bus_start || {
      error "could not start a private session bus"
      return 1
    }
    bus_pid=$_PGO_DBUS_PID
    _pgo_xdg_prepare "$work" || {
      error "could not prepare the sandboxed XDG state under $work"
      return 1
    }
    unset WAYLAND_DISPLAY DISPLAY
    export XDG_CURRENT_DESKTOP=umbriel

    _pgo_umbriel_start "$work/umbriel.log"
    pid=$_PGO_UMBRIEL_PID
    socket=$(_pgo_wait_socket "$_PGO_RT") || {
      warning "umbriel never published a Wayland socket (see $work/umbriel.log)"
      return 1
    }
    export WAYLAND_DISPLAY=${socket##*/}

    sleep 3
    umbriel outputs >/dev/null 2>&1 || true
    umbriel output-create pgo-headless 1920x1080@60 >/dev/null 2>&1 || true
    sleep 2
    umbriel outputs >/dev/null 2>&1 || true
    umbriel workspaces >/dev/null 2>&1 || true
    umbriel output-destroy pgo-headless >/dev/null 2>&1 || true
    umbriel outputs >/dev/null 2>&1 || true
    sleep 15
    return 0
  )
}
