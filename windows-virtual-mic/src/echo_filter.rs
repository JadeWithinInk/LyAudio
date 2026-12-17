use crate::speex::SpeexEcho;
use crate::{FRAME, SAMPLE_RATE};

const RATE: i64 = SAMPLE_RATE as i64;
const TAIL_FRAMES: u8 = 12;
const WINDOW: usize = FRAME * 6;
const STRIDE: usize = 12;
const SEARCH_RANGE: usize = FRAME * 72;
const SNAPSHOT: usize = SEARCH_RANGE + WINDOW;
const HISTORY: usize = 65_536;
const WIDTH: usize = WINDOW / STRIDE;
const SEARCH_INTERVAL: u8 = 5;

fn signature(pcm: &[i16], features: &mut [f32]) {
    let mut previous = 0;
    for (chunk, feature) in pcm.as_chunks::<STRIDE>().0.iter().zip(features) {
        let sum: i32 = chunk.iter().map(|&sample| i32::from(sample)).sum();
        *feature = (f64::from(sum) - f64::from(previous) * 0.65) as f32;
        previous = sum;
    }
}

fn energy<T: Copy + Into<f64>>(samples: &[T]) -> f64 {
    samples
        .iter()
        .map(|&sample| {
            let x = sample.into();
            x * x
        })
        .sum()
}

fn square(feature: f32) -> f64 {
    let x = f64::from(feature);
    x * x
}

// Independent lanes break the floating-point add chain so the coarse search can vectorize.
fn dot(reference: &[f32], microphone: &[f32]) -> f64 {
    const LANES: usize = 8;
    let (reference, reference_rest) = reference.as_chunks::<LANES>();
    let (microphone, microphone_rest) = microphone.as_chunks::<LANES>();
    let mut lanes = [0.0; LANES];
    for (x, y) in reference.iter().zip(microphone) {
        for lane in 0..LANES {
            lanes[lane] += f64::from(x[lane]) * f64::from(y[lane]);
        }
    }
    let rest: f64 = reference_rest
        .iter()
        .zip(microphone_rest)
        .map(|(&x, &y)| f64::from(x) * f64::from(y))
        .sum();
    lanes.iter().sum::<f64>() + rest
}

// Integer sums stay exact for a 60 ms window of 16-bit PCM.
fn correlation(reference: &[i16], microphone: &[i16], mic_power: f64) -> f64 {
    let (mut dot, mut power) = (0i64, 0i64);
    for (&x, &y) in reference.iter().zip(microphone) {
        let x = i32::from(x);
        dot += i64::from(x * i32::from(y));
        power += i64::from(x * x);
    }
    if power == 0 || mic_power == 0.0 {
        0.0
    } else {
        dot.unsigned_abs() as f64 / (power as f64 * mic_power).sqrt()
    }
}

fn read_history(history: &[i16], start: i64, output: &mut [i16]) {
    let pos = (start % HISTORY as i64) as usize;
    let first = output.len().min(HISTORY - pos);
    let (head, tail) = output.split_at_mut(first);
    head.copy_from_slice(&history[pos..pos + first]);
    tail.copy_from_slice(&history[..tail.len()]);
}

pub struct EchoFilter {
    speex: SpeexEcho,
    history: Vec<i16>,
    mic: [i16; WINDOW],
    snapshot: Vec<i16>,
    far_features: Vec<f32>,
    mic_features: [f32; WIDTH],
    scores: Vec<f32>,
    far_end: i64,
    near_end: i64,
    previous_far_end: i64,
    offset: f64,
    desired_offset: f64,
    path_offset: f64,
    candidate: Option<(f64, i64)>,
    last_match: i64,
    frames_until_search: u8,
    starved: u8,
    quiet: u8,
    locked: bool,
}

impl EchoFilter {
    pub fn new() -> Result<Self, String> {
        Ok(Self {
            speex: SpeexEcho::new()?,
            history: vec![0; HISTORY],
            mic: [0; WINDOW],
            snapshot: vec![0; SNAPSHOT],
            far_features: vec![0.0; SNAPSHOT / STRIDE],
            mic_features: [0.0; WIDTH],
            scores: vec![0.0; SEARCH_RANGE / STRIDE + 1],
            far_end: 0,
            near_end: 0,
            previous_far_end: 0,
            offset: 0.0,
            desired_offset: 0.0,
            path_offset: 0.0,
            candidate: None,
            last_match: 0,
            frames_until_search: 0,
            starved: 0,
            quiet: 0,
            locked: false,
        })
    }

    pub fn push_reference(&mut self, mut samples: &[i16]) {
        while !samples.is_empty() {
            let pos = (self.far_end % HISTORY as i64) as usize;
            let count = (HISTORY - pos).min(samples.len());
            self.history[pos..pos + count].copy_from_slice(&samples[..count]);
            samples = &samples[count..];
            self.far_end += count as i64;
        }
    }

    pub fn reset(&mut self) {
        self.forget_alignment();
        self.far_end = 0;
        self.near_end = 0;
        self.previous_far_end = 0;
        self.starved = 0;
    }

    fn forget_alignment(&mut self) {
        if self.locked {
            self.speex.reset();
        }
        self.locked = false;
        self.candidate = None;
        self.quiet = 0;
        self.frames_until_search = 0;
    }

    fn observe(&mut self, estimate: f64) {
        let delta = estimate - self.path_offset;
        if self.locked && delta.abs() < STRIDE as f64 {
            self.last_match = self.near_end;
            self.path_offset += delta * 0.4;
            self.desired_offset += delta * 0.4;
            self.candidate = None;
            return;
        }
        if !self.candidate.is_some_and(|(previous, at)| {
            self.near_end - at <= RATE / 5 && (estimate - previous).abs() <= (STRIDE * 4) as f64
        }) {
            self.candidate = Some((estimate, self.near_end));
            return;
        }
        self.speex.reset();
        self.path_offset = estimate;
        self.last_match = self.near_end;
        // Lead the strongest path so the adaptive filter can model earlier reflections.
        self.offset =
            (estimate + (FRAME / 2) as f64).min((self.far_end - self.near_end - 1) as f64);
        self.desired_offset = self.offset;
        self.candidate = None;
        self.locked = true;
        self.quiet = 0;
    }

    fn search(&mut self) {
        let earliest = (self.far_end - SNAPSHOT as i64).max(0);
        let start = earliest + (-earliest).rem_euclid(STRIDE as i64);
        let count = (self.far_end - start) as usize;
        if count < WINDOW {
            return;
        }
        let snapshot = &mut self.snapshot[..count];
        read_history(&self.history, start, snapshot);
        let groups = count / STRIDE;
        let features = &mut self.far_features[..groups];
        signature(snapshot, features);
        signature(&self.mic, &mut self.mic_features);
        let mic = &self.mic_features[1..];
        let mic_power = energy(mic);
        let min_power = WIDTH as f64 * 1000.0;
        if mic_power < min_power {
            return;
        }
        let scores = &mut self.scores[..groups - WIDTH + 1];
        let mut best = 0;
        let mut power = energy(&features[1..WIDTH]);
        for i in 0..scores.len() {
            if i > 0 {
                power += square(features[i + WIDTH - 1]) - square(features[i]);
            }
            scores[i] = if power < min_power {
                0.0
            } else {
                (dot(&features[i + 1..i + WIDTH], mic).abs() / (power * mic_power).sqrt()) as f32
            };
            if scores[i] > scores[best] {
                best = i;
            }
        }
        if self.locked {
            let predicted = (((self.near_end - WINDOW as i64) as f64 + self.path_offset
                - start as f64)
                / STRIDE as f64)
                .round() as i64;
            let low = (predicted - 1).clamp(0, scores.len() as i64) as usize;
            let high = (predicted + 2).clamp(0, scores.len() as i64) as usize;
            if scores[low..high].iter().any(|&score| score > 0.39) {
                self.last_match = self.near_end;
            }
        }
        if scores[best] < 0.43
            || scores
                .iter()
                .enumerate()
                .any(|(i, &score)| i.abs_diff(best) > 12 && score > scores[best] * 0.91)
        {
            return;
        }

        let mut index = best * STRIDE;
        let begin = index.saturating_sub(STRIDE);
        let finish = (index + STRIDE).min(count - WINDOW);
        let mut highest = 0.0;
        let mut fine = [0.0; STRIDE * 2 + 1];
        let near_power = energy(&self.mic);
        for (i, reference) in snapshot[begin..finish + WINDOW].windows(WINDOW).enumerate() {
            let score = correlation(reference, &self.mic, near_power);
            fine[i] = score;
            if score > highest {
                highest = score;
                index = begin + i;
            }
        }
        if highest > 0.32 {
            let mut fraction = 0.0;
            if index > begin && index < finish {
                let j = index - begin;
                let curvature = 2.0 * fine[j] - fine[j - 1] - fine[j + 1];
                if curvature > 0.0 {
                    fraction = (fine[j + 1] - fine[j - 1]) / (2.0 * curvature);
                }
            }
            let sample_offset = start + index as i64 - (self.near_end - WINDOW as i64);
            self.observe(sample_offset as f64 + fraction);
        }
    }

    fn aligned_reference(&mut self, render: &mut [i16; FRAME]) -> bool {
        let step = (self.desired_offset - self.offset).clamp(-0.30, 0.30) / FRAME as f64;
        let end_offset = self.offset + FRAME as f64 * step;
        let first = self.offset.min(end_offset).floor() as i64;
        let last = self.offset.max(end_offset).floor() as i64 + FRAME as i64;
        let base = self.near_end - FRAME as i64;
        if base + first < (self.far_end - HISTORY as i64).max(0) || base + last >= self.far_end {
            return false;
        }
        let mut samples = [0i16; FRAME + 2];
        read_history(
            &self.history,
            base + first,
            &mut samples[..(last - first + 1) as usize],
        );
        for (i, sample) in render.iter_mut().enumerate() {
            let position = self.offset - first as f64 + i as f64 * step + i as f64;
            let j = position as usize;
            let x = f64::from(samples[j]);
            let y = f64::from(samples[j + 1]);
            *sample = (x + (y - x) * (position - j as f64)).round() as i16;
        }
        self.offset = end_offset;
        true
    }

    pub fn process(&mut self, input: &mut [i16; FRAME]) -> bool {
        self.mic.copy_within(FRAME.., 0);
        self.mic[WINDOW - FRAME..].copy_from_slice(input);
        self.near_end += FRAME as i64;
        self.starved = if self.previous_far_end == self.far_end {
            (self.starved + 1).min(10)
        } else {
            0
        };
        self.previous_far_end = self.far_end;
        if self.starved >= 10 {
            self.forget_alignment();
            return false;
        }
        if self.near_end >= WINDOW as i64 {
            self.frames_until_search = self.frames_until_search.saturating_sub(1);
            if self.frames_until_search == 0 {
                self.frames_until_search = SEARCH_INTERVAL;
                self.search();
            }
        }
        if !self.locked {
            return false;
        }
        let mut render = [0; FRAME];
        if !self.aligned_reference(&mut render) {
            self.forget_alignment();
            return false;
        }
        self.quiet = if energy(&render) < FRAME as f64 * 9.0 {
            (self.quiet + 1).min(TAIL_FRAMES)
        } else {
            0
        };
        if self.quiet >= TAIL_FRAMES {
            self.last_match = self.near_end;
            return false;
        }
        if self.near_end - self.last_match >= RATE * 3 / 4 {
            self.forget_alignment();
            return false;
        }
        let mut cleaned = [0; FRAME];
        self.speex.cancel(input, &render, &mut cleaned);
        if energy(&cleaned) > energy(input) * 1.05 {
            return false;
        }
        *input = cleaned;
        true
    }
}

#[cfg(test)]
mod tests;
