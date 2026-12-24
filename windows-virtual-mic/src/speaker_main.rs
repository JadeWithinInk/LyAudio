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

#[cfg(not(windows))]
fn run(_: Options, _: &Events, _: Arc<AtomicBool>) -> Result<(), Box<dyn std::error::Error>> {
    Err("WASAPI capture requires Windows".into())
}

fn main() -> ExitCode {
    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        Some("devices") if args.len() == 0 => devices::print(),
        Some("start") => {
            let args: Vec<_> = args.collect();
            let json_lines = args.iter().any(|a| a == "--events-json");
            events::session(json_lines, |events, stop| {
                run(parse(args.into_iter())?, events, stop).map_err(|e| e.to_string())
            })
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

#[cfg(all(test, windows))]
mod tests {
    use super::*;
    use lyaudio_virtual_mic::sender::{Encoding, Format, Server};

    #[test]
    fn device_loss_ends_the_session_and_releases_both_sockets() {
        let format = Format {
            encoding: Encoding::Float32,
            channels: 2,
            sample_rate: 48_000,
        };
        // Windows can reserve UDP ports that TCP still hands out, so start from a port UDP accepts.
        let server = (0..20)
            .find_map(|_| {
                let probe = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
                let port = probe.local_addr().unwrap().port();
                drop(probe);
                Server::bind(format!("127.0.0.1:{port}").parse().unwrap(), format).ok()
            })
            .expect("no loopback port is free for both TCP and UDP");
        let address = server.local_addr();
        let error = serve(server, &Events::default(), &AtomicBool::new(false), |_| {
            Err("capture device invalidated".into())
        })
        .unwrap_err();
        assert_eq!(error.to_string(), "capture device invalidated");
        assert!(Server::bind(address, format).is_ok());
    }
}
