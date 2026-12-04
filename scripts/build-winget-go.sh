#!/bin/bash
# Builds the winget-go helper as a universal macOS binary into
# build/helpers/winget-go, from the commit named in Config/winget-go.ref.
# The Xcode build copies it into the app (Contents/Helpers/winget-go) when
# it exists; without it the app works, minus the winget source.
# Needs Go (brew install go).
set -euo pipefail
cd "$(dirname "$0")/.."
ref="$(tr -d '[:space:]' < Config/winget-go.ref)"
src="build/winget-go-src"
out="build/helpers"
mkdir -p "$out"
if [[ ! -d "$src/.git" ]]; then
  git clone --quiet https://github.com/badamsz/winget-go "$src"
fi
git -C "$src" fetch --quiet origin "$ref" 2>/dev/null || git -C "$src" fetch --quiet origin
git -C "$src" checkout --quiet "$ref"
for arch in arm64 amd64; do
  (cd "$src" && CGO_ENABLED=0 GOOS=darwin GOARCH="$arch" go build -trimpath -ldflags "-s -w" -o "../helpers/winget-go-$arch" ./cmd/winget-go)
done
lipo -create -output "$out/winget-go" "$out/winget-go-arm64" "$out/winget-go-amd64"
rm -f "$out/winget-go-arm64" "$out/winget-go-amd64"
echo "Built $out/winget-go from winget-go $ref"
