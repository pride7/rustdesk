//! Windows display scaling: the "Scale" of Settings > System > Display, which
//! makes text and apps larger at the same resolution.
//!
//! Windows has no public API for it. The Settings app uses
//! `DisplayConfigGetDeviceInfo` and `DisplayConfigSetDeviceInfo` with
//! undocumented request types, as do tools such as
//! https://github.com/imniko/SetDPI. Those requests count scales in steps of
//! [`SCALES`] relative to the scale Windows recommends for the display.
//!
//! The scale is a setting of the logged-in user: change it from a process of
//! that user, not from the SYSTEM account the server runs as when installed.

use hbb_common::{bail, ResultType};
use std::{mem, ptr};
use winapi::{
    shared::ntdef::{LONG, LUID, WCHAR},
    um::wingdi::{
        DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME, DISPLAYCONFIG_DEVICE_INFO_HEADER,
        DISPLAYCONFIG_MODE_INFO, DISPLAYCONFIG_PATH_INFO, DISPLAYCONFIG_SOURCE_DEVICE_NAME,
        DISPLAYCONFIG_TOPOLOGY_ID,
    },
};

/// The scales Windows offers, in percent. A display offers the ones from 100%
/// up to a maximum that depends on its resolution.
pub const SCALES: [u32; 12] = [100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500];

const QDC_ONLY_ACTIVE_PATHS: u32 = 2;
const DISPLAYCONFIG_DEVICE_INFO_GET_DPI_SCALE: i32 = -3;
const DISPLAYCONFIG_DEVICE_INFO_SET_DPI_SCALE: i32 = -4;

// Scales in steps relative to the recommended scale.
#[repr(C)]
struct DpiScaleGet {
    header: DISPLAYCONFIG_DEVICE_INFO_HEADER,
    min_scale_rel: i32,
    cur_scale_rel: i32,
    max_scale_rel: i32,
}

#[repr(C)]
struct DpiScaleSet {
    header: DISPLAYCONFIG_DEVICE_INFO_HEADER,
    scale_rel: i32,
}

#[link(name = "user32")]
extern "system" {
    fn GetDisplayConfigBufferSizes(
        flags: u32,
        num_path_array_elements: *mut u32,
        num_mode_info_array_elements: *mut u32,
    ) -> LONG;
    fn QueryDisplayConfig(
        flags: u32,
        num_path_array_elements: *mut u32,
        path_array: *mut DISPLAYCONFIG_PATH_INFO,
        num_mode_info_array_elements: *mut u32,
        mode_info_array: *mut DISPLAYCONFIG_MODE_INFO,
        current_topology_id: *mut DISPLAYCONFIG_TOPOLOGY_ID,
    ) -> LONG;
    fn DisplayConfigGetDeviceInfo(request_packet: *mut DISPLAYCONFIG_DEVICE_INFO_HEADER) -> LONG;
    fn DisplayConfigSetDeviceInfo(set_packet: *mut DISPLAYCONFIG_DEVICE_INFO_HEADER) -> LONG;
}

/// The scales of one display, in percent.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DisplayScale {
    pub current: u32,
    pub recommended: u32,
    pub maximum: u32,
}

/// The scales of the display whose GDI name is `display_name`, such as
/// `\\.\DISPLAY1`.
pub fn get_display_scale(display_name: &str) -> ResultType<DisplayScale> {
    let (adapter_id, source_id) = find_source(display_name)?;
    query_scale(adapter_id, source_id)
}

/// Sets the scale of the display whose GDI name is `display_name` to
/// `percent`, rounded down to a scale the display offers. Returns the scale
/// the display had before.
pub fn set_display_scale(display_name: &str, percent: u32) -> ResultType<u32> {
    let (adapter_id, source_id) = find_source(display_name)?;
    let before = query_scale(adapter_id, source_id)?;
    let (target, scale_rel) = target_scale(percent, &before);
    if target == before.current {
        return Ok(before.current);
    }
    unsafe {
        let mut request: DpiScaleSet = mem::zeroed();
        request.header._type = DISPLAYCONFIG_DEVICE_INFO_SET_DPI_SCALE as _;
        request.header.size = mem::size_of::<DpiScaleSet>() as _;
        request.header.adapterId = adapter_id;
        request.header.id = source_id;
        request.scale_rel = scale_rel;
        let res = DisplayConfigSetDeviceInfo(&mut request.header);
        if res != 0 {
            bail!(
                "Failed to set the scale of display '{}' to {}%: error {}",
                display_name,
                target,
                res
            );
        }
    }
    Ok(before.current)
}

fn query_scale(adapter_id: LUID, source_id: u32) -> ResultType<DisplayScale> {
    let request = unsafe {
        let mut request: DpiScaleGet = mem::zeroed();
        request.header._type = DISPLAYCONFIG_DEVICE_INFO_GET_DPI_SCALE as _;
        request.header.size = mem::size_of::<DpiScaleGet>() as _;
        request.header.adapterId = adapter_id;
        request.header.id = source_id;
        let res = DisplayConfigGetDeviceInfo(&mut request.header);
        if res != 0 {
            bail!("Failed to get the display scale: error {}", res);
        }
        request
    };
    match scales_from_steps(
        request.min_scale_rel,
        request.cur_scale_rel,
        request.max_scale_rel,
    ) {
        Some(scale) => Ok(scale),
        None => bail!(
            "Unexpected display scale steps: min {}, current {}, max {}",
            request.min_scale_rel,
            request.cur_scale_rel,
            request.max_scale_rel
        ),
    }
}

// The scales described by the steps that DISPLAYCONFIG_DEVICE_INFO_GET_DPI_SCALE
// returns, which count from the recommended scale.
fn scales_from_steps(min_rel: i32, cur_rel: i32, max_rel: i32) -> Option<DisplayScale> {
    // The lowest scale is 100%, so the recommended one is |min| steps above it.
    let recommended = i32::try_from(min_rel.unsigned_abs()).ok()?;
    let scale_at = |rel: i32| -> Option<u32> {
        let index = usize::try_from(recommended.checked_add(rel)?).ok()?;
        SCALES.get(index).copied()
    };
    Some(DisplayScale {
        current: scale_at(cur_rel.max(min_rel).min(max_rel))?,
        recommended: scale_at(0)?,
        maximum: scale_at(max_rel)?,
    })
}

// The scale to set for `percent`, the largest the display offers that is at
// most `percent`, and its step relative to the recommended scale.
fn target_scale(percent: u32, scale: &DisplayScale) -> (u32, i32) {
    let target = SCALES
        .iter()
        .copied()
        .filter(|&s| s <= percent.min(scale.maximum))
        .max()
        .unwrap_or(SCALES[0]);
    let index = |s: u32| SCALES.iter().position(|&x| x == s).unwrap_or(0) as i32;
    (target, index(target) - index(scale.recommended))
}

// The adapter and source id of the active display named `display_name`.
fn find_source(display_name: &str) -> ResultType<(LUID, u32)> {
    let wide_name: Vec<WCHAR> = display_name.encode_utf16().collect();
    unsafe {
        let mut n_paths = 0u32;
        let mut n_modes = 0u32;
        let res = GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &mut n_paths, &mut n_modes);
        if res != 0 {
            bail!(
                "Failed to get the display config buffer sizes: error {}",
                res
            );
        }
        let mut paths: Vec<DISPLAYCONFIG_PATH_INFO> = vec![mem::zeroed(); n_paths as usize];
        let mut modes: Vec<DISPLAYCONFIG_MODE_INFO> = vec![mem::zeroed(); n_modes as usize];
        let res = QueryDisplayConfig(
            QDC_ONLY_ACTIVE_PATHS,
            &mut n_paths,
            paths.as_mut_ptr(),
            &mut n_modes,
            modes.as_mut_ptr(),
            ptr::null_mut(),
        );
        if res != 0 {
            bail!("Failed to query the display config: error {}", res);
        }
        for path in &paths[..n_paths as usize] {
            let mut source: DISPLAYCONFIG_SOURCE_DEVICE_NAME = mem::zeroed();
            source.header._type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
            source.header.size = mem::size_of::<DISPLAYCONFIG_SOURCE_DEVICE_NAME>() as _;
            source.header.adapterId = path.sourceInfo.adapterId;
            source.header.id = path.sourceInfo.id;
            if DisplayConfigGetDeviceInfo(&mut source.header) == 0
                && wide_eq(&source.viewGdiDeviceName, &wide_name)
            {
                return Ok((path.sourceInfo.adapterId, path.sourceInfo.id));
            }
        }
    }
    bail!("No active display named '{}'", display_name)
}

// Whether the NUL-terminated `a` equals `b`.
fn wide_eq(a: &[WCHAR], b: &[WCHAR]) -> bool {
    let end = a.iter().position(|&c| c == 0).unwrap_or(a.len());
    &a[..end] == b
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_scales_from_steps() {
        // A 3840x2160 display at 175%, for which Windows recommends 150%.
        assert_eq!(
            scales_from_steps(-2, 1, 6),
            Some(DisplayScale {
                current: 175,
                recommended: 150,
                maximum: 350,
            })
        );
        // A 2560x1440 display at 125%, for which Windows recommends 100%.
        assert_eq!(
            scales_from_steps(0, 1, 5),
            Some(DisplayScale {
                current: 125,
                recommended: 100,
                maximum: 225,
            })
        );
        assert_eq!(scales_from_steps(-2, 1, 20), None);
    }

    #[test]
    fn targets_an_offered_scale_counted_from_the_recommended_one() {
        let scale = DisplayScale {
            current: 175,
            recommended: 150,
            maximum: 350,
        };
        assert_eq!(target_scale(200, &scale), (200, 2));
        assert_eq!(target_scale(160, &scale), (150, 0));
        assert_eq!(target_scale(100, &scale), (100, -2));
        assert_eq!(target_scale(90, &scale), (100, -2));
        assert_eq!(target_scale(500, &scale), (350, 6));
    }
}
