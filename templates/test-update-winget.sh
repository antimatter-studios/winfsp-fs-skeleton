#!/usr/bin/env bash
# test-update-winget.sh -- installer/update-winget.sh generates all three
# winget manifests for a release tag from the built Setup.exe files.
#
# Runs customize.sh into a throwaway consumer, builds fake x64 and arm64
# Setup.exe files, runs the helper against them, and checks the layout,
# the release values, the URLs and the SHA256 hashes. When winget is on
# PATH it also runs winget validate; otherwise it parses the YAML itself.
#
# Usage: templates/test-update-winget.sh   (from anywhere; exits non-zero on failure)

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    openssl dgst -sha256 "$1" | awk '{print $NF}'
  fi
}

repo="antimatter-studios/zfs-win-driver"
name="zfs-win-driver"
publisher_id="AcmeCorp"
version="1.4.2"
tag="v$version"
date="2026-12-21"
winget_id="$publisher_id.$name"

consumer="$work/consumer"
mkdir -p "$consumer"
if bash "$HERE/customize.sh" \
    --target "$consumer" \
    --name "$name" \
    --fs-name zfs \
    --service-name ZettaWatcher \
    --launcher-class zfs-mount \
    --file-extension vhd \
    --publisher-id "$publisher_id" \
    --publisher-name "Acme Corp" \
    --manufacturer "Test Maker" \
    --winfsp-version 9.8.7 \
    --winfsp-sha256 0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa \
    --github-repo "$repo" \
    --upgrade-code-msi 11111111-1111-1111-1111-111111111111 \
    --upgrade-code-bundle 22222222-2222-2222-2222-222222222222 \
    >"$work/customize.log" 2>&1; then
  ok "customize.sh exits 0"
else
  fail "customize.sh exits non-zero:"
  cat "$work/customize.log"
fi

dist="$consumer/dist"
mkdir -p "$dist"
x64_exe="$dist/$name-$version-x64-Setup.exe"
arm64_exe="$dist/$name-$version-arm64-Setup.exe"
printf 'fake x64 Setup.exe payload\n' >"$x64_exe"
printf 'fake arm64 Setup.exe payload\n' >"$arm64_exe"
want_x64="$(sha256_file "$x64_exe" | tr '[:lower:]' '[:upper:]')"
want_arm64="$(sha256_file "$arm64_exe" | tr '[:lower:]' '[:upper:]')"

helper="$consumer/installer/update-winget.sh"
if [[ -f "$helper" ]]; then
  ok "customize.sh copies installer/update-winget.sh"
else
  fail "installer/update-winget.sh is missing from the customized consumer"
fi

check_manifest_dir() {
  local out="$1" label="$2"
  local f
  for suffix in installer.yaml locale.en-US.yaml yaml; do
    f="$out/$winget_id.$suffix"
    if [[ -f "$f" ]]; then
      ok "$label: $winget_id.$suffix is under winget/v$version/"
    else
      fail "$label: $winget_id.$suffix is missing from $out"
    fi
  done
  [[ -d "$out" ]] || return 0

  local left
  left="$(grep -rn -E '0\.1\.0|2026-05-08|v0\.1\.0|5CDA072B13625F877BA8866052DFC46E7C4F348958E3164D3E45E7047311F8AA|BEBC7A8782B645008DB44AEFB972B715BE6E25F077B158D144836D0A32B1BC1A|@@WINGET_' "$out" 2>/dev/null || true)"
  if [[ -z "$left" ]]; then
    ok "$label: no reference release value or placeholder is left"
  else
    fail "$label: reference release value or placeholder is left:"
    printf '%s\n' "$left"
  fi

  for f in "$out/$winget_id.yaml" "$out/$winget_id.locale.en-US.yaml" "$out/$winget_id.installer.yaml"; do
    [[ -f "$f" ]] || continue
    if grep -qx "PackageVersion: $version" "$f"; then
      ok "$label: $(basename "$f") has PackageVersion $version"
    else
      fail "$label: $(basename "$f") lacks PackageVersion $version"
    fi
  done

  local inst="$out/$winget_id.installer.yaml"
  if [[ -f "$inst" ]]; then
    if grep -qx "ReleaseDate: $date" "$inst"; then
      ok "$label: installer.yaml has ReleaseDate $date"
    else
      fail "$label: installer.yaml lacks ReleaseDate $date"
    fi
    local want_arm_url want_x64_url
    want_arm_url="https://github.com/$repo/releases/download/$tag/$name-$version-arm64-Setup.exe"
    want_x64_url="https://github.com/$repo/releases/download/$tag/$name-$version-x64-Setup.exe"
    if grep -qF "InstallerUrl: $want_arm_url" "$inst"; then
      ok "$label: arm64 InstallerUrl points at $tag"
    else
      fail "$label: arm64 InstallerUrl is not $want_arm_url"
    fi
    if grep -qF "InstallerUrl: $want_x64_url" "$inst"; then
      ok "$label: x64 InstallerUrl points at $tag"
    else
      fail "$label: x64 InstallerUrl is not $want_x64_url"
    fi

    local got_arm got_x64
    got_arm="$(awk '/- Architecture:[[:space:]]*arm64/{arch="arm64"} /InstallerSha256:/ && arch=="arm64"{print $2; exit}' "$inst" | tr '[:lower:]' '[:upper:]')"
    got_x64="$(awk '/- Architecture:[[:space:]]*x64/{arch="x64"} /InstallerSha256:/ && arch=="x64"{print $2; exit}' "$inst" | tr '[:lower:]' '[:upper:]')"
    if [[ "$got_arm" == "$want_arm64" ]]; then
      ok "$label: arm64 InstallerSha256 equals the built arm64 Setup.exe hash"
    else
      fail "$label: arm64 InstallerSha256 is '$got_arm', want '$want_arm64'"
    fi
    if [[ "$got_x64" == "$want_x64" ]]; then
      ok "$label: x64 InstallerSha256 equals the built x64 Setup.exe hash"
    else
      fail "$label: x64 InstallerSha256 is '$got_x64', want '$want_x64'"
    fi

    if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' >/dev/null 2>&1; then
      if python3 - "$out/$winget_id.installer.yaml" "$out/$winget_id.locale.en-US.yaml" "$out/$winget_id.yaml" >/dev/null 2>&1 <<'PY'
import sys, yaml
for path in sys.argv[1:]:
    with open(path) as fh:
        doc = yaml.safe_load(fh)
    if not isinstance(doc, dict) or doc.get("PackageVersion") != "1.4.2":
        raise SystemExit(1)
PY
      then
        ok "$label: Python yaml parses all three manifests"
      else
        fail "$label: Python yaml failed to parse the manifests"
      fi
    fi

    if command -v winget >/dev/null 2>&1; then
      if winget validate --manifest "$out" >"$work/winget-validate.log" 2>&1; then
        ok "$label: winget validate accepts the manifests"
      else
        fail "$label: winget validate rejected the manifests:"
        cat "$work/winget-validate.log"
      fi
    else
      ok "$label: winget is not available; YAML keys and SHA256 were checked"
    fi
  fi
}

if [[ -f "$helper" ]]; then
  if bash "$helper" --tag "$tag" --date "$date" --dist "$dist" >"$work/run.log" 2>&1; then
    ok "update-winget.sh --dist exits 0"
  else
    fail "update-winget.sh --dist exits non-zero:"
    cat "$work/run.log"
  fi
  check_manifest_dir "$consumer/winget/v$version" "--dist"

  explicit="$work/explicit"
  if bash "$helper" --tag "$tag" --date "$date" \
      --setup-x64 "$x64_exe" --setup-arm64 "$arm64_exe" \
      --out "$explicit" >"$work/run-explicit.log" 2>&1; then
    ok "update-winget.sh --setup-x64/--setup-arm64 exits 0"
  else
    fail "update-winget.sh --setup-x64/--setup-arm64 exits non-zero:"
    cat "$work/run-explicit.log"
  fi
  check_manifest_dir "$explicit" "explicit"
fi

if (( fails > 0 )); then
  printf '%s: %d check(s) failed\n' "$(basename "$0")" "$fails"
  exit 1
fi
printf '%s: all checks passed\n' "$(basename "$0")"
