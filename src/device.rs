//! Block-source abstraction for the CLI.
//!
//! `BlockSource` is a tiny `read_at(offset, buf)` + `size()` trait. The
//! single implementation, [`FileSource`], wraps `std::fs::File` and uses
//! positional reads (`pread` on Unix, `ReadFile` with `OVERLAPPED` on
//! Windows) so it's safe to share across threads without a `Mutex`.
//!
//! [`FileSource::open_rw`] takes an exclusive OS lock and
//! [`FileSource::open`] a shared lock: a second writer is refused clearly,
//! readers share the image, and the lock is released when the source drops
//! (including on an error while opening).
//!
//! On Windows, [`FileSource::open`] additionally:
//!   - opens with `FILE_SHARE_READ | FILE_SHARE_WRITE` (not
//!     `FILE_SHARE_DELETE`, so a mounted image cannot be unlinked or
//!     replaced underneath the mount);
//!   - falls back to `IOCTL_DISK_GET_LENGTH_INFO` when `metadata().len()`
//!     reports 0 (raw devices like `\\.\X:` and `\\.\PhysicalDriveN`).
//!
//! On Unix, raw block devices are out of scope for now — the use case is
//! Windows. macOS regular files Just Work for the test images we exercise
//! during development.

use anyhow::{Context, Result};
use std::fs::File;
use std::path::Path;

/// Random-access read source. `Send + Sync` so it can sit behind an `Arc`
/// shared between the CLI and the C ABI's read callback.
///
/// `write_at` and `flush` are optional. The default impls return an error
/// so existing read-only impls don't need to change. Implementors that
/// open the underlying handle for write should override them.
pub trait BlockSource: Send + Sync {
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<()>;
    fn size(&self) -> u64;

    /// Logical sector size in bytes used to interpret MBR/GPT LBAs.
    /// Defaults to 512, the fallback for regular-file images; raw
    /// devices override this with their detected logical sector size.
    fn sector_size(&self) -> u64 {
        512
    }

    /// Write `buf` at `offset`. Default = NotConnected so a RW callback
    /// fed a read-only `BlockSource` fails fast instead of corrupting.
    fn write_at(&self, _offset: u64, _buf: &[u8]) -> std::io::Result<()> {
        Err(std::io::Error::new(
            std::io::ErrorKind::Unsupported,
            "write_at: BlockSource is read-only",
        ))
    }

    /// Flush buffered writes to the underlying device. Default = no-op
    /// success (RO sources have nothing to flush).
    fn flush(&self) -> std::io::Result<()> {
        Ok(())
    }
}

#[cfg(all(test, windows))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum IoTrace {
    Read { offset: u64, len: usize },
    Write { offset: u64, len: usize },
}

/// The whole-sector range of a file that covers a requested one.
#[cfg(any(windows, test))]
#[derive(Debug, PartialEq, Eq)]
struct SectorSpan {
    /// Where the request ends.
    end: u64,
    /// The request's start, rounded down to a sector.
    aligned_offset: u64,
    /// The request's end, rounded up to a sector.
    aligned_end: u64,
}

/// The sectors that cover `len` bytes at `offset`. `sector` is a power of
/// two; 1 leaves the range as it is.
///
/// Windows file offsets are signed, so a range ending past `i64::MAX` is
/// an error. It must not reach the system call: some take the offsets -1
/// and -2 to mean the end of the file and the handle's current position.
#[cfg(any(windows, test))]
fn sector_span(offset: u64, len: usize, sector: u64) -> std::io::Result<SectorSpan> {
    let end = offset
        .checked_add(len as u64)
        .filter(|&end| end <= i64::MAX as u64)
        .ok_or_else(|| {
            std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                format!("{len} bytes at offset {offset} end past the last file offset"),
            )
        })?;
    Ok(SectorSpan {
        end,
        aligned_offset: offset & !(sector - 1),
        aligned_end: (end + sector - 1) & !(sector - 1),
    })
}

/// File-backed source. Works for regular files everywhere and for raw
/// Windows devices (`\\.\X:`, `\\.\PhysicalDriveN`).
pub struct FileSource {
    file: File,
    size: u64,
    writable: bool,
    /// Required IO alignment in bytes. `1` for regular files (no
    /// constraint); for raw Windows devices we set it to the device's
    /// physical sector size (512 on classic drives, 4096 on advanced
    /// format / 4Kn). Read and write paths round down/up to this
    /// granularity because Windows raw-disk handles reject `ReadFile`
    /// and `WriteFile` calls whose offset or length isn't a multiple
    /// of the sector size.
    sector: u64,
    #[cfg(all(test, windows))]
    io_log: std::sync::Mutex<Vec<IoTrace>>,
}

impl FileSource {
    /// Open read-only.
    pub fn open(path: &Path) -> Result<Self> {
        let file = open_with_share(path, false)?;
        lock_source(&file, false, path)?;
        let size = compute_size(&file).with_context(|| format!("sizing {path:?}"))?;
        let sector = detect_sector_alignment(&file);
        Ok(Self {
            file,
            size,
            writable: false,
            sector,
            #[cfg(all(test, windows))]
            io_log: std::sync::Mutex::new(Vec::new()),
        })
    }

    /// Open read-write with an exclusive lock, so a second writer fails
    /// with a clear "already in use" error. On Windows opens with
    /// `FILE_SHARE_READ | FILE_SHARE_WRITE` (no delete sharing) plus
    /// `.write(true)`. On Unix this is `OpenOptions::new().read(true).write(true)`.
    pub fn open_rw(path: &Path) -> Result<Self> {
        let file = open_with_share(path, true)?;
        lock_source(&file, true, path)?;
        let size = compute_size(&file).with_context(|| format!("sizing {path:?}"))?;
        let sector = detect_sector_alignment(&file);
        Ok(Self {
            file,
            size,
            writable: true,
            sector,
            #[cfg(all(test, windows))]
            io_log: std::sync::Mutex::new(Vec::new()),
        })
    }

    /// Test-only: open a regular file read-write but force a non-trivial
    /// sector size so the slow alignment paths in `read_at` and
    /// `write_at` are exercised on hosts where
    /// `IOCTL_DISK_GET_DRIVE_GEOMETRY_EX` doesn't apply.
    #[cfg(test)]
    pub(crate) fn open_with_sector(path: &Path, sector: u64) -> Result<Self> {
        let file = open_with_share(path, true)?;
        lock_source(&file, true, path)?;
        let size = compute_size(&file).with_context(|| format!("sizing {path:?}"))?;
        Ok(Self {
            file,
            size,
            writable: true,
            sector,
            #[cfg(all(test, windows))]
            io_log: std::sync::Mutex::new(Vec::new()),
        })
    }

    #[cfg(windows)]
    fn seek_read_logged(&self, buf: &mut [u8], offset: u64) -> std::io::Result<usize> {
        use std::os::windows::fs::FileExt;
        #[cfg(test)]
        self.io_log.lock().unwrap().push(IoTrace::Read {
            offset,
            len: buf.len(),
        });
        self.file.seek_read(buf, offset)
    }

    #[cfg(windows)]
    fn seek_write_logged(&self, buf: &[u8], offset: u64) -> std::io::Result<usize> {
        use std::os::windows::fs::FileExt;
        #[cfg(test)]
        self.io_log.lock().unwrap().push(IoTrace::Write {
            offset,
            len: buf.len(),
        });
        self.file.seek_write(buf, offset)
    }
}

impl BlockSource for FileSource {
    fn size(&self) -> u64 {
        self.size
    }

    fn sector_size(&self) -> u64 {
        if self.sector > 1 {
            self.sector
        } else {
            512
        }
    }

    #[cfg(unix)]
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<()> {
        use std::os::unix::fs::FileExt;
        self.file.read_exact_at(buf, offset)
    }

    #[cfg(windows)]
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<()> {
        // Fast path: regular files (sector == 1) or raw-device reads
        // that happen to already be sector-aligned. Avoids the bounce
        // buffer + memcpy for the common case.
        let SectorSpan {
            aligned_offset,
            aligned_end,
            ..
        } = sector_span(offset, buf.len(), self.sector)?;
        let aligned_len_needed = aligned_end - aligned_offset;
        if self.sector == 1 || (aligned_offset == offset && aligned_len_needed == buf.len() as u64)
        {
            let mut total = 0usize;
            while total < buf.len() {
                let n = self.seek_read_logged(&mut buf[total..], offset + total as u64)?;
                if n == 0 {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::UnexpectedEof,
                        "short read",
                    ));
                }
                total += n;
            }
            return Ok(());
        }

        // Slow path: raw-device read that isn't sector-aligned. Round
        // offset down + length up to the device's sector size, read
        // into a scratch buffer, then memcpy the requested range out.
        // The overhead is at most one extra sector at each end --
        // negligible next to the syscall + DMA cost.
        let mut scratch = vec![0u8; aligned_len_needed as usize];
        let mut total = 0usize;
        while total < scratch.len() {
            let n = self.seek_read_logged(&mut scratch[total..], aligned_offset + total as u64)?;
            if n == 0 {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::UnexpectedEof,
                    "short read",
                ));
            }
            total += n;
        }
        let copy_start = (offset - aligned_offset) as usize;
        buf.copy_from_slice(&scratch[copy_start..copy_start + buf.len()]);
        Ok(())
    }

    #[cfg(unix)]
    fn write_at(&self, offset: u64, buf: &[u8]) -> std::io::Result<()> {
        use std::os::unix::fs::FileExt;
        if !self.writable {
            return Err(std::io::Error::new(
                std::io::ErrorKind::PermissionDenied,
                "FileSource opened read-only",
            ));
        }
        self.file.write_all_at(buf, offset)
    }

    #[cfg(windows)]
    fn write_at(&self, offset: u64, buf: &[u8]) -> std::io::Result<()> {
        if !self.writable {
            return Err(std::io::Error::new(
                std::io::ErrorKind::PermissionDenied,
                "FileSource opened read-only",
            ));
        }
        if buf.is_empty() {
            return Ok(());
        }

        // Fast path: regular files (sector == 1) or raw-device writes
        // that already cover whole sectors. One aligned write, no
        // read-modify-write.
        let SectorSpan {
            end,
            aligned_offset,
            aligned_end,
        } = sector_span(offset, buf.len(), self.sector)?;
        if self.sector == 1 || (aligned_offset == offset && aligned_end == end) {
            let mut total = 0usize;
            while total < buf.len() {
                let n = self.seek_write_logged(&buf[total..], offset + total as u64)?;
                if n == 0 {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::WriteZero,
                        "short write",
                    ));
                }
                total += n;
            }
            return Ok(());
        }

        // Slow path: raw-device write that isn't sector-aligned. Round
        // offset down + length up to the sector size, read the existing
        // bytes into a scratch buffer, overlay the requested range, and
        // write the whole aligned span back. Clamp the tail to the
        // source's size so rounding up never writes past the end.
        let write_end = if end <= self.size {
            aligned_end.min(self.size)
        } else {
            aligned_end
        };
        let mut scratch = vec![0u8; (write_end - aligned_offset) as usize];
        let mut total = 0usize;
        while total < scratch.len() {
            let n = self.seek_read_logged(&mut scratch[total..], aligned_offset + total as u64)?;
            if n == 0 {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::UnexpectedEof,
                    "short read",
                ));
            }
            total += n;
        }
        let copy_start = (offset - aligned_offset) as usize;
        scratch[copy_start..copy_start + buf.len()].copy_from_slice(buf);
        let mut total = 0usize;
        while total < scratch.len() {
            let n = self.seek_write_logged(&scratch[total..], aligned_offset + total as u64)?;
            if n == 0 {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::WriteZero,
                    "short write",
                ));
            }
            total += n;
        }
        Ok(())
    }

    fn flush(&self) -> std::io::Result<()> {
        if !self.writable {
            return Ok(());
        }
        self.file.sync_data()
    }
}

// ---------------------------------------------------------------------------
// Platform-specific opening + sizing
// ---------------------------------------------------------------------------

/// Take the OS advisory lock for a source: exclusive for a writer, shared
/// for a reader. The `File` owns the lock; dropping it (including when a
/// later open step fails) releases it.
fn lock_source(file: &File, write: bool, path: &Path) -> Result<()> {
    let outcome = if write {
        file.try_lock()
    } else {
        file.try_lock_shared()
    };
    match outcome {
        Ok(()) => Ok(()),
        Err(std::fs::TryLockError::WouldBlock) => Err(anyhow::anyhow!(
            "{path:?} is already in use by another mount; a read-write mount needs an exclusive lock"
        )),
        Err(std::fs::TryLockError::Error(e)) => {
            Err(anyhow::Error::new(e).context(format!("locking {path:?}")))
        }
    }
}

#[cfg(unix)]
fn open_with_share(path: &Path, write: bool) -> Result<File> {
    use std::fs::OpenOptions;
    OpenOptions::new()
        .read(true)
        .write(write)
        .open(path)
        .with_context(|| format!("opening {path:?}"))
}

#[cfg(windows)]
fn open_with_share(path: &Path, write: bool) -> Result<File> {
    use std::fs::OpenOptions;
    use std::os::windows::fs::OpenOptionsExt;
    // FILE_SHARE_READ | FILE_SHARE_WRITE = 3. Share read/write so readers
    // and the lock error can be checked, but not delete: a mounted image
    // must not be unlinked or replaced while open.
    OpenOptions::new()
        .read(true)
        .write(write)
        .share_mode(0x3)
        .open(path)
        .with_context(|| format!("opening {path:?}"))
}

#[cfg(unix)]
fn compute_size(file: &File) -> Result<u64> {
    use std::io::{Seek, SeekFrom};
    if let Ok(m) = file.metadata() {
        let len = m.len();
        if len > 0 {
            return Ok(len);
        }
    }
    // Block-device sizing on Unix needs platform-specific ioctls (Linux:
    // BLKGETSIZE64, macOS: DKIOCGETBLOCKCOUNT). Out of scope -- the goal
    // is Windows. Best effort: seek-to-end.
    let mut f = file.try_clone()?;
    Ok(f.seek(SeekFrom::End(0))?)
}

/// Required IO alignment in bytes. `1` means "no constraint" -- regular
/// files behave that way. For raw Windows devices (`\\.\X:`,
/// `\\.\PhysicalDriveN`) we query the device's logical sector size via
/// `IOCTL_DISK_GET_DRIVE_GEOMETRY_EX` and round to that. The IOCTL
/// fails on regular files, which is how we distinguish the two.
#[cfg(unix)]
fn detect_sector_alignment(_file: &File) -> u64 {
    1
}

#[cfg(windows)]
fn compute_size(file: &File) -> Result<u64> {
    if let Ok(m) = file.metadata() {
        let len = m.len();
        if len > 0 {
            return Ok(len);
        }
    }
    win32_device_size(file)
}

#[cfg(windows)]
fn win32_device_size(file: &File) -> Result<u64> {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::System::Ioctl::{GET_LENGTH_INFORMATION, IOCTL_DISK_GET_LENGTH_INFO};
    use windows_sys::Win32::System::IO::DeviceIoControl;
    let mut info: GET_LENGTH_INFORMATION = unsafe { std::mem::zeroed() };
    let mut returned: u32 = 0;
    let ok = unsafe {
        DeviceIoControl(
            file.as_raw_handle() as _,
            IOCTL_DISK_GET_LENGTH_INFO,
            std::ptr::null_mut(),
            0,
            &mut info as *mut _ as *mut _,
            std::mem::size_of::<GET_LENGTH_INFORMATION>() as u32,
            &mut returned,
            std::ptr::null_mut(),
        )
    };
    if ok == 0 {
        return Err(std::io::Error::last_os_error()).context("IOCTL_DISK_GET_LENGTH_INFO");
    }
    Ok(info.Length as u64)
}

/// Probe `IOCTL_DISK_GET_DRIVE_GEOMETRY_EX` to find the device's
/// logical sector size. Returns 1 (i.e. "no alignment constraint")
/// when the IOCTL fails -- which is what we want for regular files.
#[cfg(windows)]
fn detect_sector_alignment(file: &File) -> u64 {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::System::Ioctl::{DISK_GEOMETRY_EX, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX};
    use windows_sys::Win32::System::IO::DeviceIoControl;

    let mut g: DISK_GEOMETRY_EX = unsafe { std::mem::zeroed() };
    let mut returned: u32 = 0;
    let ok = unsafe {
        DeviceIoControl(
            file.as_raw_handle() as _,
            IOCTL_DISK_GET_DRIVE_GEOMETRY_EX,
            std::ptr::null_mut(),
            0,
            &mut g as *mut _ as *mut _,
            std::mem::size_of::<DISK_GEOMETRY_EX>() as u32,
            &mut returned,
            std::ptr::null_mut(),
        )
    };
    if ok == 0 {
        // Regular file (or other non-disk handle). No alignment
        // constraint at all.
        return 1;
    }
    let bps = g.Geometry.BytesPerSector;
    if bps == 0 || (bps & (bps - 1)) != 0 {
        // Defensive: only accept power-of-two sector sizes.
        return 512;
    }
    bps as u64
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    /// Build a tempfile with a deterministic byte pattern so reads can
    /// be checked against `expected_byte(offset)`.
    fn tempfile_with_pattern(len: usize) -> (tempfile::NamedTempFile, Vec<u8>) {
        let mut f = tempfile::NamedTempFile::new().expect("tempfile");
        let bytes: Vec<u8> = (0..len)
            .map(|i| (i as u8).wrapping_mul(7).wrapping_add(13))
            .collect();
        f.write_all(&bytes).expect("write");
        f.flush().expect("flush");
        (f, bytes)
    }

    /// Regular files get sector == 1 so every read goes through the
    /// fast path. This proves the basic FileSource round-trips bytes.
    #[test]
    fn fast_path_regular_file() {
        let (tf, bytes) = tempfile_with_pattern(8192);
        let src = FileSource::open(tf.path()).expect("open");
        assert_eq!(src.size(), bytes.len() as u64);
        let mut buf = vec![0u8; 4096];
        src.read_at(1024, &mut buf).expect("read");
        assert_eq!(&buf[..], &bytes[1024..1024 + 4096]);
    }

    /// A read-write mount takes an exclusive lock: a second writer is
    /// refused, read-only readers share the image with each other, and
    /// dropping a source releases the lock for the next one.
    #[test]
    fn one_writer_and_shared_readers_are_enforced() {
        let (tf, _) = tempfile_with_pattern(4096);
        let ro1 = FileSource::open(tf.path()).expect("first reader");
        let ro2 = FileSource::open(tf.path()).expect("second shared reader");
        drop(ro1);
        drop(ro2);

        let rw1 = FileSource::open_rw(tf.path()).expect("first writer");
        let err = match FileSource::open_rw(tf.path()) {
            Ok(_) => panic!("second writer was accepted"),
            Err(e) => e,
        };
        let message = format!("{err:#}");
        assert!(
            message.contains("in use") || message.contains("locked"),
            "second writer error does not say why: {message}"
        );
        drop(rw1);

        let _rw2 = FileSource::open_rw(tf.path()).expect("lock released on drop");
    }

    /// Read past EOF must error rather than silently returning short
    /// data. The fast-path loop breaks on `n == 0` -> UnexpectedEof.
    #[test]
    fn read_past_eof_errors() {
        let (tf, bytes) = tempfile_with_pattern(2048);
        let src = FileSource::open(tf.path()).expect("open");
        let mut buf = vec![0u8; 1024];
        let r = src.read_at(bytes.len() as u64, &mut buf);
        assert!(r.is_err(), "read at EOF should error, got {r:?}");
    }

    /// `(offset, len)` of ranges no file has. Most end past `u64::MAX`;
    /// the others end past `i64::MAX`, the last offset Windows has.
    const IMPOSSIBLE_RANGES: [(u64, usize); 6] = [
        // The last sector that starts below 2^64, as a probe reads it.
        (u64::MAX - 511, 4096),
        // Misaligned, and a wrapped end is small enough to look valid.
        (u64::MAX - 99, 200),
        // The end fits in u64, but rounding it up to a sector does not.
        (u64::MAX - 99, 50),
        // Windows gives these two offsets, -1 and -2, a meaning of their
        // own: the end of the file, and the handle's current position.
        (u64::MAX, 4),
        (u64::MAX - 1, 4),
        // The same, with an end that fits in u64.
        (u64::MAX - 1, 1),
    ];

    #[test]
    fn a_range_ending_past_the_last_file_offset_has_no_sector_span() {
        for sector in [1, 512, 4096] {
            for (offset, len) in IMPOSSIBLE_RANGES {
                let span = sector_span(offset, len, sector);
                assert!(
                    span.is_err(),
                    "{len} bytes at {offset} in {sector}-byte sectors: {span:?}"
                );
            }
        }
    }

    #[test]
    fn a_sector_span_covers_the_request_in_whole_sectors() {
        let span = |offset, len, sector| {
            let s = sector_span(offset, len, sector).expect("a valid range");
            (s.aligned_offset, s.end, s.aligned_end)
        };
        assert_eq!(span(100, 50, 1), (100, 150, 150));
        assert_eq!(span(4096, 4096, 4096), (4096, 8192, 8192));
        assert_eq!(span(100, 4096, 4096), (0, 4196, 8192));
        assert_eq!(span(512, 10, 512), (512, 522, 1024));
    }

    /// `FileSource` on a regular file, then with each sector size forced:
    /// an impossible range is an error, and no I/O is asked of Windows.
    #[cfg(windows)]
    fn assert_impossible_ranges_are_refused(
        io: impl Fn(&FileSource, u64, usize) -> std::io::Result<()>,
    ) {
        for sector in [None, Some(512), Some(4096)] {
            for (offset, len) in IMPOSSIBLE_RANGES {
                let (tf, original) = tempfile_with_pattern(16384);
                let src = match sector {
                    None => FileSource::open_rw(tf.path()),
                    Some(s) => FileSource::open_with_sector(tf.path(), s),
                }
                .expect("open");
                let case = format!("{len} bytes at {offset}, sector {sector:?}");
                let outcome = io(&src, offset, len);
                assert!(outcome.is_err(), "{case}: accepted");
                let log = src.io_log.lock().unwrap();
                assert!(log.is_empty(), "{case}: reached the file: {log:?}");
                drop(log);
                drop(src);
                let after = std::fs::read(tf.path()).expect("read back");
                assert!(after == original, "{case}: the file changed");
            }
        }
    }

    #[cfg(windows)]
    #[test]
    fn read_at_refuses_a_range_ending_past_the_last_file_offset() {
        assert_impossible_ranges_are_refused(|src, offset, len| {
            src.read_at(offset, &mut vec![0u8; len])
        });
    }

    #[cfg(windows)]
    #[test]
    fn write_at_refuses_a_range_ending_past_the_last_file_offset() {
        assert_impossible_ranges_are_refused(|src, offset, len| {
            src.write_at(offset, &vec![0xA5u8; len])
        });
    }

    // The slow path (alignment rounding + scratch buffer) lives only
    // on `#[cfg(windows)]` -- the unix impl always calls
    // `read_exact_at`, ignoring `sector`. The tests below exercise
    // that path and so are gated to Windows. macOS / Linux runs of
    // `cargo test --lib` skip them.
    #[cfg(windows)]
    #[test]
    fn slow_path_offset_aligned_len_aligned() {
        let (tf, bytes) = tempfile_with_pattern(8192);
        let src = FileSource::open_with_sector(tf.path(), 4096).expect("open");
        let mut buf = vec![0u8; 4096];
        src.read_at(0, &mut buf).expect("read");
        assert_eq!(&buf[..], &bytes[..4096]);
    }

    #[cfg(windows)]
    #[test]
    fn slow_path_offset_misaligned_len_aligned() {
        let (tf, bytes) = tempfile_with_pattern(16384);
        let src = FileSource::open_with_sector(tf.path(), 4096).expect("open");
        let mut buf = vec![0u8; 4096];
        // offset 100 is not aligned to 4096.
        src.read_at(100, &mut buf).expect("read");
        assert_eq!(&buf[..], &bytes[100..100 + 4096]);
    }

    #[cfg(windows)]
    #[test]
    fn slow_path_offset_aligned_len_misaligned() {
        let (tf, bytes) = tempfile_with_pattern(16384);
        let src = FileSource::open_with_sector(tf.path(), 4096).expect("open");
        let mut buf = vec![0u8; 1000]; // not aligned
        src.read_at(4096, &mut buf).expect("read");
        assert_eq!(&buf[..], &bytes[4096..4096 + 1000]);
    }

    #[cfg(windows)]
    #[test]
    fn slow_path_both_misaligned() {
        let (tf, bytes) = tempfile_with_pattern(16384);
        let src = FileSource::open_with_sector(tf.path(), 4096).expect("open");
        let mut buf = vec![0u8; 1234];
        src.read_at(50, &mut buf).expect("read");
        assert_eq!(&buf[..], &bytes[50..50 + 1234]);
    }

    #[cfg(windows)]
    fn assert_write_case(offset: usize, payload: &[u8], single_write: bool) {
        const SECTOR: u64 = 4096;
        let (tf, original) = tempfile_with_pattern(16384);
        let mut expected = original.clone();
        expected[offset..offset + payload.len()].copy_from_slice(payload);

        let src = FileSource::open_with_sector(tf.path(), SECTOR).expect("open");
        src.write_at(offset as u64, payload).expect("write");
        let log = src.io_log.lock().unwrap();
        let writes: Vec<_> = log
            .iter()
            .filter_map(|entry| match entry {
                IoTrace::Write { offset, len } => Some((*offset, *len)),
                IoTrace::Read { .. } => None,
            })
            .collect();
        let reads: Vec<_> = log
            .iter()
            .filter_map(|entry| match entry {
                IoTrace::Read { offset, len } => Some((*offset, *len)),
                IoTrace::Write { .. } => None,
            })
            .collect();

        assert!(!writes.is_empty(), "write issued no raw writes");
        for (raw_offset, raw_len) in &writes {
            assert_eq!(
                *raw_offset % SECTOR,
                0,
                "raw write offset {raw_offset} is not sector-aligned"
            );
            assert_eq!(
                *raw_len as u64 % SECTOR,
                0,
                "raw write length {raw_len} is not sector-aligned"
            );
        }
        for (raw_offset, raw_len) in &reads {
            assert_eq!(
                *raw_offset % SECTOR,
                0,
                "raw read offset {raw_offset} is not sector-aligned"
            );
            assert_eq!(
                *raw_len as u64 % SECTOR,
                0,
                "raw read length {raw_len} is not sector-aligned"
            );
        }
        if single_write {
            assert_eq!(writes.len(), 1, "aligned write should be one call");
            assert!(reads.is_empty(), "aligned write should not read first");
        } else {
            assert!(!reads.is_empty(), "unaligned write should read first");
        }
        drop(log);
        drop(src);
        let actual = std::fs::read(tf.path()).expect("read back");
        assert_eq!(actual, expected, "file bytes differ at offset {offset}");
    }

    #[cfg(windows)]
    #[test]
    fn write_path_aligned_offset_aligned_length() {
        let payload = vec![0xA5u8; 4096];
        assert_write_case(4096, &payload, true);
    }

    #[cfg(windows)]
    #[test]
    fn write_path_misaligned_offset() {
        let payload = vec![0x5Au8; 4096];
        assert_write_case(100, &payload, false);
    }

    #[cfg(windows)]
    #[test]
    fn write_path_misaligned_length() {
        let payload = vec![0x3Cu8; 1000];
        assert_write_case(4096, &payload, false);
    }

    #[cfg(windows)]
    #[test]
    fn write_path_both_misaligned() {
        let payload = vec![0x77u8; 1234];
        assert_write_case(50, &payload, false);
    }

    #[cfg(windows)]
    #[test]
    fn write_path_spanning_two_sectors() {
        let payload: Vec<u8> = (0..6144).map(|i| (i as u8).wrapping_mul(11)).collect();
        assert_write_case(2048, &payload, false);
    }
}
