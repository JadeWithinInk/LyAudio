#[cfg(windows)]
pub struct ComApartment(std::marker::PhantomData<std::rc::Rc<()>>);

#[cfg(windows)]
impl ComApartment {
    pub fn enter() -> windows::core::Result<Self> {
        use windows::Win32::System::Com::{CoInitializeEx, COINIT_MULTITHREADED};
        unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok()? };
        Ok(Self(std::marker::PhantomData))
    }
}

#[cfg(windows)]
impl Drop for ComApartment {
    fn drop(&mut self) {
        unsafe { windows::Win32::System::Com::CoUninitialize() };
    }
}

#[cfg(windows)]
unsafe fn take_string(value: windows::core::PWSTR) -> String {
    let text = String::from_utf16_lossy(value.as_wide());
    windows::Win32::System::Com::CoTaskMemFree(Some(value.0.cast()));
    text
}

#[cfg(windows)]
pub(crate) fn endpoint_id(
    device: &windows::Win32::Media::Audio::IMMDevice,
) -> windows::core::Result<String> {
    unsafe { Ok(take_string(device.GetId()?)) }
}

#[cfg(windows)]
pub fn list() -> Result<serde_json::Value, String> {
    use windows::core::Result as WinResult;
    use windows::Win32::Devices::FunctionDiscovery::PKEY_Device_FriendlyName;
    use windows::Win32::Foundation::ERROR_NOT_FOUND;
    use windows::Win32::Media::Audio::{
        eConsole, eRender, IMMDeviceEnumerator, MMDeviceEnumerator, DEVICE_STATE_ACTIVE,
    };
    use windows::Win32::System::Com::StructuredStorage::{
        PropVariantClear, PropVariantToStringAlloc,
    };
    use windows::Win32::System::Com::{CoCreateInstance, CLSCTX_ALL, STGM_READ};

    unsafe fn enumerate() -> WinResult<serde_json::Value> {
        let enumerator: IMMDeviceEnumerator =
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
        let default = match enumerator.GetDefaultAudioEndpoint(eRender, eConsole) {
            Ok(device) => Some(endpoint_id(&device)?),
            Err(e) if e.code() == ERROR_NOT_FOUND.to_hresult() => None,
            Err(e) => return Err(e),
        };
        let devices = enumerator.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE)?;
        let mut entries = Vec::new();
        for index in 0..devices.GetCount()? {
            let device = devices.Item(index)?;
            let id = endpoint_id(&device)?;
            let store = device.OpenPropertyStore(STGM_READ)?;
            let name = store
                .GetValue(&PKEY_Device_FriendlyName)
                .ok()
                .and_then(|mut value| {
                    let name = PropVariantToStringAlloc(&value)
                        .ok()
                        .map(|ptr| take_string(ptr));
                    let _ = PropVariantClear(&mut value);
                    name
                });
            entries.push(serde_json::json!({
                "id": id, "name": name.as_ref().unwrap_or(&id), "isDefault": default.as_ref() == Some(&id),
            }));
        }
        Ok(entries.into())
    }

    let _com = ComApartment::enter().map_err(|e| e.to_string())?;
    unsafe { enumerate() }.map_err(|e| e.to_string())
}

pub fn print() -> std::process::ExitCode {
    match list() {
        Ok(devices) => {
            println!("{devices}");
            std::process::ExitCode::SUCCESS
        }
        Err(error) => {
            eprintln!("{error}");
            std::process::ExitCode::FAILURE
        }
    }
}

#[cfg(not(windows))]
pub fn list() -> Result<serde_json::Value, String> {
    Err("Playback endpoint enumeration requires Windows".to_owned())
}
