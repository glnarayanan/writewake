#!/bin/sh
set -eu
. "$(dirname "$0")/pilot-launch-agent.sh"

[ "$#" -eq 1 ] && [ "$(/usr/bin/id -u)" -ne 0 ] ||
    pilot_die "Usage: $0 /absolute/private-stage-directory"
case "$1" in /*) ;; *) pilot_die "Supply the absolute staging directory" ;; esac
[ -d "$1" ] && [ ! -L "$1" ] || pilot_die "Invalid staging directory"
stage=$(cd "$1" && pwd -P)
[ "$(/usr/bin/stat -f '%u:%Lp' "$stage")" = "$(/usr/bin/id -u):700" ] ||
    pilot_die "Unsafe staging directory"
[ -f "$stage/current" ] && [ ! -L "$stage/current" ] || pilot_die "No unambiguous staged selection"
[ "$(/usr/bin/stat -f %z "$stage/current")" -le 128 ] || pilot_die "Oversized release selection"
selected=$(/bin/cat "$stage/current")
pilot_release_name "$selected" || pilot_die "Ambiguous staged selection"
pilot_pair "$stage" "$selected"
"$program" pilot-trust --directory --private "$stage" >/dev/null
"$program" pilot-trust --private "$stage/current" >/dev/null
"$program" pilot-trust --private "$plist" >/dev/null
"$program" pilot-trust --private "$stage/pilot-state" >/dev/null
if pilot_loaded; then
    pilot_unload_matching "$loaded" "$plist" "$program"
fi
/bin/rm "$stage/current"
printf '%s\n' 'Pilot unloaded and deselected. Release pairs and collected data were preserved.'
