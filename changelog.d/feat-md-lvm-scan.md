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
