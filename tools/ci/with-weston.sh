#!/usr/bin/env bash
# Runs a command as a client of a weston compositor started for it, with
# WAYLAND_DISPLAY set and BISMUTH_WINDOW=wayland, and stops weston after.
# Arguments up to `--` are weston's (e.g. --backend=headless); the rest is
# the command. Exits 77 when weston is missing or does not start (a CI
# host without it skips), else with the command's status.
#
#   tools/ci/with-weston.sh --backend=headless -- ./window --frames 60
set -uo pipefail
wargs=()
while [ $# -gt 0 ] && [ "$1" != "--" ]; do
  wargs+=("$1")
  shift
done
[ $# -gt 0 ] && shift
command -v weston >/dev/null || { echo "with-weston: no weston" >&2; exit 77; }
own_rt=
if [ -z "${XDG_RUNTIME_DIR:-}" ] || [ ! -d "$XDG_RUNTIME_DIR" ] || [ ! -w "$XDG_RUNTIME_DIR" ]; then
  own_rt=$(mktemp -d)
  chmod 700 "$own_rt"
  export XDG_RUNTIME_DIR=$own_rt
fi
sock=bismuth-weston-$$
log=$(mktemp)
weston --socket="$sock" --idle-time=0 --no-config "${wargs[@]}" >"$log" 2>&1 &
wpid=$!
up=0
for _ in $(seq 100); do
  if [ -S "$XDG_RUNTIME_DIR/$sock" ]; then up=1; break; fi
  kill -0 "$wpid" 2>/dev/null || break
  sleep 0.1
done
if [ $up = 0 ]; then
  echo "with-weston: weston ${wargs[*]} did not start:" >&2
  tail -5 "$log" >&2
  kill "$wpid" 2>/dev/null
  rm -f "$log"
  [ -n "$own_rt" ] && rm -rf "$own_rt"
  exit 77
fi
sleep 0.3   # the shell client and outputs settle
WAYLAND_DISPLAY=$sock BISMUTH_WINDOW=wayland timeout 120 "$@"
rc=$?
kill "$wpid" 2>/dev/null
wait "$wpid" 2>/dev/null
rm -f "$log"
[ -n "$own_rt" ] && rm -rf "$own_rt"
exit $rc
