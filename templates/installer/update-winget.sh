#!/usr/bin/env bash
# update-winget.sh -- generate the three winget manifests for one release.
#
# Reads the placeholder winget manifests copied by customize.sh, fills
# PackageVersion, ReleaseDate, the x64/arm64 InstallerUrl values and the
# InstallerSha256 hashes computed from the built Setup.exe files, and writes
# them as winget/v<X.Y.Z>/<PackageIdentifier>*.yaml.
#
# Usage:
#   installer/update-winget.sh --tag v<X.Y.Z> --dist dist
#   installer/update-winget.sh --tag v<X.Y.Z> \
#       --setup-x64 path/to/x64-Setup.exe \
#       --setup-arm64 path/to/arm64-Setup.exe
#
# Options:
#   --tag TAG              Release tag (required), e.g. v1.2.3.
#   --dist DIR             Directory holding *-x64-Setup.exe and
#                          *-arm64-Setup.exe.
#   --setup-x64 PATH       Built x64 Setup.exe (with --setup-arm64).
#   --setup-arm64 PATH     Built arm64 Setup.exe (with --setup-x64).
#   --date YYYY-MM-DD      ReleaseDate. Default: today in UTC.
#   --source DIR           Placeholder manifests directory.
#                          Default: ../winget beside this script.
#   --out DIR              Output directory. Default: ../winget/v<X.Y.Z>.
#
# Requires: bash, awk, sed and a SHA256 tool (sha256sum, shasum or openssl).

set -euo pipefail

usage() {
  sed -n '2,26p' "$0" | sed -e 's/^# \{0,1\}//'
}

TAG=""
DIST=""
SETUP_X64=""
SETUP_ARM64=""
DATE=""
OUT=""
SOURCE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag) TAG="$2"; shift 2 ;;
    --dist) DIST="$2"; shift 2 ;;
    --setup-x64) SETUP_X64="$2"; shift 2 ;;
    --setup-arm64) SETUP_ARM64="$2"; shift 2 ;;
    --date) DATE="$2"; shift 2 ;;
    --source) SOURCE="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown flag: $1" >&2; usage >&2; exit 2 ;;
  esac
done

die() { echo "update-winget.sh: $*" >&2; exit 1; }

[[ -n "$TAG" ]] || die "--tag is required"
version="${TAG#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.+-][0-9A-Za-z.-]+)?$ ]] \
  || die "tag '$TAG' does not yield a PackageVersion (got '$version')"

if [[ -z "$DATE" ]]; then
  DATE="$(date -u +%Y-%m-%d)"
fi
[[ "$DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] \
  || die "date '$DATE' is not YYYY-MM-DD"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
parent_dir="$(cd "$script_dir/.." && pwd)"

[[ -n "$SOURCE" ]] || SOURCE="$parent_dir/winget"
[[ -n "$OUT" ]] || OUT="$parent_dir/winget/v$version"

installer_src="$SOURCE/installer.yaml"
locale_src="$SOURCE/locale.en-US.yaml"
version_src="$SOURCE/version.yaml"
for f in "$installer_src" "$locale_src" "$version_src"; do
  [[ -f "$f" ]] || die "missing source manifest: $f"
done

if [[ -z "$SETUP_X64" || -z "$SETUP_ARM64" ]]; then
  [[ -n "$DIST" ]] || die "provide --dist DIR or both --setup-x64 and --setup-arm64"
  [[ -d "$DIST" ]] || die "--dist '$DIST' is not a directory"
  shopt -s nullglob
  x64_matches=("$DIST"/*-x64-Setup.exe)
  arm64_matches=("$DIST"/*-arm64-Setup.exe)
  shopt -u nullglob
  if [[ -z "$SETUP_X64" ]]; then
    (( ${#x64_matches[@]} == 1 )) \
      || die "expected one *-x64-Setup.exe in '$DIST', found ${#x64_matches[@]}"
    SETUP_X64="${x64_matches[0]}"
  fi
  if [[ -z "$SETUP_ARM64" ]]; then
    (( ${#arm64_matches[@]} == 1 )) \
      || die "expected one *-arm64-Setup.exe in '$DIST', found ${#arm64_matches[@]}"
    SETUP_ARM64="${arm64_matches[0]}"
  fi
fi
[[ -f "$SETUP_X64" ]] || die "x64 Setup.exe not found: $SETUP_X64"
[[ -f "$SETUP_ARM64" ]] || die "arm64 Setup.exe not found: $SETUP_ARM64"

x64_base="$(basename "$SETUP_X64")"
arm64_base="$(basename "$SETUP_ARM64")"
x64_suffix="-$version-x64-Setup.exe"
(( ${#x64_suffix} < ${#x64_base} )) || die "unexpected x64 Setup.exe name: $x64_base"
[[ "$x64_base" == *"$x64_suffix" ]] \
  || die "x64 Setup.exe '$x64_base' does not end in $x64_suffix"
asset_name="${x64_base%$x64_suffix}"
[[ "$arm64_base" == "$asset_name-$version-arm64-Setup.exe" ]] \
  || die "arm64 Setup.exe '$arm64_base' does not match '$asset_name-$version-arm64-Setup.exe'"

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 "$1" | awk '{print $NF}'
  else
    die "no sha256sum, shasum or openssl found in PATH"
  fi
}

sha_x64="$(sha256_file "$SETUP_X64" | tr '[:lower:]' '[:upper:]')"
sha_arm64="$(sha256_file "$SETUP_ARM64" | tr '[:lower:]' '[:upper:]')"

pkg_id="$(sed -n 's/^PackageIdentifier:[[:space:]]*//p' "$version_src" | head -n1 | tr -d '\r' | sed -E 's/[[:space:]]+$//')"
[[ -n "$pkg_id" ]] || die "no PackageIdentifier in $version_src"
[[ "$pkg_id" != *"/"* && "$pkg_id" != *"@@"* ]] \
  || die "invalid PackageIdentifier '$pkg_id'"

pkg_url="$(sed -n 's/^PackageUrl:[[:space:]]*//p' "$locale_src" | head -n1 | tr -d '\r' | sed -E 's/[[:space:]]+$//')"
[[ "$pkg_url" =~ ^https://github\.com/[^/]+/[^/]+/?$ ]] \
  || die "PackageUrl '$pkg_url' is not https://github.com/<owner>/<repo>"
github_slug="${pkg_url#https://github.com/}"
github_slug="${github_slug%/}"

url_arm64="https://github.com/$github_slug/releases/download/$TAG/$asset_name-$version-arm64-Setup.exe"
url_x64="https://github.com/$github_slug/releases/download/$TAG/$asset_name-$version-x64-Setup.exe"

mkdir -p "$OUT"
out_installer="$OUT/$pkg_id.installer.yaml"
out_locale="$OUT/$pkg_id.locale.en-US.yaml"
out_version="$OUT/$pkg_id.yaml"

replace_version() {
  local src="$1" dst="$2"
  awk -v ver="$version" '
    /^PackageVersion:/ { print "PackageVersion: " ver; found=1; next }
    { print }
    END { if (!found) exit 1 }
  ' "$src" > "$dst"
}

tmp_installer="$(mktemp "$OUT/.installer.XXXXXX")"
awk \
  -v ver="$version" \
  -v date="$DATE" \
  -v arm_url="$url_arm64" \
  -v x64_url="$url_x64" \
  -v arm_sha="$sha_arm64" \
  -v x64_sha="$sha_x64" '
  /^PackageVersion:/ { print "PackageVersion: " ver; next }
  /^ReleaseDate:/ { print "ReleaseDate: " date; next }
  /- Architecture:[[:space:]]*arm64/ { arch="arm64" }
  /- Architecture:[[:space:]]*x64/ { arch="x64" }
  /^[[:space:]]*InstallerUrl:/ {
    match($0, /^[[:space:]]*/)
    ind = substr($0, 1, RLENGTH)
    if (arch == "arm64") print ind "InstallerUrl: " arm_url
    else if (arch == "x64") print ind "InstallerUrl: " x64_url
    else print
    next
  }
  /^[[:space:]]*InstallerSha256:/ {
    match($0, /^[[:space:]]*/)
    ind = substr($0, 1, RLENGTH)
    if (arch == "arm64") print ind "InstallerSha256: " arm_sha
    else if (arch == "x64") print ind "InstallerSha256: " x64_sha
    else print
    next
  }
  { print }
' "$installer_src" > "$tmp_installer"
mv "$tmp_installer" "$out_installer"

replace_version "$locale_src" "$out_locale"
replace_version "$version_src" "$out_version"

grep -qF "InstallerUrl: $url_arm64" "$out_installer" \
  || die "arm64 InstallerUrl was not written to $out_installer"
grep -qF "InstallerUrl: $url_x64" "$out_installer" \
  || die "x64 InstallerUrl was not written to $out_installer"
grep -qF "InstallerSha256: $sha_arm64" "$out_installer" \
  || die "arm64 InstallerSha256 was not written to $out_installer"
grep -qF "InstallerSha256: $sha_x64" "$out_installer" \
  || die "x64 InstallerSha256 was not written to $out_installer"
if grep -qF '@@WINGET_' "$out_installer" "$out_locale" "$out_version"; then
  die "an unresolved @@WINGET_* placeholder remains in $OUT"
fi

echo "winget manifests for $TAG -> $OUT"
echo "  PackageVersion: $version"
echo "  ReleaseDate:    $DATE"
echo "  arm64 sha256:   $sha_arm64"
echo "  x64 sha256:     $sha_x64"
