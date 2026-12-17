use crate::FRAME;
use nnnoiseless::DenoiseState;

const _: () = assert!(FRAME == DenoiseState::FRAME_SIZE);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DenoiseStrength {
    Standard,
    Strong,
}

pub struct NeuralDenoiser {
    model: Box<DenoiseState<'static>>,
    strength: DenoiseStrength,
    previous: [f32; FRAME],
}

impl Default for NeuralDenoiser {
    fn default() -> Self {
        Self::new(DenoiseStrength::Standard)
    }
}

impl NeuralDenoiser {
    pub fn new(strength: DenoiseStrength) -> Self {
        Self {
            model: DenoiseState::new(),
            strength,
            previous: [0.0; FRAME],
        }
    }

    pub fn process(&mut self, frame: &mut [i16; FRAME]) {
        let input = frame.map(f32::from);
        let mut wet = [0.0; FRAME];
        self.model.process_frame(&mut wet, &input);
        match self.strength {
            DenoiseStrength::Standard => {
                // RNNoise emits the previous 10 ms, so align the dry signal before mixing.
                for ((out, wet), dry) in frame.iter_mut().zip(wet).zip(self.previous) {
                    *out = (0.80 * wet + 0.20 * dry).round() as i16;
                }
                self.previous = input;
            }
            DenoiseStrength::Strong => *frame = wet.map(|sample| sample.round() as i16),
        }
    }
}
