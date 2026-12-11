# Shared helpers. The callers run as a regular user.
pilot_label=org.ssd-sentinel.monitor
pilot_domain="gui/$(/usr/bin/id -u)"
pilot_die() { printf '%s\n' "$*" >&2; exit 2; }

pilot_loaded() {
    if loaded=$(/bin/launchctl print "$pilot_domain/$pilot_label" 2>&1); then return 0; fi
    case "$loaded" in
        *"Could not find service \"$pilot_label\" in domain"*)
            /bin/launchctl print "$pilot_domain" >/dev/null 2>&1 || pilot_die "Cannot inspect GUI launchd domain"
            return 1 ;;
        *) pilot_die "Cannot establish whether the pilot is loaded: $loaded" ;;
    esac
}

pilot_matches() {
    printf '%s\n' "$1" | PILOT_MATCH_PLIST="$2" PILOT_MATCH_PROGRAM="$3" /usr/bin/awk '
        BEGIN { plist=ENVIRON["PILOT_MATCH_PLIST"]; program=ENVIRON["PILOT_MATCH_PROGRAM"] }
        /^[[:space:]]*path = / { sub(/^[[:space:]]*path = /, ""); paths++; if ($0 == plist) correctPath++ }
        /^[[:space:]]*program = / { sub(/^[[:space:]]*program = /, ""); programs++; if ($0 == program) correctProgram++ }
        END { exit !(paths == 1 && programs == 1 && correctPath == 1 && correctProgram == 1) }
    '
}

pilot_release_name() {
    case "$1" in release.*) ;; *) return 1 ;; esac
    case "$1" in *[!a-zA-Z0-9.]*|*..*|release.) return 1 ;; esac
}

pilot_select() {
    pilot_release_name "$2" || pilot_die "Invalid staged release name"
    [ ! -L "$1/current" ] && { [ ! -e "$1/current" ] || [ -f "$1/current" ]; } || pilot_die "Unsafe release selection path"
    selection=$(/usr/bin/mktemp "$1/.selection.XXXXXXXX")
    printf '%s\n' "$2" > "$selection"
    /bin/mv -fh "$selection" "$1/current"
}

pilot_pair() {
    pilot_release_name "$2" || pilot_die "Invalid staged release name"
    release="$1/releases/$2"
    plist="$release/$pilot_label.plist"
    program="$release/ssd-sentinel"
    [ -d "$release" ] && [ ! -L "$release" ] && [ -f "$release/ready" ] && [ ! -L "$release/ready" ] && [ ! -L "$program" ] && [ ! -L "$plist" ] &&
        [ -x "$program" ] && [ -f "$plist" ] || pilot_die "Incomplete staged release"
    [ "$(/usr/bin/stat -f '%u:%Lp' "$release")" = "$(/usr/bin/id -u):700" ] &&
        [ "$(/usr/bin/stat -f '%u:%Lp' "$program")" = "$(/usr/bin/id -u):700" ] &&
        [ "$(/usr/bin/stat -f '%u:%Lp' "$plist")" = "$(/usr/bin/id -u):600" ] ||
        pilot_die "Unsafe staged release ownership or permissions"
    [ -f "$1/pilot-state" ] && [ ! -L "$1/pilot-state" ] || pilot_die "Missing staged pilot state binding"
    IFS= read -r bound_state < "$1/pilot-state"
    [ "$(/usr/bin/plutil -extract ProgramArguments.5 raw -o - "$plist")" = "--state" ] &&
        [ "$(/usr/bin/plutil -extract ProgramArguments.6 raw -o - "$plist")" = "$bound_state" ] ||
        pilot_die "Staged release points to a different pilot state"
    [ "$(/usr/bin/plutil -extract Program raw -o - "$plist")" = "$program" ] &&
        [ "$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$plist")" = "$program" ] &&
        [ "$(/usr/bin/plutil -extract Label raw -o - "$plist")" = "$pilot_label" ] ||
        pilot_die "Staged plist does not match the release executable"
}

pilot_bootout() { /bin/launchctl bootout "$pilot_domain/$pilot_label"; }

pilot_unload_matching() {
    pilot_matches "$1" "$2" "$3" || pilot_die "Loaded pilot belongs to a different release or cannot be identified"
    pilot_bootout
}
