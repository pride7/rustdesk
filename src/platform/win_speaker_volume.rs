//! Not in upstream RustDesk. Reads and sets the volume of the peer's default
//! speakers, so that a controller can turn them down or mute them while it
//! keeps hearing the session audio.

use hbb_common::{anyhow::anyhow, ResultType};
use windows::Win32::{
    Media::Audio::{
        eConsole, eRender, Endpoints::IAudioEndpointVolume, IMMDeviceEnumerator,
        MMDeviceEnumerator,
    },
    System::Com::{CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_ALL, COINIT_MULTITHREADED},
};

/// Sets the volume (0 to 100) and mute of the default speakers, or only reads
/// them when `volume` is negative. Returns what they are afterwards. Runs on a
/// thread of its own, which COM is set up for.
pub fn apply(volume: i32, muted: bool) -> ResultType<(i32, bool)> {
    std::thread::spawn(move || unsafe {
        let init = CoInitializeEx(None, COINIT_MULTITHREADED);
        let result = apply_com(volume, muted);
        if init.is_ok() {
            CoUninitialize();
        }
        result
    })
    .join()
    .map_err(|_| anyhow!("speaker volume thread panicked"))?
}

unsafe fn apply_com(volume: i32, muted: bool) -> ResultType<(i32, bool)> {
    let enumerator: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
    let device = enumerator.GetDefaultAudioEndpoint(eRender, eConsole)?;
    let endpoint: IAudioEndpointVolume = device.Activate(CLSCTX_ALL, None)?;
    if volume >= 0 {
        endpoint.SetMasterVolumeLevelScalar(volume.min(100) as f32 / 100.0, std::ptr::null())?;
        endpoint.SetMute(muted, std::ptr::null())?;
    }
    let level = endpoint.GetMasterVolumeLevelScalar()?;
    let muted = endpoint.GetMute()?.as_bool();
    Ok(((level * 100.0).round() as i32, muted))
}
