#!/usr/bin/env bash
# Prints the GitHub release notes for a version: its CHANGELOG.md section,
# then the download links and how the build was signed.
#
#   scripts/ci/release-notes.sh <version> <tag> <notarized: true|false> [repo]
#
# Exits 3 (after printing the download block) when CHANGELOG.md has no
# section for the version, so the caller can warn or add generated notes.
set -euo pipefail

version="$1"
tag="$2"
notarized="$3"
repo="${4:-badamsz/Mac-Update-Manager}"
changelog="${CHANGELOG:-CHANGELOG.md}"

# The lines between "## [<version>]" and the next "## [" heading or the
# link references at the end, with the section's own heading dropped.
section="$(awk -v v="$version" '
  /^## \[/ { if (found) exit; if (index($0, "## [" v "]") == 1) { found = 1; next } }
  /^\[[^]]+\]: / { if (found) exit }
  found { print }
' "$changelog" 2>/dev/null || true)"
# Trim leading and trailing blank lines.
section="$(printf '%s\n' "$section" | sed -e '/./,$!d' | sed -e ':a' -e '/^\n*$/{$d;N;ba' -e '}')"

base="https://github.com/$repo/releases/download/$tag"
if [[ -n "$section" ]]; then
  printf '%s\n\n' "$section"
fi
cat <<EOF
### Download and install

- [Download the disk image]($base/MacUpdateManager-$version.dmg), open it, and drag **Mac Update Manager** to Applications.
- Or [download the ZIP]($base/MacUpdateManager-$version.zip).
EOF
if [[ "$notarized" == true ]]; then
  echo "- The app is signed with Developer ID and notarized by Apple. [SHA-256 checksums]($base/SHA256SUMS.txt) are also available."
else
  echo "- **This build is not notarized.** macOS will block the first launch: open it once, then go to System Settings › Privacy & Security and click **Open Anyway**. [SHA-256 checksums]($base/SHA256SUMS.txt) are also available."
fi

[[ -n "$section" ]] || exit 3
