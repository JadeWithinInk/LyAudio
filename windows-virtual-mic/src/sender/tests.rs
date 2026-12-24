use super::*;
use std::net::Ipv4Addr;
use Encoding::{Float32, Signed16, Signed24, Signed32, Unsigned8};

fn loopback_server() -> Server {
    let format = Format {
        encoding: Signed24,
        channels: 2,
        sample_rate: 48000,
    };
    // Windows can reserve UDP ports that TCP still hands out, so start from a port UDP accepts.
    (0..20)
        .find_map(|_| {
            let port = phone_socket().local_addr().unwrap().port();
            Server::bind(SocketAddrV4::new(Ipv4Addr::LOCALHOST, port), format).ok()
        })
        .expect("no loopback port is free for both TCP and UDP")
}

fn pump_until(
    server: &mut Server,
    mut ready: impl FnMut(&Server) -> bool,
) -> Vec<(bool, SocketAddr)> {
    let mut events = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(3);
    loop {
        server
            .poll(|connected, peer| events.push((connected, peer)))
            .unwrap();
        if ready(server) {
            return events;
        }
        assert!(
            Instant::now() < deadline,
            "timed out waiting for network I/O"
        );
        std::thread::sleep(Duration::from_millis(1));
    }
}

fn connect(server: &mut Server) -> (TcpStream, i32) {
    let mut control = TcpStream::connect(server.local_addr()).unwrap();
    control
        .set_read_timeout(Some(Duration::from_secs(2)))
        .unwrap();
    control.set_nodelay(true).unwrap();
    let address = control.local_addr().unwrap();
    control.write_all(&[1, 0]).unwrap();
    pump_until(server, |s| {
        s.peers
            .iter()
            .any(|p| p.address == address && p.received == 2)
    });
    control.write_all(&[0, 0, 2, 0, 0, 0]).unwrap();
    pump_until(server, |s| {
        s.peers
            .iter()
            .any(|p| p.address == address && p.playing && p.sent == p.reply.len())
    });

    let mut reply = [0; 24];
    control.read_exact(&mut reply).unwrap();
    assert_eq!(
        reply[..20],
        [1, 0, 0, 0, 8, 0, 0, 0, 8, 4, 16, 2, 24, 0x80, 0xf7, 2, 2, 0, 0, 0]
    );
    let id = i32::from_le_bytes(reply[20..].try_into().unwrap());
    assert!(id > 0);
    (control, id)
}

fn phone_socket() -> UdpSocket {
    let socket = UdpSocket::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
    socket
        .set_read_timeout(Some(Duration::from_secs(2)))
        .unwrap();
    socket
}

#[test]
fn fragmented_controls_multiple_udp_peers_and_disconnect() {
    let mut server = loopback_server();
    let (mut first, first_id) = connect(&mut server);
    let (second, second_id) = connect(&mut server);
    assert_ne!(first_id, second_id);
    let first_addr = first.local_addr().unwrap();
    let second_addr = second.local_addr().unwrap();
    let a = phone_socket();
    let b = phone_socket();
    let target = server.local_addr();
    a.send_to(&first_id.to_le_bytes(), target).unwrap();
    a.send_to(&first_id.to_le_bytes(), target).unwrap();
    b.send_to(&second_id.to_le_bytes(), target).unwrap();
    let connected = pump_until(&mut server, |s| {
        s.peers.iter().all(|p| p.udp_address.is_some())
    });
    assert_eq!(connected.len(), 2);
    assert!(connected.contains(&(true, first_addr)) && connected.contains(&(true, second_addr)));

    let pcm: Vec<u8> = (0..3000).map(|n| n as u8).collect();
    server.broadcast(&pcm).unwrap();
    for phone in [a, b] {
        let mut received = Vec::new();
        let mut packet = [0; 2048];
        while received.len() < pcm.len() {
            let (size, sender) = phone.recv_from(&mut packet).unwrap();
            assert_eq!(sender, SocketAddr::V4(target));
            assert!(size <= UDP_PAYLOAD && size % 6 == 0);
            received.extend_from_slice(&packet[..size]);
        }
        assert_eq!(received, pcm);
    }
    first.write_all(&START_PLAY.to_le_bytes()).unwrap();
    let events = pump_until(&mut server, |s| s.peers.len() == 1);
    assert_eq!(events, [(false, first_addr)]);
    assert_eq!(server.peers[0].address, second_addr);
    drop(second);
    let events = pump_until(&mut server, |s| s.peers.is_empty());
    assert_eq!(events, [(false, second_addr)]);
}

#[test]
fn heartbeat_response_and_expiry() {
    let mut server = loopback_server();
    let (mut control, id) = connect(&mut server);
    let phone = phone_socket();
    phone
        .send_to(&id.to_le_bytes(), server.local_addr())
        .unwrap();
    pump_until(&mut server, |s| s.peers[0].udp_address.is_some());
    server.peers[0].next_heartbeat = Instant::now();
    server.poll(|_, _| {}).unwrap();
    server.poll(|_, _| {}).unwrap();
    let mut heartbeat = [0; 4];
    control.read_exact(&mut heartbeat).unwrap();
    assert_eq!(heartbeat, HEARTBEAT.to_le_bytes());
    let last = Instant::now() - Duration::from_secs(1);
    server.peers[0].last_response = last;
    control.write_all(&heartbeat).unwrap();
    pump_until(&mut server, |s| s.peers[0].last_response > last);
    server.peers[0].last_response = Instant::now() - Duration::from_secs(6);
    server.peers[0].next_heartbeat = Instant::now();
    let events = pump_until(&mut server, |s| s.peers.is_empty());
    assert_eq!(events, [(false, control.local_addr().unwrap())]);
}

#[test]
fn format_and_frame_alignment() {
    let formats = [
        (Float32, 4),
        (Unsigned8, 1),
        (Signed16, 2),
        (Signed24, 3),
        (Signed32, 4),
    ];
    for (encoding, bytes) in formats {
        let format = Format {
            encoding,
            channels: 6,
            sample_rate: 44100,
        };
        assert_eq!(format.frame_bytes().unwrap(), bytes * 6);
        assert_eq!(&format.reply()[12..], &[24, 0xc4, 0xd8, 2]);
    }
    let server = loopback_server();
    assert!(server.broadcast(&[0; 5]).is_err());
    assert!(server.broadcast(&[]).is_ok());
}

#[test]
fn failed_udp_bind_releases_tcp_listener() {
    let occupied = phone_socket();
    let SocketAddr::V4(address) = occupied.local_addr().unwrap() else {
        unreachable!()
    };
    let format = Format {
        encoding: Float32,
        channels: 2,
        sample_rate: 48000,
    };
    assert!(Server::bind(address, format).is_err());
    drop(occupied);
    let server = Server::bind(address, format).unwrap();
    assert_eq!(server.local_addr(), address);
}
