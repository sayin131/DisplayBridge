//! Windows host for DisplayBridge: ffmpeg captures and hardware-encodes, this relays over USB.
mod win;
use std::hash::{BuildHasher, Hasher};
use std::io::{self, Read, Write};
use std::net::{TcpListener, TcpStream, UdpSocket};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

type Out = Arc<Mutex<TcpStream>>;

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
        Command::new("ffmpeg")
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

fn start(out: &Out, encoder: &str, pick: Choice, w: u32, h: u32) -> io::Result<Stream> {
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
    let mut child = Command::new("ffmpeg")
        .args(["-loglevel", "error", "-f", "lavfi", "-i"])
        .arg(format!("ddagrab=output_idx={}:framerate=60", pick.0))
        .arg("-vf").arg(format!("hwdownload,format=bgra,scale={w}:{h},format=nv12"))
        .args(["-c:v", encoder])
        .args(tune)
        .args(["-b:v", "30M", "-g", "60", "-bf", "0", "-bsf:v", "h264_metadata=aud=insert", "-flush_packets", "1", "-f", "h264", "-"])
        .stdout(Stdio::piped()).spawn()?;
    let video = child.stdout.take().unwrap();
    let out = out.clone();
    let thread = thread::spawn(move || { let _ = relay(video, out, w, h); });
    Ok(Stream { child, thread })
}

fn serve(mut input: TcpStream, encoder: &str, pick: Choice, stream: &mut Option<Stream>) -> io::Result<()> {
    input.set_nodelay(true)?;
    let out: Out = Arc::new(Mutex::new(input.try_clone()?));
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
                if let Some(s) = stream.take() { s.stop(); }
                *stream = Some(start(&out, encoder, pick, at(i) as u32, at(i + 2) as u32)?);
            }
            (3, 7) => win::mouse(pick.0, p[0], at(3), at(5)),
            (5, 8) => send(&out, 0x85, &[&p])?,
            _ => {}
        }
    }
}

type Choice = (usize, bool); // screen number, resize it to fit
static PROMPT: Mutex<()> = Mutex::new(()); // one question at a time

fn ask(question: &str) -> io::Result<String> {
    print!("{question} ");
    io::stdout().flush()?;
    let mut line = String::new();
    io::stdin().read_line(&mut line)?;
    Ok(line.trim().to_lowercase())
}

/// Lists the screens and returns the ffmpeg output index of the chosen one.
fn choose_screen(window: u16) -> io::Result<Choice> {
    println!("\nQuest window {}:", window + 1);
    let all = win::monitors();
    for (i, m) in all.iter().enumerate() {
        let [l, t, r, b] = m.rect;
        println!("  {}) {}x{} at {l},{t}{}", i + 1, r - l, b - t, if win::primary(m) { " (main)" } else { "" });
    }
    let n = loop {
        match ask("Which screen should the Quest show?")?.parse::<usize>() {
            Ok(n) if (1..=all.len()).contains(&n) => break n - 1,
            _ => println!("Type a number from the list."),
        }
    };
    let fit = !win::primary(&all[n]) && ask("Change its resolution to fit the Quest window? (y/N)")? == "y";
    Ok((n, fit))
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
        let text = String::from_utf8_lossy(&buf[..n]);
        let now = Instant::now();
        if text == "DB1 FIND" {
            let _ = socket.send_to(format!("DB1 HERE {name}").as_bytes(), from);
        } else if text == "DB1 PAIR" && now >= expires && now >= blocked {
            code = random(100_000).to_string();
            tries = 0;
            expires = now + Duration::from_secs(120);
            println!("\nPairing code: {code} (type it on the Quest, valid 2 minutes)");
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

/// Serves one Quest window; asks which screen unless it just dropped and came back.
fn listen(window: u16, listener: TcpListener, encoder: &'static str, code: String) {
    let mut last: Option<(Choice, Instant)> = None;
    for mut client in listener.incoming().flatten() {
        if !authorize(&mut client, &code).unwrap_or(false) { continue; }
        let pick = match last {
            Some((pick, left)) if left.elapsed() < Duration::from_secs(10) => pick,
            _ => {
                let _one = PROMPT.lock().unwrap();
                match choose_screen(window) { Ok(pick) => pick, Err(_) => continue }
            }
        };
        let mut stream = None;
        if let Err(e) = serve(client, encoder, pick, &mut stream) { eprintln!("window {} disconnected: {e}", window + 1); }
        if let Some(s) = stream { s.stop(); }
        last = Some((pick, Instant::now()));
    }
}

fn main() -> io::Result<()> {
    win::init();
    let encoder = pick_encoder();
    let wifi = ask("Also allow Wi-Fi connections? (y/N)")? == "y";
    let code = pair_code()?;
    let mut threads = Vec::new();
    for window in 0..16u16 {
        let port = 27183 + window;
        let listener = TcpListener::bind((if wifi { "0.0.0.0" } else { "127.0.0.1" }, port))?;
        let tunnel = format!("tcp:{port}");
        let _ = Command::new("adb").args(["reverse", tunnel.as_str(), tunnel.as_str()]).status();
        let code = code.clone();
        threads.push(thread::spawn(move || listen(window, listener, encoder, code)));
    }
    if wifi {
        let socket = UdpSocket::bind("0.0.0.0:27180")?;
        let key = code.clone();
        thread::spawn(move || discovery(socket, key));
        println!("On the Quest, open Connections and pick this computer.");
    }
    println!("Encoder {encoder}. Open DisplayBridge on the headset.");
    for t in threads { let _ = t.join(); }
    Ok(())
}
