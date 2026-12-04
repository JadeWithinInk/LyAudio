use super::Status;
use crate::{native_filter::NativeFilter, processing::SAMPLES};
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex,
};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

const FRAME: Duration = Duration::from_millis(10);
const TAIL: Duration = Duration::from_millis(900);
const SLACK: Duration = Duration::from_millis(20);
const DEVICE_CHECK: Duration = Duration::from_millis(500);
const SILENCE: [i16; SAMPLES] = [0; SAMPLES];

trait Filter {
    fn push_reference(&mut self, samples: &[i16]);
    fn process(&mut self, samples: &mut [i16; SAMPLES]) -> bool;
    fn reset(&mut self);
}

impl Filter for NativeFilter {
    fn push_reference(&mut self, samples: &[i16]) {
        self.push_reference(samples);
    }
    fn process(&mut self, samples: &mut [i16; SAMPLES]) -> bool {
        self.process(samples)
    }
    fn reset(&mut self) {
        self.reset();
    }
}

struct ReferenceState<F> {
    filter: F,
    available: bool,
    last_signal: Option<Instant>,
    end: Instant,
    quiet: bool,
}

impl<F: Filter> ReferenceState<F> {
    fn new(filter: F) -> Self {
        Self {
            filter,
            available: false,
            last_signal: None,
            end: Instant::now(),
            quiet: true,
        }
    }

    fn clear(&mut self) {
        if self.last_signal.take().is_some() {
            self.filter.reset();
        }
        self.quiet = true;
    }

    fn disconnect(&mut self) {
        self.available = false;
        self.clear();
    }

    fn expire(&mut self, now: Instant) {
        if self
            .last_signal
            .is_some_and(|last| now.saturating_duration_since(last) >= TAIL)
        {
            self.clear();
        }
    }

    fn pad_until(&mut self, until: Instant) {
        while self.last_signal.is_some() && self.end + FRAME <= until {
            self.filter.push_reference(&SILENCE);
            self.end += FRAME;
            self.quiet = true;
        }
    }

    fn idle(&mut self, now: Instant) {
        self.expire(now);
        if let Some(until) = now.checked_sub(SLACK) {
            self.pad_until(until);
        }
    }

    fn accept(&mut self, samples: &[i16], discontinuity: bool, now: Instant) {
        self.expire(now);
        let signal = samples.iter().any(|&s| s != 0);
        if discontinuity && signal && !self.quiet {
            self.clear();
        }
        let packet_duration = Duration::from_micros(samples.len() as u64 * 1_000_000 / 48_000);
        if now.saturating_duration_since(self.end) > packet_duration + SLACK {
            self.pad_until(now - packet_duration);
        }
        if signal {
            self.last_signal = Some(now);
        }
        if self.last_signal.is_some() {
            self.filter.push_reference(samples);
            self.quiet = !signal;
            self.end = now;
        }
    }

    fn process(&mut self, samples: &mut [i16; SAMPLES], now: Instant) -> Status {
        if !self.available {
            return Status::Bypass;
        }
        self.expire(now);
        if self.last_signal.is_some() && self.filter.process(samples) {
            Status::Active
        } else {
            Status::Waiting
        }
    }
}

pub(super) struct ReferenceCapture {
    state: Arc<Mutex<ReferenceState<NativeFilter>>>,
    stop: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl ReferenceCapture {
    #[cfg(windows)]
    pub(super) fn open(endpoint: &str) -> Result<Self, String> {
        let state = Arc::new(Mutex::new(ReferenceState::new(NativeFilter::new()?)));
        let stop = Arc::new(AtomicBool::new(false));
        let worker = thread::Builder::new()
            .name("aec-reference".into())
            .spawn({
                let state = state.clone();
                let stop = stop.clone();
                let endpoint = endpoint.to_owned();
                move || {
                    while !stop.load(Ordering::Acquire) {
                        let _ = stream(&endpoint, &state, &stop);
                        state.lock().unwrap().disconnect();
                        if !stop.load(Ordering::Acquire) {
                            thread::park_timeout(DEVICE_CHECK);
                        }
                    }
                }
            })
            .map_err(|e| format!("无法启动回声参考采集：{e}"))?;
        Ok(Self {
            state,
            stop,
            worker: Some(worker),
        })
    }

    #[cfg(not(windows))]
    pub(super) fn open(_: &str) -> Result<Self, String> {
        Err("WASAPI playback reference requires Windows".to_string())
    }

    pub(super) fn process(&mut self, samples: &mut [i16; SAMPLES]) -> Status {
        self.state.lock().unwrap().process(samples, Instant::now())
    }
}

#[cfg(windows)]
fn stream(
    endpoint: &str,
    state: &Mutex<ReferenceState<NativeFilter>>,
    stop: &AtomicBool,
) -> Result<(), Box<dyn std::error::Error>> {
    use lyaudio_virtual_mic::wasapi::{Capture, CaptureFormat};

    let mut capture = Capture::open(endpoint, CaptureFormat::EchoReference)?;
    state.lock().unwrap().available = true;
    let mut next_check = Instant::now() + DEVICE_CHECK;
    let mut samples = Vec::with_capacity(SAMPLES);
    while !stop.load(Ordering::Acquire) {
        if Instant::now() >= next_check {
            if !capture.is_current()? {
                break;
            }
            next_check = Instant::now() + DEVICE_CHECK;
        }
        let received = capture.read_packet(|bytes, discontinuity| {
            samples.clear();
            samples.extend(
                bytes
                    .as_chunks::<2>()
                    .0
                    .iter()
                    .map(|&pair| i16::from_le_bytes(pair)),
            );
            state
                .lock()
                .unwrap()
                .accept(&samples, discontinuity, Instant::now());
            Ok(())
        })?;
        if !received {
            state.lock().unwrap().idle(Instant::now());
            thread::park_timeout(Duration::from_millis(5));
        }
    }
    Ok(())
}

impl Drop for ReferenceCapture {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(worker) = self.worker.take() {
            worker.thread().unpark();
            let _ = worker.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Default)]
    struct Probe {
        reference: Vec<i16>,
        resets: usize,
    }
    impl Filter for Probe {
        fn push_reference(&mut self, samples: &[i16]) {
            self.reference.extend_from_slice(samples);
        }
        fn process(&mut self, samples: &mut [i16; SAMPLES]) -> bool {
            samples.fill(7);
            true
        }
        fn reset(&mut self) {
            self.resets += 1;
            self.reference.clear();
        }
    }

    #[test]
    fn pauses_advance_reference_keep_the_tail_and_expire_after_nine_hundred_ms() {
        let mut state = ReferenceState::new(Probe::default());
        let now = Instant::now();
        state.available = true;
        state.accept(&[10; SAMPLES], false, now);
        state.idle(now + Duration::from_millis(55));
        assert_eq!(state.filter.reference.len(), 4 * SAMPLES);
        assert!(state.filter.reference[SAMPLES..].iter().all(|&s| s == 0));
        assert!(state.process(&mut [0; SAMPLES], now + FRAME * 89) == Status::Active);
        let mut dry = [12; SAMPLES];
        assert!(state.process(&mut dry, now + TAIL) == Status::Waiting);
        assert_eq!(dry, [12; SAMPLES]);
        assert_eq!(state.filter.resets, 1);
        state.idle(now + TAIL * 5);
        assert!(state.filter.reference.is_empty());
    }

    #[test]
    fn discontinuity_during_signal_clears_alignment_but_silent_gaps_do_not() {
        let mut state = ReferenceState::new(Probe::default());
        let now = Instant::now();
        state.accept(&[1; SAMPLES], true, now);
        state.accept(&[2; SAMPLES], true, now + FRAME);
        assert_eq!(state.filter.reference, [2; SAMPLES]);
        assert_eq!(state.filter.resets, 1);
        state.accept(&SILENCE, true, now + FRAME * 2);
        state.accept(&[3; SAMPLES], true, now + FRAME * 3);
        assert_eq!(state.filter.resets, 1);
        assert_eq!(state.filter.reference.len(), 3 * SAMPLES);
    }

    #[test]
    fn device_reopen_discards_old_reference_and_bypasses_while_unavailable() {
        let mut state = ReferenceState::new(Probe::default());
        let mut dry = [5; SAMPLES];
        let now = Instant::now();
        state.available = true;
        state.accept(&[1; SAMPLES], false, now);
        state.disconnect();
        assert!(state.process(&mut dry, now) == Status::Bypass);
        state.available = true;
        assert!(state.process(&mut dry, now) == Status::Waiting);
        assert_eq!(dry, [5; SAMPLES]);
        state.accept(&[2; SAMPLES], false, now + FRAME);
        assert!(state.process(&mut dry, now + FRAME) == Status::Active);
        assert_eq!(dry, [7; SAMPLES]);
        assert_eq!(state.filter.reference, [2; SAMPLES]);
    }
}
