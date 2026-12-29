//! The partition walker's md/LVM path, against on-disk layouts made here.
//!
//! The layouts are mdadm 1.2 RAID1 and LVM2 PV/VG metadata. `rust-disk-partitions`
//! validates its reading of both against `mdadm`, `lvm2` and the Linux kernel
//! in its own oracle tests; these tests prove the skeleton's walker hands it
//! the devices and exposes the assembled volumes as usable `BlockSource`s.

use std::sync::Arc;

use crate::device::BlockSource;
use crate::partition::{walk, walk_path, Device};

struct Mem(Vec<u8>);

impl BlockSource for Mem {
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<()> {
        let start = usize::try_from(offset)
            .map_err(|_| std::io::Error::new(std::io::ErrorKind::InvalidInput, "offset"))?;
        let end = start
            .checked_add(buf.len())
            .filter(|&end| end <= self.0.len())
            .ok_or_else(|| std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "short read"))?;
        buf.copy_from_slice(&self.0[start..end]);
        Ok(())
    }

    fn size(&self) -> u64 {
        self.0.len() as u64
    }
}

fn read_all(src: &dyn BlockSource, len: usize) -> Vec<u8> {
    let mut buf = vec![0u8; len];
    src.read_at(0, &mut buf)
        .expect("read volume from the start");
    buf
}

const SECTOR: usize = 512;
const MD_MEMBER: usize = 1 << 20;
const MD_DATA_OFFSET: usize = 64 * 1024;
const MD_CHUNK: usize = 16 * 1024;

fn v1_checksum(sb: &[u8]) -> u32 {
    let mut sum: u64 = 0;
    let mut i = 0;
    while i + 4 <= sb.len() {
        if i != 216 {
            sum += u64::from(u32::from_le_bytes(sb[i..i + 4].try_into().unwrap()));
        }
        i += 4;
    }
    if i + 2 <= sb.len() {
        sum += u64::from(u16::from_le_bytes(sb[i..i + 2].try_into().unwrap()));
    }
    ((sum & 0xffff_ffff) + (sum >> 32)) as u32
}

/// An md 1.2 member for slot `slot` of a two-member RAID1 array, with `data`
/// at the start of the array. Both members carry the same bytes, as RAID1
/// mirrors them.
fn md_member(slot: u16, data: &[u8]) -> Vec<u8> {
    const LEVEL: u32 = 1;
    const N: u32 = 2;
    const DATA_SIZE: u64 = ((MD_MEMBER - MD_DATA_OFFSET) as u64) / SECTOR as u64;
    let mut b = vec![0u8; 4096];
    let put32 = |b: &mut [u8], at: usize, v: u32| b[at..at + 4].copy_from_slice(&v.to_le_bytes());
    let put64 = |b: &mut [u8], at: usize, v: u64| b[at..at + 8].copy_from_slice(&v.to_le_bytes());
    put32(&mut b, 0, 0xa92b_4efc);
    put32(&mut b, 4, 1);
    b[16..32].copy_from_slice(&[0xAB; 16]);
    b[32..38].copy_from_slice(b"host:0");
    put32(&mut b, 72, LEVEL);
    put32(&mut b, 76, 0);
    let chunk_sectors = (MD_CHUNK / SECTOR) as u64;
    put64(&mut b, 80, DATA_SIZE / chunk_sectors * chunk_sectors);
    put32(&mut b, 88, chunk_sectors as u32);
    put32(&mut b, 92, N);
    put64(&mut b, 128, (MD_DATA_OFFSET as u64) / SECTOR as u64);
    put64(&mut b, 136, DATA_SIZE);
    put64(&mut b, 144, 8);
    put32(&mut b, 160, u32::from(slot));
    put64(&mut b, 200, 7);
    put32(&mut b, 220, N);
    for s in 0..N as usize {
        b[256 + 2 * s..258 + 2 * s].copy_from_slice(&(s as u16).to_le_bytes());
    }
    let len = 256 + 2 * N as usize;
    let c = v1_checksum(&b[..len]);
    put32(&mut b, 216, c);

    let mut member = vec![0u8; MD_MEMBER];
    member[4096..8192].copy_from_slice(&b);
    assert!(data.len() <= MD_MEMBER - MD_DATA_OFFSET);
    member[MD_DATA_OFFSET..MD_DATA_OFFSET + data.len()].copy_from_slice(data);
    member
}

const LVM_DEV: usize = 4 << 20;
const LVM_PE_START: usize = 1 << 20;
const LVM_EXTENT_SECTORS: u64 = 128;
const LVM_EXTENT: usize = LVM_EXTENT_SECTORS as usize * SECTOR;
const LVM_MDA_START: usize = 4096;
const LVM_MDA_SIZE: usize = 64 * 1024;

fn lvm_crc(data: &[u8]) -> u32 {
    let mut crc = 0xf597_a6cfu32;
    for &b in data {
        crc ^= u32::from(b);
        for _ in 0..8 {
            crc = if crc & 1 != 0 {
                (crc >> 1) ^ 0xedb8_8320
            } else {
                crc >> 1
            };
        }
    }
    crc
}

fn put32(b: &mut [u8], at: usize, v: u32) {
    b[at..at + 4].copy_from_slice(&v.to_le_bytes());
}

fn put64(b: &mut [u8], at: usize, v: u64) {
    b[at..at + 8].copy_from_slice(&v.to_le_bytes());
}

/// A single-PV, single-LV LVM2 disk whose logical volume `vg0/data` maps
/// physical extent 0, with `data` written there.
fn lvm_disk(data: &[u8]) -> Vec<u8> {
    let pe_count = (LVM_DEV as u64 - LVM_PE_START as u64) / LVM_EXTENT as u64;
    let text = format!(
        "vg0 {{\n\
         id = \"vgvgvg-vgvg-vgvg-vgvg-vgvg-vgvg-vgvgvg\"\n\
         seqno = 1\n\
         extent_size = {LVM_EXTENT_SECTORS}\n\
         physical_volumes {{\n\
         pv0 {{\n\
         id = \"AAAAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAAAA\"\n\
         pe_start = {}\n\
         pe_count = {pe_count}\n\
         }}\n\
         }}\n\
         logical_volumes {{\n\
         data {{\n\
         id = \"lvdata\"\n\
         status = [\"READ\", \"WRITE\", \"VISIBLE\"]\n\
         segment1 {{\n\
         start_extent = 0\n\
         extent_count = 1\n\
         type = \"striped\"\n\
         stripe_count = 1\n\
         stripes = [\"pv0\", 0]\n\
         }}\n\
         }}\n\
         }}\n\
         }}\n\
         contents = \"Text Format Volume Group\"\n\
         version = 1\n",
        LVM_PE_START / SECTOR
    );
    let mut d = vec![0u8; LVM_DEV];
    let l = SECTOR;
    d[l..l + 8].copy_from_slice(b"LABELONE");
    put64(&mut d, l + 8, 1);
    put32(&mut d, l + 20, 32);
    d[l + 24..l + 32].copy_from_slice(b"LVM2 001");
    let h = l + 32;
    d[h..h + 32].copy_from_slice(&[b'A'; 32]);
    put64(&mut d, h + 32, LVM_DEV as u64);
    put64(&mut d, h + 40, LVM_PE_START as u64);
    put64(&mut d, h + 72, LVM_MDA_START as u64);
    put64(&mut d, h + 80, LVM_MDA_SIZE as u64);
    let crc = lvm_crc(&d[l + 20..l + SECTOR]);
    put32(&mut d, l + 16, crc);

    let m = LVM_MDA_START;
    d[m + 4..m + 20].copy_from_slice(b" LVM2 x[5A%r0N*>");
    put64(&mut d, m + 20, 1);
    put64(&mut d, m + 24, LVM_MDA_START as u64);
    put64(&mut d, m + 32, LVM_MDA_SIZE as u64);
    put64(&mut d, m + 40, SECTOR as u64);
    put64(&mut d, m + 48, text.len() as u64);
    put32(&mut d, m + 56, lvm_crc(text.as_bytes()));
    d[m + SECTOR..m + SECTOR + text.len()].copy_from_slice(text.as_bytes());
    let crc = lvm_crc(&d[m + 4..m + SECTOR]);
    put32(&mut d, m, crc);

    assert!(data.len() <= LVM_EXTENT);
    d[LVM_PE_START..LVM_PE_START + data.len()].copy_from_slice(data);
    d
}

fn mbr_disk(partition_bytes: &[u8]) -> Vec<u8> {
    const START: usize = 8;
    let sectors = partition_bytes.len() / SECTOR;
    let mut disk = vec![0u8; (START + sectors) * SECTOR];
    disk[510] = 0x55;
    disk[511] = 0xaa;
    let entry = 446;
    disk[entry + 4] = 0x83;
    put32(&mut disk, entry + 8, START as u32);
    put32(&mut disk, entry + 12, sectors as u32);
    disk[START * SECTOR..START * SECTOR + partition_bytes.len()].copy_from_slice(partition_bytes);
    disk
}

fn device(name: &str, bytes: Vec<u8>) -> Device {
    Device::from_source(name, Arc::new(Mem(bytes)))
}

const PAYLOAD: &[u8] = b"the volume's bytes, through the walker";

#[test]
fn an_md_array_over_two_disks_is_walked_and_reads_its_bytes() {
    let found = walk(vec![
        device("disk0", md_member(0, PAYLOAD)),
        device("disk1", md_member(1, PAYLOAD)),
    ]);
    assert!(found.refused.is_empty(), "{:?}", found.refused);
    assert_eq!(found.volumes.len(), 1, "{:?}", found.volumes);
    let volume = &found.volumes[0];
    assert_eq!(volume.name(), "md array host:0");
    assert!(!volume.is_degraded());
    assert_eq!(
        read_all(volume.source().as_ref(), PAYLOAD.len()),
        PAYLOAD,
        "the assembled array did not read the mirrored data"
    );
}

#[test]
fn a_degraded_md_array_still_opens_and_says_it_is_degraded() {
    let found = walk(vec![device("disk0", md_member(0, PAYLOAD))]);
    assert!(found.refused.is_empty(), "{:?}", found.refused);
    assert_eq!(found.volumes.len(), 1, "{:?}", found.volumes);
    let volume = &found.volumes[0];
    assert_eq!(volume.name(), "md array host:0");
    assert!(volume.is_degraded(), "one of two members was missing");
    assert_eq!(
        read_all(volume.source().as_ref(), PAYLOAD.len()),
        PAYLOAD,
        "the degraded RAID1 did not read the surviving member"
    );
}

#[test]
fn an_md_member_inside_an_mbr_partition_is_found_by_the_walker() {
    let member = md_member(0, PAYLOAD);
    let found = walk(vec![device("disk", mbr_disk(&member))]);
    assert!(found.refused.is_empty(), "{:?}", found.refused);
    assert_eq!(found.volumes.len(), 1, "{:?}", found.volumes);
    let volume = &found.volumes[0];
    assert_eq!(volume.name(), "md array host:0");
    assert!(volume.is_degraded());
    assert_eq!(read_all(volume.source().as_ref(), PAYLOAD.len()), PAYLOAD);
}

#[test]
fn an_lvm_logical_volume_is_walked_from_a_path_and_reads_its_bytes() {
    let image = lvm_disk(PAYLOAD);
    let path = std::env::temp_dir().join(format!(
        "winfsp_skeleton_lvm_{}_{}.img",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::write(&path, &image).unwrap();
    let found = walk_path(&path);
    std::fs::remove_file(&path).ok();
    let found = found.expect("walk the LVM image");
    assert!(found.refused.is_empty(), "{:?}", found.refused);
    assert_eq!(found.volumes.len(), 1, "{:?}", found.volumes);
    let volume = &found.volumes[0];
    assert_eq!(volume.name(), "vg0/data");
    assert!(!volume.is_degraded());
    assert_eq!(read_all(volume.source().as_ref(), PAYLOAD.len()), PAYLOAD);
}

#[test]
fn plain_partitions_and_unpartitioned_disks_are_still_volumes() {
    let mut part = vec![0u8; 64 * SECTOR];
    part[0] = 0x5a;
    part[100] = 0xa5;
    let found = walk(vec![device("disk", mbr_disk(&part))]);
    assert!(found.refused.is_empty(), "{:?}", found.refused);
    assert_eq!(found.volumes.len(), 1, "{:?}", found.volumes);
    let volume = &found.volumes[0];
    assert_eq!(volume.name(), "disk partition 1");
    assert_eq!(volume.source().size(), part.len() as u64);
    assert_eq!(read_all(volume.source().as_ref(), part.len()), part);

    let mut whole = vec![0u8; 64 * SECTOR];
    whole[0] = 0x11;
    whole[SECTOR + 7] = 0x22;
    let found = walk(vec![device("whole", whole.clone())]);
    assert!(found.refused.is_empty(), "{:?}", found.refused);
    assert_eq!(found.volumes.len(), 1, "{:?}", found.volumes);
    assert_eq!(found.volumes[0].name(), "whole");
    assert_eq!(found.volumes[0].source().size(), whole.len() as u64);
    assert_eq!(
        read_all(found.volumes[0].source().as_ref(), whole.len()),
        whole
    );
}

#[test]
fn a_damaged_md_member_is_refused_and_not_listed_as_a_plain_volume() {
    let mut member = md_member(0, PAYLOAD);
    member[4096 + 100] ^= 0xff;
    let found = walk(vec![device("disk", member)]);
    assert!(found.volumes.is_empty(), "{:?}", found.volumes);
    assert_eq!(found.refused.len(), 1, "{:?}", found.refused);
    let error = found.refused[0].to_string();
    assert!(
        error.contains("md member disk"),
        "refusal did not name the member: {error}"
    );
}
