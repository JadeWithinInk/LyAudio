use crate::devices::ComApartment;
use crate::sender::Format;
use std::io;
use windows::core::{GUID, HSTRING};
use windows::Win32::Media::Audio::{
    eConsole, eRender, IAudioCaptureClient, IAudioClient, IMMDeviceEnumerator, MMDeviceEnumerator,
    AUDCLNT_BUFFERFLAGS_SILENT, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK,
    WAVEFORMATEX, WAVEFORMATEXTENSIBLE, WAVE_FORMAT_PCM,
};
use windows::Win32::Media::KernelStreaming::{KSDATAFORMAT_SUBTYPE_PCM, WAVE_FORMAT_EXTENSIBLE};
use windows::Win32::Media::Multimedia::{KSDATAFORMAT_SUBTYPE_IEEE_FLOAT, WAVE_FORMAT_IEEE_FLOAT};
use windows::Win32::System::Com::{CoCreateInstance, CoTaskMemFree, CLSCTX_ALL};

struct MixFormat(*mut WAVEFORMATEX);

impl Drop for MixFormat {
    fn drop(&mut self) {
        unsafe { CoTaskMemFree(Some(self.0.cast())) };
    }
}

fn wire_format(wave: WAVEFORMATEX, subtype: Option<GUID>) -> io::Result<Format> {
    let tag = u32::from(wave.wFormatTag);
    let pcm = tag == WAVE_FORMAT_PCM || subtype == Some(KSDATAFORMAT_SUBTYPE_PCM);
    let float = tag == WAVE_FORMAT_IEEE_FLOAT || subtype == Some(KSDATAFORMAT_SUBTYPE_IEEE_FLOAT);
    let bits = wave.wBitsPerSample;
    let encoding = match (pcm, float, bits) {
        (true, _, 8) => 2,
        (true, _, 16) => 3,
        (true, _, 24) => 4,
        (true, _, 32) => 5,
        (_, true, 32) => 1,
        _ => {
            return Err(io::Error::other(format!(
                "Unsupported WASAPI format (tag {tag}, {bits} bits)"
            )))
        }
    };
    let channels = wave.nChannels;
    let rate = wave.nSamplesPerSec;
    if !(1..=8).contains(&channels)
        || !(4000..=384000).contains(&rate)
        || wave.nBlockAlign != wave.nChannels * (bits / 8)
    {
        return Err(io::Error::other(
            "Playback device has an unsupported PCM layout",
        ));
    }
    Ok(Format {
        encoding,
        channels: wave.nChannels,
        sample_rate: wave.nSamplesPerSec,
    })
}

pub struct Capture {
    pub format: Format,
    stride: usize,
    silence: Vec<u8>,
    capture: IAudioCaptureClient,
    client: IAudioClient,
    _apartment: ComApartment,
}

impl Capture {
    pub fn open(endpoint: &str) -> Result<Self, Box<dyn std::error::Error>> {
        let apartment = ComApartment::enter()?;
        unsafe {
            let devices: IMMDeviceEnumerator =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
            let device = if endpoint == "default" {
                devices.GetDefaultAudioEndpoint(eRender, eConsole)?
            } else {
                devices.GetDevice(&HSTRING::from(endpoint))?
            };
            let client: IAudioClient = device.Activate(CLSCTX_ALL, None)?;
            let mix = MixFormat(client.GetMixFormat()?);
            let wave = *mix.0;
            let subtype = if u32::from(wave.wFormatTag) == WAVE_FORMAT_EXTENSIBLE {
                if usize::from(wave.cbSize)
                    < size_of::<WAVEFORMATEXTENSIBLE>() - size_of::<WAVEFORMATEX>()
                {
                    return Err(io::Error::other("Incomplete WASAPI extensible format").into());
                }
                Some((*mix.0.cast::<WAVEFORMATEXTENSIBLE>()).SubFormat)
            } else {
                None
            };
            let format = wire_format(wave, subtype)?;
            client.Initialize(
                AUDCLNT_SHAREMODE_SHARED,
                AUDCLNT_STREAMFLAGS_LOOPBACK,
                10_000_000,
                0,
                mix.0,
                None,
            )?;
            let capture = client.GetService()?;
            client.Start()?;
            Ok(Self {
                format,
                stride: wave.nBlockAlign.into(),
                silence: Vec::new(),
                capture,
                client,
                _apartment: apartment,
            })
        }
    }

    pub fn read_packet(
        &mut self,
        consume: impl FnOnce(&[u8]) -> io::Result<()>,
    ) -> Result<bool, Box<dyn std::error::Error>> {
        unsafe {
            if self.capture.GetNextPacketSize()? == 0 {
                return Ok(false);
            }
            let (mut data, mut frames, mut flags) = (std::ptr::null_mut(), 0, 0);
            self.capture
                .GetBuffer(&mut data, &mut frames, &mut flags, None, None)?;
            let bytes = frames as usize * self.stride;
            let result = if flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32 != 0 {
                self.silence
                    .resize(bytes, if self.format.encoding == 2 { 128 } else { 0 });
                consume(&self.silence)
            } else if bytes == 0 {
                Ok(())
            } else if data.is_null() {
                Err(io::Error::other(
                    "WASAPI returned an empty buffer for audible frames",
                ))
            } else {
                consume(std::slice::from_raw_parts(data, bytes))
            };
            self.capture.ReleaseBuffer(frames)?;
            result?;
            Ok(true)
        }
    }
}

impl Drop for Capture {
    fn drop(&mut self) {
        unsafe {
            let _ = self.client.Stop();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extensible_format_preserves_container_width_and_rejects_inconsistent_stride() {
        let mut wave = WAVEFORMATEX {
            wFormatTag: WAVE_FORMAT_EXTENSIBLE as u16,
            nChannels: 2,
            nSamplesPerSec: 48_000,
            wBitsPerSample: 32,
            nBlockAlign: 8,
            ..Default::default()
        };
        assert_eq!(
            wire_format(wave, Some(KSDATAFORMAT_SUBTYPE_IEEE_FLOAT))
                .unwrap()
                .encoding,
            1
        );
        assert_eq!(
            wire_format(wave, Some(KSDATAFORMAT_SUBTYPE_PCM))
                .unwrap()
                .encoding,
            5
        );
        wave.nBlockAlign = 6;
        assert!(wire_format(wave, Some(KSDATAFORMAT_SUBTYPE_PCM)).is_err());
    }
}
