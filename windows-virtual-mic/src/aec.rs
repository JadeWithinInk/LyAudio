use crate::{FRAME, SAMPLE_RATE};
use sonora::config::{EchoCanceller, EchoCanceller3Config};
use sonora::{AudioProcessing, Config, StreamConfig};
use std::str::FromStr;

const STEREO_FRAME: usize = FRAME * 2;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum AecBackend {
    #[default]
    Sonora,
    Speex,
}

impl AecBackend {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Sonora => "sonora",
            Self::Speex => "speex",
        }
    }

    pub fn reference_channels(self) -> u16 {
        match self {
            Self::Sonora => 2,
            Self::Speex => 1,
        }
    }
}

impl FromStr for AecBackend {
    type Err = String;

    fn from_str(value: &str) -> Result<Self, Self::Err> {
        match value {
            "sonora" => Ok(Self::Sonora),
            "speex" => Ok(Self::Speex),
            _ => Err(format!(
                "Unknown AEC backend '{value}', expected sonora or speex"
            )),
        }
    }
}

pub struct SonoraFilter {
    engine: AudioProcessing,
    pending: [i16; STEREO_FRAME],
    used: usize,
    ready: bool,
}

impl Default for SonoraFilter {
    fn default() -> Self {
        let mut config = Config {
            echo_canceller: Some(EchoCanceller::default()),
            ..Default::default()
        };
        config.pipeline.multi_channel_render = true;
        let mut aec3 = EchoCanceller3Config::default();
        aec3.delay.num_filters = 8;
        let engine = AudioProcessing::builder()
            .config(config)
            .echo_canceller3_config(aec3)
            .render_config(StreamConfig::new(SAMPLE_RATE, 2))
            .capture_config(StreamConfig::new(SAMPLE_RATE, 1))
            .build();
        Self {
            engine,
            pending: [0; STEREO_FRAME],
            used: 0,
            ready: false,
        }
    }
}

impl SonoraFilter {
    pub fn push_reference(&mut self, mut interleaved: &[i16]) {
        while !interleaved.is_empty() {
            let count = (STEREO_FRAME - self.used).min(interleaved.len());
            self.pending[self.used..self.used + count].copy_from_slice(&interleaved[..count]);
            self.used += count;
            interleaved = &interleaved[count..];
            if self.used == STEREO_FRAME {
                self.ready = self
                    .engine
                    .process_render_i16(&self.pending, &mut [0; STEREO_FRAME])
                    .is_ok();
                self.used = 0;
            }
        }
    }

    pub fn process(&mut self, mic: &mut [i16; FRAME]) -> bool {
        let mut output = [0; FRAME];
        if !self.ready || self.engine.process_capture_i16(mic, &mut output).is_err() {
            return false;
        }
        *mic = output;
        true
    }

    pub fn reset(&mut self) {
        *self = Self::default();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reset_discards_partial_stereo_reference() {
        let mut filter = SonoraFilter::default();
        filter.push_reference(&[1; STEREO_FRAME - 2]);
        let mut mic = [37; FRAME];
        assert!(!filter.process(&mut mic));
        filter.reset();
        filter.push_reference(&[2; 2]);
        assert!(!filter.process(&mut mic));
        assert_eq!(mic, [37; FRAME]);
        filter.push_reference(&[3; STEREO_FRAME - 2]);
        assert!(filter.process(&mut mic));
    }

    #[test]
    fn independent_left_and_right_echo_paths_survive_fragmented_render_packets() {
        let mut stereo = SonoraFilter::default();
        let mut folded = SonoraFilter::default();
        let mut seed = 19113u32;
        let mut previous = [0i16; 2];
        let render: Vec<i16> = (0..700 * STEREO_FRAME)
            .map(|i| {
                seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                let source = (seed >> 16) as i16;
                let sample = (i32::from(previous[i % 2]) * 3 + i32::from(source)) / 4;
                previous[i % 2] = sample as i16;
                sample as i16
            })
            .collect();
        let (mut stereo_power, mut folded_power) = (0.0, 0.0);
        for (frame, lr) in render.as_chunks::<STEREO_FRAME>().0.iter().enumerate() {
            for part in lr.chunks(254) {
                stereo.push_reference(part);
            }
            let mono = std::array::from_fn::<_, STEREO_FRAME, _>(|i| {
                let n = i & !1;
                ((i32::from(lr[n]) + i32::from(lr[n + 1])) / 2) as i16
            });
            folded.push_reference(&mono);
            let mut mic = [0; FRAME];
            if frame >= 15 {
                let start = (frame - 15) * STEREO_FRAME;
                for (n, sample) in mic.iter_mut().enumerate() {
                    let at = start + n * 2;
                    *sample = ((i32::from(render[at]) - i32::from(render[at + 1])) / 3) as i16;
                }
            }
            let mut baseline = mic;
            assert!(stereo.process(&mut mic));
            assert!(folded.process(&mut baseline));
            if frame >= 400 {
                stereo_power += mic.iter().map(|&s| f64::from(s).powi(2)).sum::<f64>();
                folded_power += baseline.iter().map(|&s| f64::from(s).powi(2)).sum::<f64>();
            }
        }
        let improvement = 10.0 * (folded_power / stereo_power.max(1.0)).log10();
        assert!(
            improvement > 10.0,
            "Stereo reference advantage: {improvement:.2} dB"
        );
    }
}
