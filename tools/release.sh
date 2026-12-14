#!/bin/bash
# Build, tag and publish a GitHub release from a clean main checkout on Apple silicon.
set -euo pipefail
[[ $# == 1 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-alpha\.[0-9]+)?$ && $EUID != 0 ]] ||
    { echo "Usage as a regular user: bash tools/release.sh X.Y.Z[-alpha.N]" >&2; exit 2; }
version=$1
tag="v$version"
repo=glnarayanan/writewake
cd "$(dirname "$0")/.."
die() { echo "$*" >&2; exit 1; }

command -v gh >/dev/null || die "Install the GitHub CLI (gh) and sign in."
[[ -z $(git status --porcelain) ]] || die "Commit or stash local changes first."
[[ $(git rev-parse --abbrev-ref HEAD) == main ]] || die "Release from main."
git fetch -q origin main --tags
[[ $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] || die "Local main differs from origin/main."
! git rev-parse -q --verify "refs/tags/$tag" >/dev/null || die "Tag $tag already exists."

notes=$(mktemp)
log=$(mktemp)
trap 'rm -f "$notes" "$log"' EXIT
awk -v h="## $version" '$0==h || index($0, h" ")==1 {on=1; next} on && /^## /{exit} on' CHANGELOG.md > "$notes"
grep -q '[^[:space:]]' "$notes" || die "Add a '## $version' section to CHANGELOG.md."

bash tools/package-local.sh "$version" | tee "$log"
output=$(sed -n 's/^Output: //p' "$log")
archive="writewake-$version-macos-arm64.zip"
(cd "$output" && shasum -a 256 -c SHA256SUMS)
bash tools/test-cli.sh "$output/extracted/writewake"

echo
echo "Ready to tag $tag at $(git rev-parse --short HEAD) and publish:"
echo "  $output/$archive"
echo "  $output/SHA256SUMS"
echo "  tools/install.sh"
read -r -p "Type $version to publish: " answer
[[ $answer == "$version" ]] || die "Not published."

prerelease=()
[[ $version == *-alpha.* ]] && prerelease=(--prerelease)
git tag -a "$tag" -m "Writewake $version"
git push origin "$tag"
gh release create "$tag" --repo "$repo" --verify-tag --title "Writewake $version" \
    --notes-file "$notes" ${prerelease[@]+"${prerelease[@]}"} \
    "$output/$archive" "$output/SHA256SUMS" tools/install.sh
echo
echo "Homebrew formula values:"
echo "  url \"https://github.com/$repo/releases/download/$tag/$archive\""
echo "  sha256 \"$(cut -d ' ' -f 1 "$output/SHA256SUMS")\""
