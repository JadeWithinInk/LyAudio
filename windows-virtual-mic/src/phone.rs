use crate::{echo::EchoSession, events::Events, processing::MicProcessing, source::PcmQueue};
use std::io::{self, ErrorKind, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::sync::Mutex;
use std::thread;
use std::time::{Duration, Instant};

fn chunk(
    stream: &mut TcpStream,
    buf: &mut [u8],
    deadline: Instant,
    stopping: &mut impl FnMut() -> bool,
) -> io::Result<usize> {
    loop {
        if stopping() {
            return Ok(0);
        }
        if Instant::now() >= deadline {
            return Err(ErrorKind::TimedOut.into());
        }
        match stream.read(buf) {
            Err(e)
                if matches!(
                    e.kind(),
                    ErrorKind::WouldBlock | ErrorKind::TimedOut | ErrorKind::Interrupted
                ) => {}
            other => return other,
        }
    }
}

fn handshake(stream: &mut TcpStream, stopping: &mut impl FnMut() -> bool) -> io::Result<bool> {
    stream.set_nonblocking(false)?;
    stream.set_read_timeout(Some(Duration::from_millis(100)))?;
    stream.set_write_timeout(Some(Duration::from_secs(2)))?;
    stream.set_nodelay(true)?;
    let deadline = Instant::now() + Duration::from_secs(3);
    let mut header = [0; 8];
    let mut filled = 0;
    while filled < header.len() {
        let n = chunk(stream, &mut header[filled..], deadline, stopping)?;
        if n == 0 {
            return Ok(false);
        }
        filled += n;
    }
    if &header != b"ASMIC001" {
        return Err(io::Error::new(ErrorKind::InvalidData, "expected ASMIC001"));
    }
    stream.write_all(&[1])?;
    Ok(true)
}

fn stream_pcm(
    stream: &mut TcpStream,
    queue: &Mutex<PcmQueue>,
    events: &Events,
    mut processing: MicProcessing,
    stopping: &mut impl FnMut() -> bool,
) -> io::Result<()> {
    let mut bytes = [0; 8192];
    let mut last_report = Instant::now();
    let mut peak = 0;
    loop {
        let n = chunk(
            stream,
            &mut bytes,
            Instant::now() + Duration::from_secs(5),
            &mut || {
                if events.machine() && last_report.elapsed() >= Duration::from_millis(100) {
                    events.level(peak);
                    peak = 0;
                    last_report = Instant::now();
                }
                stopping()
            },
        )?;
        if n == 0 {
            return Ok(());
        }
        let observed = processing.push(&bytes[..n], queue, events);
        peak = peak.max(observed);
    }
}

fn session(
    mut stream: TcpStream,
    peer: SocketAddr,
    queue: &Mutex<PcmQueue>,
    events: &Events,
    aec_device: Option<&str>,
    ai_denoise: bool,
    stopping: &mut impl FnMut() -> bool,
) -> io::Result<()> {
    if !handshake(&mut stream, stopping)? {
        return Ok(());
    }
    events.connected(peer);
    let echo = aec_device.and_then(|device| EchoSession::open(device, events));
    let processing = MicProcessing::new(echo, ai_denoise);
    let result = stream_pcm(&mut stream, queue, events, processing, stopping);
    queue.lock().unwrap().reset();
    let reason = match &result {
        Err(e) if e.kind() == ErrorKind::TimedOut => "timeout",
        Err(_) => "io_error",
        Ok(()) if stopping() => "stopped",
        Ok(()) => "closed",
    };
    events.disconnected(peer, reason);
    result
}

pub fn receive(
    listener: TcpListener,
    queue: &Mutex<PcmQueue>,
    events: &Events,
    aec_device: Option<&str>,
    ai_denoise: bool,
    mut stopping: impl FnMut() -> bool,
) -> io::Result<()> {
    listener.set_nonblocking(true)?;
    while !stopping() {
        match listener.accept() {
            Ok((stream, addr)) => {
                if let Err(e) = session(
                    stream,
                    addr,
                    queue,
                    events,
                    aec_device,
                    ai_denoise,
                    &mut stopping,
                ) {
                    events.error(&format!("phone {addr}: {e}"), false);
                }
            }
            Err(e) if e.kind() == ErrorKind::WouldBlock => thread::sleep(Duration::from_millis(20)),
            Err(e) if e.kind() == ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::source::Source;
    use std::sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    };
    use usbip_audio::uac2::Uac2Streams;

    #[test]
    fn receiver_accepts_fragmented_handshake_and_reconnects_with_silence() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let audio = Arc::new(Source::Phone(Default::default()));
        let running = AtomicBool::new(true);
        thread::scope(|scope| {
            scope.spawn(|| {
                let Source::Phone(queue) = audio.as_ref() else {
                    unreachable!()
                };
                receive(listener, queue, &Events::default(), None, false, || {
                    !running.load(Ordering::Relaxed)
                })
                .unwrap();
            });
            let run = std::panic::catch_unwind(|| {
                let mut invalid = TcpStream::connect(addr).unwrap();
                invalid
                    .set_read_timeout(Some(Duration::from_secs(2)))
                    .unwrap();
                invalid.write_all(b"BADINPUT").unwrap();
                assert_eq!(invalid.read(&mut [0]).unwrap(), 0);
                for sample in [-2345_i16, 4321] {
                    let mut client = TcpStream::connect(addr).unwrap();
                    client
                        .set_read_timeout(Some(Duration::from_secs(2)))
                        .unwrap();
                    client.write_all(b"ASM").unwrap();
                    client.write_all(b"IC001").unwrap();
                    let mut ack = [0];
                    client.read_exact(&mut ack).unwrap();
                    assert_eq!(ack, [1]);
                    let mut read = [99; 1];
                    audio.capture(0, &mut read);
                    assert_eq!(read, [0]);
                    let data = sample.to_le_bytes().repeat(2400);
                    client.write_all(&data[..1]).unwrap();
                    client.write_all(&data[1..]).unwrap();
                    let deadline = Instant::now() + Duration::from_secs(2);
                    loop {
                        audio.capture(0, &mut read);
                        if read == [i32::from(sample) << 16] {
                            break;
                        }
                        assert!(Instant::now() < deadline, "no samples received");
                        thread::sleep(Duration::from_millis(5));
                    }
                    client.write_all(&[0xff]).unwrap();
                }
            });
            running.store(false, Ordering::Relaxed);
            if let Err(panic) = run {
                std::panic::resume_unwind(panic);
            }
        });
    }
}
