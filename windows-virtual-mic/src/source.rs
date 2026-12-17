use lyaudio_virtual_mic::SAMPLE_RATE;
use std::collections::VecDeque;
use std::sync::Mutex;
use usbip_audio::uac2::Uac2Streams;

const START_FRAMES: usize = SAMPLE_RATE as usize * 30 / 1000;
const MAX_FRAMES: usize = SAMPLE_RATE as usize / 10;

pub struct PcmQueue {
    frames: VecDeque<i16>,
    low_byte: Option<u8>,
    playing: bool,
}

impl Default for PcmQueue {
    fn default() -> Self {
        Self {
            frames: VecDeque::with_capacity(MAX_FRAMES),
            low_byte: None,
            playing: false,
        }
    }
}

impl PcmQueue {
    pub fn reset(&mut self) {
        self.frames.clear();
        self.low_byte = None;
        self.playing = false;
    }

    pub fn push(&mut self, mut bytes: &[u8]) -> u16 {
        let mut peak = 0;
        if let Some(low) = self.low_byte.take() {
            let Some((&high, rest)) = bytes.split_first() else {
                self.low_byte = Some(low);
                return 0;
            };
            peak = self.push_samples(&[i16::from_le_bytes([low, high])]);
            bytes = rest;
        }
        let (pairs, tail) = bytes.as_chunks::<2>();
        self.low_byte = tail.first().copied();
        peak.max(self.extend(pairs.iter().map(|&pair| i16::from_le_bytes(pair))))
    }

    pub fn push_samples(&mut self, samples: &[i16]) -> u16 {
        self.extend(samples.iter().copied())
    }

    fn extend(&mut self, samples: impl ExactSizeIterator<Item = i16> + Clone) -> u16 {
        let peak = samples.clone().map(i16::unsigned_abs).max().unwrap_or(0);
        let overflow = (self.frames.len() + samples.len()).saturating_sub(MAX_FRAMES);
        let dropped = overflow.min(self.frames.len());
        self.frames.drain(..dropped);
        self.frames.extend(samples.skip(overflow - dropped));
        peak
    }

    fn capture(&mut self, out: &mut [i32]) {
        if !self.playing && self.frames.len() < START_FRAMES {
            out.fill(0);
            return;
        }
        let count = out.len().min(self.frames.len());
        for (dst, src) in out.iter_mut().zip(self.frames.drain(..count)) {
            *dst = i32::from(src) << 16;
        }
        self.playing = count == out.len();
        out[count..].fill(0);
    }
}

pub enum Source {
    Phone(Mutex<PcmQueue>),
    Tone,
}

impl Uac2Streams for Source {
    fn playback(&self, _: u64, _: &[i32]) {}

    fn capture(&self, frame: u64, samples: &mut [i32]) {
        match self {
            Self::Phone(queue) => queue.lock().unwrap().capture(samples),
            Self::Tone => {
                const PERIOD: u64 = SAMPLE_RATE as u64 / 1000;
                for (i, sample) in samples.iter_mut().enumerate() {
                    let phase = ((frame % PERIOD + i as u64) % PERIOD) as f64 / PERIOD as f64;
                    *sample =
                        ((phase * std::f64::consts::TAU).sin() * (1 << 29) as f64) as i32 & !255;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn little_endian_split_samples_and_signed_extremes() {
        let mut queue = PcmQueue::default();
        let values: Vec<_> = [i16::MIN, -1, 0, 1, i16::MAX]
            .into_iter()
            .cycle()
            .take(START_FRAMES)
            .collect();
        let bytes: Vec<_> = values.iter().flat_map(|v| v.to_le_bytes()).collect();
        for chunk in bytes.chunks(7) {
            queue.push(chunk);
        }
        let mut read = vec![42; START_FRAMES + 3];
        queue.capture(&mut read);
        assert!(values
            .iter()
            .zip(&read)
            .all(|(&v, &w)| w == i32::from(v) << 16));
        assert_eq!(&read[START_FRAMES..], &[0; 3]);
        queue.push(&[1, 2]);
        queue.capture(&mut read[..1]);
        assert_eq!(read[0], 0);
    }

    #[test]
    fn bounded_latency_and_new_session_discards_partial_sample() {
        let mut queue = PcmQueue::default();
        for i in 0..MAX_FRAMES + 200 {
            queue.push(&(i as i16).to_le_bytes());
        }
        let mut out = [0; 1];
        queue.capture(&mut out);
        assert_eq!(out, [200 << 16]);
        assert_eq!(queue.frames.len(), MAX_FRAMES - 1);
        queue.push(&[0xff]);
        queue.reset();
        queue.push(&[1, 0].repeat(START_FRAMES - 1));
        queue.capture(&mut out);
        assert_eq!(out, [0]);
        queue.push(&[1, 0]);
        queue.capture(&mut out);
        assert_eq!(out, [1 << 16]);
    }

    #[test]
    fn oversized_push_keeps_the_newest_samples_and_reports_the_dropped_peak() {
        let mut queue = PcmQueue::default();
        queue.push_samples(&[7; 100]);
        let mut samples: Vec<i16> = (0..MAX_FRAMES as i16 + 50).collect();
        samples[3] = i16::MIN;
        let bytes: Vec<_> = samples.iter().flat_map(|v| v.to_le_bytes()).collect();
        assert_eq!(queue.push(&bytes[..1]), 0);
        assert_eq!(queue.push(&[]), 0);
        assert_eq!(queue.push(&bytes[1..]), 1 << 15);
        assert_eq!(queue.frames.len(), MAX_FRAMES);
        assert!(queue.frames.iter().copied().eq(50..MAX_FRAMES as i16 + 50));
        assert_eq!(queue.push_samples(&[-9, 4]), 9);
        assert_eq!(queue.frames.len(), MAX_FRAMES);
        assert_eq!(queue.frames.back(), Some(&4));
        assert_eq!(queue.frames.front(), Some(&52));
    }

    #[test]
    fn tone_tracks_usb_frame_position_and_has_quarter_scale_peak() {
        let mut whole = [0; 96];
        Source::Tone.capture(0, &mut whole);
        assert_eq!(whole[..48], whole[48..]);
        assert_eq!((whole[12], whole[36]), (1 << 29, -(1 << 29)));
        let mut tail = [0; 13];
        Source::Tone.capture(47, &mut tail);
        assert_eq!(&tail, &whole[47..60]);
    }
}
