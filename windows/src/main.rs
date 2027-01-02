//! Windows host for DisplayBridge: ffmpeg captures and hardware-encodes, this relays to the Quest.
#![windows_subsystem = "windows"] // no console: it lives in the system tray
mod audio;
mod tray;
mod usblink;
mod win;
use std::os::windows::process::CommandExt;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering::SeqCst};
use std::hash::{BuildHasher, Hasher};
use std::io::{self, Read, Write};
use std::net::{TcpListener, TcpStream, UdpSocket};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

type Out = Arc<Mutex<TcpStream>>;

const NO_WINDOW: u32 = 0x0800_0000;
const MAIN: usize = usize::MAX; // "show the main screen"
static WIFI: AtomicBool = AtomicBool::new(false);
static FIT: AtomicBool = AtomicBool::new(false);
static AUTOLAUNCH: AtomicBool = AtomicBool::new(false);
static PICK: [AtomicUsize; 16] = [const { AtomicUsize::new(MAIN) }; 16];
static CLIENTS: Mutex<[Option<TcpStream>; 16]> = Mutex::new([const { None }; 16]);

fn quiet(program: &str) -> Command {
    let mut c = Command::new(program);
    c.creation_flags(NO_WINDOW).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    c
}

fn data_file(name: &str) -> std::path::PathBuf {
    std::path::Path::new(&std::env::var("APPDATA").unwrap_or_default()).join(name)
}

fn log(line: &str) {
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(data_file("DisplayBridge.log")) {
        let _ = writeln!(f, "{line}");
    }
}

fn send(out: &Out, kind: u8, parts: &[&[u8]]) -> io::Result<()> {
    let len: usize = parts.iter().map(|p| p.len()).sum();
    let mut msg = Vec::with_capacity(5 + len);
    msg.push(kind);
    msg.extend((len as u32).to_be_bytes());
    for p in parts { msg.extend_from_slice(p); }
    out.lock().unwrap().write_all(&msg)
}

fn pick_encoder() -> &'static str {
    ["h264_nvenc", "h264_qsv", "h264_amf"].into_iter().find(|e| {
        quiet("ffmpeg")
            .args(["-loglevel", "quiet", "-f", "lavfi", "-i", "color=s=640x360", "-frames:v", "1", "-c:v", e, "-f", "null", "-"])
            .status().map(|s| s.success()).unwrap_or(false)
    }).unwrap_or("libx264")
}

/// Positions of `00 00 01` start codes with the NAL type that follows.
fn nals(d: &[u8]) -> impl Iterator<Item = (usize, u8)> + '_ {
    d.windows(4).enumerate().filter(|(_, w)| w[..3] == [0, 0, 1]).map(|(i, w)| (i, w[3] & 31))
}

/// One NAL (by type) with a 4-byte start code, as the Quest app expects.
fn parameter_set(frame: &[u8], kind: u8) -> Option<Vec<u8>> {
    let start = nals(frame).find(|n| n.1 == kind)?.0;
    let mut end = nals(frame).map(|n| n.0).find(|&i| i > start).unwrap_or(frame.len());
    while end > start && frame[end - 1] == 0 { end -= 1; }
    Some([&[0u8][..], &frame[start..end]].concat())
}

/// Splits ffmpeg's stream at access unit delimiters (NAL 9) and forwards each frame.
fn relay(mut video: impl Read, out: Out, w: u16, h: u16) -> io::Result<()> {
    let (mut buf, mut chunk) = (Vec::new(), vec![0u8; 1 << 16]);
    let (start, mut configured, mut scanned) = (Instant::now(), false, 4);
    loop {
        let n = video.read(&mut chunk)?;
        if n == 0 { return Ok(()); }
        buf.extend_from_slice(&chunk[..n]);
        loop {
            let next = nals(&buf[scanned.min(buf.len())..]).find(|n| n.1 == 9).map(|n| n.0 + scanned);
            let Some(i) = next else { break };
            let cut = if buf[i - 1] == 0 { i - 1 } else { i };
            let frame: Vec<u8> = buf.drain(..cut).collect();
            scanned = 4;
            let key = nals(&frame).any(|n| n.1 == 5);
            if !configured {
                let (Some(sps), Some(pps)) = (parameter_set(&frame, 7), parameter_set(&frame, 8)) else { continue };
                send(&out, 0x81, &[&[1], &w.to_be_bytes(), &h.to_be_bytes(), &sps, &pps])?;
                configured = true;
            }
            let pts = start.elapsed().as_micros() as u64;
            send(&out, 0x82, &[&[key as u8], &pts.to_be_bytes(), &frame])?;
        }
        scanned = buf.len().saturating_sub(3).max(4); // don't rescan old bytes
    }
}

struct Stream { child: Child, thread: JoinHandle<()> }
impl Stream {
    fn stop(mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = self.thread.join();
    }
}

fn start(out: &Out, encoder: &str, pick: Choice, w: u32, h: u32, mbit: u32, fps: u32) -> io::Result<Stream> {
    let monitor = win::screen(pick.0).ok_or_else(|| io::Error::other("the chosen screen is gone"))?;
    let (limit_w, limit_h) = (w, h);
    if pick.1 {
        // as tall as the main screen, shaped like the Quest window
        let tall = win::monitors().iter().find(|m| win::primary(m))
            .map(|m| (m.rect[3] - m.rect[1]) as u32).unwrap_or(h);
        let shape = (w as f64 / h.max(1) as f64).clamp(1.0, 2.4);
        win::resize(&monitor, (tall as f64 * shape) as u32, tall);
    }
    thread::sleep(Duration::from_millis(500));
    let r = win::screen(pick.0).ok_or_else(|| io::Error::other("monitor lost"))?.rect;
    let (sw, sh) = ((r[2] - r[0]) as f64, (r[3] - r[1]) as f64);
    let fit = (limit_w as f64 / sw).min(limit_h as f64 / sh).min(1.0);
    let (w, h) = ((sw * fit) as u16 & !1, (sh * fit) as u16 & !1);
    let tune: &[&str] = match encoder {
        "h264_nvenc" => &["-preset", "p1", "-tune", "ull", "-zerolatency", "1", "-delay", "0"],
        "h264_qsv" => &["-preset", "veryfast", "-async_depth", "1"],
        "h264_amf" => &["-usage", "ultralowlatency"],
        _ => &["-preset", "ultrafast", "-tune", "zerolatency"],
    };
    let errors = std::fs::File::create(data_file("DisplayBridge-ffmpeg.log"))?;
    let mut child = quiet("ffmpeg")
        .args(["-loglevel", "error", "-f", "lavfi", "-i"])
        .arg(format!("ddagrab=output_idx={}:framerate={fps}", pick.0))
        .arg("-vf").arg(format!("hwdownload,format=bgra,scale={w}:{h},format=nv12"))
        .args(["-c:v", encoder])
        .args(tune)
        .args(["-b:v", &format!("{mbit}M"), "-maxrate", &format!("{mbit}M"), "-bufsize", &format!("{}k", mbit * 100),
            // a full frame only every 10 s; the Quest asks when it needs one sooner
            "-g", &(fps * 10).to_string(), "-bf", "0", "-bsf:v", "h264_metadata=aud=insert", "-flush_packets", "1", "-f", "h264", "-"])
        .stdout(Stdio::piped()).stderr(errors).spawn()?;
    let video = child.stdout.take().unwrap();
    let out = out.clone();
    let thread = thread::spawn(move || { let _ = relay(video, out, w, h); });
    Ok(Stream { child, thread })
}

fn serve(mut input: TcpStream, encoder: &str, pick: Choice, stream: &mut Option<Stream>) -> io::Result<()> {
    input.set_nodelay(true)?;
    let (mut mbit, mut fps) = (20, 60); // until the Quest says otherwise
    let mut size = None;
    let mut started = Instant::now();
    let out: Out = Arc::new(Mutex::new(input.try_clone()?));
    let mut sound = audio::Sound::default(); // stops and unmutes when this window disconnects
    loop {
        let mut head = [0u8; 5];
        input.read_exact(&mut head)?;
        let len = u32::from_be_bytes(head[1..].try_into().unwrap()) as usize;
        if len > 64 { return Err(io::Error::other("bad message")); }
        let mut p = vec![0; len];
        input.read_exact(&mut p)?;
        let at = |i: usize| u16::from_be_bytes([p[i], p[i + 1]]);
        match (head[0], len) {
            (1, 10) | (2, 6) => {
                let i = if head[0] == 1 { 2 } else { 0 };
                let (w, h) = (at(i) as u32, at(i + 2) as u32);
                size = Some((w, h));
                if let Some(s) = stream.take() { s.stop(); }
                *stream = Some(start(&out, encoder, pick, w, h, mbit, fps)?);
                started = Instant::now();
            }
            (9, 2) => {
                let new = ((p[0] as u32).clamp(3, 100), (p[1] as u32).clamp(30, 90));
                if new != (mbit, fps) {
                    (mbit, fps) = new;
                    // ffmpeg cannot change these while running, so restart it
                    if let (Some((w, h)), Some(s)) = (size, stream.take()) {
                        s.stop();
                        *stream = Some(start(&out, encoder, pick, w, h, mbit, fps)?);
                    }
                }
            }
            (4, 0) if started.elapsed() > Duration::from_secs(1) => {
                if let (Some((w, h)), Some(s)) = (size, stream.take()) {
                    s.stop();
                    *stream = Some(start(&out, encoder, pick, w, h, mbit, fps)?);
                    started = Instant::now();
                }
            }
            (3, 7) => win::mouse(pick.0, p[0], at(3), at(5)),
            (7, 1) => {
                let out = out.clone();
                sound.set(p[0], move |pcm| send(&out, 0x87, &[pcm]).is_ok());
            }
            (8, 5) => {
                win::mouse(pick.0, 1, at(0), at(2));
                win::wheel(p[4] as i8);
            }
            (5, 8) => send(&out, 0x85, &[&p])?,
            _ => {}
        }
    }
}

type Choice = (usize, bool); // screen number, resize it to fit

fn choice(window: usize) -> Choice {
    let all = win::monitors();
    let main = all.iter().position(win::primary).unwrap_or(0);
    let picked = PICK[window].load(SeqCst);
    let n = if picked < all.len() { picked } else { main };
    (n, FIT.load(SeqCst) && n != main)
}

/// Makes a window reconnect, so it picks up new settings.
fn drop_client(window: usize) {
    if let Some(c) = &CLIENTS.lock().unwrap()[window] { let _ = c.shutdown(std::net::Shutdown::Both); }
}

fn save_settings() {
    let saved = format!("{} {} {}", WIFI.load(SeqCst), FIT.load(SeqCst), AUTOLAUNCH.load(SeqCst));
    let _ = std::fs::write(data_file("DisplayBridge.settings"), saved);
}

/// Opens the Quest app when the headset is plugged in (the idea comes from ALVR's wired mode).
fn watch_for_quest() {
    let run = |args: &[&str]| quiet("adb").args(args).status().map(|s| s.success()).unwrap_or(false);
    let mut was_there = false;
    loop {
        let there = run(&["get-state"]);
        if there && !was_there && AUTOLAUNCH.load(SeqCst) {
            run(&["shell", "am", "start", "-n", "io.github.sayin131.displaybridge/.MainActivity"]);
        }
        was_there = there;
        thread::sleep(Duration::from_secs(3));
    }
}

fn menu() -> Vec<tray::Item> {
    use tray::Item::{Action, Separator, Sub};
    let mut items = Vec::new();
    let screens = win::monitors();
    for window in 0..16 {
        if window > 0 && CLIENTS.lock().unwrap()[window].is_none() { continue; }
        let current = choice(window).0;
        let list = screens.iter().enumerate().map(|(i, m)| {
            let [l, t, r, b] = m.rect;
            let main = if win::primary(m) { " (main)" } else { "" };
            Action((1000 + window * 100 + i) as u32, format!("Screen {}: {}x{}{main}", i + 1, r - l, b - t), i == current)
        }).collect();
        items.push(Sub(format!("Quest window {}", window + 1), list));
    }
    items.push(Separator);
    items.push(Action(2, "Fit extra screens to the Quest window".into(), FIT.load(SeqCst)));
    items.push(Action(4, "Open on Quest when plugged in (ADB)".into(), AUTOLAUNCH.load(SeqCst)));
    items.push(Action(1, "Allow Wi-Fi connections".into(), WIFI.load(SeqCst)));
    items.push(Separator);
    items.push(Action(3, "Quit DisplayBridge".into(), false));
    items
}

fn picked(id: u32) {
    match id {
        1 | 2 => {
            let flag = if id == 1 { &WIFI } else { &FIT };
            flag.fetch_xor(true, SeqCst);
            save_settings();
            (0..16).for_each(drop_client);
        }
        3 => std::process::exit(0),
        4 => { AUTOLAUNCH.fetch_xor(true, SeqCst); save_settings(); }
        id if id >= 1000 => {
            let (window, screen) = ((id as usize - 1000) / 100, (id as usize - 1000) % 100);
            PICK[window].store(screen, SeqCst);
            drop_client(window);
        }
        _ => {}
    }
}

/// Eight digit pairing code, remembered between runs.
fn pair_code() -> io::Result<String> {
    let path = std::path::Path::new(&std::env::var("APPDATA").unwrap_or_default()).join("DisplayBridge.code");
    if let Ok(code) = std::fs::read_to_string(&path) {
        if code.len() == 8 { return Ok(code); }
    }
    let code = random(10_000_000).to_string();
    std::fs::write(path, &code)?;
    Ok(code)
}

/// USB (loopback) is trusted; network clients must send the pairing code first.
fn authorize(client: &mut TcpStream, code: &str) -> io::Result<bool> {
    client.set_read_timeout(Some(Duration::from_secs(5)))?; // the app pings every second
    client.set_write_timeout(Some(Duration::from_secs(5)))?;
    if client.peer_addr()?.ip().is_loopback() { return Ok(true); }
    if !WIFI.load(SeqCst) { return Ok(false); }
    let mut message = [0u8; 13];
    let ok = client.read_exact(&mut message).is_ok()
        && message[..5] == [6, 0, 0, 0, 8] && &message[5..] == code.as_bytes();
    if !ok { thread::sleep(Duration::from_secs(1)); }
    Ok(ok)
}

fn random(from: u64) -> u64 {
    from + std::collections::hash_map::RandomState::new().build_hasher().finish() % (from * 9)
}

/// Answers the Quest's network search and pairing requests (UDP 27180).
fn discovery(socket: UdpSocket, key: String) {
    let name = std::env::var("COMPUTERNAME").unwrap_or("Windows PC".into());
    let (mut code, mut tries) = (String::new(), 0);
    let mut expires = Instant::now();
    let mut blocked = Instant::now();
    let mut buf = [0u8; 256];
    loop {
        let Ok((n, from)) = socket.recv_from(&mut buf) else { continue };
        if !WIFI.load(SeqCst) { continue; }
        let text = String::from_utf8_lossy(&buf[..n]);
        let now = Instant::now();
        if text == "DB1 FIND" {
            let _ = socket.send_to(format!("DB1 HERE {name}").as_bytes(), from);
        } else if text == "DB1 PAIR" && now >= expires && now >= blocked {
            code = random(100_000).to_string();
            tries = 0;
            expires = now + Duration::from_secs(120);
            let text = format!("Pairing code: {code}\n\nType it on the Quest. It works once, for 2 minutes.");
            thread::spawn(move || tray::message(&text));
        } else if let Some(entered) = text.strip_prefix("DB1 CODE ") {
            if now < expires && entered == code {
                let _ = socket.send_to(format!("DB1 OK {key}").as_bytes(), from);
                expires = now;
            } else {
                tries += 1;
                if tries >= 3 { expires = now; blocked = now + Duration::from_secs(60); }
                let _ = socket.send_to(b"DB1 NO", from);
            }
        }
    }
}

/// Serves one Quest window.
fn listen(window: usize, listener: TcpListener, encoder: &'static str, code: String) {
    for mut client in listener.incoming().flatten() {
        if !authorize(&mut client, &code).unwrap_or(false) { continue; }
        CLIENTS.lock().unwrap()[window] = client.try_clone().ok();
        let mut stream = None;
        if let Err(e) = serve(client, encoder, choice(window), &mut stream) { log(&format!("window {} disconnected: {e}", window + 1)); }
        if let Some(s) = stream { s.stop(); }
        CLIENTS.lock().unwrap()[window] = None;
    }
}

fn main() -> io::Result<()> {
    win::init();
    let mut listeners = Vec::new();
    for window in 0..16u16 {
        match TcpListener::bind(("0.0.0.0", 27183 + window)) {
            Ok(l) => listeners.push(l),
            Err(e) => { tray::message(&format!("Cannot start. Is DisplayBridge already running?\n{e}")); return Ok(()); }
        }
    }
    let saved = std::fs::read_to_string(data_file("DisplayBridge.settings")).unwrap_or_default();
    let mut flags = saved.split_whitespace();
    WIFI.store(flags.next() == Some("true"), SeqCst);
    FIT.store(flags.next() == Some("true"), SeqCst);
    AUTOLAUNCH.store(flags.next() == Some("true"), SeqCst);
    for tool in ["ffmpeg", "adb"] {
        if quiet(tool).arg("-version").status().is_err() {
            thread::spawn(move || tray::message(&format!("{tool} was not found. Install it, add it to PATH and restart DisplayBridge.")));
        }
    }
    let encoder = pick_encoder();
    log(&format!("started, encoder {encoder}"));
    let code = pair_code()?;
    for (window, listener) in listeners.into_iter().enumerate() {
        let code = code.clone();
        thread::spawn(move || listen(window, listener, encoder, code));
    }
    match UdpSocket::bind("0.0.0.0:27180") {
        Ok(socket) => { let key = code.clone(); thread::spawn(move || discovery(socket, key)); }
        Err(e) => log(&format!("discovery unavailable: {e}")),
    }
    // keeps the USB tunnel open, also after the cable is replugged
    thread::spawn(|| loop {
        for port in 27183..27199 {
            let tunnel = format!("tcp:{port}");
            if !quiet("adb").args(["reverse", tunnel.as_str(), tunnel.as_str()]).status().map(|s| s.success()).unwrap_or(false) { break; }
        }
        thread::sleep(Duration::from_secs(5));
    });
    usblink::start(code.clone(), log);
    thread::spawn(watch_for_quest);
    tray::run(menu, picked);
    Ok(())
}
