use libloading::Library;
use std::ffi::c_void;
use std::ptr::NonNull;

type Create = unsafe extern "C" fn() -> *mut c_void;
type Push = unsafe extern "C" fn(*mut c_void, *const i16, usize);
type Process = unsafe extern "C" fn(*mut c_void, *mut i16) -> i32;
type Unary = unsafe extern "C" fn(*mut c_void);

pub struct NativeFilter {
    handle: NonNull<c_void>,
    push: Push,
    process: Process,
    reset: Unary,
    destroy: Unary,
    _library: Library,
}

// The handle owns only filter state, has no COM/thread affinity, and is accessed exclusively.
unsafe impl Send for NativeFilter {}

impl NativeFilter {
    pub fn new() -> Result<Self, String> {
        let path = std::env::current_exe()
            .map_err(|e| e.to_string())?
            .with_file_name("lyaudio_aec.dll");
        unsafe {
            let library =
                Library::new(path).map_err(|e| format!("无法加载 lyaudio_aec.dll：{e}"))?;
            let create: Create = *library
                .get(b"lyaec_filter_create\0")
                .map_err(|e| e.to_string())?;
            let push = *library
                .get(b"lyaec_filter_push\0")
                .map_err(|e| e.to_string())?;
            let process = *library
                .get(b"lyaec_filter_process\0")
                .map_err(|e| e.to_string())?;
            let reset = *library
                .get(b"lyaec_filter_reset\0")
                .map_err(|e| e.to_string())?;
            let destroy = *library
                .get(b"lyaec_filter_destroy\0")
                .map_err(|e| e.to_string())?;
            let handle = NonNull::new(create()).ok_or("无法初始化回声滤波器")?;
            Ok(Self {
                handle,
                push,
                process,
                reset,
                destroy,
                _library: library,
            })
        }
    }

    pub fn push_reference(&mut self, samples: &[i16]) {
        unsafe { (self.push)(self.handle.as_ptr(), samples.as_ptr(), samples.len()) }
    }

    pub fn process(&mut self, samples: &mut [i16; 480]) -> bool {
        unsafe { (self.process)(self.handle.as_ptr(), samples.as_mut_ptr()) == 1 }
    }

    pub fn reset(&mut self) {
        unsafe { (self.reset)(self.handle.as_ptr()) }
    }
}

impl Drop for NativeFilter {
    fn drop(&mut self) {
        unsafe { (self.destroy)(self.handle.as_ptr()) }
    }
}
