use crate::{events::Events, source::PcmQueue};
use libloading::Library;
use std::ffi::{c_char, c_int, c_void, CString};
use std::ptr::NonNull;
use std::sync::Mutex;
use std::time::{Duration, Instant};

const SAMPLES: usize = 480;
type Open = unsafe extern "C" fn(*const c_char, *mut c_char, usize) -> *mut c_void;
type Process = unsafe extern "C" fn(*mut c_void, *mut i16) -> c_int;
type Close = unsafe extern "C" fn(*mut c_void);

struct NativeFilter {
    handle: NonNull<c_void>,
    process: Process,
    close: Close,
    _library: Library,
}

impl NativeFilter {
    fn open(endpoint: &str) -> Result<Self, String> {
        let path = std::env::current_exe()
            .map_err(|e| e.to_string())?
            .with_file_name("lyaudio_aec.dll");
        let endpoint = CString::new(endpoint).map_err(|_| "参考设备标识包含空字符")?;
        // The library owns the opaque context and stays loaded until after close().
        unsafe {
            let library =
                Library::new(&path).map_err(|e| format!("无法加载 lyaudio_aec.dll：{e}"))?;
            let open: Open = *library.get(b"lyaec_open\0").map_err(|e| e.to_string())?;
            let process: Process = *library.get(b"lyaec_process\0").map_err(|e| e.to_string())?;
            let close: Close = *library.get(b"lyaec_close\0").map_err(|e| e.to_string())?;
            let mut error = [0u8; 512];
            let ptr = open(endpoint.as_ptr(), error.as_mut_ptr().cast(), error.len());
            let handle = NonNull::new(ptr).ok_or_else(|| {
                let end = error.iter().position(|&b| b == 0).unwrap_or(error.len());
                format!(
                    "无法初始化回声消除：{}",
                    String::from_utf8_lossy(&error[..end])
                )
            })?;
            Ok(Self {
                handle,
                process,
                close,
                _library: library,
            })
        }
    }

    fn filter(&mut self, samples: &mut [i16; SAMPLES]) -> c_int {
        unsafe { (self.process)(self.handle.as_ptr(), samples.as_mut_ptr()) }
    }
}

impl Drop for NativeFilter {
    fn drop(&mut self) {
        unsafe { (self.close)(self.handle.as_ptr()) };
    }
}

struct Frames {
    bytes: [u8; SAMPLES * 2],
    filled: usize,
}

impl Frames {
    fn new() -> Self {
        Self {
            bytes: [0; SAMPLES * 2],
            filled: 0,
        }
    }

    fn push(&mut self, mut input: &[u8], mut frame: impl FnMut(&[u8; SAMPLES * 2])) {
        while !input.is_empty() {
            let n = input.len().min(self.bytes.len() - self.filled);
            self.bytes[self.filled..self.filled + n].copy_from_slice(&input[..n]);
            self.filled += n;
            input = &input[n..];
            if self.filled == self.bytes.len() {
                frame(&self.bytes);
                self.filled = 0;
            }
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Status {
    Waiting,
    Active,
    Bypass,
}

impl Status {
    fn announce(self, events: &Events) {
        let (state, message) = match self {
            Self::Waiting => ("waiting", "正在等待可匹配的音响参考"),
            Self::Active => ("active", "正在消除所选音响的回声"),
            Self::Bypass => ("bypass", "音响参考暂不可用，正在传送手机原声"),
        };
        events.aec(state, message);
    }
}

pub struct EchoSession {
    engine: NativeFilter,
    frames: Frames,
    reported: Status,
    candidate: Status,
    changed: Instant,
}

impl EchoSession {
    pub fn open(endpoint: &str, events: &Events) -> Option<Self> {
        match NativeFilter::open(endpoint) {
            Ok(engine) => {
                Status::Waiting.announce(events);
                Some(Self {
                    engine,
                    frames: Frames::new(),
                    reported: Status::Waiting,
                    candidate: Status::Waiting,
                    changed: Instant::now(),
                })
            }
            Err(e) => {
                events.aec("bypass", &format!("{e}；正在传送手机原声"));
                None
            }
        }
    }

    pub fn push(&mut self, input: &[u8], queue: &Mutex<PcmQueue>, events: &Events) -> u16 {
        let mut peak = 0;
        self.frames.push(input, |raw| {
            let mut samples = [0i16; SAMPLES];
            for (s, pair) in samples.iter_mut().zip(raw.chunks_exact(2)) {
                *s = i16::from_le_bytes([pair[0], pair[1]]);
            }
            let state = match self.engine.filter(&mut samples) {
                1 => Status::Active,
                0 => Status::Waiting,
                _ => Status::Bypass,
            };
            let mut processed = [0u8; SAMPLES * 2];
            let output = if state == Status::Active {
                for (b, sample) in processed.chunks_exact_mut(2).zip(samples) {
                    b.copy_from_slice(&sample.to_le_bytes());
                }
                &processed
            } else {
                raw
            };
            peak = peak.max(queue.lock().unwrap().push(output));
            if state != self.candidate {
                self.candidate = state;
                self.changed = Instant::now();
            }
            if self.reported != state
                && (state == Status::Bypass || self.changed.elapsed() >= Duration::from_millis(150))
            {
                state.announce(events);
                self.reported = state;
            }
        });
        peak
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn arbitrary_tcp_fragments_preserve_complete_frames_and_drop_partial_on_reconnect() {
        let bytes: Vec<u8> = (0..3411).map(|v| (v % 251) as u8).collect();
        let mut frames = Frames::new();
        let mut output = Vec::new();
        for piece in bytes.chunks(117) {
            frames.push(piece, |b| output.extend_from_slice(b));
        }
        assert_eq!(output, bytes[..SAMPLES * 6]);
        let mut next = Frames::new();
        next.push(&bytes[..960], |b| assert_eq!(b, &bytes[..960]));
    }
}
