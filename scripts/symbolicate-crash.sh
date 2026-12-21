#!/usr/bin/env bash
# Names the functions of a crash report OpenArch sent as a GitHub issue
# (App/Sources/OpenArch/Model/CrashReports.swift).
#
# The engine's framework ships stripped, so a report gives a frame in it as
# its offset ("Chromium Framework +0x44ddc60") and the framework's UUID
# ("UUID Chromium Framework 4C4C4404-…"). The engine's release keeps the
# unstripped framework (openarch-engine-<version>-macos-arm64-symbols.zip,
# scripts/chromium-engine-ci.sh); this script downloads the one whose UUID
# is the report's and looks each offset up in it with atos.
#
#   scripts/symbolicate-crash.sh 80              the issue #80
#   scripts/symbolicate-crash.sh report.txt      a report in a file
#   pbpaste | scripts/symbolicate-crash.sh -     a report on stdin
#
# The release is the engine of the app's commit in the report's first line
# ("Nightly 262, 3cbe992"), else ENGINE_TAG, else each engine release of
# the report's Chromium version in turn. SYMBOLS_BINARY looks offsets up in
# that file instead of a release's. Downloads are kept in
# ~/Library/Caches/OpenArch/symbols.
# Written for bash 3.2.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_SLUG="${ENGINE_REPO:-dpfaffenbauer/OpenArch}"
CACHE="$HOME/Library/Caches/OpenArch/symbols"
FRAMEWORK="Chromium Framework"

usage() {
  echo "usage: $0 <issue number>|<file>|-" >&2
  exit 2
}

[[ $# == 1 ]] || usage
case "$1" in
  -) report="$(cat)" ;;
  *[!0-9]*) report="$(cat "$1")" ;;
  *) report="$(gh issue view "$1" -R "$REPO_SLUG" --json body --jq .body)" ;;
esac
report="$(printf '%s\n' "$report" | tr -d '\r')"

version="$(printf '%s\n' "$report" | sed -n 's/^Chromium \([0-9][0-9.]*\)$/\1/p' | head -1)"
commit="$(printf '%s\n' "$report" | sed -n 's/^OpenArch .*(.*, \([0-9a-f]\{7,40\}\)).*/\1/p' | head -1)"
uuids="$(printf '%s\n' "$report" | sed -n "s/^UUID $FRAMEWORK \([0-9A-Fa-f-]\{36\}\)$/\1/p" | tr a-f A-F | sort -u)"

if ! printf '%s\n' "$report" | grep -q "^$FRAMEWORK +0x[0-9a-f]*$"; then
  if printf '%s\n' "$report" | grep -q "^$FRAMEWORK ChromeMain$"; then
    echo "This report is from before OpenArch gave offsets: each frame in the framework says only ChromeMain," >&2
    echo "the exported function macOS found before it. It cannot be symbolicated." >&2
  else
    echo "The report has no frames in the $FRAMEWORK to look up." >&2
  fi
  exit 1
fi
[[ -n "$version" ]] || { echo "The report names no Chromium version." >&2; exit 1; }
if [[ "$(printf '%s\n' "$uuids" | grep -c .)" -gt 1 ]]; then
  echo "The report is from more than one framework ($(echo $uuids)); the first is looked up." >&2
fi
uuid="$(printf '%s\n' "$uuids" | head -1)"

uuid_of() {
  dwarfdump --uuid "$1" 2> /dev/null | awk 'NR == 1 { print $2 }'
}

# The engine release of a commit: fetch-chromium-engine.sh's key, computed
# from the commit's files instead of the working tree's.
tag_of_commit() {
  local commit="$1" paths key
  git -C "$ROOT" cat-file -e "$commit^{commit}" 2> /dev/null ||
    git -C "$ROOT" fetch -q origin "$commit" 2> /dev/null || return 1
  paths="$(sed -n '/^KEY_PATHS="/,/"$/p' <(git -C "$ROOT" show "$commit:scripts/fetch-chromium-engine.sh") |
    tr -d '"' | sed 's/^KEY_PATHS=//')"
  [[ -n "$paths" ]] || return 1
  key="$(git -C "$ROOT" ls-tree -r "$commit" -- $paths |
    awk -F'\t' '$1 !~ /^120000/ { print $2 }' | grep -v '/\.DS_Store$' | LC_ALL=C sort |
    while read -r file; do
      printf '%s  %s\n' "$(git -C "$ROOT" show "$commit:$file" | shasum -a 256 | cut -d' ' -f1)" "$file"
    done | shasum -a 256 | cut -c1-12)"
  echo "engine-$version-$key"
}

# Downloads the symbols of release $1 into the cache; prints the binary.
symbols_of() {
  local tag="$1" name dir
  name="openarch-engine-$version-macos-arm64-symbols.zip"
  dir="$CACHE/$tag"
  if [[ ! -f "$dir/$FRAMEWORK" ]]; then
    mkdir -p "$dir"
    gh release download "$tag" -R "$REPO_SLUG" -p "$name" -p "$name.sha256" -D "$dir" --clobber 2> /dev/null ||
      { rm -rf "$dir"; return 1; }
    (cd "$dir" && shasum -a 256 -c "$name.sha256" > /dev/null) || { rm -rf "$dir"; return 1; }
    ditto -x -k "$dir/$name" "$dir"
    rm -f "$dir/$name"
  fi
  echo "$dir/$FRAMEWORK"
}

binary="${SYMBOLS_BINARY:-}"
if [[ -z "$binary" ]]; then
  tags=""
  if [[ -n "${ENGINE_TAG:-}" ]]; then
    tags="$ENGINE_TAG"
  elif [[ -n "$commit" ]] && tag="$(tag_of_commit "$commit")"; then
    tags="$tag"
  fi
  if [[ -z "$tags" ]] || ! symbols_of "$tags" > /dev/null; then
    [[ -z "$tags" ]] || echo "No symbols in $tags; trying the other engines of Chromium $version." >&2
    tags="$(gh release list -R "$REPO_SLUG" --limit 200 --json tagName,createdAt \
      --jq "sort_by(.createdAt) | reverse | .[].tagName | select(startswith(\"engine-$version-\"))")"
  fi
  for tag in $tags; do
    candidate="$(symbols_of "$tag")" || continue
    if [[ -z "$uuid" || "$(uuid_of "$candidate")" == "$uuid" ]]; then
      binary="$candidate"
      echo "Symbols: $tag" >&2
      break
    fi
  done
  [[ -n "$binary" ]] || { echo "No engine release of Chromium $version has symbols for the framework ${uuid:-of this report}." >&2; exit 1; }
fi
if [[ -n "$uuid" && "$(uuid_of "$binary")" != "$uuid" ]]; then
  echo "$binary is $(uuid_of "$binary"), the report's framework $uuid: the names would be wrong." >&2
  exit 1
fi

# The framework's offsets are from its __TEXT segment's address.
text="$(otool -l "$binary" | awk '/segname __TEXT$/ { found = 1 } found && $1 == "vmaddr" { print $2; exit }')"
text="${text:-0x0}"

# The report, with each frame in the framework followed by its function.
printf '%s\n' "$report" | while IFS= read -r line; do
  case "$line" in
    "$FRAMEWORK +0x"*)
      offset="${line#"$FRAMEWORK +"}"
      address="$(printf '0x%x' $(( text + offset )))"
      name="$(atos -arch arm64 -o "$binary" -l "$text" "$address" 2> /dev/null || true)"
      if [[ -z "$name" || "$name" == "$address" ]]; then name="?"; fi
      printf '%s  %s\n' "$line" "$name"
      ;;
    *) printf '%s\n' "$line" ;;
  esac
done
