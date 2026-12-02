mod phone;
mod source;

use source::{Source, RATE};
use std::net::{SocketAddrV4, TcpListener};
use std::path::PathBuf;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::time::{Duration, Instant};
use usbip_audio::uac2::{Uac2Config, Uac2Device};
use usbip_audio::{usbip_exe, MonotonicClock, Server};

const NAME: &str = "LyAudio Microphone";
const BUS_ID: &str = "1-1";
const USAGE: &str = "LyAudioMic tone [--attach] [--stop-file PATH]\nLyAudioMic phone [--bind IPv4:PORT] [--attach] [--stop-file PATH]\nPhone input defaults to 127.0.0.1:65529. USB/IP is local. Press Ctrl+C to stop.";

#[derive(PartialEq)]
enum Mode {
    Tone,
    Phone,
}

struct Options {
    mode: Mode,
    bind: SocketAddrV4,
    attach: bool,
    stop_file: Option<PathBuf>,
}

fn options(mut args: impl Iterator<Item = String>) -> Result<Option<Options>, String> {
    let mode = match args.next().as_deref() {
        Some("tone") => Mode::Tone,
        Some("phone") => Mode::Phone,
        Some("--help" | "-h") => return Ok(None),
        _ => return Err(USAGE.into()),
    };
    let mut opts = Options {
        mode,
        bind: SocketAddrV4::new(std::net::Ipv4Addr::LOCALHOST, 65529),
        attach: false,
        stop_file: None,
    };
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--attach" => opts.attach = true,
            "--stop-file" => {
                opts.stop_file = Some(args.next().ok_or("--stop-file needs a path")?.into())
            }
            "--bind" if opts.mode == Mode::Phone => {
                opts.bind = args
                    .next()
                    .ok_or("--bind needs IPv4:PORT")?
                    .parse()
                    .map_err(|_| "--bind needs IPv4:PORT")?;
                if opts.bind.ip().is_unspecified() {
                    return Err("choose a specific LAN or loopback IP for phone input".into());
                }
            }
            _ => return Err(format!("unknown option {arg}\n{USAGE}")),
        }
    }
    Ok(Some(opts))
}

fn device_config() -> Uac2Config {
    Uac2Config {
        vendor_id: 0x1209,
        product_id: 0x0001, // pid.codes test PID for the prototype.
        bcd_device: 0x0100,
        manufacturer: "LyAudio".into(),
        product: NAME.into(),
        serial: "LyAudio-Mic-0001".into(),
        sample_rate: RATE,
        playback_channels: 0,
        capture_channels: 1,
        playback_name: None,
        capture_name: None,
        capture_connector: false,
    }
}

fn run(opts: Options) -> Result<(), String> {
    let stop = Arc::new(AtomicBool::new(false));
    let signal = stop.clone();
    ctrlc::set_handler(move || signal.store(true, Ordering::Relaxed)).map_err(|e| e.to_string())?;
    let mut next_check = Instant::now();
    let mut stopping = || {
        if Instant::now() >= next_check {
            next_check = Instant::now() + Duration::from_millis(100);
            if opts.stop_file.as_ref().is_some_and(|path| path.exists()) {
                stop.store(true, Ordering::Relaxed);
            }
        }
        stop.load(Ordering::Relaxed)
    };
    if stopping() {
        return Ok(());
    }
    let (source, listener) = match opts.mode {
        Mode::Tone => (Source::Tone, None),
        Mode::Phone => {
            let listener = TcpListener::bind(opts.bind)
                .map_err(|e| format!("phone input {}: {e}", opts.bind))?;
            println!(
                "phone input {}",
                listener.local_addr().map_err(|e| e.to_string())?
            );
            (Source::Phone(Default::default()), Some(listener))
        }
    };
    let source = Arc::new(source);
    let device = Uac2Device::new(device_config(), source.clone())?;
    let server = Server::start(0, Arc::new(MonotonicClock::new())).map_err(|e| e.to_string())?;
    server.add(BUS_ID, Arc::new(device));
    println!("USB/IP 127.0.0.1:{} bus {BUS_ID}", server.port());
    let attachment = if opts.attach {
        let exe = usbip_exe::find()
            .ok_or("usbip-win2 client not found; install the client or set USBIP_EXE")?;
        let port = usbip_exe::attach(&exe, server.port(), BUS_ID)?;
        println!("attached {NAME} to port {port}");
        Some((exe, port))
    } else {
        None
    };
    println!("ready");
    let capture = if let (Some(listener), Source::Phone(queue)) = (listener, source.as_ref()) {
        phone::receive(listener, queue, stopping).map_err(|e| format!("phone input: {e}"))
    } else {
        while !stopping() {
            std::thread::sleep(Duration::from_millis(100));
        }
        Ok(())
    };
    if let Some((exe, port)) = attachment {
        usbip_exe::detach(&exe, port)?;
    }
    capture
}

fn main() -> std::process::ExitCode {
    let result = options(std::env::args().skip(1)).and_then(|opts| match opts {
        Some(opts) => run(opts),
        None => {
            println!("{USAGE}");
            Ok(())
        }
    });
    match result {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            std::process::ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use usbip_audio::{IsoTiming, UsbDevice};

    #[test]
    fn usb_capture_has_one_channel_and_preserves_phone_sample_alignment() {
        let source = Arc::new(Source::Phone(Default::default()));
        let device = Uac2Device::new(device_config(), source.clone()).unwrap();
        assert!(device.iso_endpoint(0x01).is_none());
        let capture = device.iso_endpoint(0x82).unwrap();
        let timing = IsoTiming {
            start_ns: 0,
            packet_ns: capture.packet_ns,
        };
        let input: [i16; 6] = [i16::MIN, -1, 0, 1, 6789, i16::MAX];
        let Source::Phone(queue) = source.as_ref() else {
            unreachable!()
        };
        let bytes: Vec<_> = input.iter().flat_map(|v| v.to_le_bytes()).collect();
        queue.lock().unwrap().push(&bytes.repeat(240));
        let mut pcm = vec![];
        assert_eq!(
            device.iso_in(0x82, timing, &[24, 24], &mut pcm),
            vec![24, 24]
        );
        let expected: Vec<_> = input
            .iter()
            .flat_map(|&v| (i32::from(v) << 16).to_le_bytes())
            .collect();
        assert_eq!(pcm, expected.repeat(2));
        queue.lock().unwrap().reset();
        pcm.clear();
        assert_eq!(device.iso_in(0x82, timing, &[24], &mut pcm), vec![24]);
        assert_eq!(pcm, vec![0; 24]);
    }

    #[test]
    fn defaults_to_loopback_requires_explicit_lan_ip() {
        let parse = |s: &str| options(s.split_whitespace().map(str::to_string));
        let phone = parse("phone").unwrap().unwrap();
        assert!(phone.bind.ip().is_loopback() && !phone.attach);
        assert!(parse("tone --bind 192.168.1.2:65529").is_err());
        assert!(parse("phone --bind 0.0.0.0:65529").is_err());
        let lan = parse("phone --bind 192.168.1.2:65529 --attach")
            .unwrap()
            .unwrap();
        assert_eq!(lan.bind.to_string(), "192.168.1.2:65529");
        assert!(lan.attach);
        let config = device_config();
        assert_eq!(
            (
                config.playback_channels,
                config.capture_channels,
                config.sample_rate
            ),
            (0, 1, 48_000)
        );
        assert!(!config.capture_connector);
    }
}
