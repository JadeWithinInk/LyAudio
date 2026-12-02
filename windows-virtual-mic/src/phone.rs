use crate::source::PcmQueue;
use std::io::{self, ErrorKind, Read, Write};
use std::net::{TcpListener, TcpStream};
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

fn session(
    mut stream: TcpStream,
    queue: &Mutex<PcmQueue>,
    stopping: &mut impl FnMut() -> bool,
) -> io::Result<()> {
    stream.set_nonblocking(false)?;
    stream.set_read_timeout(Some(Duration::from_millis(100)))?;
    stream.set_write_timeout(Some(Duration::from_secs(2)))?;
    stream.set_nodelay(true)?;
    let deadline = Instant::now() + Duration::from_secs(3);
    let mut header = [0; 8];
    let mut filled = 0;
    while filled < header.len() {
        let n = chunk(&mut stream, &mut header[filled..], deadline, stopping)?;
        if n == 0 {
            return Ok(());
        }
        filled += n;
    }
    if &header != b"ASMIC001" {
        return Err(io::Error::new(ErrorKind::InvalidData, "expected ASMIC001"));
    }
    stream.write_all(&[1])?;
    let mut bytes = [0; 8192];
    loop {
        let n = chunk(
            &mut stream,
            &mut bytes,
            Instant::now() + Duration::from_secs(5),
            stopping,
        )?;
        if n == 0 {
            return Ok(());
        }
        queue.lock().unwrap().push(&bytes[..n]);
    }
}

pub fn receive(
    listener: TcpListener,
    queue: &Mutex<PcmQueue>,
    mut stopping: impl FnMut() -> bool,
) -> io::Result<()> {
    listener.set_nonblocking(true)?;
    while !stopping() {
        match listener.accept() {
            Ok((stream, addr)) => {
                let result = session(stream, queue, &mut stopping);
                queue.lock().unwrap().reset();
                if let Err(e) = result {
                    eprintln!("phone {addr}: {e}");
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
                receive(listener, queue, || !running.load(Ordering::Relaxed)).unwrap();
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
