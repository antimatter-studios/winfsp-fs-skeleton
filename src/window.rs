//! The window user-data pointer slot, for 32- and 64-bit Windows.
//!
//! `windows-sys` declares `SetWindowLongPtrW` and `GetWindowLongPtrW` as
//! `isize` functions on 64-bit targets. On 32-bit targets it aliases them
//! to `SetWindowLongW` and `GetWindowLongW`, whose payload is a 32-bit
//! `LONG` (`i32`). A pointer stored in `GWLP_USERDATA` has to cross that
//! width difference explicitly, so both the watcher and the service go
//! through these two helpers.

use windows_sys::Win32::Foundation::HWND;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    GetWindowLongPtrW, SetWindowLongPtrW, GWLP_USERDATA,
};

#[cfg(target_pointer_width = "64")]
type WindowLongPtr = isize;
#[cfg(target_pointer_width = "32")]
type WindowLongPtr = i32;

/// Store `ptr` in the window's `GWLP_USERDATA` slot.
pub(crate) fn set_user_data<T>(hwnd: HWND, ptr: *const T) {
    let raw: WindowLongPtr = ptr as isize as WindowLongPtr;
    unsafe {
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw);
    }
}

/// Load the pointer stored in the window's `GWLP_USERDATA` slot.
pub(crate) fn user_data<T>(hwnd: HWND) -> *const T {
    let raw = unsafe { GetWindowLongPtrW(hwnd, GWLP_USERDATA) };
    raw as isize as *const T
}
