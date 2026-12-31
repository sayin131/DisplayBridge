//! System tray icon, its menu and message boxes (raw Win32).
use std::sync::OnceLock;

pub enum Item { Action(u32, String, bool), Sub(String, Vec<Item>), Separator }

#[repr(C)]
struct WndClass { style: u32, proc_: unsafe extern "system" fn(isize, u32, usize, isize) -> isize, cls: i32, wnd: i32,
    instance: isize, icon: isize, cursor: isize, brush: isize, menu: *const u16, name: *const u16 }
#[repr(C)]
struct IconData { size: u32, hwnd: isize, id: u32, flags: u32, message: u32, icon: isize, tip: [u16; 128],
    state: u32, state_mask: u32, info: [u16; 256], version: u32, title: [u16; 64], info_flags: u32, guid: [u32; 4], balloon: isize }

#[link(name = "user32")]
extern "system" {
    fn RegisterClassW(c: *const WndClass) -> u16;
    fn CreateWindowExW(ex: u32, class: *const u16, name: *const u16, style: u32, x: i32, y: i32, w: i32, h: i32, parent: isize, menu: isize, instance: isize, param: isize) -> isize;
    fn DefWindowProcW(h: isize, m: u32, w: usize, l: isize) -> isize;
    fn GetMessageW(msg: *mut u64, h: isize, min: u32, max: u32) -> i32;
    fn DispatchMessageW(msg: *const u64) -> isize;
    fn LoadIconW(instance: isize, name: usize) -> isize;
    fn CreatePopupMenu() -> isize;
    fn AppendMenuW(menu: isize, flags: u32, id: usize, text: *const u16) -> i32;
    fn TrackPopupMenu(menu: isize, flags: u32, x: i32, y: i32, reserved: i32, hwnd: isize, rect: *const i32) -> i32;
    fn DestroyMenu(menu: isize) -> i32;
    fn GetCursorPos(p: *mut [i32; 2]) -> i32;
    fn SetForegroundWindow(h: isize) -> i32;
    fn MessageBoxW(h: isize, text: *const u16, title: *const u16, flags: u32) -> i32;
}
#[link(name = "shell32")]
extern "system" { fn Shell_NotifyIconW(message: u32, data: *const IconData) -> i32; }
#[link(name = "kernel32")]
extern "system" { fn GetModuleHandleW(name: *const u16) -> isize; }

type Handlers = (fn() -> Vec<Item>, fn(u32));
static HANDLERS: OnceLock<Handlers> = OnceLock::new();

fn wide(s: &str) -> Vec<u16> { s.encode_utf16().chain([0]).collect() }

pub fn message(text: &str) {
    unsafe { MessageBoxW(0, wide(text).as_ptr(), wide("DisplayBridge").as_ptr(), 0x40000); }
}

unsafe fn build(items: &[Item]) -> isize {
    let menu = CreatePopupMenu();
    for item in items {
        match item {
            Item::Action(id, label, checked) => { AppendMenuW(menu, if *checked { 8 } else { 0 }, *id as usize, wide(label).as_ptr()); }
            Item::Sub(label, inner) => { AppendMenuW(menu, 0x10, build(inner) as usize, wide(label).as_ptr()); }
            Item::Separator => { AppendMenuW(menu, 0x800, 0, std::ptr::null()); }
        }
    }
    menu
}

unsafe extern "system" fn window_proc(h: isize, m: u32, w: usize, l: isize) -> isize {
    let click = (l & 0xFFFF) as u32;
    if m == 0x8001 && (click == 0x202 || click == 0x205) {
        if let Some((items, on_pick)) = HANDLERS.get() {
            let menu = build(&items());
            let mut at = [0i32; 2];
            GetCursorPos(&mut at);
            SetForegroundWindow(h); // so the menu closes when clicking elsewhere
            let id = TrackPopupMenu(menu, 0x102, at[0], at[1], 0, h, std::ptr::null());
            DestroyMenu(menu);
            if id > 0 { on_pick(id as u32); }
        }
        return 0;
    }
    DefWindowProcW(h, m, w, l)
}

fn icon_data(hwnd: isize) -> IconData {
    let mut d: IconData = unsafe { std::mem::zeroed() };
    d.size = std::mem::size_of::<IconData>() as u32;
    d.hwnd = hwnd;
    d.id = 1;
    d
}

/// Shows the tray icon and handles clicks until the process exits.
pub fn run(items: fn() -> Vec<Item>, on_pick: fn(u32)) {
    let _ = HANDLERS.set((items, on_pick));
    unsafe {
        let instance = GetModuleHandleW(std::ptr::null());
        let name = wide("DisplayBridgeTray");
        let class = WndClass { style: 0, proc_: window_proc, cls: 0, wnd: 0, instance, icon: 0, cursor: 0, brush: 0, menu: std::ptr::null(), name: name.as_ptr() };
        RegisterClassW(&class);
        let hwnd = CreateWindowExW(0, name.as_ptr(), name.as_ptr(), 0, 0, 0, 0, 0, 0, 0, instance, 0);
        let mut d = icon_data(hwnd);
        d.flags = 7; // message, icon, tooltip
        d.message = 0x8001;
        d.icon = LoadIconW(instance, 1); // resource 1 from app.rc
        for (to, from) in d.tip.iter_mut().zip(wide("DisplayBridge")) { *to = from; }
        Shell_NotifyIconW(0, &d);
        let mut msg = [0u64; 8];
        while GetMessageW(msg.as_mut_ptr(), 0, 0, 0) > 0 { DispatchMessageW(msg.as_ptr()); }
    }
}

