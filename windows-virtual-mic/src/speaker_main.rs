use lyaudio_virtual_mic::{
    devices,
    events::{self, Events},
};
use serde_json::json;
use std::net::SocketAddrV4;
use std::process::ExitCode;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};

const USAGE: &str = "LyAudioSender devices | start --bind <IPv4:port> [--endpoint <id|default>] [--events-json] [--stop-on-stdin-close]";

struct Options {
    bind: SocketAddrV4,
    endpoint: String,
    stop_on_eof: bool,
}

fn parse(mut args: impl Iterator<Item = String>) -> Result<Options, String> {
    let mut bind = None;
    let mut endpoint = String::from("default");
    let mut stop_on_eof = false;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--bind" => {
                bind = Some(
                    args.next()
                        .ok_or("--bind needs IPv4:port")?
                        .parse::<SocketAddrV4>()
                        .map_err(|_| "invalid IPv4:port")?,
                )
            }
            "--endpoint" => {
                endpoint = args
                    .next()
                    .filter(|s| !s.is_empty() && !s.starts_with("--"))
                    .ok_or("missing endpoint ID")?
            }
            "--events-json" => (),
            "--stop-on-stdin-close" => stop_on_eof = true,
            _ => return Err(format!("unknown argument {arg}")),
        }
    }
    Ok(Options {
        bind: bind.ok_or("missing --bind")?,
        endpoint,
        stop_on_eof,
    })
}

#[cfg(windows)]
fn run(
    options: Options,
    events: &Events,
    stop: Arc<AtomicBool>,
) -> Result<(), Box<dyn std::error::Error>> {
    use lyaudio_virtual_mic::{
        sender::Server,
        wasapi::{Capture, CaptureFormat},
    };
    events::install_stop_handler(&stop, options.stop_on_eof)?;
    let mut capture = Capture::open(&options.endpoint, CaptureFormat::DeviceMix)?;
    let server = Server::bind(options.bind, capture.format)?;
    serve(server, events, &stop, |server| {
        capture.read_packet(|pcm, _| server.broadcast(pcm))
    })
}

#[cfg(windows)]
fn serve(
    mut server: lyaudio_virtual_mic::sender::Server,
    events: &Events,
    stop: &AtomicBool,
    mut read_packet: impl FnMut(
        &lyaudio_virtual_mic::sender::Server,
    ) -> Result<bool, Box<dyn std::error::Error>>,
) -> Result<(), Box<dyn std::error::Error>> {
    let address = server.local_addr();
    events.emit(json!({"event":"ready", "address":address}));
    while !stop.load(Ordering::Relaxed) {
        server.poll(|connected, peer| {
            if connected {
                events.connected(peer);
            } else {
                events.disconnected(peer, "session ended");
            }
        })?;
        for _ in 0..32 {
            if !read_packet(&server)? {
                break;
            }
        }
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    Ok(())
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;
    use lyaudio_virtual_mic::sender::{Format, Server};

    #[test]
    fn device_loss_ends_the_session_and_releases_both_sockets() {
        let format = Format {
            encoding: 1,
            channels: 2,
            sample_rate: 48_000,
        };
        let server = Server::bind("127.0.0.1:0".parse().unwrap(), format).unwrap();
        let address = server.local_addr();
        let error = serve(server, &Events::default(), &AtomicBool::new(false), |_| {
            Err("capture device invalidated".into())
        })
        .unwrap_err();
        assert_eq!(error.to_string(), "capture device invalidated");
        assert!(Server::bind(address, format).is_ok());
    }
}

#[cfg(not(windows))]
fn run(_: Options, _: &Events, _: Arc<AtomicBool>) -> Result<(), Box<dyn std::error::Error>> {
    Err("WASAPI capture requires Windows".into())
}

fn main() -> ExitCode {
    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        Some("devices") if args.len() == 0 => match devices::list() {
            Ok(devices) => {
                println!("{devices}");
                ExitCode::SUCCESS
            }
            Err(message) => {
                eprintln!("{message}");
                ExitCode::FAILURE
            }
        },
        Some("start") => {
            let args: Vec<_> = args.collect();
            let stop = Arc::new(AtomicBool::new(false));
            let (events, writer) =
                Events::create(args.iter().any(|a| a == "--events-json"), stop.clone());
            let result = parse(args.into_iter())
                .and_then(|options| run(options, &events, stop).map_err(|e| e.to_string()));
            if let Err(message) = &result {
                events.error(message, true);
            }
            events.emit(json!({"event":"stopped"}));
            drop(events);
            if let Some(writer) = writer {
                let _ = writer.join();
            }
            if result.is_ok() {
                ExitCode::SUCCESS
            } else {
                ExitCode::FAILURE
            }
        }
        Some("--help" | "-h") => {
            println!("{USAGE}");
            ExitCode::SUCCESS
        }
        _ => {
            eprintln!("{USAGE}");
            ExitCode::FAILURE
        }
    }
}
