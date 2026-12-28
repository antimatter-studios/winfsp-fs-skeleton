# Templates

Copy these into the matching paths in your consumer repo and search-
replace the placeholders below. They're checked into the skeleton in
their **shipped form** (i.e. the actual files
[ext4-win-driver](https://github.com/antimatter-studios/ext4-win-driver)
uses today, with `ext4` / `ext4-win-driver` / `ExtFsWatcher` etc.
still hard-coded), so you can diff them against your customised copy
to see what's a parameter and what's structural.

## File map

| Skeleton path | Consumer path |
|---|---|
| `templates/installer/Bundle.wxs` | `installer/Bundle.wxs` |
| `templates/installer/Product.wxs` | `installer/Product.wxs` |
| `templates/installer/build.ps1` | `installer/build.ps1` |
| `templates/installer/check-winfsp-pin.ps1` | `installer/check-winfsp-pin.ps1` |
| `templates/installer/Mount-Fs.ps1` | `installer/Mount-<Fs>.ps1` |
| `templates/installer/update-winfsp-pin.sh` | `installer/update-winfsp-pin.sh` |
| `templates/installer/update-winget.sh` | `installer/update-winget.sh` |
| `templates/release.yml` | `.github/workflows/release.yml` |
| `templates/winget/installer.yaml` | `winget/installer.yaml` placeholder seed; the release helper writes `winget/v<X.Y.Z>/<Publisher>.<Package>.installer.yaml` |
| `templates/winget/locale.en-US.yaml` | `winget/locale.en-US.yaml` placeholder seed; the release helper writes `winget/v<X.Y.Z>/<Publisher>.<Package>.locale.en-US.yaml` |
| `templates/winget/version.yaml` | `winget/version.yaml` placeholder seed; the release helper writes `winget/v<X.Y.Z>/<Publisher>.<Package>.yaml` |

## Scripted onboarding

If you'd rather not do the copy + sed dance by hand, run
`./customize.sh` from this directory. Typical invocation:

```sh
./customize.sh \
  --name ntfs-win-driver \
  --fs-name ntfs \
  --service-name NtfsFsWatcher \
  --launcher-class ntfs-mount \
  --file-extension vhd \
  --publisher-id AntimatterStudios \
  --publisher-name "Antimatter Studios" \
  --manufacturer "Your Name" \
  --winfsp-version 2.1.25156 \
  --winfsp-tag v2.1 \
  --winfsp-sha256 0123abcd... \
  --target /path/to/new-consumer-repo
```

The WinFsp release tag in `build.ps1`'s `$WinFspUrl` is derived from
`--winfsp-version`'s `<major>.<minor>` (`2.1.25156` -> `v2.1`) unless
`--winfsp-tag` overrides it, for example when a release tag does not
follow that scheme.

The target must exist and be empty (or contain only `.git/`). Fresh
GUIDs for `MSI UpgradeCode` + `Bundle UpgradeCode` are generated via
`uuidgen` if `--upgrade-code-msi` / `--upgrade-code-bundle` are
omitted. The script's substitution table mirrors the table below --
keep them in sync if you tweak either.

## Substitutions

Find/replace these tokens with your project's values. Most appear in
multiple files; a single sed pass over the copied tree handles it.

| Token | Example (ext4-win-driver) | Where it appears |
|---|---|---|
| Crate / package name | `ext4-win-driver` | `Cargo.toml`, MSI Name, file names |
| FS short name | `ext4` | log lines, service-class prefix |
| FS name, capitalised | `Ext4` | `Mount-Ext4.ps1`, WiX ids such as `Ext4Msi` and `MountAsExt4` |
| SCM service name | `ExtFsWatcher` | `<ServiceInstall Name=...>` in Product.wxs, your `FsBackend::SERVICE_NAME` |
| WinFsp.Launcher class | `ext4-mount` | registry key in Product.wxs, your `FsBackend::LAUNCHER_SERVICE_CLASS` |
| File extension verb | `.img` | `HKCR\SystemFileAssociations\.<ext>\shell\...` in Product.wxs |
| Verb display name | `Mount as ext4` | Product.wxs |
| Manufacturer / publisher | `Chris Thomas`, `Antimatter Studios` | Product.wxs, Bundle.wxs, winget locale |
| MSI UpgradeCode (GUID) | `d6f3a7c2-9b14-4e7a-9b23-7c5f1f4a8e91` | **regenerate per consumer**, never reuse |
| Bundle UpgradeCode (GUID) | `b6d4e8a1-3f29-4c7d-9e22-1a8c5d6f7e34` | **regenerate per consumer**, never reuse |
| GitHub repo URL | `antimatter-studios/ext4-win-driver` | Product.wxs `AboutUrl`, Bundle.wxs, release.yml `gh release upload` |
| GitHub owner | `antimatter-studios` | winget `PublisherUrl`; the owner half of the repo slug |
| winget package id | `AntimatterStudios.ext4-win-driver` | all three winget yamls |
| winget release version | `@@WINGET_VERSION@@` | `PackageVersion` and `InstallerUrl` filenames; filled by `installer/update-winget.sh --tag` |
| winget release date | `@@WINGET_RELEASE_DATE@@` | `ReleaseDate`; filled by the helper (`--date` or UTC today) |
| winget release tag | `@@WINGET_TAG@@` | `InstallerUrl` release tag; filled by the helper from `--tag` |
| winget arm64 Setup.exe SHA256 | `@@WINGET_SHA256_ARM64@@` | arm64 `InstallerSha256`; computed by the helper from the built `*-arm64-Setup.exe` |
| winget x64 Setup.exe SHA256 | `@@WINGET_SHA256_X64@@` | x64 `InstallerSha256`; computed by the helper from the built `*-x64-Setup.exe` |
| WinFsp redist version | `2.1.25156` | build.ps1's `WinFspVersion` pin |
| WinFsp release tag | `v2.1` | build.ps1's `$WinFspUrl` release tag; derived from `--winfsp-version`'s `<major>.<minor>` unless `--winfsp-tag` overrides |
| WinFsp redist SHA256 | hex | build.ps1's `WinFspSha256` pin |

## Hardened installer defaults

The installer's WinFsp.Launcher registration grants Start/Stop/List only to
LocalSystem and Built-in Administrators
(`D:P(A;;RPWPLC;;;SY)(A;;RPWPLC;;;BA)`), and its launcher command line passes
`--ro` so automatic mounts are read-only. The right-click `Mount-<Fs>.ps1`
script also defaults to read-only; pass `-ReadWrite` to opt in to writes.

## WinFsp SHA256 pin

`installer/build.ps1` refuses to build when `$WinFspSha256` is empty.
Local development may pass `-AllowUnverifiedWinFsp` to skip verification
explicitly; release builds never pass it. `templates/release.yml` runs
`installer/check-winfsp-pin.ps1` before building or uploading and fails
with a message naming `$WinFspSha256` and
`installer/update-winfsp-pin.sh`. Run
`installer/update-winfsp-pin.sh --apply` to refresh and set the pin from
the latest WinFsp release.

## What must be the driver's own

Copy everything else freely. These values are how Windows tells one driver
from another, so each driver needs its own, recorded as its row of
[`identity/family.tsv`](../identity/family.tsv):

| Value | Two drivers sharing it on one PC |
|---|---|
| MSI and bundle `UpgradeCode` | installing one removes the other, or is refused as a downgrade |
| Service name | the second install fails, or takes over the first's service |
| WinFsp launcher class | the second registration overwrites the first, so its disks open with the wrong program |
| Context-menu verb | the second menu entry replaces the first, and uninstalling either removes it |
| Name: install, Start-menu and `HKCU\Software` folder | files and shortcuts overwrite each other |
| Program name | whichever folder is first on PATH wins |
| Filesystem name | Windows reports one driver's volumes as the other's |
| winget package id | one package replaces the other in winget |

Never give a component a fixed `Guid` or the package a `ProductCode`: WiX
makes both. The volume serial number is not the driver's at all, but the
mounted volume's: `translate::volume_serial` makes it from the UUID. The
x64 and arm64 installers of one driver share its codes on purpose.

A value a released driver has shipped never changes, so a clash is always
fixed in the driver that has not shipped it.

1. Make the driver with `customize.sh`, which generates both GUIDs.
2. Add its row to `identity/family.tsv` in this repository.
3. Run `python3 ../winfsp-fs-skeleton/scripts/check-identity.py .` in the
   driver's CI. It fails until every value matches the row, and whenever one
   is a sibling's.
4. In the driver's release matrix, install a sibling beside it with
   `scripts/side-by-side.ps1`, and remove each in turn.

> **Generate fresh GUIDs per consumer.** Reusing `UpgradeCode` across
> products breaks Windows' major-upgrade detection (a `winget upgrade`
> on `ext4-win-driver` would try to "upgrade" to your unrelated package).
> `uuidgen | tr A-Z a-z` is enough.

## Why templates and not generated code

A code generator that turned a single `consumer.toml` into all of the
above would be neat but adds a dependency on the generator's stability
and a debugging surface no one wants when a WiX warning surfaces three
months later. The templates here are deliberately **the same files as
the reference consumer ships** -- the only "magic" is that you're
told which strings to replace, and you can verify the result against a
known-good binary install.

## Per-release winget manifests

`customize.sh` copies the winget YAML files as placeholder seeds in
`winget/`. It substitutes the package identity, publisher, URLs and prose
but leaves `@@WINGET_VERSION@@`, `@@WINGET_RELEASE_DATE@@`,
`@@WINGET_TAG@@`, `@@WINGET_SHA256_ARM64@@` and
`@@WINGET_SHA256_X64@@` in place, so those files deliberately cannot
pass `winget validate` until a release fills them.

After a release has built both Setup.exe files (in `dist/` by default),
run the helper from the consumer repo:

```sh
./installer/update-winget.sh --tag v1.2.3 --dist dist
```

It derives `PackageVersion` from the tag (without the leading `v`), sets
`ReleaseDate` to today in UTC (or `--date YYYY-MM-DD`), reads the GitHub
owner/repo from the locale file's `PackageUrl`, builds both `InstallerUrl`
values from the tag and built asset names, and computes `InstallerSha256`
from the built `*-x64-Setup.exe` and `*-arm64-Setup.exe`. It writes all
three manifests to `winget/v<X.Y.Z>/<PackageIdentifier>.installer.yaml`,
`winget/v<X.Y.Z>/<PackageIdentifier>.locale.en-US.yaml` and
`winget/v<X.Y.Z>/<PackageIdentifier>.yaml` (the layout the file map
above names), with no reference release values or placeholders left.

Pass `--setup-x64 PATH --setup-arm64 PATH` instead of `--dist DIR` to
name the built files explicitly, or `--out DIR` / `--source DIR` to
override the output and placeholder directories. `templates/release.yml`
runs the helper in a `winget` job after both architecture builds and
uploads the generated `winget/v*/` tree as the `winget-manifests`
workflow artefact. Where `winget` is installed,
`winget validate --manifest winget/v<X.Y.Z>` checks the result;
`templates/test-update-winget.sh` exercises the helper with fake built
Setup.exe files and checks the layout, release values, URLs, hashes and
(optionally) PyYAML parsing.

## Keeping the skeleton in sync

When the skeleton's `release.yml` template gets a fix (e.g. a new
toolchain workaround), bump the submodule pointer in your consumer
and copy the patched template back over your `.github/workflows/`.
Diff first to see if you've made consumer-specific edits that need
preserving.
