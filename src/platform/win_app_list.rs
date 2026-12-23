//! Not in upstream RustDesk. The programs a controller can open as an app
//! window, see `AppWindowTarget`: the open windows and what Windows has in its
//! folder of all apps. That folder is the user's own and not there for SYSTEM,
//! so a helper, `--app-list`, reads it as the user and hands it over through
//! shared memory. `--app-start` starts a program from it.

use super::{win_app_window::window_exe, win_window_pull, windows::run_as_user};
use base::message_proto::{AppWindowTarget, AppWindowTargets};
use hbb_common::{bail, protobuf::Message as _, ResultType};
use std::{
    collections::{HashMap, HashSet},
    ffi::c_void,
    mem,
    path::Path,
    ptr,
    sync::atomic::{AtomicU32, Ordering},
    time::{Duration, Instant},
};
use windows::{
    core::{Interface, BSTR, HSTRING, PCWSTR, PWSTR},
    Win32::{
        Foundation::{
            CloseHandle, GetLastError, ERROR_ALREADY_EXISTS, ERROR_SUCCESS, HANDLE, HWND,
            INVALID_HANDLE_VALUE, PROPERTYKEY, SIZE,
        },
        Graphics::Gdi::{
            DeleteObject, GetDC, GetDIBits, GetObjectW, ReleaseDC, BITMAP, BITMAPINFO,
            BITMAPINFOHEADER, DIB_RGB_COLORS, HBITMAP,
        },
        Storage::{
            EnhancedStorage::{
                PKEY_AppUserModel_ID, PKEY_FileDescription, PKEY_Link_Arguments,
                PKEY_Link_TargetParsingPath,
            },
            Packaging::Appx::GetApplicationUserModelId,
        },
        System::{
            Com::{
                CoInitializeEx, CoTaskMemFree, CoUninitialize, COINIT_APARTMENTTHREADED,
                COINIT_MULTITHREADED,
            },
            Memory::{
                CreateFileMappingW, MapViewOfFile, OpenFileMappingW, UnmapViewOfFile,
                FILE_MAP_ALL_ACCESS, MEMORY_MAPPED_VIEW_ADDRESS, PAGE_READWRITE,
            },
            Threading::{OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION},
        },
        UI::{
            Shell::{
                BHID_EnumItems, FOLDERID_AppsFolder, IEnumShellItems, IShellItem, IShellItem2,
                IShellItemImageFactory,
                PropertiesSystem::{IPropertyStore, SHGetPropertyStoreForWindow},
                SHCreateItemFromParsingName, SHGetKnownFolderItem, ShellExecuteExW,
                KF_FLAG_DEFAULT, SEE_MASK_FLAG_NO_UI, SEE_MASK_NOASYNC, SHELLEXECUTEINFOW, SIGDN,
                SIGDN_NORMALDISPLAY, SIGDN_PARENTRELATIVEPARSING, SIIGBF_ICONONLY,
            },
            WindowsAndMessaging::{GetWindowThreadProcessId, SW_SHOWNORMAL},
        },
    },
};

const MAX_TARGETS: usize = 500;
const ICON_SIZE: i32 = 48;
const TIMEOUT: Duration = Duration::from_secs(20);
// The list comes in two parts, without icons first.
const PARTS: usize = 2;
const PART_SIZE: usize = 4 << 20;
const HEADER_SIZE: usize = 64;
const SHARE_SIZE: usize = HEADER_SIZE + PARTS * PART_SIZE;

#[repr(C)]
struct Header {
    // Set by the server, whose handle keeps the memory from then on.
    opened: AtomicU32,
    // The length plus one, 0 until the part is there.
    lengths: [AtomicU32; PARTS],
}

struct Share {
    map: HANDLE,
    view: *mut u8,
}

impl Share {
    fn name(name: &str) -> HSTRING {
        HSTRING::from(format!(r"Local\{name}-list"))
    }

    fn create(name: &str) -> ResultType<Self> {
        unsafe {
            let map = CreateFileMappingW(
                INVALID_HANDLE_VALUE,
                None,
                PAGE_READWRITE,
                0,
                SHARE_SIZE as u32,
                &Self::name(name),
            )?;
            if GetLastError() == ERROR_ALREADY_EXISTS {
                let _ = CloseHandle(map);
                bail!("The shared memory exists already");
            }
            Self::with_view(map)
        }
    }

    fn open(name: &str) -> ResultType<Self> {
        let share = unsafe {
            Self::with_view(OpenFileMappingW(
                FILE_MAP_ALL_ACCESS.0,
                false,
                &Self::name(name),
            )?)?
        };
        share.header().opened.store(1, Ordering::Release);
        Ok(share)
    }

    unsafe fn with_view(map: HANDLE) -> ResultType<Self> {
        // Fails when the memory is smaller.
        let view = MapViewOfFile(map, FILE_MAP_ALL_ACCESS, 0, 0, SHARE_SIZE);
        let share = Self {
            map,
            view: view.Value as _,
        };
        if share.view.is_null() {
            bail!("Failed to map the shared memory: {:?}", GetLastError());
        }
        Ok(share)
    }

    fn header(&self) -> &Header {
        unsafe { &*(self.view as *const Header) }
    }

    fn write(&self, part: usize, data: &[u8]) -> ResultType<()> {
        if data.len() >= PART_SIZE {
            bail!("The list is too long");
        }
        unsafe {
            let to = self.view.add(HEADER_SIZE + part * PART_SIZE);
            ptr::copy_nonoverlapping(data.as_ptr(), to, data.len());
        }
        self.header().lengths[part].store(data.len() as u32 + 1, Ordering::Release);
        Ok(())
    }

    fn read(&self, part: usize) -> Option<Vec<u8>> {
        let len = self.header().lengths[part].load(Ordering::Acquire) as usize;
        if len == 0 || len > PART_SIZE {
            return None;
        }
        let mut data = vec![0u8; len - 1];
        unsafe {
            let from = self.view.add(HEADER_SIZE + part * PART_SIZE);
            ptr::copy_nonoverlapping(from, data.as_mut_ptr(), data.len());
        }
        Some(data)
    }
}

impl Drop for Share {
    fn drop(&mut self) {
        unsafe {
            if !self.view.is_null() {
                let _ = UnmapViewOfFile(MEMORY_MAPPED_VIEW_ADDRESS {
                    Value: self.view as *mut c_void,
                });
            }
            let _ = CloseHandle(self.map);
        }
    }
}

/// Calls `on_list` with the programs, open windows first, top first, and again
/// once their icons are there. Takes up to some seconds.
pub fn read(
    cancelled: impl Fn() -> bool,
    mut on_list: impl FnMut(Vec<AppWindowTarget>),
) -> ResultType<()> {
    let name = format!("app-list-{}", uuid::Uuid::new_v4());
    run_as_user(vec!["--app-list", &name])?;
    let started = Instant::now();
    let (mut share, mut part) = (None, 0);
    while part < PARTS && !cancelled() {
        if started.elapsed() > TIMEOUT {
            bail!("The list helper did not answer, {} parts came", part);
        }
        std::thread::sleep(Duration::from_millis(30));
        if share.is_none() {
            share = Share::open(&name).ok();
        }
        if let Some(data) = share.as_ref().and_then(|s| s.read(part)) {
            on_list(AppWindowTargets::parse_from_bytes(&data)?.targets);
            part += 1;
        }
    }
    Ok(())
}

/// `--app-list <name>` or `--app-start <app id in base64>`, as the user.
pub fn run_helper(args: &[String]) -> ResultType<()> {
    let (Some(command), Some(arg)) = (args.first(), args.get(1)) else {
        bail!("Invalid arguments");
    };
    unsafe {
        CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok()?;
        if command == "--app-start" {
            start(&String::from_utf8(crate::decode64(arg)?)?)
        } else {
            write_list(arg)
        }
    }
}

unsafe fn start(app_id: &str) -> ResultType<()> {
    let name = HSTRING::from(format!(r"shell:AppsFolder\{app_id}"));
    // Without this, Explorer opens some other folder for an unknown name.
    let _: IShellItem = SHCreateItemFromParsingName(&name, None)?;
    ShellExecuteExW(&mut SHELLEXECUTEINFOW {
        cbSize: mem::size_of::<SHELLEXECUTEINFOW>() as u32,
        fMask: SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI,
        lpFile: PCWSTR(name.as_ptr()),
        nShow: SW_SHOWNORMAL.0,
        ..Default::default()
    })?;
    Ok(())
}

unsafe fn write_list(name: &str) -> ResultType<()> {
    let share = Share::create(name)?;
    let (apps, items) = apps()?;
    let own_exe = std::env::current_exe()?;
    let mut targets = merge(windows(), apps, &own_exe);
    let bytes = |targets: &Vec<AppWindowTarget>| {
        AppWindowTargets {
            targets: targets.clone(),
            ..Default::default()
        }
        .write_to_bytes()
    };
    share.write(0, &bytes(&targets)?)?;
    let mut total = 0;
    let mut icons = HashMap::new();
    for target in targets.iter_mut() {
        let key = (target.app_id.clone(), target.path.clone());
        let png: &Vec<u8> = icons.entry(key).or_insert_with(|| {
            let item = match items.get(&target.app_id) {
                Some(item) => Ok(item.clone()),
                None => SHCreateItemFromParsingName(&HSTRING::from(&target.path), None),
            };
            item.map_err(Into::into)
                .and_then(|item: IShellItem| icon(&item))
                .unwrap_or_default()
        });
        total += png.len();
        if total > PART_SIZE / 2 {
            break;
        }
        target.icon = png.clone().into();
    }
    share.write(1, &bytes(&targets)?)?;
    let started = Instant::now();
    while share.header().opened.load(Ordering::Acquire) == 0
        && started.elapsed() < Duration::from_secs(5)
    {
        std::thread::sleep(Duration::from_millis(20));
    }
    Ok(())
}

struct App {
    name: String,
    id: String,
    // Empty when the program alone is not the app: a store app, or a shortcut
    // that tells a browser which site to show.
    path: String,
}

struct OpenWindow {
    window: i64,
    title: String,
    name: String,
    app_id: String,
    path: String,
}

fn merge(windows: Vec<OpenWindow>, mut apps: Vec<App>, own_exe: &Path) -> Vec<AppWindowTarget> {
    let same = |a: &str, b: &str| !a.is_empty() && a.to_lowercase() == b.to_lowercase();
    let own = |path: &str| same(path, &own_exe.to_string_lossy());
    let mut open = HashSet::new();
    let mut targets = Vec::new();
    for w in windows.into_iter().filter(|w| !own(&w.path)) {
        let app = apps
            .iter()
            .find(|a| same(&a.id, &w.app_id))
            .or_else(|| apps.iter().find(|a| same(&a.path, &w.path)));
        let (name, app_id, path) = match app {
            Some(app) => (app.name.clone(), app.id.clone(), app.path.clone()),
            None => (w.name, String::new(), w.path),
        };
        open.insert(app_id.clone());
        targets.push(AppWindowTarget {
            name,
            app_id,
            path,
            window: w.window,
            title: w.title,
            ..Default::default()
        });
    }
    apps.sort_by_key(|a| a.name.to_lowercase());
    for app in apps {
        if !own(&app.path) && !open.contains(&app.id) {
            targets.push(AppWindowTarget {
                name: app.name,
                app_id: app.id,
                path: app.path,
                ..Default::default()
            });
        }
    }
    targets.truncate(MAX_TARGETS);
    targets
}

// What the folder of all apps has besides programs: web pages, manuals and
// uninstallers.
fn is_program(name: &str, id: &str, path: &str) -> bool {
    let (name, path) = (name.to_lowercase(), path.to_lowercase());
    let file = path.rsplit('\\').next().unwrap_or_default();
    (path.is_empty() || path.ends_with(".exe"))
        && !id.contains("://")
        && !name.contains("uninstall")
        && !name.contains("卸载")
        && !file.starts_with("unins")
}

unsafe fn apps() -> ResultType<(Vec<App>, HashMap<String, IShellItem>)> {
    let folder: IShellItem = SHGetKnownFolderItem(&FOLDERID_AppsFolder, KF_FLAG_DEFAULT, None)?;
    let list: IEnumShellItems = folder.BindToHandler(None, &BHID_EnumItems)?;
    let (mut apps, mut items) = (Vec::new(), HashMap::new());
    loop {
        let mut next = [None];
        if list.Next(&mut next, None).is_err() {
            break;
        }
        let [Some(item)] = next else {
            break;
        };
        let name = display_name(&item, SIGDN_NORMALDISPLAY);
        let id = display_name(&item, SIGDN_PARENTRELATIVEPARSING);
        let path = property(&item, &PKEY_Link_TargetParsingPath);
        if name.is_empty() || id.is_empty() || !is_program(&name, &id, &path) {
            continue;
        }
        let alone = property(&item, &PKEY_Link_Arguments).is_empty();
        apps.push(App {
            name,
            id: id.clone(),
            path: if alone { path } else { String::new() },
        });
        items.insert(id, item);
    }
    Ok((apps, items))
}

fn windows() -> Vec<OpenWindow> {
    win_window_pull::list(&[])
        .into_iter()
        .filter_map(|w| {
            let path = window_exe(w.id)?;
            Some(OpenWindow {
                window: w.id,
                title: w.title,
                name: program_name(&path),
                app_id: window_app_id(w.id),
                path,
            })
        })
        .collect()
}

fn program_name(exe: &str) -> String {
    let description = unsafe {
        SHCreateItemFromParsingName::<_, _, IShellItem>(&HSTRING::from(exe), None)
            .map(|item| property(&item, &PKEY_FileDescription))
            .unwrap_or_default()
    };
    if description.trim().is_empty() {
        let stem = Path::new(exe).file_stem();
        stem.map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default()
    } else {
        description
    }
}

/// The app a window belongs to, by its name in the folder of all apps, empty
/// if the window does not tell.
pub fn window_app_id(window: i64) -> String {
    let hwnd = HWND(window as isize as _);
    unsafe {
        let init = CoInitializeEx(None, COINIT_MULTITHREADED);
        let id = SHGetPropertyStoreForWindow::<IPropertyStore>(hwnd)
            .and_then(|store| store.GetValue(&PKEY_AppUserModel_ID))
            .and_then(|value| BSTR::try_from(&value))
            .map(|id| id.to_string())
            .unwrap_or_default();
        if init.is_ok() {
            CoUninitialize();
        }
        if !id.is_empty() {
            return id;
        }
        let mut pid = 0;
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
        let Ok(process) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) else {
            return String::new();
        };
        let mut buf = [0u16; 256];
        let mut len = buf.len() as u32;
        let res = GetApplicationUserModelId(process, &mut len, Some(PWSTR(buf.as_mut_ptr())));
        let _ = CloseHandle(process);
        if res != ERROR_SUCCESS {
            return String::new();
        }
        String::from_utf16_lossy(&buf[..(len as usize).saturating_sub(1).min(buf.len())])
    }
}

unsafe fn take(text: windows::core::Result<PWSTR>) -> String {
    let Ok(text) = text else {
        return String::new();
    };
    let string = text.to_string().unwrap_or_default();
    CoTaskMemFree(Some(text.0 as _));
    string
}

unsafe fn display_name(item: &IShellItem, kind: SIGDN) -> String {
    take(item.GetDisplayName(kind))
}

unsafe fn property(item: &IShellItem, key: &PROPERTYKEY) -> String {
    match item.cast::<IShellItem2>() {
        Ok(item) => take(item.GetString(key)),
        Err(_) => String::new(),
    }
}

// The icon as a PNG.
unsafe fn icon(item: &IShellItem) -> ResultType<Vec<u8>> {
    let size = SIZE {
        cx: ICON_SIZE,
        cy: ICON_SIZE,
    };
    let bitmap = item
        .cast::<IShellItemImageFactory>()?
        .GetImage(size, SIIGBF_ICONONLY)?;
    let pixels = pixels(bitmap);
    let _ = DeleteObject(bitmap.into());
    let (width, height, rgba) = pixels?;
    let mut png = Vec::new();
    let mut encoder = repng::Options::smallest(width, height).build(&mut png)?;
    encoder.write(&rgba)?;
    encoder.finish()?;
    Ok(png)
}

unsafe fn pixels(bitmap: HBITMAP) -> ResultType<(u32, u32, Vec<u8>)> {
    let mut size = BITMAP::default();
    GetObjectW(
        bitmap.into(),
        mem::size_of::<BITMAP>() as i32,
        Some(&mut size as *mut BITMAP as _),
    );
    let (width, height) = (size.bmWidth, size.bmHeight.abs());
    if width <= 0 || height <= 0 || width > 256 || height > 256 {
        bail!("The icon is {}x{}", width, height);
    }
    let mut info = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: width,
            biHeight: -height,
            biPlanes: 1,
            biBitCount: 32,
            ..Default::default()
        },
        ..Default::default()
    };
    let mut data = vec![0u8; (width * height * 4) as usize];
    let dc = GetDC(None);
    let lines = GetDIBits(
        dc,
        bitmap,
        0,
        height as u32,
        Some(data.as_mut_ptr() as _),
        &mut info,
        DIB_RGB_COLORS,
    );
    ReleaseDC(None, dc);
    if lines != height {
        bail!("Failed to read the icon");
    }
    let has_alpha = data.chunks_exact(4).any(|p| p[3] != 0);
    for p in data.chunks_exact_mut(4) {
        p.swap(0, 2);
        if !has_alpha {
            p[3] = 255;
        } else if p[3] != 0 {
            // The shell gives colors that are multiplied by alpha.
            let alpha = p[3] as u32;
            for c in &mut p[..3] {
                *c = (*c as u32 * 255 / alpha).min(255) as u8;
            }
        }
    }
    Ok((width as u32, height as u32, data))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn open_windows_come_first_and_other_programs_once() {
        let window = |window, app_id: &str, path: &str| OpenWindow {
            window,
            title: String::new(),
            name: "by itself".to_owned(),
            app_id: app_id.to_owned(),
            path: path.to_owned(),
        };
        let app = |name: &str, id: &str, path: &str| App {
            name: name.to_owned(),
            id: id.to_owned(),
            path: path.to_owned(),
        };
        let targets = merge(
            vec![
                window(1, "", r"C:\WeChat\WeChat.exe"),
                window(2, "Notes!App", ""),
                window(3, "", r"C:\RustDesk\rustdesk.exe"),
                window(4, "", r"C:\tool.exe"),
                window(5, "", r"C:\WeChat\WeChat.exe"),
            ],
            vec![
                app("Zip", "zip", r"C:\zip.exe"),
                app("微信", "wechat", r"c:\wechat\wechat.exe"),
                app("Notes", "Notes!App", ""),
                app("Mail", "Mail!App", ""),
                app("RustDesk", "rustdesk", r"C:\RustDesk\rustdesk.exe"),
            ],
            Path::new(r"C:\RustDesk\rustdesk.exe"),
        );
        let got: Vec<_> = targets
            .iter()
            .map(|t| (t.window, t.name.as_str()))
            .collect();
        assert_eq!(
            got,
            [
                (1, "微信"),
                (2, "Notes"),
                (4, "by itself"),
                (5, "微信"),
                (0, "Mail"),
                (0, "Zip")
            ]
        );
    }

    #[test]
    fn explorer_has_a_name_and_an_icon_that_is_partly_clear() {
        let windir = std::env::var("windir").unwrap_or_else(|_| r"C:\Windows".to_owned());
        let exe = format!(r"{}\explorer.exe", windir);
        let png = unsafe {
            CoInitializeEx(None, COINIT_APARTMENTTHREADED).unwrap();
            assert_ne!(program_name(&exe), "explorer");
            icon(&SHCreateItemFromParsingName(&HSTRING::from(&exe), None).unwrap()).unwrap()
        };
        let image = image::load_from_memory(&png).unwrap().to_rgba8();
        assert_eq!(image.dimensions(), (48, 48));
        assert!(image.pixels().any(|p| p[3] == 0));
        assert!(image.pixels().any(|p| p[3] == 255));
    }
}
