#!/usr/bin/env python3
"""No two drivers of the family share a value Windows tells them apart by.

  check-identity.py              identity/family.tsv repeats nothing
  check-identity.py DRIVER_DIR   and the driver in DRIVER_DIR has exactly the
                                 values its row records, and no sibling's

A driver's CI runs the second form from its ../winfsp-fs-skeleton checkout.
A driver is made by copying another one, and a value left over from the copy
builds, installs and passes every test alone; it breaks only on a PC that has
both. A new driver adds its row here first (templates/README.md).
"""
import csv
import pathlib
import re
import sys

LIST = pathlib.Path(__file__).resolve().parent.parent / "identity" / "family.tsv"
GUID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", re.I)
CODES = ("msi_upgrade_code", "bundle_upgrade_code")


def family_problems(rows):
    problems, seen = [], {}
    for row in rows:
        for column, value in row.items():
            if not value:
                problems.append(f"{row['name']}: {column} is empty")
                continue
            if column in CODES and not GUID.fullmatch(value):
                problems.append(f"{row['name']}: {column} {value} is not a GUID")
            # The two codes are one namespace: an MSI's may not be a bundle's.
            key = ("code" if column in CODES else column, value.lower())
            if key in seen:
                problems.append(f"{row['name']} and {seen[key]} share {column} {value}")
            seen[key] = row["name"]
    return problems


def driver_problems(root, rows):
    product = (root / "installer/Product.wxs").read_text(encoding="utf-8")
    bundle = (root / "installer/Bundle.wxs").read_text(encoding="utf-8")
    strip = lambda text: re.sub(r"<!--.*?-->", "", text, flags=re.S)
    product, bundle = strip(product), strip(bundle)
    source = "\n".join(p.read_text(encoding="utf-8") for p in sorted((root / "src").rglob("*.rs")))
    winget = "\n".join(p.read_text(encoding="utf-8") for p in sorted((root / "winget").rglob("*.yaml")))

    name = re.search(r'<Package\b[^>]*?\bName="([^"]+)"', product, re.S)
    if not name:
        return ["installer/Product.wxs names no package"]
    row = next((r for r in rows if r["name"] == name[1]), None)
    if row is None:
        return [f"{name[1]} has no row in winfsp-fs-skeleton's identity/family.tsv: add it there first"]

    problems = []

    def expect(what, pattern, text, want):
        found = {v.lower() if GUID.fullmatch(v) else v for v in re.findall(pattern, text, re.S)}
        if found != {want}:
            problems.append(f"{what}: found {sorted(found) or 'nothing'}, the family list records {want}")

    me = row["name"]
    expect("Product.wxs UpgradeCode", r'\bUpgradeCode="\{?([^"}]+)', product, row["msi_upgrade_code"])
    expect("Bundle.wxs UpgradeCode", r'\bUpgradeCode="\{?([^"}]+)', bundle, row["bundle_upgrade_code"])
    expect("Bundle.wxs name", r'<Bundle\b[^>]*?\bName="([^"]+)"', bundle, me)
    expect("install folder", r'Id="INSTALLFOLDER"\s+Name="([^"]+)"', product, me)
    expect("Start-menu folder", r'Id="ApplicationProgramsFolder"\s+Name="([^"]+)"', product, me)
    expect("per-user registry key", r'Root="HKCU"\s+Key="Software\\([^"]+)"', product, me)
    expect("installed service", r'<Service(?:Install|Control)\b[^>]*?\sName="([^"]+)"', product, row["service"])
    expect("launcher registration", r'WinFsp\\Services\\([^"\\]+)', product, row["launcher"])
    expect("context-menu verb", r'\\shell\\([^"\\]+)', product, row["verb"])
    expect("executable", r'\bName="([^"]+\.exe)"', product, row["exe"])
    expect("SERVICE_NAME", r'const SERVICE_NAME:[^=]*=\s*"([^"]+)"', source, row["service"])
    expect("LAUNCHER_SERVICE_CLASS", r'const LAUNCHER_SERVICE_CLASS:[^=]*=\s*"([^"]+)"', source, row["launcher"])
    expect("FS_NAME", r'const FS_NAME:[^=]*=\s*"([^"]+)"', source, row["fs_name"])
    expect("filesystem_name", r'\.filesystem_name\("([^"]+)"\)', source, row["fs_name"])
    ids = set(re.findall(r"(?m)^PackageIdentifier:\s*(\S+)", winget))
    if ids != {row["winget_id"]}:
        problems.append(f"winget PackageIdentifier: found {sorted(ids) or 'nothing'}, the family list records {row['winget_id']}")

    # A fixed ProductCode or component GUID would have to be recorded too;
    # WiX makes them (Guid="*", no ProductCode), so none is allowed.
    for what, pattern in (("ProductCode", r'\bProductCode="([^"]+)"'), ("component Guid", r'\bGuid="([^"]+)"')):
        for value in re.findall(pattern, product):
            if value != "*":
                problems.append(f"Product.wxs fixes a {what}, {value}: leave it to WiX")
    # The volume serial number is the mounted volume's, never a constant.
    serials = re.findall(r"\.volume_serial_number\(([^\n]*)", source)
    if not serials:
        problems.append("the mount sets no volume_serial_number: derive it with translate::volume_serial")
    problems += [f"volume_serial_number({s} is not derived with translate::volume_serial" for s in serials if "volume_serial(" not in s]

    # And no sibling's code anywhere else it could be copied to.
    theirs = {r[c]: r["name"] for r in rows if r is not row for c in CODES}
    for folder in ("installer", "winget", "src", "scripts"):
        for path in sorted((root / folder).rglob("*")):
            if path.is_file():
                text = path.read_text(encoding="utf-8", errors="replace")
                for code in sorted({g.lower() for g in GUID.findall(text)} & set(theirs)):
                    problems.append(f"{path.relative_to(root)} holds {theirs[code]}'s code {code}")
    return problems


def main():
    if len(sys.argv) > 2:
        sys.exit(__doc__)
    with LIST.open(encoding="utf-8", newline="") as f:
        rows = list(csv.DictReader(f, delimiter="\t"))
    if len(rows) < 2:
        sys.exit(f"check-identity: {LIST} holds {len(rows)} driver(s), so there is nothing to compare")
    problems = family_problems(rows)
    if len(sys.argv) == 2:
        problems += driver_problems(pathlib.Path(sys.argv[1]).resolve(), rows)
    for problem in problems:
        print(f"check-identity: {problem}", file=sys.stderr)
    if problems:
        sys.exit(1)
    print(f"check-identity: {len(rows)} drivers, no shared value")


main()
