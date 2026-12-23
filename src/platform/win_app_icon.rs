//! Not in upstream RustDesk. The icons of the programs in `AppWindowTarget`.

use hbb_common::{bail, ResultType};
use std::{mem, os::windows::ffi::OsStrExt, path::Path};
use windows::Win32::{
    Graphics::Gdi::{
        DeleteObject, GetDC, GetDIBits, ReleaseDC, BITMAPINFO, BITMAPINFOHEADER, DIB_RGB_COLORS,
        HBITMAP,
    },
    UI::WindowsAndMessaging::{DestroyIcon, GetIconInfo, PrivateExtractIconsW, HICON, ICONINFO},
};

const SIZE: i32 = 48;

/// The program's icon as a PNG of 48x48 pixels.
pub fn png(exe: &str) -> ResultType<Vec<u8>> {
    let mut path = [0u16; 260];
    let name: Vec<u16> = Path::new(exe).as_os_str().encode_wide().collect();
    if name.len() >= path.len() {
        bail!("The path is too long");
    }
    path[..name.len()].copy_from_slice(&name);
    let mut icons = [HICON::default()];
    unsafe {
        PrivateExtractIconsW(&path, 0, SIZE, SIZE, Some(&mut icons), None, 0);
        if icons[0].is_invalid() {
            bail!("The program has no icon");
        }
        let rgba = pixels(icons[0]);
        let _ = DestroyIcon(icons[0]);
        let mut png = Vec::new();
        let mut encoder = repng::Options::smallest(SIZE as _, SIZE as _).build(&mut png)?;
        encoder.write(&rgba?)?;
        encoder.finish()?;
        Ok(png)
    }
}

unsafe fn pixels(icon: HICON) -> ResultType<Vec<u8>> {
    let mut info = ICONINFO::default();
    GetIconInfo(icon, &mut info)?;
    let color = bits(info.hbmColor);
    let mask = bits(info.hbmMask);
    let _ = DeleteObject(info.hbmColor.into());
    let _ = DeleteObject(info.hbmMask.into());
    let (mut rgba, mask) = (color?, mask?);
    // Old icons have no alpha, only a mask that is white where they are clear.
    let has_alpha = rgba.chunks_exact(4).any(|p| p[3] != 0);
    for (p, m) in rgba.chunks_exact_mut(4).zip(mask.chunks_exact(4)) {
        p.swap(0, 2);
        if !has_alpha {
            p[3] = if m[0] == 0 { 255 } else { 0 };
        }
    }
    Ok(rgba)
}

unsafe fn bits(bitmap: HBITMAP) -> ResultType<Vec<u8>> {
    if bitmap.is_invalid() {
        bail!("The icon has no such picture");
    }
    let mut info = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: SIZE,
            biHeight: -SIZE,
            biPlanes: 1,
            biBitCount: 32,
            ..Default::default()
        },
        ..Default::default()
    };
    let mut data = vec![0u8; (SIZE * SIZE * 4) as usize];
    let dc = GetDC(None);
    let lines = GetDIBits(
        dc,
        bitmap,
        0,
        SIZE as u32,
        Some(data.as_mut_ptr() as _),
        &mut info,
        DIB_RGB_COLORS,
    );
    ReleaseDC(None, dc);
    if lines != SIZE {
        bail!("Failed to read the icon");
    }
    Ok(data)
}

#[cfg(test)]
mod tests {
    #[test]
    fn explorer_has_an_icon_that_is_partly_clear() {
        let windir = std::env::var("windir").unwrap_or_else(|_| r"C:\Windows".to_owned());
        let png = super::png(&format!(r"{}\explorer.exe", windir)).unwrap();
        let image = image::load_from_memory(&png).unwrap().to_rgba8();
        assert_eq!(image.dimensions(), (48, 48));
        assert!(image.pixels().any(|p| p[3] == 0));
        assert!(image.pixels().any(|p| p[3] == 255));
    }
}
