//! USB without ADB: serves the Quest's own USB network (IPv6 link-local), then relays to the
//! local server. Same protocol as the Mac's UsbLink.swift.
use std::io::{self, Read};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream, UdpSocket};
use std::thread;
use std::time::Duration;

#[link(name = "iphlpapi")]
extern "system" { fn ConvertInterfaceIndexToLuid(index: u32, luid: *mut u64) -> u32; }

/// Link-local only, and never over Wi-Fi.
fn from_cable(peer: SocketAddr) -> bool {
    let SocketAddr::V6(a) = peer else { return false };
    if a.ip().segments()[0] & 0xffc0 != 0xfe80 { return false; }
    let mut luid = 0u64;
    // the top 16 bits of a LUID are the interface type; 71 is Wi-Fi
    unsafe { ConvertInterfaceIndexToLuid(a.scope_id(), &mut luid) == 0 && luid >> 48 != 71 }
}

pub fn start(key: String, log: fn(&str)) {
    match UdpSocket::bind("[::]:27200") {
        Ok(udp) => {
            thread::spawn(move || {
                let mut buf = [0u8; 16];
                loop {
                    let Ok((n, from)) = udp.recv_from(&mut buf) else { continue };
                    if &buf[..n] == b"DB?" && from_cable(from) { let _ = udp.send_to(b"DB!", from); }
                }
            });
        }
        Err(e) => log(&format!("cable discovery unavailable: {e}")),
    }
    for slot in 0..16u16 {
        let Ok(listener) = TcpListener::bind(("::", 27200 + slot)) else { continue };
        let key = key.clone();
        thread::spawn(move || {
            for client in listener.incoming().flatten() {
                let key = key.clone();
                thread::spawn(move || { let _ = relay(client, &key, 27183 + slot); });
            }
        });
    }
}

/// The Quest must send the saved pairing key; only then is it connected to the local server.
fn relay(mut client: TcpStream, key: &str, port: u16) -> io::Result<()> {
    if !from_cable(client.peer_addr()?) { return Ok(()); }
    client.set_read_timeout(Some(Duration::from_secs(3)))?;
    let mut hello = [0u8; 13];
    client.read_exact(&mut hello)?;
    if hello[..5] != [6, 0, 0, 0, 8] || hello[5..] != *key.as_bytes() {
        thread::sleep(Duration::from_secs(1));
        return Ok(());
    }
    client.set_read_timeout(None)?;
    let local = TcpStream::connect(("127.0.0.1", port))?;
    client.set_nodelay(true)?;
    local.set_nodelay(true)?;
    let (mut from_quest, mut to_host) = (client.try_clone()?, local.try_clone()?);
    let up = thread::spawn(move || {
        let _ = io::copy(&mut from_quest, &mut to_host);
        let _ = to_host.shutdown(Shutdown::Both);
    });
    let (mut from_host, mut to_quest) = (local, client);
    let _ = io::copy(&mut from_host, &mut to_quest);
    let _ = to_quest.shutdown(Shutdown::Both);
    let _ = up.join();
    Ok(())
}
