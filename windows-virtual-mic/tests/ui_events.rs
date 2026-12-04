use serde_json::Value;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, Receiver};
use std::time::{Duration, Instant};

struct Backend {
    child: Child,
    lines: Receiver<String>,
}

impl Backend {
    fn spawn(command: &mut Command) -> Self {
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let output = child.stdout.take().unwrap();
        let (sender, lines) = mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(output).lines().map_while(Result::ok) {
                if sender.send(line).is_err() {
                    break;
                }
            }
        });
        Self { child, lines }
    }

    fn next(&self) -> Value {
        let line = self.lines.recv_timeout(Duration::from_secs(5)).unwrap();
        serde_json::from_str(&line).unwrap()
    }

    fn expect(&self, event: &str) -> Value {
        let item = self.next();
        assert_eq!(item["event"], event, "{item}");
        item
    }
}

impl Drop for Backend {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn command() -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_LyAudioMic"));
    command.args([
        "phone",
        "--bind",
        "127.0.0.1:0",
        "--events-json",
        "--stop-on-stdin-close",
    ]);
    command
}

#[test]
fn events_follow_handshake_amplitude_idle_disconnect_and_parent_exit() {
    let mut backend = Backend::spawn(&mut command());
    let listening = backend.expect("listening");
    let address = listening["address"].as_str().unwrap();
    let mut bad = TcpStream::connect(address).unwrap();
    bad.write_all(b"BADINPUT").unwrap();
    assert_eq!(backend.expect("error")["fatal"], false);

    for (sample, expected) in [(i16::MIN, 1.0), (8192i16, 0.25)] {
        let mut phone = TcpStream::connect(address).unwrap();
        phone
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        phone.write_all(b"ASMI").unwrap();
        phone.write_all(b"C001").unwrap();
        let mut ack = [0];
        phone.read_exact(&mut ack).unwrap();
        assert_eq!(ack, [1]);
        let connected = backend.expect("connected");
        assert_eq!(connected["ip"], "127.0.0.1");
        assert_eq!(connected["peer"], phone.local_addr().unwrap().to_string());
        let [low, high] = sample.to_le_bytes();
        phone.write_all(&[low]).unwrap();
        phone.write_all(&[high]).unwrap();
        let until = Instant::now() + Duration::from_secs(3);
        while backend.expect("level")["peak"] != expected {
            assert!(Instant::now() < until, "expected {expected}");
        }
        assert_eq!(backend.expect("level")["peak"], 0.0);
        if expected == 1.0 {
            drop(phone);
        } else {
            drop(backend.child.stdin.take());
        }
        loop {
            let item = backend.next();
            if item["event"] == "level" {
                continue;
            }
            assert_eq!(item["event"], "disconnected");
            assert_eq!(
                item["reason"],
                if expected == 1.0 { "closed" } else { "stopped" }
            );
            break;
        }
    }
    backend.expect("stopped");
    assert!(backend.child.wait().unwrap().success());
}

#[test]
fn attach_error_does_not_mark_device_ready() {
    let mut cmd = command();
    cmd.arg("--attach").env(
        "USBIP_EXE",
        std::env::temp_dir().join("lyaudio-missing-usbip-test-executable"),
    );
    let mut backend = Backend::spawn(&mut cmd);
    backend.expect("listening");
    assert_eq!(backend.expect("error")["fatal"], true);
    backend.expect("stopped");
    assert!(!backend.child.wait().unwrap().success());
}

#[test]
fn attached_backend_reports_ready_and_detaches_only_its_own_port() {
    let id = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let directory = std::env::temp_dir().join(format!("lyaudio-usbip-{}-{id}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let log = directory.join("commands.txt");
    #[cfg(windows)]
    let (filename, script) = ("usbip-test.cmd", "@echo off\necho %*>>\"%LYAUDIO_TEST_COMMANDS%\"\nif \"%1\"==\"--tcp-port\" (echo 19) else (echo port 19 detached)\n");
    #[cfg(not(windows))]
    let (filename, script) = ("usbip-test", "#!/bin/sh\necho \"$*\" >> \"$LYAUDIO_TEST_COMMANDS\"\nif [ \"$1\" = --tcp-port ]; then echo 19; else echo 'port 19 detached'; fi\n");
    let exe = directory.join(filename);
    std::fs::write(&exe, script).unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&exe, std::fs::Permissions::from_mode(0o700)).unwrap();
    }
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_LyAudioMic"));
    cmd.args([
        "start",
        "--bind",
        "127.0.0.1:0",
        "--events-json",
        "--stop-on-stdin-close",
    ])
    .env("USBIP_EXE", &exe)
    .env("LYAUDIO_TEST_COMMANDS", &log);
    let mut backend = Backend::spawn(&mut cmd);
    backend.expect("listening");
    let ready = backend.expect("ready");
    assert_eq!(ready["port"], 19);
    assert_eq!(ready["device"], "LyAudio Microphone");
    drop(backend.child.stdin.take());
    backend.expect("stopped");
    assert!(backend.child.wait().unwrap().success());
    let history = std::fs::read_to_string(&log).unwrap();
    let commands: Vec<_> = history.lines().map(str::trim).collect();
    assert_eq!(commands.len(), 2);
    assert!(commands[0].ends_with("attach --remote 127.0.0.1 --bus-id 1-1 --once --terse"));
    assert_eq!(commands[1], "detach --port 19");
    std::fs::remove_file(exe).unwrap();
    std::fs::remove_file(log).unwrap();
    std::fs::remove_dir(directory).unwrap();
}
#[test]
fn missing_aec_plugin_preserves_phone_audio() {
    let folder = std::env::temp_dir().join(format!("lyaudio-aec-bypass-{}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    let executable = folder.join(format!("LyAudioMic{}", std::env::consts::EXE_SUFFIX));
    std::fs::copy(env!("CARGO_BIN_EXE_LyAudioMic"), &executable).unwrap();

    let mut cmd = Command::new(executable);
    cmd.args([
        "phone",
        "--bind",
        "127.0.0.1:0",
        "--events-json",
        "--stop-on-stdin-close",
        "--aec-device",
        "default",
    ]);
    let mut backend = Backend::spawn(&mut cmd);
    let listening = backend.expect("listening");
    let mut phone = TcpStream::connect(listening["address"].as_str().unwrap()).unwrap();
    phone.write_all(b"ASMIC001").unwrap();
    let mut ack = [0];
    phone.read_exact(&mut ack).unwrap();
    assert_eq!(ack, [1]);
    backend.expect("connected");
    let event = backend.expect("aec");
    assert_eq!(event["state"], "bypass");
    assert!(event["message"]
        .as_str()
        .unwrap()
        .contains("lyaudio_aec.dll"));
    phone.write_all(&8192i16.to_le_bytes().repeat(480)).unwrap();
    let until = Instant::now() + Duration::from_secs(3);
    while backend.expect("level")["peak"] != 0.25 {
        assert!(Instant::now() < until);
    }
    drop(backend.child.stdin.take());
    assert!(backend.child.wait().unwrap().success());
    drop(backend);
    std::fs::remove_dir_all(folder).unwrap();
}
