//! Minimal user32 bindings: find the virtual monitor, resize it, move the mouse.
use std::sync::atomic::{AtomicUsize, Ordering};

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Monitor { size: u32, pub rect: [i32; 4], work: [i32; 4], flags: u32, name: [u16; 32] }

type EnumProc = unsafe extern "system" fn(isize, isize, *const i32, isize) -> i32;
#[link(name = "user32")]
extern "system" {
    fn EnumDisplayMonitors(dc: isize, clip: *const i32, f: EnumProc, data: isize) -> i32;
    fn GetMonitorInfoW(m: isize, info: *mut Monitor) -> i32;
    fn EnumDisplaySettingsW(dev: *const u16, mode: u32, dm: *mut u32) -> i32;
    fn ChangeDisplaySettingsExW(dev: *const u16, dm: *mut u32, w: isize, flags: u32, p: isize) -> i32;
    fn SetCursorPos(x: i32, y: i32) -> i32;
    fn mouse_event(flags: u32, x: i32, y: i32, data: u32, extra: usize);
    fn SetProcessDpiAwarenessContext(c: isize) -> i32;
}

unsafe extern "system" fn visit(m: isize, _: isize, _: *const i32, out: isize) -> i32 {
    let mut i: Monitor = std::mem::zeroed();
    i.size = std::mem::size_of::<Monitor>() as u32;
    if GetMonitorInfoW(m, &mut i) != 0 {
        (*(out as *mut Vec<Monitor>)).push(i);
    }
    1
}

pub fn init() { unsafe { SetProcessDpiAwarenessContext(-4); } }

/// All monitors, ordered by device name (DISPLAY1, DISPLAY2, ...).
pub fn monitors() -> Vec<Monitor> {
    let mut found: Vec<Monitor> = Vec::new();
    unsafe { EnumDisplayMonitors(0, std::ptr::null(), visit, &mut found as *mut _ as isize) };
    found.sort_by_key(|m| (m.name.iter().position(|&c| c == 0), m.name));
    found
}

pub static SELECTED: AtomicUsize = AtomicUsize::new(0);
pub fn selected() -> Option<Monitor> { monitors().get(SELECTED.load(Ordering::Relaxed)).copied() }
pub fn primary(m: &Monitor) -> bool { m.flags & 1 != 0 }

/// Switches to the supported mode closest in shape, then size. DEVMODEW is 55 u32s.
pub fn resize(m: &Monitor, w: u32, h: u32) {
    let mut dm = [0u32; 55];
    dm[17] = 220; // dmSize
    let (mut best, mut score, mut i) = (dm, f64::MAX, 0);
    while unsafe { EnumDisplaySettingsW(m.name.as_ptr(), i, dm.as_mut_ptr()) } != 0 {
        let (mw, mh) = (dm[43] as f64, dm[44] as f64);
        let s = 4.0 * (mw / mh / (w as f64 / h as f64)).ln().abs() + (mw / w as f64).ln().abs();
        if s < score { score = s; best = dm; }
        i += 1;
    }
    if score < f64::MAX {
        best[18] = 0x180000; // change width and height only
        unsafe { ChangeDisplaySettingsExW(m.name.as_ptr(), best.as_mut_ptr(), 0, 0, 0) };
    }
}

pub fn mouse(action: u8, x: u16, y: u16) {
    let Some(m) = selected() else { return };
    let [l, t, r, b] = m.rect;
    unsafe {
        SetCursorPos(l + (x as i64 * (r - l - 1) as i64 / 65535) as i32,
                     t + (y as i64 * (b - t - 1) as i64 / 65535) as i32);
        match action { 0 => mouse_event(2, 0, 0, 0, 0), 2 | 3 => mouse_event(4, 0, 0, 0, 0), _ => {} }
    }
}
