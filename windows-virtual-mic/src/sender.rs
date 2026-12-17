use std::io::{self, ErrorKind, Read, Write};
use std::net::{SocketAddr, SocketAddrV4, TcpListener, TcpStream, UdpSocket};
use std::time::{Duration, Instant};

const GET_FORMAT: u32 = 1;
const START_PLAY: u32 = 2;
const HEARTBEAT: u32 = 3;
const HEARTBEAT_INTERVAL: Duration = Duration::from_secs(3);
const HEARTBEAT_TIMEOUT: Duration = Duration::from_secs(5);
const UDP_PAYLOAD: usize = 1492 - 20 - 8;

// Wire values of AudioFormat.Encoding in protos/client.proto; PCM is little endian.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Encoding {
    Float32 = 1,
    Unsigned8 = 2,
    Signed16 = 3,
    Signed24 = 4,
    Signed32 = 5,
}

impl Encoding {
    fn sample_bytes(self) -> usize {
        match self {
            Self::Unsigned8 => 1,
            Self::Signed16 => 2,
            Self::Signed24 => 3,
            Self::Float32 | Self::Signed32 => 4,
        }
    }

    pub fn silence(self) -> u8 {
        if self == Self::Unsigned8 {
            128
        } else {
            0
        }
    }
}

#[derive(Clone, Copy, Debug)]
pub struct Format {
    pub encoding: Encoding,
    pub channels: u16,
    pub sample_rate: u32,
}

impl Format {
    pub(crate) fn frame_bytes(self) -> io::Result<usize> {
        if !(1..=8).contains(&self.channels) || !(4000..=384000).contains(&self.sample_rate) {
            return Err(io::Error::new(
                ErrorKind::InvalidInput,
                "unsupported PCM format",
            ));
        }
        Ok(self.encoding.sample_bytes() * usize::from(self.channels))
    }

    fn reply(self) -> Vec<u8> {
        // AudioFormat from protos/client.proto has three positive varint fields.
        let mut proto = vec![8, self.encoding as u8, 16, self.channels as u8, 24];
        let mut rate = self.sample_rate;
        while rate >= 128 {
            proto.push(rate as u8 | 0x80);
            rate >>= 7;
        }
        proto.push(rate as u8);
        let mut reply = GET_FORMAT.to_le_bytes().to_vec();
        reply.extend_from_slice(&(proto.len() as u32).to_le_bytes());
        reply.extend_from_slice(&proto);
        reply
    }
}

struct Peer {
    socket: TcpStream,
    address: SocketAddr,
    id: i32,
    playing: bool,
    udp_address: Option<SocketAddr>,
    command: [u8; 4],
    received: usize,
    reply: Vec<u8>,
    sent: usize,
    last_response: Instant,
    next_heartbeat: Instant,
}

impl Peer {
    fn new(socket: TcpStream, address: SocketAddr, id: i32) -> Self {
        let now = Instant::now();
        Self {
            socket,
            address,
            id,
            playing: false,
            udp_address: None,
            command: [0; 4],
            received: 0,
            reply: Vec::new(),
            sent: 0,
            last_response: now,
            next_heartbeat: now + HEARTBEAT_INTERVAL,
        }
    }

    fn poll(&mut self, format_reply: &[u8], now: Instant) -> io::Result<()> {
        // Pending bytes survive partial writes; a slow client never blocks capture.
        for _ in 0..16 {
            if self.sent < self.reply.len() {
                match self.socket.write(&self.reply[self.sent..]) {
                    Ok(0) => return Err(ErrorKind::WriteZero.into()),
                    Ok(count) => {
                        self.sent += count;
                        continue;
                    }
                    Err(e) if e.kind() == ErrorKind::WouldBlock => break,
                    Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                    Err(e) => return Err(e),
                }
            }
            self.reply.clear();
            self.sent = 0;
            match self.socket.read(&mut self.command[self.received..]) {
                Ok(0) => return Err(ErrorKind::UnexpectedEof.into()),
                Ok(count) => self.received += count,
                Err(e) if e.kind() == ErrorKind::WouldBlock => break,
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                Err(e) => return Err(e),
            }
            if self.received != 4 {
                continue;
            }
            self.received = 0;
            match u32::from_le_bytes(self.command) {
                GET_FORMAT => self.reply.extend_from_slice(format_reply),
                START_PLAY if !self.playing => {
                    self.playing = true;
                    self.last_response = now;
                    self.next_heartbeat = now + HEARTBEAT_INTERVAL;
                    self.reply.extend_from_slice(&START_PLAY.to_le_bytes());
                    self.reply.extend_from_slice(&self.id.to_le_bytes());
                }
                HEARTBEAT if self.playing => self.last_response = now,
                _ => return Err(ErrorKind::InvalidData.into()),
            }
        }
        if self.playing && now >= self.next_heartbeat {
            if now.duration_since(self.last_response) > HEARTBEAT_TIMEOUT {
                return Err(ErrorKind::TimedOut.into());
            }
            self.reply.extend_from_slice(&HEARTBEAT.to_le_bytes());
            self.next_heartbeat = now + HEARTBEAT_INTERVAL;
        } else if !self.playing && now.duration_since(self.last_response) > Duration::from_secs(30)
        {
            return Err(ErrorKind::TimedOut.into());
        }
        Ok(())
    }
}

pub struct Server {
    listener: TcpListener,
    udp: UdpSocket,
    address: SocketAddrV4,
    peers: Vec<Peer>,
    next_id: i32,
    format_reply: Vec<u8>,
    frame_bytes: usize,
    packet_bytes: usize,
}

impl Server {
    pub fn bind(address: SocketAddrV4, format: Format) -> io::Result<Self> {
        let frame_bytes = format.frame_bytes()?;
        let listener = TcpListener::bind(address)?;
        listener.set_nonblocking(true)?;
        let address = SocketAddrV4::new(*address.ip(), listener.local_addr()?.port());
        let udp = UdpSocket::bind(address)?;
        udp.set_nonblocking(true)?;
        Ok(Self {
            listener,
            udp,
            address,
            peers: Vec::new(),
            next_id: 1,
            format_reply: format.reply(),
            frame_bytes,
            packet_bytes: UDP_PAYLOAD / frame_bytes * frame_bytes,
        })
    }

    pub fn local_addr(&self) -> SocketAddrV4 {
        self.address
    }

    pub fn poll(&mut self, mut on_peer: impl FnMut(bool, SocketAddr)) -> io::Result<()> {
        for _ in 0..16 {
            let (stream, address) = match self.listener.accept() {
                Ok(peer) => peer,
                Err(e) if e.kind() == ErrorKind::WouldBlock => break,
                Err(e)
                    if matches!(
                        e.kind(),
                        ErrorKind::ConnectionAborted
                            | ErrorKind::ConnectionReset
                            | ErrorKind::Interrupted
                    ) =>
                {
                    continue
                }
                Err(e) => return Err(e),
            };
            if stream.set_nonblocking(true).is_err() || stream.set_nodelay(true).is_err() {
                continue;
            }
            let id = self.next_id;
            self.peers.push(Peer::new(stream, address, id));
            self.next_id = self.next_id.checked_add(1).unwrap_or(1);
            while self.peers.iter().any(|p| p.id == self.next_id) {
                self.next_id = self.next_id.checked_add(1).unwrap_or(1);
            }
        }
        let now = Instant::now();
        self.peers.retain_mut(|p| {
            if p.poll(&self.format_reply, now).is_ok() {
                return true;
            }
            if p.udp_address.is_some() {
                on_peer(false, p.address);
            }
            false
        });
        read_registrations(&self.udp, |id, from| {
            if let Some(peer) = self
                .peers
                .iter_mut()
                .find(|peer| peer.playing && peer.id == id && peer.address.ip() == from.ip())
            {
                if peer.udp_address.replace(from).is_none() {
                    on_peer(true, peer.address);
                }
            }
        })
    }

    pub fn broadcast(&self, pcm: &[u8]) -> io::Result<()> {
        if !pcm.len().is_multiple_of(self.frame_bytes) {
            return Err(io::Error::new(ErrorKind::InvalidData, "partial PCM frame"));
        }
        for target in self.peers.iter().filter_map(|peer| peer.udp_address) {
            for packet in pcm.chunks(self.packet_bytes) {
                // A full send buffer or an unreachable phone can drop real-time audio.
                let _ = self.udp.send_to(packet, target);
            }
        }
        Ok(())
    }
}

fn read_registrations(
    socket: &UdpSocket,
    mut handle: impl FnMut(i32, SocketAddr),
) -> io::Result<()> {
    let mut bytes = [0; 5];
    for _ in 0..64 {
        match socket.recv_from(&mut bytes) {
            Ok((count, from)) => {
                if let Ok(id) = bytes[..count].try_into() {
                    handle(i32::from_le_bytes(id), from);
                }
            }
            Err(e) if e.kind() == ErrorKind::WouldBlock => break,
            // Winsock reports WSAEMSGSIZE for truncated incoming datagrams.
            Err(e)
                if e.raw_os_error() == Some(10040)
                    || matches!(
                        e.kind(),
                        ErrorKind::Interrupted
                            | ErrorKind::ConnectionReset
                            | ErrorKind::ConnectionRefused
                    ) =>
            {
                continue
            }
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

#[cfg(test)]
#[path = "sender/tests.rs"]
mod tests;
