### Fixed

- **The watcher and the service compile for 32-bit Windows.** On
  `i686-pc-windows-gnullvm`, windows-sys aliases `SetWindowLongPtrW` and
  `GetWindowLongPtrW` to the 32-bit `SetWindowLongW` and `GetWindowLongW`,
  whose payload is `i32` rather than `isize`, so handing `state_ptr: isize` to
  the window user-data slot failed to compile at both call sites. A shared
  conversion in `window` now stores and loads the pointer for either target
  width, with 64-bit behavior unchanged, and CI checks both feature
  configurations for the target.
