use nnnoiseless::DenoiseState;

pub const SAMPLES: usize = DenoiseState::FRAME_SIZE;

pub struct NeuralDenoiser {
    model: Box<DenoiseState<'static>>,
    previous: [f32; SAMPLES],
}

impl Default for NeuralDenoiser {
    fn default() -> Self {
        Self {
            model: DenoiseState::new(),
            previous: [0.0; SAMPLES],
        }
    }
}

impl NeuralDenoiser {
    pub fn process(&mut self, frame: &mut [i16; SAMPLES]) {
        let input = frame.map(f32::from);
        let mut wet = [0.0; SAMPLES];
        self.model.process_frame(&mut wet, &input);
        // RNNoise overlap-add emits the previous 10 ms. Align the dry signal
        // before mixing to preserve quieter speech without creating a second onset.
        for ((out, wet), dry) in frame.iter_mut().zip(wet).zip(self.previous) {
            *out = (0.80 * wet + 0.20 * dry).round() as i16;
        }
        self.previous = input;
    }
}
