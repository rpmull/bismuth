#!/usr/bin/env bash
# Runs a command with an ibus-daemon serving it, on the X display already
# set (run it inside xvfb-run and dbus-run-session): ibus's own bus, found
# through the address file under a fresh XDG_CONFIG_HOME, the xkb:us::eng
# engine (which composes dead keys), no panel or XIM. Stops ibus after.
# Exits 77 when ibus-daemon is missing or does not start, else with the
# command's status.
#
#   xvfb-run -a dbus-run-session -- tools/ci/with-ibus.sh ./im
set -uo pipefail
command -v ibus-daemon >/dev/null || { echo "with-ibus: no ibus-daemon" >&2; exit 77; }
home=$(mktemp -d)
export HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_CACHE_HOME="$home/.cache" GSETTINGS_BACKEND=memory
ibus-daemon --xim=no --panel=disable --emoji-extension=disable -d -r >/dev/null 2>&1
for _ in $(seq 1 100); do
  ls "$XDG_CONFIG_HOME"/ibus/bus/* >/dev/null 2>&1 && break
  sleep 0.1
done
if ! ls "$XDG_CONFIG_HOME"/ibus/bus/* >/dev/null 2>&1; then
  echo "with-ibus: ibus-daemon did not start" >&2
  rm -rf "$home"
  exit 77
fi
for _ in $(seq 1 50); do
  ibus engine xkb:us::eng >/dev/null 2>&1 && break
  sleep 0.1
done
"$@"
status=$?
ibus exit >/dev/null 2>&1
rm -rf "$home"
exit $status
