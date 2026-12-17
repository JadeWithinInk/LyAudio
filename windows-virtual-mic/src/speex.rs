use crate::{FRAME, SAMPLE_RATE};
use std::ffi::{c_int, c_void};
use std::ptr::NonNull;

const TAIL: c_int = (FRAME * 12) as c_int;
const SPEEX_ECHO_SET_SAMPLING_RATE: c_int = 24;

unsafe extern "C" {
    fn speex_echo_state_init(frame_size: c_int, filter_length: c_int) -> *mut c_void;
    fn speex_echo_state_destroy(state: *mut c_void);
    fn speex_echo_state_reset(state: *mut c_void);
    fn speex_echo_ctl(state: *mut c_void, request: c_int, value: *mut c_void) -> c_int;
    fn speex_echo_cancellation(
        state: *mut c_void,
        recorded: *const i16,
        playback: *const i16,
        output: *mut i16,
    );
}

pub(crate) struct SpeexEcho(NonNull<c_void>);

// Each instance owns one SpeexEchoState; all processing requires exclusive access.
unsafe impl Send for SpeexEcho {}

impl SpeexEcho {
    pub(crate) fn new() -> Result<Self, String> {
        let raw = unsafe { speex_echo_state_init(FRAME as c_int, TAIL) };
        let state = Self(NonNull::new(raw).ok_or("无法创建回声消除滤波器")?);
        let mut rate = SAMPLE_RATE as c_int;
        let result = unsafe {
            speex_echo_ctl(
                state.0.as_ptr(),
                SPEEX_ECHO_SET_SAMPLING_RATE,
                (&raw mut rate).cast(),
            )
        };
        if result != 0 {
            return Err("无法配置回声消除采样率".to_owned());
        }
        Ok(state)
    }

    pub(crate) fn reset(&mut self) {
        unsafe { speex_echo_state_reset(self.0.as_ptr()) }
    }

    pub(crate) fn cancel(
        &mut self,
        input: &[i16; FRAME],
        reference: &[i16; FRAME],
        output: &mut [i16; FRAME],
    ) {
        unsafe {
            speex_echo_cancellation(
                self.0.as_ptr(),
                input.as_ptr(),
                reference.as_ptr(),
                output.as_mut_ptr(),
            )
        }
    }
}

impl Drop for SpeexEcho {
    fn drop(&mut self) {
        unsafe { speex_echo_state_destroy(self.0.as_ptr()) }
    }
}
