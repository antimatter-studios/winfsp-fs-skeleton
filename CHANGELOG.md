# Changelog

Notable changes to `winfsp-fs-skeleton`, newest first. This is a `0.x` crate,
so the **minor** is the compatibility boundary: a minor bump may break API, a
patch never does.

## [Unreleased]

## [0.3.1] — 2026-12-31

Patch rather than minor: no public API changes, so every driver that compiled
against 0.3.0 still compiles.

### Fixed

- **The watcher and the service compile for 32-bit Windows.** On
  `i686-pc-windows-gnullvm`, windows-sys aliases `SetWindowLongPtrW` and
  `GetWindowLongPtrW` to the 32-bit `SetWindowLongW` and `GetWindowLongW`,
  whose payload is `i32` rather than `isize`, so handing `state_ptr: isize` to
  the window user-data slot failed to compile at both call sites. A shared
  conversion in `window` now stores and loads the pointer for either target
  width, with 64-bit behavior unchanged, and CI checks both feature
  configurations for the target.

## [0.3.0] — 2026-12-29

Minor rather than patch: `watch::run` and `service::run` now return an error
on targets where they cannot run, so a driver that returns the result from
`main` exits non-zero; the new partition-walk APIs are additive.

### Changed

- **Breaking: `service::run` returns an error in a build that has no
  service.** Without the `service` feature, or on a target other than Windows,
  it printed a diagnostic and returned `Ok(())`, so the process exited 0 with
  nothing mounted. The error names what the build is missing. The signature is
  unchanged; a driver that returns the result from `main` now exits non-zero.

- **The winget template declares GPL-3.0-or-later**, the skeleton's own
  licence, so a driver made from it no longer publishes GPL-3.0 only.

- **Breaking: `watch::run` returns an error on a target other than Windows.**
  It printed a diagnostic and returned `Ok(())`, so the process exited 0 having
  watched nothing. The error names the target. The signature is unchanged; a
  driver that returns the result from `main` now exits non-zero.


### Added

- **The partition walker finds Linux md arrays and LVM2 logical volumes.**
  `partition::walk` and `partition::walk_path` hand disks or partitions to
  `disk_partitions::volumes::scan` (rust-disk-partitions 0.9) and return every
  readable disk, partition, md array and visible logical volume once as a
  `Volume` with a read-only `BlockSource`. Missing members mark a readable
  volume degraded, and damaged or unsupported devices are named in
  `Walk::refused` instead of being listed as plain volumes. Drivers get
  md/LVM transport detection from the skeleton without scanning code of their
  own.

- **The values each Windows driver must have to itself are recorded and
  checked.** `identity/family.tsv` holds them for the family,
  `scripts/check-identity.py` fails a driver that has a sibling's, and
  `scripts/side-by-side.ps1` adds or removes one driver and checks the others
  still work. `templates/README.md` lists what a new driver must generate.

- **`translate::volume_serial` makes a volume's serial number from its UUID.**

- **The winget manifests are generated per release.** `installer/update-winget.sh --tag v<X.Y.Z> --dist dist` writes `winget/v<X.Y.Z>/<Publisher>.<Package>*.yaml` with `PackageVersion`, `ReleaseDate`, both `InstallerUrl` values and `InstallerSha256` computed from the built `*-x64-Setup.exe` and `*-arm64-Setup.exe`. The release workflow runs it after both architecture builds and uploads the manifests as the `winget-manifests` artefact. The winget templates now carry placeholder release values instead of hard-coded reference values, and `templates/README.md` documents the helper and placeholders.

- **`FsBackend::PROBE_BYTES` says how far into a partition `detect` needs to
  see.** It defaults to 4096, so every existing backend probes exactly as
  before; a filesystem whose magic is further in, such as Btrfs at 64 KiB +
  0x40, declares its own. `probe::detect_at` is the one probe path the
  watcher and the service share, and it is tested on every host.

### Fixed

- **Installer templates are hardened.** The WinFsp.Launcher DACL grants Start/Stop/List only to LocalSystem and Built-in Administrators (`D:P(A;;RPWPLC;;;SY)(A;;RPWPLC;;;BA)`), the launcher command line and the foreground watcher pass `--ro`, and `Mount-Fs.ps1` defaults to read-only with a `-ReadWrite` switch.
- **Duplicate disk arrivals no longer leak mounts.** The watcher and service skip a disk that is already mounted, replace an existing mount key only after stopping or killing it, compare disk paths case-insensitively, and probe at most 32 GPT entries per disk.
- **Read-write image mounts hold an exclusive OS lock.** `FileSource::open_rw` takes an exclusive lock and `FileSource::open` a shared lock, so a second writer fails with a clear in-use error, readers share, locks release on drop, and Windows handles omit `FILE_SHARE_DELETE`.

- **A corrupt GPT no longer overflows the partition parser.** An entry array
  whose byte range does not fit in `u64` is an error naming its LBA; it
  panicked a debug build, and a release build wrapped and could accept a
  table elsewhere on the disk. An entry spanning LBA 0 to `u64::MAX` is
  dropped, where a release build listed it as a partition of 0 sectors.

- **An empty WinFsp SHA256 pin fails the bundle build and release
  workflow.** `installer/build.ps1` now throws when `$WinFspSha256` is
  empty unless `-AllowUnverifiedWinFsp` is passed explicitly for local
  development, and the release workflow runs
  `installer/check-winfsp-pin.ps1` before building or uploading. Its
  failure message names `$WinFspSha256` and
  `installer/update-winfsp-pin.sh --apply`; `templates/README.md` and the
  `build.ps1` header document the enforced behavior.

- **A corrupt GPT entry near 2^64 bytes no longer overflows the watcher, the
  service or `FileSource`.** An entry whose byte offset does not fit in `u64`
  is reported and never probed; it panicked a debug build, and a release
  build probed the start of the disk and could mount what it found there. On
  Windows, `read_at` and `write_at` return an error for a range ending past
  `i64::MAX`, the last file offset.

- **`customize.sh` rewrites the WinFsp release tag in `build.ps1`'s download
  URL.** `$WinFspUrl` stayed at `v2.1` regardless of `--winfsp-version`, so a
  pin from another WinFsp release downloaded an MSI from the wrong tag. The
  release tag now derives from `--winfsp-version`'s `<major>.<minor>`
  (`2.2.12345` -> `v2.2`), `--winfsp-tag` overrides it explicitly, and the
  default pin still downloads from `v2.1`. `templates/README.md` documents the
  flag and substitution row.

- **Windows raw-device writes are sector-aligned.** `FileSource::write_at`
  passed unaligned offsets and lengths straight to `seek_write`, which
  raw-disk handles reject. Unaligned writes now read-modify-write the
  surrounding sectors in a scratch buffer, preserve the bytes outside
  the requested range, clamp the rounded tail to the source size, and
  keep a single aligned write fast path for aligned ranges.

- **Partition parsing and probing use the source's logical sector
  size.** GPT header, entry array, MBR and EBR reads assumed 512-byte
  sectors, so a 4Kn disk was probed at the wrong offset and never
  detected or mounted. `BlockSource::sector_size` exposes the detected
  size (512 for regular files), `Partition` records the sector size it
  was parsed under, and the watcher and service probe at
  `start_lba * sector_size`.
- **The probe reads as far into a partition as the backend asks.** Both
  probe paths read a fixed 4 KiB, so a filesystem whose magic is past it
  was never detected and its disks were silently never auto-mounted. They
  now read `PROBE_BYTES`, rounded up to whole 4 KiB sectors so a raw
  512-byte or 4Kn device accepts the read.
- **`customize.sh` produces an installer that builds.** `Product.wxs`
  installed `Mount-Ext4.ps1` after the script had renamed it to
  `Mount-<Fs>.ps1`, because only lowercase `ext4` was substituted; the
  capitalised form is now replaced too, along with `Ext4Msi`,
  `Ext4WinDriver`, `Ext4Exe` and `MountAsExt4`.
- **`customize.sh` writes `--github-repo` as given.** Each substitution ran
  over the output of the ones before it, so the bare-owner rule rewrote
  `antimatter-studios/<name>` to `<publisher-id>/<name>`. Substitutions now
  go through placeholders no later rule matches, and the bare owner is the
  owner half of `--github-repo`.

## [0.2.2] — 2026-10-04

Patch rather than minor: the new `scan` module is additive, so nothing that
compiled against 0.2.1 stops compiling.

### Fixed

- **Disks attached before the watcher starts are mounted.** The service and
  the foreground watcher reacted only to `WM_DEVICECHANGE` arrivals, so a
  disk present at boot never produced one and stayed unmounted until it was
  replugged. Both now walk the present `GUID_DEVINTERFACE_DISK` interfaces
  when they start and probe each disk as if it had just arrived. The service
  also rescans on logon or console connect, because at boot there is no
  console session to mount into. A rescan skips disks that already hold a
  mount, and removal matches disk paths case-blind, because the set-up API
  lowercases the interface path the arrival notification spells in mixed
  case.

- **Logical partitions are listed.** `partition::list` read only the four
  primary MBR slots, so an extended partition (0x05, 0x0F, 0x85) came back
  as one opaque entry and every logical partition inside it was invisible
  — an ext4 root in a logical, the usual dual-boot BIOS layout, was never
  found. The EBR chain is now walked, the logicals follow the primaries in
  chain order, and the extended container itself is no longer listed. A
  corrupt chain (loop, out-of-range link, bad signature) ends the walk
  rather than the listing.

## [0.2.1] — 2026-09-04

Patch rather than minor: purely additive, so nothing that compiled
against 0.2.0 stops compiling.

### Added

- **`filetime_to_unix`** — the inverse of `unix_to_filetime`, which the
  drivers needed and had been writing themselves. Their copies were wrong
  in both directions: they returned `None` for any FILETIME predating the
  Unix epoch, which the caller reads as WinFSP's "leave unchanged"
  sentinel and so silently discards a time the user asked for, and they
  clamped anything past 2106 because they returned `u32` seconds.

  Here `None` means only the zero sentinel, and the return type is the
  signed `Timestamp`, so a pre-1970 time converts rather than vanishing.


## [0.2.0] — 2026-09-04

Two new public modules. Together they are what a driver needs in order to stop
being written against one specific filesystem reader, and the split between
them is deliberate: `translate` absorbs differences in how a value is
**represented**, `reader` absorbs differences in the **shape of the calls**.

### Added

- **`translate` — the POSIX-to-Windows conversions, written once.** Both
  drivers carried their own copies of `unix_to_filetime` and
  `winpath_to_unix`; the latter was byte-for-byte identical in both, which is
  the clearest possible case for lifting it rather than writing it a third
  time.

  It also carries the types that make those conversions safe to call.
  `NodeKind` exists because a naive `mode_to_attributes(mode: u16)` would have
  misclassified every EROFS directory: EROFS's `mode` carries no type bits, so
  a shared helper that reads them would have been silently wrong for one of
  its two callers while looking right.

- **`reader` — `FsReader` and `FsWriter`.** `FsBackend` is four constants and
  `detect()`, which covers the parts of a driver that only need to *name* the
  filesystem. It does not cover `mount.rs`, so each driver called its own
  reader's API directly at around thirty sites.

  `FsReader::Node` is an associated type, and that is the whole design.
  Whatever a reader must carry between "I resolved this path" and "now read
  from it" lives there, opaque to the skeleton — EROFS puts an inode in it,
  XFS puts an inode *and* the raw inode fork, because an XFS inode keeps its
  extents and inline data there. An abstraction that refused to carry those
  bytes would be wrong about XFS.

  Measured rather than assumed: copying `erofs-win-driver` into an XFS driver
  and renaming every identifier left a tree eight compile errors from
  building, and five of the eight were this.

  Reading and writing are separate traits because the drivers are — EROFS
  mounts a read-only format and gets its writability from an in-memory
  overlay, ext4 writes to the device. One trait would force the read-only
  driver to implement mutating methods it could only answer with an error.

- **`writable(&fs)?`**, the single point at which a mount's *permission* is
  checked before its *capability* is used. Implementing `FsWriter` says this
  reader has a write path; `is_writable()` says this mount was opened for
  writing. Both questions have to be asked, and `is_writable` has no default
  so that neither can be answered by accident.

### Fixed

- **`unix_to_filetime` takes signed seconds.** It took `u64`, and the comment
  explained at length why 64 bits rather than 32 while saying nothing about
  the sign — which is the other half. A Unix timestamp before 1970 is
  negative, and FILETIME represents it perfectly well: its epoch is 1601, 369
  years earlier than Unix's, so a negative Unix second is still a positive
  FILETIME. With an unsigned parameter the loss happened at the call site,
  before the function ran.

  `Timestamp::to_filetime` had been compensating with a hand-written branch
  for the negative case — a second implementation of one conversion. It is
  gone, and removing it is what made the tests honest: with the branch in
  place a mutation to the shared function was invisible, because the special
  case caught it first.

### Changed

- **The toolchain is pinned at 1.95.0.** CI ran `dtolnay/rust-toolchain@stable`
  with no `rust-toolchain.toml` to override it, so the compiler moved whenever
  upstream shipped. It did: clippy 1.98 added a lint that fires on
  `decode_utf16le` — code nobody touched — and `-D warnings` turned it into a
  hard failure on an unrelated pull request.

  Not a free choice: this crate is statically linked into the win-drivers
  alongside the `am-fs-*` drivers, and two crates built by different
  toolchains link two copies of `_rust_eh_personality`.

## [0.1.1] — 2026-05-29

Note that `Cargo.toml` was never bumped for this release and still read
`0.1.0`; the tag is the only record. Corrected from 0.2.0 onwards.

### Added

- Multi-OS check/test/clippy/fmt CI.
- `customize.sh` for consumer onboarding, and a Getting Started guide.
- Coverage for `device.rs` alignment and device-interface name parsing.

### Fixed

- **The `LINUX_FS` GUID's mixed-endian encoding**, which mis-identified Linux
  partitions.
- **Whole-disk probing before auto-mounting unpartitioned media**, so a
  superfloppy is recognised rather than skipped.
- `pub mod service` is exposed unconditionally, with the stub `run()` handling
  the no-feature and non-Windows builds.
- Watch and service unavailability messages agree with each other.
- The `Win32_Graphics_Gdi` feature is declared, which `WNDCLASSW` and
  `RegisterClassW` need.

## [0.1.0]

### Added

- Initial release, extracted from `ext4-win-driver`: the SCM dispatcher, the
  disk-arrival event pump, the partition walker, raw-device I/O with sector
  alignment, and drive-letter selection — the parts of a WinFSP driver that
  have nothing to do with which filesystem is being hosted.

[Unreleased]: https://github.com/antimatter-studios/winfsp-fs-skeleton/compare/v0.2.1...HEAD
[0.2.1]: https://github.com/antimatter-studios/winfsp-fs-skeleton/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/antimatter-studios/winfsp-fs-skeleton/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/antimatter-studios/winfsp-fs-skeleton/releases/tag/v0.1.1
