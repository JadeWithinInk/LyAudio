pub mod aec;
pub mod denoiser;
pub mod devices;
pub mod echo_filter;
pub mod events;
pub mod sender;
mod speex;
#[cfg(windows)]
pub mod wasapi;

pub const SAMPLE_RATE: u32 = 48_000;
pub const FRAME: usize = SAMPLE_RATE as usize / 100;
