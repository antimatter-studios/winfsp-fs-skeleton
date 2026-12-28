//! Mount bookkeeping shared by the watcher and the service.
//!
//! A mount is keyed by `(disk_device_path, partition_number)`. Duplicate
//! arrival notifications for the same disk or partition must not overwrite
//! a live mount without stopping it first, and device paths compare
//! case-insensitively (see [`crate::scan::same_device`]).

use std::collections::HashMap;

use crate::scan::same_device;

/// Mounts keyed by `(disk_device_path, partition_number)`.
pub struct MountTable<M> {
    entries: HashMap<(String, usize), M>,
}

impl<M> Default for MountTable<M> {
    fn default() -> Self {
        Self {
            entries: HashMap::new(),
        }
    }
}

impl<M> MountTable<M> {
    /// Whether any partition of `disk_path` is currently mounted.
    pub fn contains_disk(&self, disk_path: &str) -> bool {
        self.entries.keys().any(|(d, _)| same_device(d, disk_path))
    }

    /// Insert a mount, returning the mount it replaced under the same
    /// logical key, if any.
    pub fn insert(&mut self, disk_path: &str, partition: usize, mount: M) -> Option<M> {
        let existing = self
            .entries
            .keys()
            .find(|(d, n)| *n == partition && same_device(d, disk_path))
            .cloned();
        let replaced = existing.and_then(|k| self.entries.remove(&k));
        self.entries
            .insert((disk_path.to_string(), partition), mount);
        replaced
    }

    /// Remove and return the mount for `(disk_path, partition)`.
    pub fn remove(&mut self, disk_path: &str, partition: usize) -> Option<M> {
        let key = self
            .entries
            .keys()
            .find(|(d, n)| *n == partition && same_device(d, disk_path))
            .cloned()?;
        self.entries.remove(&key)
    }

    /// Remove and return every mount for `disk_path`, with its stored key.
    pub fn remove_disk(&mut self, disk_path: &str) -> Vec<((String, usize), M)> {
        let keys: Vec<(String, usize)> = self
            .entries
            .keys()
            .filter(|(d, _)| same_device(d, disk_path))
            .cloned()
            .collect();
        keys.into_iter()
            .filter_map(|k| self.entries.remove(&k).map(|m| (k, m)))
            .collect()
    }

    /// The device paths that hold at least one mount.
    pub fn tracked_disks(&self) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        for (disk, _) in self.entries.keys() {
            if !out.iter().any(|d| same_device(d, disk)) {
                out.push(disk.clone());
            }
        }
        out
    }

    /// Remove and return every mount.
    pub fn drain(&mut self) -> Vec<((String, usize), M)> {
        self.entries.drain().collect()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const USB: &str =
        r"\\?\usbstor#disk&ven_generic&prod_flash#0001#{53f56307-b6bf-11d0-94f2-00a0c91efb8b}";

    #[test]
    fn a_duplicate_key_returns_the_previous_mount_and_keeps_one_entry() {
        let mut table = MountTable::default();
        assert_eq!(table.insert("disk", 1, 'E'), None);
        assert_eq!(
            table.insert("DISK", 1, 'F'),
            Some('E'),
            "a duplicate arrival leaked the previous mount"
        );
        assert_eq!(table.len(), 1);
    }

    #[test]
    fn duplicate_arrival_matches_disk_paths_case_insensitively() {
        let mut table = MountTable::default();
        table.insert(USB, 1, 'E');
        let upper = USB.to_ascii_uppercase();
        assert!(table.contains_disk(&upper));
        let removed = table.remove_disk(&upper);
        assert_eq!(removed.len(), 1);
        assert_eq!(table.len(), 0);
    }
}
