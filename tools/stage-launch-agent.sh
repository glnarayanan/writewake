#!/bin/sh
set -eu
umask 077
. "$(dirname "$0")/pilot-launch-agent.sh"

[ "$#" -eq 4 ] && [ "$(/usr/bin/id -u)" -ne 0 ] ||
    pilot_die "Usage: $0 /absolute/ssd-sentinel /approved/absolute/smartctl /fresh/pilot-state /private/stage"
case "$1" in /*) ;; *) pilot_die "The release executable must be an absolute path" ;; esac
[ -x "$1" ] && [ -f "$1" ] || pilot_die "Missing reviewed release executable"
input_binary=$1
[ ! -L "$input_binary" ] || pilot_die "The reviewed release path may not be a symlink"
/usr/bin/codesign --verify "$input_binary" || pilot_die "Release executable signature verification failed"
"$input_binary" pilot-trust --executable "$input_binary" >/dev/null
case "$4" in /*) ;; *) pilot_die "Staging requires an absolute directory" ;; esac
[ ! -L "$4" ] || pilot_die "The stage must not be a symlink"
parent=$(/usr/bin/dirname "$4")
"$input_binary" pilot-trust --directory "$parent" >/dev/null
/bin/mkdir -p "$4"
stage=$("$input_binary" pilot-trust --directory --private "$4")
provider=$("$input_binary" pilot-trust --smartctl --resolve "$2")
if pilot_loaded; then pilot_die "Stop the loaded pilot before staging"; fi
state=$("$input_binary" pilot-prepare --state "$3")
if [ ! -e "$stage/pilot-state" ] && [ ! -L "$stage/pilot-state" ]; then
    (set -C; printf '%s\n' "$state" > "$stage/pilot-state") || pilot_die "Could not bind the pilot stage"
fi
"$input_binary" pilot-trust --private "$stage/pilot-state" >/dev/null
IFS= read -r bound_state < "$stage/pilot-state"
[ "$bound_state" = "$state" ] || pilot_die "Stage is already bound to a different pilot state"
/bin/mkdir -p "$stage/releases"
"$input_binary" pilot-trust --directory --private "$stage/releases" >/dev/null
draft=$(/usr/bin/mktemp -d "$stage/releases/release.XXXXXXXX")
program="$draft/ssd-sentinel"
plist="$draft/$pilot_label.plist"
# Unpublished directories are harmless even if interrupted. Publish only a complete pair.
/usr/bin/install -m 700 "$input_binary" "$program"
"$program" pilot-trust --private --executable "$program" >/dev/null
/usr/bin/plutil -create xml1 "$plist"
/usr/bin/plutil -insert Label -string "$pilot_label" "$plist"
/usr/bin/plutil -insert Program -string "$program" "$plist"
/usr/bin/plutil -insert ProgramArguments -json '[]' "$plist"
index=0
for argument in "$program" watch --quiet --pilot --launchd --state "$state" --smartctl "$provider" --interval 30 --smart-interval 300 --budget-mb 100; do
    /usr/bin/plutil -insert "ProgramArguments.$index" -string "$argument" "$plist"
    index=$((index+1))
done
/usr/bin/plutil -insert RunAtLoad -bool YES "$plist"
/usr/bin/plutil -insert KeepAlive -json '{"SuccessfulExit":false}' "$plist"
/usr/bin/plutil -insert ThrottleInterval -integer 60 "$plist"
/usr/bin/plutil -insert ProcessType -string Background "$plist"
/bin/chmod 600 "$plist"
"$program" pilot-trust --private "$plist" >/dev/null
/usr/bin/plutil -lint "$plist"
printf "%s\n" complete > "$draft/ready"
pilot_pair "$stage" "${draft##*/}"
pilot_select "$stage" "${draft##*/}"
printf 'Staged %s\n' "$plist"
