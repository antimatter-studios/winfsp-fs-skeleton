#!/usr/bin/env bash
# test-customize.sh -- customize.sh, run for a driver that shares nothing with
# the reference consumer, leaves none of the reference values behind and
# produces an installer whose files exist.
#
# Every value passed in the first invocation is chosen so that no reference
# value (ext4, ext4-win-driver, ExtFsWatcher, the reference GUIDs and WinFsp
# pins) is a substring of it: anything of the reference left in the output
# was missed by a substitution, not reintroduced by one. The last invocation
# deliberately uses the default WinFsp pin to check that the default still
# downloads from the reference release tag.
#
# Usage: templates/test-customize.sh   (from anywhere; exits non-zero on failure)

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
out="$work/out"
mkdir -p "$out"

repo="antimatter-studios/zfs-win-driver"
tag="v2.2"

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
    --winfsp-tag "$tag" \
    --winfsp-sha256 0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa \
    --github-repo "$repo" \
    --upgrade-code-msi 11111111-1111-1111-1111-111111111111 \
    --upgrade-code-bundle 22222222-2222-2222-2222-222222222222 \
    >"$work/log" 2>&1; then
  ok "customize.sh exits 0"
else
  fail "customize.sh exits non-zero:"
  cat "$work/log"
fi

# 1. No reference value survives, in any spelling.
left="$(grep -rn -i -E 'ext4|ExtFs|Chris Thomas|d6f3a7c2-9b14-4e7a-9b23-7c5f1f4a8e91|b6d4e8a1-3f29-4c7d-9e22-1a8c5d6f7e34|2\.1\.25156|073a70e00f77423e34bed98b86e600def93393ba5822204fac57a29324db9f7a' "$out" || true)"
if [[ -z "$left" ]]; then
  ok "no reference value is left in the customized tree"
else
  fail "reference values are left in the customized tree:"
  printf '%s\n' "$left"
fi

# 1b. No reference release value survives in the customized winget
# manifests, and the release version is a placeholder the release helper
# must fill before winget validate could accept it.
winget_left="$(grep -rn -E '0\.1\.0|2026-05-08|v0\.1\.0|5CDA072B13625F877BA8866052DFC46E7C4F348958E3164D3E45E7047311F8AA|BEBC7A8782B645008DB44AEFB972B715BE6E25F077B158D144836D0A32B1BC1A' "$out/winget" 2>/dev/null || true)"
if [[ -z "$winget_left" ]]; then
  ok "no reference release version, date or hash is left in winget/"
else
  fail "reference release values are left in winget/:"
  printf '%s\n' "$winget_left"
fi

missing_placeholder=""
for f in "$out/winget/installer.yaml" "$out/winget/locale.en-US.yaml" "$out/winget/version.yaml"; do
  grep -q '@@WINGET_VERSION@@' "$f" || missing_placeholder+=" $(basename "$f")"
done
if [[ -z "$missing_placeholder" ]]; then
  ok "the customized winget manifests carry the release version placeholder"
else
  fail "the customized winget manifests lack @@WINGET_VERSION@@:$missing_placeholder"
fi

# 2. Every Mount-*.ps1 the installer names is a file it can install.
missing=""
for f in $(grep -rhoE 'Mount-[A-Za-z0-9]+\.ps1' "$out/installer" | sort -u); do
  [[ -f "$out/installer/$f" ]] || missing+=" $f"
done
if [[ -z "$missing" ]]; then
  ok "every Mount-*.ps1 named by the installer exists"
else
  fail "the installer names Mount scripts that do not exist:$missing"
fi

# 3. --github-repo is written exactly as given wherever the repository is linked.
for spec in \
    "installer/Bundle.wxs|AboutUrl=\"https://github.com/$repo\"" \
    "installer/Product.wxs|Value=\"https://github.com/$repo\"" \
    "winget/locale.en-US.yaml|PackageUrl: https://github.com/$repo" \
    "winget/locale.en-US.yaml|PublisherUrl: https://github.com/${repo%%/*}"; do
  file="${spec%%|*}"
  want="${spec#*|}"
  if grep -qF -- "$want" "$out/$file"; then
    ok "$file links $want"
  else
    fail "$file does not link $want; it has: $(grep -E 'github\.com' "$out/$file" | head -3 | tr '\n' ' ')"
  fi
done

# 4. build.ps1 downloads WinFsp from the requested release tag and names
# the requested MSI version.
want_url="https://github.com/winfsp/winfsp/releases/download/$tag/\$WinFspMsiName"
if grep -qF -- "$want_url" "$out/installer/build.ps1"; then
  ok "installer/build.ps1 downloads WinFsp under $tag"
else
  fail "installer/build.ps1 does not download WinFsp under $tag; it has: $(grep -F '$WinFspUrl' "$out/installer/build.ps1" | head -1)"
fi
want_msi="winfsp-9.8.7.msi"
if grep -qF -- "\$WinFspMsiName = '$want_msi'" "$out/installer/build.ps1"; then
  ok "installer/build.ps1 names $want_msi"
else
  fail "installer/build.ps1 does not name $want_msi; it has: $(grep -F '$WinFspMsiName' "$out/installer/build.ps1" | head -1)"
fi

# 5. With no --winfsp-tag, the default pin still downloads under v2.1.
default_out="$work/default-out"
mkdir -p "$default_out"
if bash "$HERE/customize.sh" \
    --target "$default_out" \
    --name zfs-win-driver \
    --fs-name zfs \
    --service-name ZettaWatcher \
    --launcher-class zfs-mount \
    --file-extension vhd \
    --publisher-id AcmeCorp \
    --publisher-name "Acme Corp" \
    --manufacturer "Test Maker" \
    --winfsp-version 2.1.25156 \
    --winfsp-sha256 073a70e00f77423e34bed98b86e600def93393ba5822204fac57a29324db9f7a \
    --github-repo "$repo" \
    --upgrade-code-msi 11111111-1111-1111-1111-111111111111 \
    --upgrade-code-bundle 22222222-2222-2222-2222-222222222222 \
    >"$work/default-log" 2>&1; then
  ok "customize.sh exits 0 without --winfsp-tag"
else
  fail "customize.sh exits non-zero without --winfsp-tag:"
  cat "$work/default-log"
fi
default_url="https://github.com/winfsp/winfsp/releases/download/v2.1/\$WinFspMsiName"
if grep -qF -- "$default_url" "$default_out/installer/build.ps1" && \
   grep -qF -- "\$WinFspMsiName = 'winfsp-2.1.25156.msi'" "$default_out/installer/build.ps1"; then
  ok "the default pin downloads WinFsp from v2.1 with winfsp-2.1.25156.msi"
else
  fail "the default pin does not download from v2.1 with winfsp-2.1.25156.msi; it has: $(grep -E '^\\$WinFsp(MsiName|Url)' "$default_out/installer/build.ps1" | tr '\n' ' ')"
fi

# 6. The installer is hardened: only LocalSystem and Administrators may
# Start/Stop/List the WinFsp.Launcher class, the launcher mounts read-only,
# and the Mount script defaults to read-only.
security='Value="D:P(A;;RPWPLC;;;SY)(A;;RPWPLC;;;BA)"'
if grep -qF -- "$security" "$out/installer/Product.wxs" && \
   ! grep -qF 'Value="D:P(A;;RPWPLC;;;WD)"' "$out/installer/Product.wxs"; then
  ok "Product.wxs restricts the WinFsp.Launcher DACL to SYSTEM and Administrators"
else
  fail "Product.wxs does not have the hardened WinFsp.Launcher DACL: $(grep -F 'Name="Security"' "$out/installer/Product.wxs" | tr '\n' ' ')"
fi
if grep -qF -- 'Value="mount %2 --drive %1 --part %3 --ro"' "$out/installer/Product.wxs"; then
  ok "Product.wxs launcher command line mounts read-only"
else
  fail "Product.wxs launcher command line does not mount read-only: $(grep -F 'Name="CommandLine"' "$out/installer/Product.wxs" | tr '\n' ' ')"
fi
ps1="$out/installer/Mount-Zfs.ps1"
if grep -qF -- '[switch]$ReadWrite' "$ps1" && \
   grep -qF -- 'if (-not $ReadWrite)' "$ps1" && \
   grep -qF -- "\$args += '--ro'" "$ps1" && \
   ! grep -qi 'Default is read-write' "$ps1"; then
  ok "Mount-Zfs.ps1 mounts read-only by default and offers -ReadWrite"
else
  fail "Mount-Zfs.ps1 does not default to read-only with a -ReadWrite switch"
fi

if (( fails > 0 )); then
  printf '%s: %d check(s) failed\n' "$(basename "$0")" "$fails"
  exit 1
fi
printf '%s: all checks passed\n' "$(basename "$0")"
