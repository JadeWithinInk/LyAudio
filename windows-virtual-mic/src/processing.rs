use crate::{echo::EchoSession, events::Events, source::PcmQueue};
pub use lyaudio_virtual_mic::denoiser::SAMPLES;
use lyaudio_virtual_mic::denoiser::{DenoiseStrength, NeuralDenoiser};
use std::sync::Mutex;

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

    fn push(&mut self, mut input: &[u8], mut frame: impl FnMut(&mut [u8; SAMPLES * 2])) {
        while !input.is_empty() {
            let n = input.len().min(self.bytes.len() - self.filled);
            self.bytes[self.filled..self.filled + n].copy_from_slice(&input[..n]);
            self.filled += n;
            input = &input[n..];
            if self.filled == self.bytes.len() {
                frame(&mut self.bytes);
                self.filled = 0;
            }
        }
    }
}

pub struct MicProcessing {
    frames: Frames,
    echo: Option<EchoSession>,
    denoiser: Option<NeuralDenoiser>,
}

impl MicProcessing {
    pub fn new(echo: Option<EchoSession>, denoise: Option<DenoiseStrength>) -> Self {
        Self {
            frames: Frames::new(),
            echo,
            denoiser: denoise.map(NeuralDenoiser::new),
        }
    }

    pub fn push(&mut self, input: &[u8], queue: &Mutex<PcmQueue>, events: &Events) -> u16 {
        if self.echo.is_none() && self.denoiser.is_none() {
            return queue.lock().unwrap().push(input);
        }
        let mut peak = 0;
        self.frames.push(input, |bytes| {
            let mut samples = [0i16; SAMPLES];
            for (s, &pair) in samples.iter_mut().zip(bytes.as_chunks::<2>().0) {
                *s = i16::from_le_bytes(pair);
            }
            if let Some(echo) = &mut self.echo {
                echo.process(&mut samples, events);
            }
            if let Some(denoiser) = &mut self.denoiser {
                denoiser.process(&mut samples);
            }
            for (pair, s) in bytes.as_chunks_mut::<2>().0.iter_mut().zip(samples) {
                *pair = s.to_le_bytes();
            }
            peak = peak.max(queue.lock().unwrap().push(bytes));
        });
        peak
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::source::Source;
    use nnnoiseless::DenoiseState;
    use usbip_audio::uac2::Uac2Streams;

    #[test]
    fn neural_and_mixed_impulse_peak_are_delayed_by_one_frame() {
        let mut model = DenoiseState::new();
        let mut mixed = NeuralDenoiser::default();
        let mut wet_peak = (0.0, 0);
        let mut mixed_peak = (0, 0);
        let onset = SAMPLES * 3 + 157;
        for frame_id in 0..8 {
            let mut input = [0; SAMPLES];
            if frame_id == onset / SAMPLES {
                input[onset % SAMPLES] = 20_000;
            }
            let mut wet = [0.0; SAMPLES];
            model.process_frame(&mut wet, &input.map(f32::from));
            mixed.process(&mut input);
            for (n, (wet, mixed)) in wet.into_iter().zip(input).enumerate() {
                let at = frame_id * SAMPLES + n;
                if wet.abs() > wet_peak.0 {
                    wet_peak = (wet.abs(), at);
                }
                if mixed.unsigned_abs() > mixed_peak.0 {
                    mixed_peak = (mixed.unsigned_abs(), at);
                }
            }
        }
        assert_eq!(wet_peak.1 - onset, SAMPLES);
        assert_eq!(mixed_peak.1 - onset, SAMPLES);
    }

    #[test]
    fn neural_suppresses_stationary_noise_and_accepts_silence() {
        let mut suppressor = NeuralDenoiser::default();
        let mut silence = [0; SAMPLES];
        suppressor.process(&mut silence);
        assert_eq!(silence, [0; SAMPLES]);
        let mut rng = 391735u32;
        let mut power_in = 0.0;
        let mut power_out = 0.0;
        let mut last_power = 0.0;
        let mut fan = 0.0;
        for frame_id in 0..110 {
            let mut noise = std::array::from_fn(|_| {
                rng = rng.wrapping_mul(1664525).wrapping_add(1013904223);
                let white = f32::from((rng >> 16) as i16) / 8.0;
                fan += 0.12 * (white - fan);
                fan.round() as i16
            });
            let power = |x: &[i16]| x.iter().map(|&s| f64::from(s).powi(2)).sum::<f64>();
            let current = power(&noise);
            suppressor.process(&mut noise);
            if frame_id > 50 {
                power_in += last_power;
                power_out += power(&noise);
            }
            last_power = current;
        }
        let reduction = 10.0 * (power_in / power_out).log10();
        eprintln!("stationary fan-like noise reduction: {reduction:.2} dB");
        assert!(reduction > 7.0, "noise reduction {reduction:.2} dB");
    }

    #[test]
    fn fragmented_postfilter_matches_frames_and_dry_path_emits_partial_frames() {
        let sample_count = 4 * SAMPLES + 7;
        let samples: Vec<i16> = (0..sample_count).map(|i| (i * 237) as i16).collect();
        let bytes: Vec<u8> = samples.iter().flat_map(|s| s.to_le_bytes()).collect();
        let read = |ai, split| {
            let mut processing = MicProcessing::new(None, ai);
            let source = Source::Phone(Default::default());
            let Source::Phone(queue) = &source else {
                unreachable!()
            };
            for piece in bytes.chunks(split) {
                processing.push(piece, queue, &Events::default());
            }
            let mut out = vec![0; sample_count];
            source.capture(0, &mut out);
            out.into_iter()
                .map(|s| (s >> 16) as i16)
                .collect::<Vec<_>>()
        };
        assert_eq!(read(None, 71), samples);
        for strength in [DenoiseStrength::Standard, DenoiseStrength::Strong] {
            let mut model = DenoiseState::new();
            let mut previous = [0.0; SAMPLES];
            let mut expected = vec![0; sample_count];
            for (input, output) in samples
                .as_chunks::<SAMPLES>()
                .0
                .iter()
                .zip(expected.as_chunks_mut::<SAMPLES>().0)
            {
                let input = input.map(f32::from);
                let mut wet = [0.0; SAMPLES];
                model.process_frame(&mut wet, &input);
                for i in 0..SAMPLES {
                    output[i] = match strength {
                        DenoiseStrength::Standard => {
                            (0.80 * wet[i] + 0.20 * previous[i]).round() as i16
                        }
                        DenoiseStrength::Strong => wet[i].round() as i16,
                    };
                }
                previous = input;
            }
            assert_eq!(read(Some(strength), 73), expected);
            assert_eq!(read(Some(strength), bytes.len()), expected);
        }
    }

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
