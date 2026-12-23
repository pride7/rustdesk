//! Not in upstream RustDesk. The wallpaper of the logged-in user as a small
//! picture, which a controller shows for this computer in its device list.

use hbb_common::{bail, ResultType};
use image::{codecs::jpeg::JpegEncoder, io::Reader};

const MAX_SIDE: u32 = 960;
const MAX_BYTES: usize = 128 * 1024;

pub fn small_jpeg() -> ResultType<Vec<u8>> {
    let Some(home) = super::get_active_user_home() else {
        bail!("No user is logged in");
    };
    // The copy Windows makes for the desktop. The path in the registry may
    // name a file that is gone, or one SYSTEM cannot read.
    let path = home.join(r"AppData\Roaming\Microsoft\Windows\Themes\TranscodedWallpaper");
    let picture = Reader::open(path)?
        .with_guessed_format()?
        .decode()?
        .thumbnail(MAX_SIDE, MAX_SIDE)
        .to_rgb8();
    for quality in [80, 60, 40] {
        let mut jpeg = Vec::new();
        JpegEncoder::new_with_quality(&mut jpeg, quality).encode_image(&picture)?;
        if jpeg.len() <= MAX_BYTES {
            return Ok(jpeg);
        }
    }
    bail!("The wallpaper is too large");
}
