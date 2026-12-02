use crate::{events::Events, processing::SAMPLES};
use libloading::Library;
use std::ffi::{c_char, c_int, c_void, CString};
use std::ptr::NonNull;
use std::time::{Duration, Instant};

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
            Self::Bypass => ("bypass", "音响参考暂不可用，已跳过回声消除"),
        };
        events.aec(state, message);
    }
}

pub struct EchoSession {
    engine: NativeFilter,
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
                    reported: Status::Waiting,
                    candidate: Status::Waiting,
                    changed: Instant::now(),
                })
            }
            Err(e) => {
                events.aec("bypass", &format!("{e}；已跳过回声消除"));
                None
            }
        }
    }

    pub fn process(&mut self, samples: &mut [i16; SAMPLES], events: &Events) {
        let state = match self.engine.filter(samples) {
            1 => Status::Active,
            0 => Status::Waiting,
            _ => Status::Bypass,
        };
        if state != self.candidate {
            self.candidate = state;
            self.changed = Instant::now();
        }
        if state != self.reported
            && (state == Status::Bypass || self.changed.elapsed() >= Duration::from_millis(150))
        {
            state.announce(events);
            self.reported = state;
        }
    }
}
