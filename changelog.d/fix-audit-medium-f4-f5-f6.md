### Fixed

- **Installer templates are hardened.** The WinFsp.Launcher DACL grants Start/Stop/List only to LocalSystem and Built-in Administrators (`D:P(A;;RPWPLC;;;SY)(A;;RPWPLC;;;BA)`), the launcher command line and the foreground watcher pass `--ro`, and `Mount-Fs.ps1` defaults to read-only with a `-ReadWrite` switch.
- **Duplicate disk arrivals no longer leak mounts.** The watcher and service skip a disk that is already mounted, replace an existing mount key only after stopping or killing it, compare disk paths case-insensitively, and probe at most 32 GPT entries per disk.
- **Read-write image mounts hold an exclusive OS lock.** `FileSource::open_rw` takes an exclusive lock and `FileSource::open` a shared lock, so a second writer fails with a clear in-use error, readers share, locks release on drop, and Windows handles omit `FILE_SHARE_DELETE`.
