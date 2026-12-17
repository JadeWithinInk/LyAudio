use serde_json::{json, Value};
use std::io::{self, Write};
use std::net::SocketAddr;
use std::process::ExitCode;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    mpsc::{self, SyncSender},
    Arc,
};
use std::thread::{self, JoinHandle};

pub fn install_stop_handler(stop: &Arc<AtomicBool>, stop_on_eof: bool) -> Result<(), String> {
    let signal = stop.clone();
    ctrlc::set_handler(move || signal.store(true, Ordering::Relaxed)).map_err(|e| e.to_string())?;
    if stop_on_eof {
        let parent_closed = stop.clone();
        thread::Builder::new()
            .name("parent-stdin".into())
            .spawn(move || {
                let _ = io::copy(&mut io::stdin().lock(), &mut io::sink());
                parent_closed.store(true, Ordering::Relaxed);
            })
            .map_err(|e| format!("watch parent stdin: {e}"))?;
    }
    Ok(())
}

pub fn session(
    json_lines: bool,
    run: impl FnOnce(&Events, Arc<AtomicBool>) -> Result<(), String>,
) -> ExitCode {
    let stop = Arc::new(AtomicBool::new(false));
    let (events, writer) = Events::create(json_lines, stop.clone());
    let result = run(&events, stop);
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

#[derive(Default)]
pub struct Events(Option<SyncSender<Value>>);

impl Events {
    fn create(json_lines: bool, stop: Arc<AtomicBool>) -> (Self, Option<JoinHandle<()>>) {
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
            self.emit(json!({"event":"connected","peer":peer}));
        }
    }

    pub fn disconnected(&self, peer: SocketAddr, reason: &str) {
        if self.machine() {
            self.emit(json!({"event":"disconnected","peer":peer,"reason":reason}));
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
