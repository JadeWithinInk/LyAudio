use serde_json::{json, Value};
use std::io::{self, Write};
use std::net::SocketAddr;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    mpsc::{self, SyncSender},
    Arc,
};
use std::thread::{self, JoinHandle};

#[derive(Default)]
pub struct Events(Option<SyncSender<Value>>);

impl Events {
    pub fn create(json_lines: bool, stop: Arc<AtomicBool>) -> (Self, Option<JoinHandle<()>>) {
        if !json_lines {
            return (Self(None), None);
        }
        let (sender, receiver) = mpsc::sync_channel::<Value>(32);
        let writer = thread::spawn(move || {
            let mut output = io::stdout().lock();
            for event in receiver {
                if writeln!(output, "{event}")
                    .and_then(|()| output.flush())
                    .is_err()
                {
                    stop.store(true, Ordering::Relaxed);
                    break;
                }
            }
        });
        (Self(Some(sender)), Some(writer))
    }

    pub fn machine(&self) -> bool {
        self.0.is_some()
    }

    pub fn emit(&self, event: Value) {
        if let Some(output) = &self.0 {
            let _ = output.send(event);
        }
    }

    pub fn connected(&self, peer: SocketAddr) {
        if self.machine() {
            self.emit(json!({"event":"connected","peer":peer,"ip":peer.ip()}));
        }
    }

    pub fn disconnected(&self, peer: SocketAddr, reason: &str) {
        if self.machine() {
            self.emit(json!({"event":"disconnected","peer":peer,"ip":peer.ip(),"reason":reason}));
        }
    }

    pub fn level(&self, peak: u16) {
        if let Some(output) = &self.0 {
            let _ = output.try_send(json!({"event":"level","peak":f64::from(peak) / 32768.0}));
        }
    }

    pub fn aec(&self, state: &str, message: &str) {
        if self.machine() {
            self.emit(json!({"event":"aec","state":state,"message":message}));
        } else {
            eprintln!("{message}");
        }
    }

    pub fn error(&self, message: &str, fatal: bool) {
        if self.machine() {
            self.emit(json!({"event":"error","message":message,"fatal":fatal}));
        } else {
            eprintln!("{message}");
        }
    }
}
