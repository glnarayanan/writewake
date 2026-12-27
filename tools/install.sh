#!/bin/bash
# Install or remove the writewake CLI for the current user. No sudo, no service, no history changes.
#   curl -fsSL https://github.com/glnarayanan/writewake/releases/latest/download/install.sh | bash
#   ... | bash -s -- --uninstall
# Env: WRITEWAKE_VERSION=X.Y.Z pins a release. WRITEWAKE_INSTALL_DIR overrides ~/.local/bin.
set -euo pipefail

main() {
    local repo=glnarayanan/writewake
    local dir=${WRITEWAKE_INSTALL_DIR:-$HOME/.local/bin}
    local target="$dir/writewake"
    die() { echo "writewake install: $*" >&2; exit 1; }

    [[ $EUID != 0 ]] || die "run as your regular user, not root."
    case ${1:-} in
        "") ;;
        --uninstall) uninstall "$target"; return ;;
        *) die "unknown option $1. Use --uninstall or no option." ;;
    esac

    [[ $(uname -s) == Darwin ]] || die "writewake runs on macOS only."
    # uname -m says x86_64 under Rosetta, so ask the hardware.
    [[ $(sysctl -n hw.optional.arm64 2>/dev/null) == 1 ]] || die "writewake needs an Apple silicon Mac."
    local major
    major=$(sw_vers -productVersion | cut -d . -f 1)
    (( major >= 15 )) || die "writewake needs macOS 15 or later."

    local version=${WRITEWAKE_VERSION:-}
    if [[ -z $version ]]; then
        local url
        url=$(curl -fsSLI --proto '=https' --proto-redir '=https' -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") ||
            die "could not reach GitHub."
        version=${url##*/tag/v}
    fi
    [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-alpha\.[0-9]+)?$ ]] || die "no usable release found (got '$version')."

    local archive="writewake-$version-macos-arm64.zip"
    local base="https://github.com/$repo/releases/download/v$version"
    work=$(mktemp -d)  # global, so the EXIT trap still sees it after main returns
    trap 'rm -rf "$work"' EXIT
    echo "Downloading writewake $version"
    curl -fsSL --proto '=https' --proto-redir '=https' -o "$work/$archive" "$base/$archive" || die "download failed."
    curl -fsSL --proto '=https' --proto-redir '=https' -o "$work/SHA256SUMS" "$base/SHA256SUMS" || die "checksum download failed."
    grep -Eq "^[0-9a-f]{64}  $archive\$" "$work/SHA256SUMS" || die "SHA256SUMS does not list $archive."
    (cd "$work" && shasum -a 256 -c SHA256SUMS >/dev/null) || die "SHA-256 mismatch. Nothing installed."

    mkdir "$work/x"
    unzip -q "$work/$archive" -d "$work/x"
    (cd "$work/x" && shasum -a 256 -c SHA256SUMS >/dev/null) || die "archive contents fail their checksums."
    codesign --verify --strict "$work/x/writewake" 2>/dev/null || die "signature check failed."
    local reported
    reported=$("$work/x/writewake" --version) && [[ $reported == "writewake $version" ]] || die "version check failed."

    mkdir -p "$dir"
    [[ -O $dir && -z $(find "$dir" -maxdepth 0 \( -perm -020 -o -perm -002 \)) ]] ||
        die "$dir must belong to you and not be writable by others."
    [[ ! -L $target ]] || die "$target is a symlink, perhaps from Homebrew. Use brew upgrade instead."
    [[ ! -e $target || ( -f $target && -O $target ) ]] || die "$target must be a regular file owned by you."
    # Keep the prior inode until the replacement passes its probe at the installed path.
    stage=$(mktemp -d "$dir/.writewake.XXXXXXXX")
    trap 'rm -rf "$work" "$stage"' EXIT
    install -m 755 "$work/x/writewake" "$stage/candidate"
    (
        cd "$stage"
        if [[ -f ../writewake ]]; then ln ../writewake previous; fi
        ln candidate new
        mv -f new ../writewake
    )
    if ! reported=$("$target" --version) || [[ $reported != "writewake $version" ]]; then
        if [[ $target -ef $stage/candidate ]]; then
            if [[ -f $stage/previous ]]; then
                if ! (cd "$stage" && mv -f previous ../writewake); then
                    trap 'rm -rf "$work"' EXIT
                    die "rollback failed. Recover the prior binary from $stage/previous."
                fi
            else
                rm -f "$target"
            fi
        fi
        die "installed version check failed."
    fi
    echo "Installed writewake $version at $target"

    case ":$PATH:" in *":$dir:"*) ;; *) echo "Add $dir to PATH, for example: echo 'export PATH=\"$dir:\$PATH\"' >> ~/.zshrc" ;; esac
    command -v smartctl >/dev/null || echo "For SSD health counters, install smartmontools (brew install smartmontools)."
    echo "Next: writewake doctor"
}

uninstall() {
    local target=$1 reported
    if [[ ! -e $target && ! -L $target ]]; then echo "Nothing to remove at $target"; return; fi
    [[ -f $target && ! -L $target && -O $target ]] || { echo "writewake install: $target was not installed by this script. Left in place." >&2; exit 1; }
    reported=$("$target" --version 2>/dev/null) && [[ $reported == "writewake "* ]] ||
        { echo "writewake install: $target is not writewake. Left in place." >&2; exit 1; }
    rm -f "$target"
    echo "Removed $target. History in ~/Library/Application Support/writewake was kept."
}

main "$@"
