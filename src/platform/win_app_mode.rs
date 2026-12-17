//! Not in upstream RustDesk. App mode: shows one program of this peer alone on
//! a virtual display of its own, so that a controller's window holds just that
//! program.

use super::win_window_pull;
use base::message_proto::{DisplayInfo, PeerApp};
use hbb_common::{bail, log, ResultType};
use std::{
    collections::HashSet,
    os::windows::ffi::OsStrExt,
    path::{Path, PathBuf},
    sync::Mutex,
    time::{Duration, Instant},
};
use windows::{
    core::{Interface, PCWSTR, PWSTR},
    Win32::{
        Foundation::{CloseHandle, HWND},
        System::{
            Com::{
                CoCreateInstance, CoInitializeEx, CoUninitialize, IPersistFile,
                CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, STGM_READ,
            },
            Threading::{
                OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32,
                PROCESS_QUERY_LIMITED_INFORMATION,
            },
        },
        UI::{
            Shell::{IShellLinkW, ShellLink},
            WindowsAndMessaging::{
                GetWindowThreadProcessId, SetForegroundWindow, ShowWindow, SW_MAXIMIZE,
            },
        },
    },
};

const WINDOW_TIMEOUT: Duration = Duration::from_secs(30);
const DISPLAY_TIMEOUT: Duration = Duration::from_secs(10);
const POLL: Duration = Duration::from_millis(300);
const MAX_APPS: usize = 400;

// The virtual display this peer plugged in for app mode. It goes away with
// the other virtual displays when the last session ends.
static APP_DISPLAY: Mutex<Option<String>> = Mutex::new(None);

/// The programs a controller can open: those with a window open, top first,
/// then those in the Start menu, by name.
pub fn list() -> Vec<PeerApp> {
    let windows = win_window_pull::list(&[])
        .into_iter()
        .filter_map(|w| Some((w.id, window_exe(w.id)?, w.title)))
        .collect();
    let own_exe = std::env::current_exe().unwrap_or_default();
    merge(windows, shortcuts(), &own_exe)
}

// `windows` are (id, program, title); `shortcuts` (name, program, shortcut).
fn merge(
    windows: Vec<(i64, String, String)>,
    shortcuts: Vec<(String, String, String)>,
    own_exe: &Path,
) -> Vec<PeerApp> {
    let key = |path: &str| path.to_lowercase();
    let own = key(&own_exe.to_string_lossy());
    let mut shortcuts: Vec<_> = shortcuts
        .into_iter()
        .filter(|(name, path, _)| !is_uninstaller(name, path))
        .collect();
    shortcuts.sort_by_key(|(name, _, _)| name.to_lowercase());
    let mut seen = HashSet::new();
    let mut apps = Vec::new();
    for (id, path, title) in windows {
        if key(&path) == own || !seen.insert(key(&path)) {
            continue;
        }
        let shortcut = shortcuts.iter().find(|(_, p, _)| key(p) == key(&path));
        let name = shortcut.map(|(name, _, _)| name.clone()).unwrap_or_else(|| {
            Path::new(&path)
                .file_stem()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_default()
        });
        apps.push(PeerApp {
            name,
            shortcut: shortcut.map(|(_, _, s)| s.clone()).unwrap_or_default(),
            path,
            window: id,
            title,
            ..Default::default()
        });
    }
    for (name, path, shortcut) in shortcuts {
        if key(&path) == own || !seen.insert(key(&path)) {
            continue;
        }
        apps.push(PeerApp {
            name,
            path,
            shortcut,
            ..Default::default()
        });
    }
    apps.truncate(MAX_APPS);
    apps
}

fn is_uninstaller(name: &str, path: &str) -> bool {
    let name = name.to_lowercase();
    let file = Path::new(path)
        .file_name()
        .map(|f| f.to_string_lossy().to_lowercase())
        .unwrap_or_default();
    name.contains("uninstall") || name.contains("卸载") || file.starts_with("unins")
}

fn window_exe(id: i64) -> Option<String> {
    unsafe {
        let mut pid = 0u32;
        GetWindowThreadProcessId(HWND(id as isize as _), Some(&mut pid));
        if pid == 0 {
            return None;
        }
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let mut buf = [0u16; 1024];
        let mut len = buf.len() as u32;
        let res = QueryFullProcessImageNameW(
            process,
            PROCESS_NAME_WIN32,
            PWSTR(buf.as_mut_ptr()),
            &mut len,
        );
        let _ = CloseHandle(process);
        res.ok()?;
        Some(String::from_utf16_lossy(&buf[..len as usize]))
    }
}

// (name, program, shortcut) of the programs in the Start menu of all users and
// of the user logged in.
fn shortcuts() -> Vec<(String, String, String)> {
    let mut dirs = Vec::new();
    if let Ok(dir) = std::env::var("ProgramData") {
        dirs.push(PathBuf::from(dir).join(r"Microsoft\Windows\Start Menu\Programs"));
    }
    if let Some(home) = super::get_active_user_home() {
        dirs.push(home.join(r"AppData\Roaming\Microsoft\Windows\Start Menu\Programs"));
    }
    let mut links = Vec::new();
    for dir in dirs {
        collect_links(&dir, 0, &mut links);
    }
    // A thread of its own, so COM is set up the way this code needs it.
    std::thread::spawn(move || resolve_links(&links))
        .join()
        .unwrap_or_default()
}

fn collect_links(dir: &Path, depth: u32, out: &mut Vec<PathBuf>) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            if depth < 3 {
                collect_links(&path, depth + 1, out);
            }
        } else if path
            .extension()
            .map_or(false, |e| e.eq_ignore_ascii_case("lnk"))
        {
            out.push(path);
        }
    }
}

fn resolve_links(links: &[PathBuf]) -> Vec<(String, String, String)> {
    let mut out = Vec::new();
    unsafe {
        let init = CoInitializeEx(None, COINIT_MULTITHREADED);
        if let Err(e) = resolve_links_com(links, &mut out) {
            log::warn!("Failed to read the Start menu: {}", e);
        }
        if init.is_ok() {
            CoUninitialize();
        }
    }
    out
}

unsafe fn resolve_links_com(
    links: &[PathBuf],
    out: &mut Vec<(String, String, String)>,
) -> windows::core::Result<()> {
    let link: IShellLinkW = CoCreateInstance(&ShellLink, None, CLSCTX_INPROC_SERVER)?;
    let file: IPersistFile = link.cast()?;
    for path in links {
        let wide: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
        if file.Load(PCWSTR(wide.as_ptr()), STGM_READ).is_err() {
            continue;
        }
        let mut buf = [0u16; 1024];
        if link.GetPath(&mut buf, std::ptr::null_mut(), 0).is_err() {
            continue;
        }
        let len = buf.iter().position(|&c| c == 0).unwrap_or(buf.len());
        let target = String::from_utf16_lossy(&buf[..len]);
        if !target.to_lowercase().ends_with(".exe") || !Path::new(&target).is_file() {
            continue;
        }
        let name = path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default();
        out.push((name, target, path.to_string_lossy().into_owned()));
    }
    Ok(())
}

/// Shows `app` maximized on the app display, starting the program and
/// plugging the display in when needed. `displays` gives the displays as the
/// controller numbers them. Returns the display's index, the window and its
/// title.
pub fn open(
    app: &PeerApp,
    displays: impl Fn() -> Vec<DisplayInfo>,
) -> ResultType<(i32, i64, String)> {
    let mut window = if app.window != 0 && window_exe(app.window).is_some() {
        Some(app.window)
    } else {
        find_window(&app.path)
    };
    if window.is_none() {
        launch(app)?;
        let deadline = Instant::now() + WINDOW_TIMEOUT;
        while window.is_none() && Instant::now() < deadline {
            std::thread::sleep(POLL);
            window = find_window(&app.path);
        }
    }
    let Some(window) = window else {
        bail!("No window of {} showed up", app.name);
    };
    let index = app_display(&displays)?;
    let Some(display) = displays().get(index).cloned() else {
        bail!("The app display is gone");
    };
    if !win_window_pull::move_to_display(window, &display) {
        bail!("Failed to move the window of {}", app.name);
    }
    unsafe {
        let hwnd = HWND(window as isize as _);
        let _ = ShowWindow(hwnd, SW_MAXIMIZE);
        let _ = SetForegroundWindow(hwnd);
    }
    let title = win_window_pull::list(&[])
        .into_iter()
        .find(|w| w.id == window)
        .map(|w| w.title)
        .unwrap_or_default();
    Ok((index as i32, window, title))
}

fn find_window(path: &str) -> Option<i64> {
    let path = path.to_lowercase();
    win_window_pull::list(&[])
        .into_iter()
        .find(|w| window_exe(w.id).map_or(false, |p| p.to_lowercase() == path))
        .map(|w| w.id)
}

// Starts the program as the user logged in. Explorer opens the shortcut, so
// the program gets the arguments and the folder the shortcut gives it.
fn launch(app: &PeerApp) -> ResultType<()> {
    if !app.shortcut.is_empty() && Path::new(&app.shortcut).is_file() {
        let windir = std::env::var("windir").unwrap_or_else(|_| r"C:\Windows".to_owned());
        let explorer = format!(r"{}\explorer.exe", windir);
        super::run_exe_in_cur_session(&explorer, vec![&format!("\"{}\"", app.shortcut)], true)?;
    } else if Path::new(&app.path).is_file() {
        super::run_exe_in_cur_session(&app.path, vec![], true)?;
    } else {
        bail!("{} is not installed", app.name);
    }
    Ok(())
}

fn app_display(displays: &impl Fn() -> Vec<DisplayInfo>) -> ResultType<usize> {
    use crate::virtual_display_manager::{amyuni_idd, rustdesk_idd};
    let current = displays();
    if let Some(name) = APP_DISPLAY.lock().unwrap().clone() {
        if let Some(i) = current.iter().position(|d| d.name == name) {
            if amyuni_idd::is_my_display(&name) || rustdesk_idd::is_virtual_display(&name) {
                return Ok(i);
            }
        }
    }
    if !crate::virtual_display_manager::is_virtual_display_supported() {
        bail!("Virtual displays are not supported on this computer");
    }
    let before: Vec<String> = current.into_iter().map(|d| d.name).collect();
    crate::virtual_display_manager::plug_in_peer_request(vec![Vec::new()])?;
    let deadline = Instant::now() + DISPLAY_TIMEOUT;
    while Instant::now() < deadline {
        std::thread::sleep(POLL);
        let now = displays();
        if let Some(i) = now.iter().position(|d| !before.contains(&d.name)) {
            *APP_DISPLAY.lock().unwrap() = Some(now[i].name.clone());
            return Ok(i);
        }
    }
    bail!("The virtual display did not show up");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn open_programs_come_first_and_each_program_once() {
        let windows = vec![
            (7, r"C:\WeChat\WeChat.exe".to_owned(), "微信".to_owned()),
            (8, r"C:\RustDesk\rustdesk.exe".to_owned(), "RustDesk".to_owned()),
        ];
        let shortcut = |name: &str, path: &str| {
            (name.to_owned(), path.to_owned(), format!(r"C:\menu\{name}.lnk"))
        };
        let shortcuts = vec![
            shortcut("Notepad", r"C:\Windows\notepad.exe"),
            shortcut("微信", r"c:\wechat\wechat.exe"),
            shortcut("Uninstall WeChat", r"C:\WeChat\Uninstall.exe"),
            shortcut("Calculator", r"C:\Windows\calc.exe"),
        ];
        let apps = merge(windows, shortcuts, Path::new(r"C:\RustDesk\rustdesk.exe"));
        let names: Vec<_> = apps.iter().map(|a| a.name.as_str()).collect();
        assert_eq!(names, ["微信", "Calculator", "Notepad"]);
        assert_eq!(apps[0].window, 7);
        assert_eq!(apps[0].shortcut, r"C:\menu\微信.lnk");
        assert_eq!(apps[1].window, 0);
    }
}
