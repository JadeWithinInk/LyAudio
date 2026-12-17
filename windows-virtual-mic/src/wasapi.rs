use crate::aec::AecBackend;
use crate::devices::{endpoint_id, ComApartment};
use crate::sender::{Encoding, Format};
use crate::SAMPLE_RATE;
use std::io;
use windows::core::{Interface, GUID, HSTRING};
use windows::Win32::Media::Audio::{
    eConsole, eRender, IAudioCaptureClient, IAudioClient, IMMDevice, IMMDeviceEnumerator,
    IMMEndpoint, MMDeviceEnumerator, AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY,
    AUDCLNT_BUFFERFLAGS_SILENT, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM,
    AUDCLNT_STREAMFLAGS_LOOPBACK, AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY, DEVICE_STATE_ACTIVE,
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
        (true, _, 8) => Encoding::Unsigned8,
        (true, _, 16) => Encoding::Signed16,
        (true, _, 24) => Encoding::Signed24,
        (true, _, 32) => Encoding::Signed32,
        (_, true, 32) => Encoding::Float32,
        _ => {
            return Err(io::Error::other(format!(
                "Unsupported WASAPI format (tag {tag}, {bits} bits)"
            )))
        }
    };
    let format = Format {
        encoding,
        channels: wave.nChannels,
        sample_rate: wave.nSamplesPerSec,
    };
    if format.frame_bytes().ok() != Some(usize::from(wave.nBlockAlign)) {
        return Err(io::Error::other(
            "Playback device has an unsupported PCM layout",
        ));
    }
    Ok(format)
}

pub struct Capture {
    pub format: Format,
    stride: usize,
    silence: Vec<u8>,
    capture: IAudioCaptureClient,
    client: IAudioClient,
    device: IMMDevice,
    default_device: Option<(IMMDeviceEnumerator, String)>,
    _apartment: ComApartment,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum CaptureFormat {
    DeviceMix,
    EchoReference(AecBackend),
}

fn reference_format(backend: AecBackend) -> WAVEFORMATEX {
    let channels = backend.reference_channels();
    WAVEFORMATEX {
        wFormatTag: WAVE_FORMAT_PCM as u16,
        nChannels: channels,
        nSamplesPerSec: SAMPLE_RATE,
        nAvgBytesPerSec: SAMPLE_RATE * 2 * u32::from(channels),
        nBlockAlign: 2 * channels,
        wBitsPerSample: 16,
        cbSize: 0,
    }
}

impl Capture {
    pub fn open(endpoint: &str, mode: CaptureFormat) -> Result<Self, Box<dyn std::error::Error>> {
        let apartment = ComApartment::enter()?;
        unsafe {
            let devices: IMMDeviceEnumerator =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
            let use_default = endpoint.is_empty() || endpoint == "default";
            let device = if use_default {
                devices.GetDefaultAudioEndpoint(eRender, eConsole)?
            } else {
                let device = devices.GetDevice(&HSTRING::from(endpoint))?;
                if device.cast::<IMMEndpoint>()?.GetDataFlow()? != eRender {
                    return Err(io::Error::other("Expected a playback endpoint").into());
                }
                device
            };
            let client: IAudioClient = device.Activate(CLSCTX_ALL, None)?;
            let reference;
            let mix;
            let (wave_ptr, flags, buffer_duration) = match mode {
                CaptureFormat::DeviceMix => {
                    mix = MixFormat(client.GetMixFormat()?);
                    (mix.0.cast_const(), AUDCLNT_STREAMFLAGS_LOOPBACK, 10_000_000)
                }
                CaptureFormat::EchoReference(backend) => {
                    reference = reference_format(backend);
                    (
                        &reference as *const _,
                        AUDCLNT_STREAMFLAGS_LOOPBACK
                            | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
                            | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                        400_000,
                    )
                }
            };
            let wave = *wave_ptr;
            let subtype = if u32::from(wave.wFormatTag) == WAVE_FORMAT_EXTENSIBLE {
                if usize::from(wave.cbSize)
                    < size_of::<WAVEFORMATEXTENSIBLE>() - size_of::<WAVEFORMATEX>()
                {
                    return Err(io::Error::other("Incomplete WASAPI extensible format").into());
                }
                Some((*wave_ptr.cast::<WAVEFORMATEXTENSIBLE>()).SubFormat)
            } else {
                None
            };
            let format = wire_format(wave, subtype)?;
            client.Initialize(
                AUDCLNT_SHAREMODE_SHARED,
                flags,
                buffer_duration,
                0,
                wave_ptr,
                None,
            )?;
            let capture = client.GetService()?;
            let default_device = if use_default && matches!(mode, CaptureFormat::EchoReference(_)) {
                Some((devices, endpoint_id(&device)?))
            } else {
                None
            };
            client.Start()?;
            Ok(Self {
                format,
                stride: wave.nBlockAlign.into(),
                silence: Vec::new(),
                capture,
                client,
                device,
                default_device,
                _apartment: apartment,
            })
        }
    }

    pub fn is_current(&self) -> windows::core::Result<bool> {
        unsafe {
            if self.device.GetState()? != DEVICE_STATE_ACTIVE {
                return Ok(false);
            }
            match &self.default_device {
                Some((devices, opened_id)) => {
                    let selected = devices.GetDefaultAudioEndpoint(eRender, eConsole)?;
                    Ok(endpoint_id(&selected)? == *opened_id)
                }
                None => Ok(true),
            }
        }
    }

    pub fn read_packet(
        &mut self,
        consume: impl FnOnce(&[u8], bool) -> io::Result<()>,
    ) -> Result<bool, Box<dyn std::error::Error>> {
        unsafe {
            if self.capture.GetNextPacketSize()? == 0 {
                return Ok(false);
            }
            let (mut data, mut frames, mut flags) = (std::ptr::null_mut(), 0, 0);
            self.capture
                .GetBuffer(&mut data, &mut frames, &mut flags, None, None)?;
            let bytes = frames as usize * self.stride;
            // GetBuffer can report AUDCLNT_S_BUFFER_EMPTY after a packet-size query.
            if frames == 0 {
                return Ok(false);
            }
            let discontinuity = flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY.0 as u32 != 0;
            let result = if flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32 != 0 {
                self.silence.resize(bytes, self.format.encoding.silence());
                consume(&self.silence, discontinuity)
            } else if data.is_null() {
                Err(io::Error::other(
                    "WASAPI returned an empty buffer for audible frames",
                ))
            } else {
                consume(std::slice::from_raw_parts(data, bytes), discontinuity)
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
    #[ignore = "requires an active Windows render endpoint"]
    fn opens_default_and_explicit_device_for_each_reference_format() {
        for backend in [AecBackend::Sonora, AecBackend::Speex] {
            let mode = CaptureFormat::EchoReference(backend);
            let capture = Capture::open("default", mode).unwrap();
            let id = endpoint_id(&capture.device).unwrap();
            assert!(capture.is_current().unwrap());
            drop(capture);
            let capture = Capture::open(&id, mode).unwrap();
            assert_eq!(capture.format.sample_rate, SAMPLE_RATE);
            assert_eq!(capture.format.channels, backend.reference_channels());
            assert_eq!(capture.format.encoding, Encoding::Signed16);
            assert!(capture.is_current().unwrap());
        }
    }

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
            Encoding::Float32
        );
        assert_eq!(
            wire_format(wave, Some(KSDATAFORMAT_SUBTYPE_PCM))
                .unwrap()
                .encoding,
            Encoding::Signed32
        );
        wave.nBlockAlign = 6;
        assert!(wire_format(wave, Some(KSDATAFORMAT_SUBTYPE_PCM)).is_err());
    }
}
