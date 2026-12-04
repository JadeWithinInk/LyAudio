use lyaudio_virtual_mic::{aec::SonoraFilter, denoiser::NeuralDenoiser, echo_filter::EchoFilter};
use serde_json::json;
use sonora::{
    AudioProcessing, Config, StreamConfig,
    config::{EchoCanceller, EchoCanceller3Config},
};
use std::{env, error::Error, fs, path::Path, time::Instant};

const FRAME: usize = 480;
const USAGE: &str = "aec-compare <speex|sonora|sonora-wide|sonora-stereo> <render.s16le> <mic.s16le> <out.s16le> [--reset-on-silence] [--ai-denoise]";
type Frame = [i16; FRAME];

enum Backend {
    Speex(Box<EchoFilter>),
    Sonora(Box<AudioProcessing>),
    Stereo(Box<SonoraFilter>),
}

impl Backend {
    fn new(name: &str) -> Result<Self, Box<dyn Error>> {
        match name {
            "speex" => Ok(Self::Speex(Box::new(EchoFilter::new()?))),
            "sonora-stereo" => Ok(Self::Stereo(Box::default())),
            "sonora" | "sonora-wide" => {
                let mut config = Config {
                    echo_canceller: Some(EchoCanceller::default()),
                    ..Default::default()
                };
                config.pipeline.multi_channel_render = true;
                let builder = AudioProcessing::builder()
                    .config(config)
                    .render_config(StreamConfig::new(48_000, 1))
                    .capture_config(StreamConfig::new(48_000, 1));
                let builder = if name != "sonora" {
                    let mut aec3 = EchoCanceller3Config::default();
                    aec3.delay.num_filters = 8;
                    builder.echo_canceller3_config(aec3)
                } else {
                    builder
                };
                Ok(Self::Sonora(Box::new(builder.build())))
            }
            _ => Err(USAGE.into()),
        }
    }

    fn process(&mut self, render: &[i16], mic: &Frame) -> Result<Frame, Box<dyn Error>> {
        let mut output = *mic;
        match self {
            Self::Speex(filter) => {
                filter.push_reference(render);
                filter.process(&mut output);
            }
            Self::Sonora(engine) => {
                engine.process_render_i16(render, &mut [0; FRAME])?;
                engine.process_capture_i16(mic, &mut output)?;
            }
            Self::Stereo(filter) => {
                filter.push_reference(render);
                filter.process(&mut output);
            }
        }
        Ok(output)
    }
}

fn read_pcm(path: &Path) -> Result<Vec<i16>, Box<dyn Error>> {
    let bytes = fs::read(path)?;
    if bytes.is_empty() || bytes.len() % (FRAME * 2) != 0 {
        return Err(format!(
            "{} must contain complete 10 ms s16le frames",
            path.display()
        )
        .into());
    }
    Ok(bytes
        .as_chunks::<2>()
        .0
        .iter()
        .copied()
        .map(i16::from_le_bytes)
        .collect())
}

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<_> = env::args_os().skip(1).collect();
    let mut reset_on_silence = false;
    let mut ai_denoise = false;
    for flag in args.get(4..).ok_or(USAGE)? {
        match flag.to_str() {
            Some("--reset-on-silence") if !reset_on_silence => reset_on_silence = true,
            Some("--ai-denoise") if !ai_denoise => ai_denoise = true,
            _ => return Err(USAGE.into()),
        }
    }
    let name = args[0].to_str().ok_or(USAGE)?;
    let render_channels = if name == "sonora-stereo" { 2 } else { 1 };
    let mut backend = Backend::new(name)?;
    let mut denoiser = ai_denoise.then(NeuralDenoiser::default);
    let render = read_pcm(Path::new(&args[1]))?;
    let mic = read_pcm(Path::new(&args[2]))?;
    if render.len() != mic.len() * render_channels {
        return Err(format!(
            "expected {render_channels} render channels for an equal-duration mono mic stream"
        )
        .into());
    }

    let mut output = Vec::with_capacity(mic.len() * 2);
    let mut timings = Vec::with_capacity(mic.len() / FRAME);
    let mut last_signal = None;
    let mut bypassed = 0;
    for (index, (render, mic)) in render
        .chunks_exact(FRAME * render_channels)
        .zip(mic.as_chunks::<FRAME>().0)
        .enumerate()
    {
        let start = Instant::now();
        if reset_on_silence {
            if last_signal.is_some_and(|last: usize| index - last >= 90) {
                backend = Backend::new(name)?;
                last_signal = None;
            }
            if render.iter().any(|&s| s != 0) {
                last_signal = Some(index);
            }
        }
        let mut frame = if reset_on_silence && last_signal.is_none() {
            bypassed += 1;
            *mic
        } else {
            backend.process(render, mic)?
        };
        if let Some(denoiser) = &mut denoiser {
            denoiser.process(&mut frame);
        }
        timings.push(start.elapsed());
        output.extend(frame.into_iter().flat_map(i16::to_le_bytes));
    }
    fs::write(&args[3], output)?;
    timings.sort_unstable();
    let percentile = |p: usize| timings[(p * timings.len()).div_ceil(100) - 1].as_secs_f64() * 1e6;
    println!(
        "{}",
        json!({
            "backend": name, "frames": timings.len(), "bypassed": bypassed,
            "render_channels": render_channels,
            "reset_on_silence": reset_on_silence,
            "ai_denoise": ai_denoise,
            "p50_us": percentile(50), "p95_us": percentile(95), "p99_us": percentile(99),
        })
    );
    Ok(())
}
