#!/usr/bin/env bash
# test-release-winfsp-pin.sh -- build.ps1 and the release workflow reject an
# empty WinFsp SHA256 pin, while a non-empty pin still builds. A stub `wix`
# on PATH replaces the Windows installer build, so this runs on non-Windows
# hosts without WiX or a real download.
#
# Usage: templates/test-release-winfsp-pin.sh   (from anywhere; exits non-zero on failure)

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

if ! command -v pwsh >/dev/null 2>&1; then
  fail "pwsh is required to run installer/build.ps1; install PowerShell 7 (pwsh)"
  printf '%s: %d check(s) failed\n' "$(basename "$0")" "$fails"
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

stub="$work/bin"
mkdir -p "$stub"
cat > "$stub/wix" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${WIX_LOG:?}"
out=""
prev=""
for arg in "$@"; do
  if [[ "$prev" == "-out" ]]; then out="$arg"; break; fi
  prev="$arg"
done
if [[ -n "$out" ]]; then
  mkdir -p "$(dirname "$out")"
  : > "$out"
fi
exit 0
STUB
chmod +x "$stub/wix"

exe="$work/ext4.exe"
printf 'MZ' > "$exe"

msi_content="dummy WinFsp MSI for pin tests"
msi_sha="$(printf '%s' "$msi_content" | sha256sum | awk '{print $1}')"

out="$work/consumer"
mkdir -p "$out"
if bash "$HERE/customize.sh" \
    --target "$out" \
    --name zfs-win-driver \
    --fs-name zfs \
    --service-name ZettaWatcher \
    --launcher-class zfs-mount \
    --file-extension vhd \
    --publisher-id AcmeCorp \
    --publisher-name "Acme Corp" \
    --manufacturer "Test Maker" \
    --winfsp-version 9.8.7 \
    --winfsp-tag v2.2 \
    --winfsp-sha256 "$msi_sha" \
    --github-repo antimatter-studios/zfs-win-driver \
    --upgrade-code-msi 11111111-1111-1111-1111-111111111111 \
    --upgrade-code-bundle 22222222-2222-2222-2222-222222222222 \
    >"$work/customize.log" 2>&1; then
  ok "customize.sh produces a consumer for the pin checks"
else
  fail "customize.sh failed:"
  cat "$work/customize.log"
fi

# Cache a WinFsp MSI whose hash matches the customized pin, so a pinned
# build never downloads because of the network.
mkdir -p "$out/installer/redist"
printf '%s' "$msi_content" > "$out/installer/redist/winfsp-9.8.7.msi"

empty="$work/empty"
cp -R "$out" "$empty"
sed -E "s|^(\\\$WinFspSha256[[:space:]]*=[[:space:]]*)'[^']*'|\\1''|" \
  "$empty/installer/build.ps1" > "$empty/installer/build.ps1.tmp"
mv "$empty/installer/build.ps1.tmp" "$empty/installer/build.ps1"
if grep -qE "^\\\$WinFspSha256[[:space:]]*=[[:space:]]*''" "$empty/installer/build.ps1"; then
  ok "the empty-pin fixture clears \$WinFspSha256"
else
  fail "could not clear \$WinFspSha256 in the fixture; line: $(grep -F '$WinFspSha256' "$empty/installer/build.ps1" | head -1)"
fi

# 1. An empty pin fails the default bundle build, naming the pin and the
# helper that sets it, and fails before wix is invoked.
empty_log="$work/empty-build.log"
empty_wix="$work/empty-wix.log"
if PATH="$stub:$PATH" WIX_LOG="$empty_wix" pwsh -NoProfile -NonInteractive -File \
    "$empty/installer/build.ps1" -ExePath "$exe" -Version 1.2.3 \
    -OutputDir "$work/dist-empty" >"$empty_log" 2>&1; then
  fail "build.ps1 accepted an empty \$WinFspSha256 by default"
else
  ok "build.ps1 rejects an empty \$WinFspSha256 by default"
fi
if grep -qF '$WinFspSha256' "$empty_log" && grep -qF 'update-winfsp-pin.sh' "$empty_log"; then
  ok "the build.ps1 failure names \$WinFspSha256 and update-winfsp-pin.sh"
else
  fail "the build.ps1 failure does not name \$WinFspSha256 and update-winfsp-pin.sh:"
  cat "$empty_log"
fi
if [[ ! -s "$empty_wix" ]]; then
  ok "build.ps1 rejects the empty pin before invoking wix"
else
  fail "build.ps1 invoked wix before rejecting the empty pin:"
  cat "$empty_wix"
fi

# 2. Local development can opt out only with the explicit flag.
bypass_log="$work/bypass-build.log"
bypass_wix="$work/bypass-wix.log"
if PATH="$stub:$PATH" WIX_LOG="$bypass_wix" pwsh -NoProfile -NonInteractive -File \
    "$empty/installer/build.ps1" -ExePath "$exe" -Version 1.2.3 \
    -OutputDir "$work/dist-bypass" -AllowUnverifiedWinFsp >"$bypass_log" 2>&1; then
  ok "build.ps1 accepts an empty \$WinFspSha256 with -AllowUnverifiedWinFsp"
else
  fail "build.ps1 rejected -AllowUnverifiedWinFsp:"
  cat "$bypass_log"
fi

# 3. A non-empty pin still builds the MSI and bundle.
pin_log="$work/pin-build.log"
pin_wix="$work/pin-wix.log"
if PATH="$stub:$PATH" WIX_LOG="$pin_wix" pwsh -NoProfile -NonInteractive -File \
    "$out/installer/build.ps1" -ExePath "$exe" -Version 1.2.3 \
    -OutputDir "$work/dist-pin" >"$pin_log" 2>&1; then
  ok "build.ps1 builds with a non-empty \$WinFspSha256"
else
  fail "build.ps1 failed with a non-empty \$WinFspSha256:"
  cat "$pin_log"
fi
if grep -qF 'WinFsp SHA256 verified' "$pin_log"; then
  ok "the pinned build verifies the cached WinFsp MSI"
else
  fail "the pinned build did not report WinFsp SHA256 verification:"
  cat "$pin_log"
fi
if [[ -f "$pin_wix" ]] && (( $(grep -c . "$pin_wix") >= 2 )); then
  ok "the pinned build ran wix for both the MSI and the bundle"
else
  fail "the pinned build did not run wix for both the MSI and the bundle:"
  [[ -f "$pin_wix" ]] && cat "$pin_wix" || true
fi

# 4. The release workflow runs the pin preflight before building or uploading
# and never passes the development bypass.
wf="$HERE/release.yml"
if [[ -f "$HERE/installer/check-winfsp-pin.ps1" ]]; then
  ok "templates/installer/check-winfsp-pin.ps1 exists"
else
  fail "templates/installer/check-winfsp-pin.ps1 is missing"
fi

guard_line="$(grep -nF 'installer\check-winfsp-pin.ps1' "$wf" 2>/dev/null | head -n1 | cut -d: -f1)"
build_line="$(grep -nF 'installer\build.ps1' "$wf" 2>/dev/null | head -n1 | cut -d: -f1)"
upload_line="$(grep -nF 'actions/upload-artifact' "$wf" 2>/dev/null | head -n1 | cut -d: -f1)"
if [[ -n "$guard_line" ]] && [[ -n "$build_line" ]] && [[ -n "$upload_line" ]] && \
   (( guard_line < build_line )) && (( guard_line < upload_line )); then
  ok "release.yml runs the WinFsp pin preflight before building and uploading"
else
  fail "release.yml does not run the WinFsp pin preflight before building and uploading (guard=${guard_line:-none}, build=${build_line:-none}, upload=${upload_line:-none})"
fi
if grep -qF -- '-AllowUnverifiedWinFsp' "$wf" 2>/dev/null; then
  fail "release.yml passes or mentions -AllowUnverifiedWinFsp"
else
  ok "release.yml never passes -AllowUnverifiedWinFsp"
fi

# 5. The release preflight itself rejects an empty pin and accepts a set one.
empty_preflight="$work/empty-preflight.log"
if pwsh -NoProfile -NonInteractive -File \
    "$empty/installer/check-winfsp-pin.ps1" >"$empty_preflight" 2>&1; then
  fail "the release pin preflight accepted an empty \$WinFspSha256"
else
  ok "the release pin preflight rejects an empty \$WinFspSha256"
fi
if grep -qF '$WinFspSha256' "$empty_preflight" && grep -qF 'update-winfsp-pin.sh' "$empty_preflight"; then
  ok "the release pin preflight failure names \$WinFspSha256 and update-winfsp-pin.sh"
else
  fail "the release pin preflight failure does not name \$WinFspSha256 and update-winfsp-pin.sh:"
  cat "$empty_preflight"
fi
if pwsh -NoProfile -NonInteractive -File \
    "$out/installer/check-winfsp-pin.ps1" >"$work/pin-preflight.log" 2>&1; then
  ok "the release pin preflight accepts a non-empty \$WinFspSha256"
else
  fail "the release pin preflight rejected a non-empty \$WinFspSha256:"
  cat "$work/pin-preflight.log"
fi

if (( fails > 0 )); then
  printf '%s: %d check(s) failed\n' "$(basename "$0")" "$fails"
  exit 1
fi
printf '%s: all checks passed\n' "$(basename "$0")"
