#!/usr/bin/env bash
# check-identity.py passes the recorded family, and refuses each value a
# copied driver could keep.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

mkdir -p "$work/skel/scripts"; cp -R "$here/../identity" "$work/skel/"; cp "$here/check-identity.py" "$work/skel/scripts/"
check() { python3 "$work/skel/scripts/check-identity.py" "$@" 2>&1; }
list="$work/skel/identity/family.tsv"

if check >/dev/null; then ok "the recorded family shares nothing"; else fail "the recorded family: $(check)"; fi

# Each column of the second driver, set to the first driver's value.
cp "$list" "$work/list"
columns="$(head -1 "$list" | awk -F'\t' '{print NF}')"
for c in $(seq 1 "$columns"); do
  awk -F'\t' -v OFS='\t' -v c="$c" 'NR==2{v=$c} NR==3{$c=v} {print}' "$work/list" > "$list"
  if check >/dev/null; then fail "a shared column $c passes"; else ok "a shared column $c is refused"; fi
done
awk -F'\t' -v OFS='\t' 'NR==2{v=$2} NR==3{$3=v} {print}' "$work/list" > "$list"
if check >/dev/null; then fail "one driver's MSI code as another's bundle code passes"; else ok "one driver's MSI code as another's bundle code is refused"; fi
cp "$work/list" "$list"

# A driver made from the templates, with a row of its own.
printf 'zfs-win-driver\t11111111-1111-4111-8111-111111111111\t22222222-2222-4222-8222-222222222222\tZfsWatcher\tzfs-mount\tMountAsZfs\tzfs.exe\tzfs\tAntimatterStudios.zfs-win-driver\n' >> "$list"
make_driver() {
  rm -rf "$work/zfs"; mkdir -p "$work/zfs"
  bash "$here/../templates/customize.sh" --target "$work/zfs" --name zfs-win-driver --fs-name zfs \
    --service-name ZfsWatcher --launcher-class zfs-mount --file-extension img --publisher-id AntimatterStudios \
    --publisher-name "Antimatter Studios" --manufacturer "Chris Thomas" --winfsp-version 2.1.25156 \
    --winfsp-sha256 0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa0000aaaa \
    --github-repo antimatter-studios/zfs-win-driver \
    --upgrade-code-msi 11111111-1111-4111-8111-111111111111 \
    --upgrade-code-bundle 22222222-2222-4222-8222-222222222222 >"$work/log" 2>&1 || { cat "$work/log"; return 1; }
  mkdir -p "$work/zfs/src"
  cat > "$work/zfs/src/main.rs" <<'R'
const FS_NAME: &'static str = "zfs";
const SERVICE_NAME: &'static str = "ZfsWatcher";
const LAUNCHER_SERVICE_CLASS: &'static str = "zfs-mount";
params.filesystem_name("zfs").volume_serial_number(volume_serial(&uuid));
R
}
make_driver || fail "customize.sh made no driver"
if check "$work/zfs" >/dev/null; then ok "a driver with its own values passes"; else fail "a driver with its own values: $(check "$work/zfs")"; fi

refused() { # what, file, sed program
  make_driver || { fail "$1: customize.sh"; return; }
  sed "$3" "$work/zfs/$2" > "$work/edited" && cmp -s "$work/edited" "$work/zfs/$2" && { fail "$1: the mutation changed nothing"; return; }
  cp "$work/edited" "$work/zfs/$2"
  if check "$work/zfs" >/dev/null; then fail "$1 passes"; else ok "$1 is refused"; fi
}
refused "ext4's MSI code"            installer/Product.wxs 's/11111111-1111-4111-8111-111111111111/d6f3a7c2-9b14-4e7a-9b23-7c5f1f4a8e91/'
refused "ext4's bundle code"         installer/Bundle.wxs  's/22222222-2222-4222-8222-222222222222/B6D4E8A1-3F29-4C7D-9E22-1A8C5D6F7E34/'
refused "ext4's service"             installer/Product.wxs 's/"ZfsWatcher"/"ExtFsWatcher"/'
refused "ext4's service in the code" src/main.rs           's/ZfsWatcher/ExtFsWatcher/'
refused "ext4's launcher"            installer/Product.wxs 's/Services\\zfs-mount/Services\\ext4-mount/'
refused "ext4's verb"                installer/Product.wxs 's/MountAsZfs/MountAsExt4/'
refused "ext4's install folder"      installer/Product.wxs 's/Id="INSTALLFOLDER" Name="zfs-win-driver"/Id="INSTALLFOLDER" Name="ext4-win-driver"/'
refused "a fixed component GUID"     installer/Product.wxs 's/Id="MountScript" Guid="\*"/Id="MountScript" Guid="33333333-3333-4333-8333-333333333333"/'
refused "a constant volume serial"   src/main.rs           's/volume_serial(&uuid)/0x1234/'
refused "no volume serial"           src/main.rs           's/\.volume_serial_number.*/;/'
refused "ext4's winget package"      winget/installer.yaml 's/AntimatterStudios.zfs/AntimatterStudios.ext4/'
cp "$work/list" "$list"; make_driver
if check "$work/zfs" >/dev/null; then fail "a driver with no row passes"; else ok "a driver with no row is refused"; fi

[ "$fails" -eq 0 ] && echo "test-check-identity: all checks passed"
exit $(( fails > 0 ))
