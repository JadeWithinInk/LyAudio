use super::EchoFilter;
use std::array;

const RATE: usize = 48_000;
const FRAME: usize = 480;
type Frame = [i16; FRAME];

fn pcm(x: f64) -> i16 {
    x.round().clamp(i16::MIN as f64, i16::MAX as f64) as i16
}

fn speech(length: usize, mut seed: u32, pitch: f64) -> Vec<i16> {
    let (mut low, mut slower, mut phase) = (0.0, 0.0, 0.0);
    (0..length)
        .map(|i| {
            let t = i as f64 / RATE as f64;
            seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
            let noise = f64::from(seed) / 2_147_483_648.0 - 1.0;
            low += 0.36 * (noise - low);
            slower += 0.075 * (low - slower);
            phase += (pitch + 27.0 * (t * 6.13).sin() + 11.0 * (t * 3.41).sin())
                * std::f64::consts::TAU
                / RATE as f64;
            let syllable = 0.25 + 0.75 * (t * (pitch / 13.0) + 0.7 * (t * 4.7).sin()).sin().powi(2);
            let voiced = phase.sin() + 0.47 * (phase * 3.0).sin() + 0.22 * (phase * 7.0).sin();
            pcm(syllable * (18_000.0 * (low - slower) + 2300.0 * voiced))
        })
        .collect()
}

fn room(far: &[i16], i: usize, delay: usize) -> f64 {
    let tap = |lag| {
        i.checked_sub(delay + lag)
            .map_or(0.0, |at| f64::from(far[at]))
    };
    0.53 * tap(0) - 0.21 * tap(319) + 0.14 * tap(941) + 0.08 * tap(1769) - 0.04 * tap(2737)
}

#[derive(Default)]
struct Metrics {
    input_error: f64,
    output_error: f64,
    near_power: f64,
    projection: f64,
}

impl Metrics {
    fn measure(&mut self, input: &Frame, output: &Frame, wanted: &Frame) {
        for i in 0..FRAME {
            let wanted = f64::from(wanted[i]);
            let output = f64::from(output[i]);
            self.input_error += (f64::from(input[i]) - wanted).powi(2);
            self.output_error += (output - wanted).powi(2);
            self.near_power += wanted * wanted;
            self.projection += output * wanted;
        }
    }

    fn improvement(&self) -> f64 {
        10.0 * (self.input_error / self.output_error.max(1.0))
            .max(1e-12)
            .log10()
    }

    fn gain(&self) -> f64 {
        self.projection / self.near_power.max(1.0)
    }
}

#[test]
fn room_echo_double_talk_delay_change_and_bypass() {
    let far = speech(RATE * 20, 0x91493cf, 164.3);
    let near = speech(far.len(), 0x14bd32, 209.7);
    let mut filter = EchoFilter::new().unwrap();
    let mut delivered = 0;
    let mut input = [0; FRAME];
    let mut echo = Metrics::default();
    let mut talk = Metrics::default();
    let mut changed = Metrics::default();
    let jitter = [0, 211, 490, -180, -378, 195, -130, 501, 250, -175, 0];
    for f in 0..1900 {
        let end = ((f + 1) * FRAME)
            .checked_add_signed(jitter[f % jitter.len()])
            .unwrap();
        while delivered < end {
            let next = (delivered + 257).min(end);
            filter.push_reference(&far[delivered..next]);
            delivered = next;
        }
        let wanted = array::from_fn(|i| {
            if (500..950).contains(&f) || f >= 1550 {
                near[f * FRAME + i]
            } else {
                0
            }
        });
        input = array::from_fn(|i| {
            let reflected = if f < 1550 {
                room(&far, f * FRAME + i, if f < 1000 { 7273 } else { 11147 })
            } else {
                0.0
            };
            pcm(f64::from(wanted[i]) + reflected)
        });
        let mut output = input;
        filter.process(&mut output);
        match f {
            250..500 => echo.measure(&input, &output, &wanted),
            520..940 => talk.measure(&input, &output, &wanted),
            1250..1550 => changed.measure(&input, &output, &wanted),
            1650.. => assert_eq!(
                output, wanted,
                "Independent voice must pass through at frame {f}"
            ),
            _ => (),
        }
    }
    println!(
        "ERLE {:.2} dB, double-talk improvement {:.2} dB, near gain {:.3}, delay-change ERLE {:.2} dB",
        echo.improvement(), talk.improvement(), talk.gain(), changed.improvement()
    );
    assert!(echo.improvement() >= 15.0 && changed.improvement() >= 15.0);
    assert!(talk.improvement() >= 6.0 && talk.gain() > 0.90 && talk.gain() < 1.10);

    for f in 0..30 {
        let mut output = input;
        let active = filter.process(&mut output);
        if f >= 10 {
            assert!(!active);
            assert_eq!(output, input, "Stale reference must bypass");
        }
    }
    filter.reset();
    for f in 0..200 {
        let span = f * FRAME..(f + 1) * FRAME;
        if f > 50 {
            filter.push_reference(&far[span.clone()]);
        }
        input.copy_from_slice(&near[span]);
        let mut output = input;
        assert!(!filter.process(&mut output));
        assert_eq!(
            output, input,
            "Uncorrelated or absent reference must bypass"
        );
    }
}

#[test]
fn follows_100_ppm_drift_and_recovers_from_reference_loss() {
    let far = speech(RATE * 15, 0x832a91, 185.3);
    let mut filter = EchoFilter::new().unwrap();
    let mut drift = Metrics::default();
    let mut recovered = Metrics::default();
    for f in 0..1500 {
        if !(700..735).contains(&f) {
            filter.push_reference(&far[f * FRAME..(f + 1) * FRAME]);
        }
        let input = array::from_fn(|n| {
            let i = f * FRAME + n;
            let delay = 8485.25 + i as f64 * 0.00010;
            let samples = delay as usize;
            let fraction = delay.fract();
            pcm(room(&far, i, samples) * (1.0 - fraction) + room(&far, i, samples + 1) * fraction)
        });
        let mut output = input;
        let active = filter.process(&mut output);
        match f {
            300..700 => drift.measure(&input, &output, &[0; FRAME]),
            710..735 => {
                assert!(!active);
                assert_eq!(output, input, "Stale reference leaked into near speech");
            }
            1035.. => recovered.measure(&input, &output, &[0; FRAME]),
            _ => (),
        }
    }
    println!(
        "Drift ERLE {:.2} dB, recovery ERLE {:.2} dB",
        drift.improvement(),
        recovered.improvement()
    );
    assert!(drift.improvement() >= 10.0 && recovered.improvement() >= 10.0);
}

#[test]
fn double_talk_onset_after_sentence_pause() {
    let mut far = speech(8 * RATE, 0x8321, 157.5);
    let near = speech(8 * RATE, 0xaf95, 209.2);
    far[4 * RATE..6 * RATE].fill(0);
    let mut filter = EchoFilter::new().unwrap();
    let mut onset = Metrics::default();
    for f in 0..700 {
        filter.push_reference(&far[f * FRAME..(f + 1) * FRAME]);
        let wanted = |n: usize| {
            if f >= 400 {
                f64::from(near[f * FRAME + n]) * 0.45
            } else {
                0.0
            }
        };
        let input = array::from_fn(|n| pcm(room(&far, f * FRAME + n, 7104) + wanted(n)));
        let mut output = input;
        let active = filter.process(&mut output);
        if (450..600).contains(&f) {
            assert!(!active);
            assert_eq!(output, input, "Voice must bypass the silent reference");
        }
        if (616..635).contains(&f) {
            onset.measure(&input, &output, &array::from_fn(|n| pcm(wanted(n))));
        }
    }
    println!(
        "First 190 ms after pause: {:.2} dB improvement",
        onset.improvement()
    );
    assert!(onset.improvement() > 8.0);
}
