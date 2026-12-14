#!/bin/bash
# Build, tag and publish a GitHub release from a clean main checkout on Apple silicon,
# then point the Homebrew tap formula at it.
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
git pull -q --ff-only origin main || die "Could not fast-forward main. Reconcile local commits first."
git fetch -q origin --tags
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
url="https://github.com/$repo/releases/download/$tag/$archive"
sha=$(cut -d ' ' -f 1 "$output/SHA256SUMS")
formula=$(mktemp)
trap 'rm -f "$notes" "$log" "$formula"' EXIT
tap=glnarayanan/homebrew-harbor
path=Formula/writewake.rb
bump_formula() {
    local blob
    blob=$(gh api "repos/$tap/contents/$path" --jq .sha) &&
    gh api -H "Accept: application/vnd.github.raw" "repos/$tap/contents/$path" |
        sed -E -e "s|^  url \".*\"$|  url \"$url\"|" -e "s|^  sha256 \".*\"$|  sha256 \"$sha\"|" > "$formula" &&
    grep -qxF "  url \"$url\"" "$formula" && grep -qxF "  sha256 \"$sha\"" "$formula" &&
    gh api -X PUT "repos/$tap/contents/$path" -f message="writewake $version" \
        -f content="$(base64 < "$formula" | tr -d '\n')" -f sha="$blob" --jq .commit.html_url
}
echo
if bump_formula; then
    echo "Updated $tap to $version."
else
    echo "Formula update failed. Set these in $tap/$path by hand:" >&2
    echo "  url \"$url\"" >&2
    echo "  sha256 \"$sha\"" >&2
    exit 1
fi
