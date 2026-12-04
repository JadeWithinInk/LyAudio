use lyaudio_virtual_mic::{aec::AecBackend, denoiser::DenoiseStrength, devices, events};
mod echo;
mod phone;
mod processing;
mod source;

use events::Events;
use serde_json::json;
use source::{Source, RATE};
use std::net::{SocketAddrV4, TcpListener};
use std::path::PathBuf;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::time::Duration;
use usbip_audio::uac2::{Uac2Config, Uac2Device};
use usbip_audio::{usbip_exe, MonotonicClock, Server};

const NAME: &str = "LyAudio Microphone";
const BUS_ID: &str = "1-1";
const USAGE: &str = "LyAudioMic devices\nLyAudioMic start [--bind IPv4:PORT] [--aec-device default|ENDPOINT_ID] [--aec-backend sonora|speex] [--ai-denoise | --strong-denoise]\nAEC: either AEC option enables cancellation; defaults to Sonora and the default playback endpoint.\nLyAudioMic tone\nSession options: --events-json, --stop-on-stdin-close, --no-attach (USB/IP diagnostics).";

#[derive(PartialEq)]
enum Mode {
    Tone,
    Phone,
}

struct Options {
    mode: Mode,
    bind: SocketAddrV4,
    attach: bool,
    aec_device: Option<String>,
    aec_backend: AecBackend,
    denoise: Option<DenoiseStrength>,
    stop_on_stdin_close: bool,
}

fn options(mut args: impl Iterator<Item = String>) -> Result<Option<Options>, String> {
    let mode = match args.next().as_deref() {
        Some("tone") => Mode::Tone,
        Some("start") => Mode::Phone,
        Some("--help" | "-h") => return Ok(None),
        _ => return Err(USAGE.into()),
    };
    let mut opts = Options {
        mode,
        bind: SocketAddrV4::new(std::net::Ipv4Addr::LOCALHOST, 65529),
        attach: true,
        aec_device: None,
        aec_backend: AecBackend::default(),
        denoise: None,
        stop_on_stdin_close: false,
    };
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--no-attach" => opts.attach = false,
            "--stop-on-stdin-close" => opts.stop_on_stdin_close = true,
            "--events-json" => {}
            "--ai-denoise" if opts.mode == Mode::Phone => {
                opts.denoise.get_or_insert(DenoiseStrength::Standard);
            }
            "--strong-denoise" if opts.mode == Mode::Phone => {
                opts.denoise = Some(DenoiseStrength::Strong);
            }
            "--aec-device" if opts.mode == Mode::Phone => {
                let device = args
                    .next()
                    .filter(|id| !id.trim().is_empty() && !id.starts_with("--"))
                    .ok_or("--aec-device needs default or a playback endpoint ID")?;
                opts.aec_device = Some(device);
            }
            "--aec-backend" if opts.mode == Mode::Phone => {
                opts.aec_backend = args
                    .next()
                    .ok_or("--aec-backend needs sonora or speex")?
                    .parse()?;
                opts.aec_device.get_or_insert_with(|| "default".to_owned());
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

struct Attachment {
    exe: PathBuf,
    port: Option<u32>,
}

impl Attachment {
    fn detach(&mut self) -> Result<(), String> {
        let Some(port) = self.port.take() else {
            return Ok(());
        };
        let result = std::process::Command::new(&self.exe)
            .args(["detach", "--port", &port.to_string()])
            .output()
            .map_err(|e| format!("usbip detach port {port}: {e}"))?;
        if result.status.success() {
            Ok(())
        } else {
            Err(format!(
                "usbip detach port {port}: {} {}{}",
                result.status,
                String::from_utf8_lossy(&result.stdout),
                String::from_utf8_lossy(&result.stderr)
            ))
        }
    }
}

impl Drop for Attachment {
    fn drop(&mut self) {
        if let Err(e) = self.detach() {
            eprintln!("{e}");
        }
    }
}

fn run(opts: Options, events: &Events, stop: Arc<AtomicBool>) -> Result<(), String> {
    events::install_stop_handler(&stop, opts.stop_on_stdin_close)?;
    let stopping = || stop.load(Ordering::Relaxed);
    if stopping() {
        return Ok(());
    }
    let (source, listener) = match opts.mode {
        Mode::Tone => (Source::Tone, None),
        Mode::Phone => {
            let listener = TcpListener::bind(opts.bind)
                .map_err(|e| format!("phone input {}: {e}", opts.bind))?;
            (Source::Phone(Default::default()), Some(listener))
        }
    };
    let source = Arc::new(source);
    let device = Uac2Device::new(device_config(), source.clone())?;
    let server = Server::start(0, Arc::new(MonotonicClock::new())).map_err(|e| e.to_string())?;
    server.add(BUS_ID, Arc::new(device));
    let mut attachment = if opts.attach {
        let exe = usbip_exe::find()
            .ok_or("usbip-win2 client not found; install the client or set USBIP_EXE")?;
        let port = usbip_exe::attach(&exe, server.port(), BUS_ID)?;
        if port == 0 || port > i32::MAX as u32 {
            return Err(format!("invalid usbip attach port {port}"));
        }
        Some(Attachment {
            exe,
            port: Some(port),
        })
    } else {
        None
    };
    let address = listener
        .as_ref()
        .map(TcpListener::local_addr)
        .transpose()
        .map_err(|e| e.to_string())?;
    let aec = opts.aec_device.as_deref().map(|id| (id, opts.aec_backend));
    if events.machine() {
        events.emit(json!({
            "event": "ready", "device": NAME, "address": address, "usbPort": server.port(),
            "port": attachment.as_ref().and_then(|a| a.port),
            "aecBackend": aec.map(|(_, backend)| backend.as_str()),
        }));
    } else {
        println!("{NAME} ready (USB/IP 127.0.0.1:{})", server.port());
        if let Some(address) = address {
            println!("Listening on {address}");
        }
    }
    let capture = if let (Some(listener), Source::Phone(queue)) = (listener, source.as_ref()) {
        phone::receive(listener, queue, events, aec, opts.denoise, stopping)
            .map_err(|e| format!("phone input: {e}"))
    } else {
        while !stopping() {
            std::thread::sleep(Duration::from_millis(100));
        }
        Ok(())
    };
    if let Some(attachment) = &mut attachment {
        attachment.detach()?;
    }
    capture
}

fn main() -> std::process::ExitCode {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if args == ["devices"] {
        return match devices::list() {
            Ok(devices) => {
                println!("{devices}");
                std::process::ExitCode::SUCCESS
            }
            Err(error) => {
                eprintln!("{error}");
                std::process::ExitCode::FAILURE
            }
        };
    }
    let stop = Arc::new(AtomicBool::new(false));
    let (events, writer) = Events::create(args.iter().any(|a| a == "--events-json"), stop.clone());
    let result = options(args.into_iter()).and_then(|opts| match opts {
        Some(opts) => run(opts, &events, stop),
        None => {
            if events.machine() {
                events.emit(json!({"event":"help","message":USAGE}));
            } else {
                println!("{USAGE}");
            }
            Ok(())
        }
    });
    let code = match result {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) => {
            events.error(&e, true);
            std::process::ExitCode::FAILURE
        }
    };
    if events.machine() {
        events.emit(json!({"event":"stopped"}));
    }
    drop(events);
    if let Some(writer) = writer {
        let _ = writer.join();
    }
    code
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
    fn selects_the_aec_backend_and_endpoint_independently() {
        let parse = |s: &str| options(s.split_whitespace().map(str::to_string));
        assert!(parse("start").unwrap().unwrap().aec_device.is_none());
        for (args, endpoint, backend) in [
            ("start --aec-device speaker", "speaker", AecBackend::Sonora),
            ("start --aec-backend sonora", "default", AecBackend::Sonora),
            ("start --aec-backend speex", "default", AecBackend::Speex),
            (
                "start --aec-device speaker --aec-backend speex",
                "speaker",
                AecBackend::Speex,
            ),
            (
                "start --aec-backend speex --aec-device speaker",
                "speaker",
                AecBackend::Speex,
            ),
        ] {
            let opts = parse(args).unwrap().unwrap();
            assert_eq!(opts.aec_device.as_deref(), Some(endpoint));
            assert_eq!(opts.aec_backend, backend);
        }
        for invalid in [
            "start --aec-backend",
            "start --aec-backend other",
            "tone --aec-backend speex",
        ] {
            assert!(parse(invalid).is_err());
        }
    }

    #[test]
    fn defaults_to_loopback_requires_explicit_lan_ip() {
        let parse = |s: &str| options(s.split_whitespace().map(str::to_string));
        let phone = parse("start").unwrap().unwrap();
        assert!(phone.bind.ip().is_loopback() && phone.attach && phone.denoise.is_none());
        assert!(!parse("tone --no-attach").unwrap().unwrap().attach);
        assert!(parse("tone --ai-denoise").is_err());
        assert!(parse("tone --strong-denoise").is_err());
        for args in [
            "start --strong-denoise",
            "start --strong-denoise --ai-denoise",
            "start --ai-denoise --strong-denoise",
        ] {
            assert_eq!(
                parse(args).unwrap().unwrap().denoise,
                Some(DenoiseStrength::Strong)
            );
        }
        let both = parse("start --aec-device default --ai-denoise")
            .unwrap()
            .unwrap();
        assert_eq!(both.denoise, Some(DenoiseStrength::Standard));
        assert_eq!(both.aec_device.as_deref(), Some("default"));
        assert!(parse("tone --bind 192.168.1.2:65529").is_err());
        assert!(parse("start --bind 0.0.0.0:65529").is_err());
        let lan = parse("start --bind 192.168.1.2:65529").unwrap().unwrap();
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
