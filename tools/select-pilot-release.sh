#!/bin/sh
set -eu
umask 077
. "$(dirname "$0")/pilot-launch-agent.sh"

[ "$#" -eq 2 ] && [ "$(/usr/bin/id -u)" -ne 0 ] ||
    pilot_die "Usage: $0 /absolute/private-stage-directory release.NAME"
case "$1" in /*) ;; *) pilot_die "Supply the absolute staging directory" ;; esac
[ -d "$1" ] && [ ! -L "$1" ] || pilot_die "Invalid staging directory"
stage=$(cd "$1" && pwd -P)
pilot_pair "$stage" "$2"
"$program" pilot-trust --directory --private "$stage" >/dev/null
"$program" pilot-trust --private "$plist" >/dev/null
"$program" pilot-trust --private "$stage/pilot-state" >/dev/null
if pilot_loaded; then pilot_die "Stop the loaded pilot before changing release"; fi
pilot_select "$stage" "$2"
printf '%s\n' "$plist"
