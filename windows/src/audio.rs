//! WASAPI loopback capture and speaker mute, through raw COM calls.
use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::sync::{atomic::{AtomicBool, Ordering::SeqCst}, Arc};
use std::thread;
use std::time::Duration;

type Ptr = *mut c_void;
#[repr(C)]
struct Guid(u32, u16, u16, [u8; 8]);
const fn guid(v: u128) -> Guid {
    Guid((v >> 96) as u32, (v >> 80) as u16, (v >> 64) as u16, (v as u64).to_be_bytes())
}
#[repr(C)]
struct Format { tag: u16, channels: u16, rate: u32, bytes: u32, align: u16, bits: u16, extra: u16 }

#[link(name = "ole32")]
extern "system" {
    fn CoInitializeEx(reserved: Ptr, flags: u32) -> i32;
    fn CoCreateInstance(class: *const Guid, outer: Ptr, context: u32, iid: *const Guid, out: *mut Ptr) -> i32;
}

/// Method number `n` of a COM object's table, as a function of type `F`.
unsafe fn method<F: Copy>(object: Ptr, n: usize) -> F {
    let table = *(object as *const *const *const c_void);
    std::mem::transmute_copy(&*table.add(n))
}

fn check(result: i32) -> Option<()> { (result >= 0).then_some(()) }

/// Activates an interface on the default speaker.
unsafe fn speaker(iid: u128) -> Option<Ptr> {
    CoInitializeEx(null_mut(), 0);
    let (mut list, mut device, mut out) = (null_mut(), null_mut(), null_mut());
    check(CoCreateInstance(&guid(0xBCDE0395_E52F_467C_8E3D_C4579291692E), null_mut(), 23,
        &guid(0xA95664D2_9614_4F35_A746_DE8DB63617E6), &mut list))?;
    let default: unsafe extern "system" fn(Ptr, i32, i32, *mut Ptr) -> i32 = method(list, 4);
    check(default(list, 0, 0, &mut device))?;
    let activate: unsafe extern "system" fn(Ptr, *const Guid, u32, Ptr, *mut Ptr) -> i32 = method(device, 3);
    check(activate(device, &guid(iid), 23, null_mut(), &mut out))?;
    Some(out)
}

unsafe fn mute(on: bool) -> Option<()> {
    let volume = speaker(0x5CDF2C82_841E_4546_9722_0CF74078229A)?;
    let set: unsafe extern "system" fn(Ptr, i32, *const Guid) -> i32 = method(volume, 14);
    check(set(volume, on as i32, null()))
}

unsafe fn capture(stop: &AtomicBool, send: &mut impl FnMut(&[u8]) -> bool) -> Option<()> {
    let client = speaker(0x1CB9AD4C_DBFA_4C32_B178_C2F568A703B2)?;
    let format = Format { tag: 1, channels: 2, rate: 48000, bytes: 192000, align: 4, bits: 16, extra: 0 };
    let init: unsafe extern "system" fn(Ptr, i32, u32, i64, i64, *const Format, *const Guid) -> i32 = method(client, 3);
    // loopback, and let Windows convert to our format
    check(init(client, 0, 0x0002_0000 | 0x8000_0000 | 0x0800_0000, 1_000_000, 0, &format, null()))?;
    let service: unsafe extern "system" fn(Ptr, *const Guid, *mut Ptr) -> i32 = method(client, 14);
    let mut reader = null_mut();
    check(service(client, &guid(0xC8ADBD64_E71E_48A0_A4DE_185C395CD317), &mut reader))?;
    let start: unsafe extern "system" fn(Ptr) -> i32 = method(client, 10);
    check(start(client))?;
    let next: unsafe extern "system" fn(Ptr, *mut u32) -> i32 = method(reader, 5);
    let get: unsafe extern "system" fn(Ptr, *mut *const u8, *mut u32, *mut u32, *mut u64, *mut u64) -> i32 = method(reader, 3);
    let release: unsafe extern "system" fn(Ptr, u32) -> i32 = method(reader, 4);
    while !stop.load(SeqCst) {
        let mut size = 0;
        check(next(reader, &mut size))?;
        if size == 0 { thread::sleep(Duration::from_millis(10)); continue; }
        let (mut data, mut frames, mut flags) = (null(), 0, 0);
        check(get(reader, &mut data, &mut frames, &mut flags, null_mut(), null_mut()))?;
        let silent = flags & 2 != 0;
        let ok = silent || send(std::slice::from_raw_parts(data, frames as usize * 4));
        check(release(reader, frames))?;
        if !ok { break; }
    }
    Some(())
}

#[derive(Default)]
pub struct Sound { stop: Option<Arc<AtomicBool>>, muted: bool }

impl Sound {
    /// 0 computer only, 1 Quest only (speakers muted), 2 both.
    pub fn set(&mut self, mode: u8, mut send: impl FnMut(&[u8]) -> bool + Send + 'static) {
        if self.muted != (mode == 1) {
            self.muted = mode == 1;
            unsafe { mute(self.muted) };
        }
        if mode == 0 {
            if let Some(stop) = self.stop.take() { stop.store(true, SeqCst); }
        } else if self.stop.is_none() {
            let stop = Arc::new(AtomicBool::new(false));
            self.stop = Some(stop.clone());
            thread::spawn(move || unsafe { capture(&stop, &mut send) });
        }
    }
}

impl Drop for Sound {
    fn drop(&mut self) { self.set(0, |_| false) }
}
