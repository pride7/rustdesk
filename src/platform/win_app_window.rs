//! Not in upstream RustDesk. The host side of app windows, see
//! `AppWindowLogin` in the protocol: which programs there are, starting one,
//! and placing its window. `win_app_capture` captures it.

use super::{
    win_app_capture::{frame_bounds, is_app_window, process_exe, Frames},
    win_window_pull,
};
use base::message_proto::{AppWindowSize, AppWindowTarget};
use hbb_common::{bail, log, ResultType};
use std::{
    collections::HashSet,
    mem,
    os::windows::ffi::OsStrExt,
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};
use windows::{
    core::{Interface, PCWSTR},
    Win32::{
        Foundation::{HWND, POINT, RECT},
        Graphics::Gdi::{
            GetMonitorInfoW, MonitorFromWindow, MONITORINFO, MONITOR_DEFAULTTONEAREST,
        },
        System::Com::{
            CoCreateInstance, CoInitializeEx, CoUninitialize, IPersistFile, CLSCTX_INPROC_SERVER,
            COINIT_MULTITHREADED, STGM_READ,
        },
        UI::{
            HiDpi::GetDpiForWindow,
            Shell::{IShellLinkW, ShellLink},
            WindowsAndMessaging::{
                GetAncestor, GetForegroundWindow, GetWindowLongPtrW, GetWindowPlacement,
                GetWindowRect, GetWindowTextW, GetWindowThreadProcessId, IsIconic, IsWindow,
                IsWindowVisible, IsZoomed, SetForegroundWindow, SetWindowPlacement, SetWindowPos,
                ShowWindowAsync, WindowFromPoint, GA_ROOT, GA_ROOTOWNER, GWL_STYLE,
                SWP_ASYNCWINDOWPOS, SWP_NOACTIVATE, SWP_NOZORDER, SW_RESTORE, SW_SHOWMAXIMIZED,
                SW_SHOWMINNOACTIVE, SW_SHOWNOACTIVATE, WINDOWPLACEMENT, WS_MAXIMIZEBOX,
                WS_THICKFRAME,
            },
        },
    },
};

const LAUNCH_TIMEOUT: Duration = Duration::from_secs(30);
// After this long, a new window in front counts as the program's, whatever
// program it is of: a shortcut may start another one.
const ANY_WINDOW_AFTER: Duration = Duration::from_secs(4);
const POLL: Duration = Duration::from_millis(200);
const MAX_APPS: usize = 400;

fn handle(window: i64) -> HWND {
    HWND(window as isize as _)
}

/// The programs a controller can open: those with a window open, top first,
/// then those in the Start menu, by name.
pub fn list() -> Vec<AppWindowTarget> {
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
) -> Vec<AppWindowTarget> {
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
        apps.push(AppWindowTarget {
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
        apps.push(AppWindowTarget {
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

fn window_exe(window: i64) -> Option<String> {
    let mut pid = 0u32;
    unsafe { GetWindowThreadProcessId(handle(window), Some(&mut pid)) };
    if pid == 0 {
        return None;
    }
    process_exe(pid)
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

// How well a window's program fits the one looked for, best first. Programs
// such as Discord are started by another program in a folder above their own,
// and Notepad's shortcut names a program that starts another of its name.
fn fit(wanted: &str, exe: &str) -> Option<u32> {
    let (wanted, exe) = (wanted.to_lowercase(), exe.to_lowercase());
    if wanted.is_empty() {
        return None;
    }
    if wanted == exe {
        return Some(0);
    }
    let (wanted, exe) = (Path::new(&wanted), Path::new(&exe));
    if wanted.file_name() == exe.file_name() {
        return Some(1);
    }
    let folder = wanted.parent()?;
    let windows = std::env::var("windir")
        .unwrap_or_else(|_| r"C:\Windows".to_owned())
        .to_lowercase();
    // The drive, its root and two folders, so not all of Program Files.
    (folder.components().count() >= 4 && !folder.starts_with(windows) && exe.starts_with(folder))
        .then_some(2)
}

/// An open window of the program, the topmost of those that fit best.
pub fn find(target: &AppWindowTarget) -> Option<i64> {
    win_window_pull::list(&[])
        .into_iter()
        .filter_map(|w| Some((fit(&target.path, &window_exe(w.id)?)?, w.id)))
        .min_by_key(|(fit, _)| *fit)
        .map(|(_, id)| id)
}

/// Finds a window of the program or starts it. The second value tells whether
/// it was started. Takes up to half a minute, `cancelled` ends it early.
pub fn open(target: &AppWindowTarget, cancelled: impl Fn() -> bool) -> ResultType<(i64, bool)> {
    if target.window != 0 && is_open(target.window) {
        return Ok((target.window, false));
    }
    if let Some(window) = find(target) {
        return Ok((window, false));
    }
    let before: HashSet<i64> = win_window_pull::list(&[]).iter().map(|w| w.id).collect();
    launch(target)?;
    let started = Instant::now();
    while started.elapsed() < LAUNCH_TIMEOUT {
        std::thread::sleep(POLL);
        if cancelled() {
            bail!("The controller left");
        }
        if let Some(window) = find(target) {
            return Ok((window, true));
        }
        if started.elapsed() > ANY_WINDOW_AFTER {
            let front = unsafe { GetForegroundWindow() }.0 as i64;
            let own_exe = std::env::current_exe().unwrap_or_default();
            if !before.contains(&front)
                && win_window_pull::list(&[]).iter().any(|w| w.id == front)
                && window_exe(front).map_or(false, |exe| Path::new(&exe) != own_exe)
            {
                return Ok((front, true));
            }
        }
    }
    bail!("The program shows no window");
}

// Starts the program as the user logged in. Explorer opens the shortcut, so
// the program gets the arguments and the folder the shortcut gives it.
fn launch(target: &AppWindowTarget) -> ResultType<()> {
    let is = |path: &str, ext: &str| {
        path.to_lowercase().ends_with(ext) && !path.contains('"') && Path::new(path).is_file()
    };
    if is(&target.shortcut, ".lnk") {
        let windir = std::env::var("windir").unwrap_or_else(|_| r"C:\Windows".to_owned());
        let explorer = format!(r"{}\explorer.exe", windir);
        let shortcut = if super::is_root() {
            format!("\"{}\"", target.shortcut)
        } else {
            target.shortcut.clone()
        };
        super::run_exe_in_cur_session(&explorer, vec![&shortcut], true)?;
    } else if is(&target.path, ".exe") {
        super::run_exe_in_cur_session(&target.path, vec![], true)?;
    } else {
        bail!("The program is not installed");
    }
    Ok(())
}

/// Open and visible, maybe minimized. A program that closes to the tray hides
/// its window instead of closing it.
pub fn is_open(window: i64) -> bool {
    unsafe {
        IsWindow(Some(handle(window))).as_bool() && IsWindowVisible(handle(window)).as_bool()
    }
}

pub fn title(window: i64) -> String {
    let mut buf = [0u16; 256];
    let len = unsafe { GetWindowTextW(handle(window), &mut buf) };
    String::from_utf16_lossy(&buf[..len.max(0) as usize])
}

/// Where a window was before the controller moved it.
pub struct Placement(WINDOWPLACEMENT);

impl Placement {
    pub fn of(window: i64) -> Option<Self> {
        let mut placement = WINDOWPLACEMENT {
            length: mem::size_of::<WINDOWPLACEMENT>() as u32,
            ..Default::default()
        };
        unsafe {
            GetWindowPlacement(handle(window), &mut placement).ok()?;
            placement.showCmd = if IsIconic(handle(window)).as_bool() {
                SW_SHOWMINNOACTIVE
            } else if IsZoomed(handle(window)).as_bool() {
                SW_SHOWMAXIMIZED
            } else {
                SW_SHOWNOACTIVATE
            }
            .0 as u32;
        }
        Some(Self(placement))
    }

    pub fn restore(&self, window: i64) {
        if is_open(window) {
            if let Err(e) = unsafe { SetWindowPlacement(handle(window), &self.0) } {
                log::warn!("Failed to put the window back: {}", e);
            }
        }
    }
}

pub fn is_minimized(window: i64) -> bool {
    unsafe { IsIconic(handle(window)).as_bool() }
}

pub fn unminimize(window: i64) {
    unsafe {
        let _ = ShowWindowAsync(handle(window), SW_SHOWNOACTIVATE);
    }
}

/// Gives the window the controller's size, no larger than the screen it is on
/// leaves room for, and moves all of it onto the screen: what is outside
/// cannot be clicked.
pub fn resize(window: i64, size: &AppWindowSize) {
    let hwnd = handle(window);
    unsafe {
        let resizable = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32
            & (WS_THICKFRAME.0 | WS_MAXIMIZEBOX.0)
            != 0;
        let mut monitor = MONITORINFO {
            cbSize: mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        if !GetMonitorInfoW(
            MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
            &mut monitor,
        )
        .as_bool()
        {
            return;
        }
        if resizable && IsZoomed(hwnd).as_bool() {
            let _ = ShowWindowAsync(hwnd, SW_RESTORE);
            let started = Instant::now();
            while IsZoomed(hwnd).as_bool() && started.elapsed() < Duration::from_secs(1) {
                std::thread::sleep(Duration::from_millis(20));
            }
        }
        let bounds = frame_bounds(hwnd);
        let mut outer = RECT::default();
        if GetWindowRect(hwnd, &mut outer).is_err() {
            return;
        }
        let (w, h) = if resizable {
            fit_size(size, GetDpiForWindow(hwnd), &monitor.rcWork)
        } else {
            (bounds.right - bounds.left, bounds.bottom - bounds.top)
        };
        let work = monitor.rcWork;
        let x = bounds.left.min(work.right - w).max(work.left);
        let y = bounds.top.min(work.bottom - h).max(work.top);
        if let Err(e) = SetWindowPos(
            hwnd,
            None,
            x - (bounds.left - outer.left),
            y - (bounds.top - outer.top),
            w + (bounds.left - outer.left) + (outer.right - bounds.right),
            h + (bounds.top - outer.top) + (outer.bottom - bounds.bottom),
            SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS,
        ) {
            log::warn!("Failed to resize the window: {}", e);
        }
    }
}

// Pixels for a size at 100%, both sides made smaller alike when it does not
// fit, so that the controller can still fill its window with it.
fn fit_size(size: &AppWindowSize, dpi: u32, work: &RECT) -> (i32, i32) {
    let scale = if dpi == 0 { 1. } else { dpi as f64 / 96. };
    let w = size.width.clamp(200, 16384) as f64 * scale;
    let h = size.height.clamp(150, 16384) as f64 * scale;
    let less = ((work.right - work.left) as f64 / w)
        .min((work.bottom - work.top) as f64 / h)
        .min(1.);
    ((w * less).round() as i32, (h * less).round() as i32)
}

pub fn bring_to_front(window: i64) {
    unsafe {
        if IsIconic(handle(window)).as_bool() {
            let _ = ShowWindowAsync(handle(window), SW_RESTORE);
        }
        let _ = SetForegroundWindow(handle(window));
    }
}

/// The window a connection shows, for its mouse and keyboard.
pub struct Shown {
    pub window: i64,
    pub frames: Arc<Frames>,
    // The offset where a button went down, kept until it goes up, so that a
    // list in a menu can be dragged out of the menu.
    held: Option<(i32, i32)>,
    last: (i32, i32),
}

impl Shown {
    pub fn new(window: i64, frames: Arc<Frames>) -> Self {
        Self {
            window,
            frames,
            held: None,
            last: (0, 0),
        }
    }

    /// The point of the screen for a point of the picture.
    pub fn move_to(&mut self, x: i32, y: i32) -> (i32, i32) {
        let (dx, dy) = self.held.unwrap_or_else(|| self.frames.offset_at(x, y));
        self.last = (x, y);
        (x + dx, y + dy)
    }

    pub fn press(&mut self) -> bool {
        self.held = Some(self.frames.offset_at(self.last.0, self.last.1));
        self.is_reachable()
    }

    /// Before a click or the wheel. Brings the window to the front if it has
    /// to; false when something the controller does not see stays over it.
    pub fn is_reachable(&self) -> bool {
        let (dx, dy) = self
            .held
            .unwrap_or_else(|| self.frames.offset_at(self.last.0, self.last.1));
        let point = POINT {
            x: self.last.0 + dx,
            y: self.last.1 + dy,
        };
        if self.owns(unsafe { WindowFromPoint(point) }) {
            return true;
        }
        bring_to_front(self.window);
        let started = Instant::now();
        while started.elapsed() < Duration::from_millis(150) {
            if self.owns(unsafe { WindowFromPoint(point) }) {
                return true;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        false
    }

    pub fn release(&mut self) {
        self.held = None;
    }

    /// Before a key.
    pub fn focus(&self) {
        let front = unsafe { GetForegroundWindow() };
        if !self.owns(front) {
            bring_to_front(self.window);
        }
    }

    fn owns(&self, window: HWND) -> bool {
        if window.is_invalid() {
            return false;
        }
        let own = handle(self.window);
        unsafe {
            let root = GetAncestor(window, GA_ROOT);
            if root == own
                || GetAncestor(window, GA_ROOTOWNER) == own
                || self.frames.has_popup(root.0 as isize as i32)
            {
                return true;
            }
            // A menu that opened after the last picture.
            let (mut a, mut b) = (0, 0);
            GetWindowThreadProcessId(root, Some(&mut a));
            GetWindowThreadProcessId(own, Some(&mut b));
            a == b && !is_app_window(root)
        }
    }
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

    #[test]
    fn a_window_is_found_for_a_program_that_is_started_by_another() {
        let discord = r"C:\Users\a\AppData\Local\Discord\Update.exe";
        let exe = r"C:\Users\a\AppData\Local\Discord\app-1.0\Discord.exe";
        assert_eq!(fit(discord, exe), Some(2));
        assert_eq!(
            fit(r"C:\Windows\System32\notepad.exe", r"C:\Program Files\WindowsApps\N\Notepad.exe"),
            Some(1)
        );
        // Not every program next to one in a folder of Windows.
        assert_eq!(fit(r"C:\Windows\explorer.exe", r"C:\Windows\System32\cmd.exe"), None);
    }

    #[test]
    fn the_size_follows_the_scale_and_stays_on_the_screen() {
        let work = RECT {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1040,
        };
        let size = |width, height| AppWindowSize {
            width,
            height,
            ..Default::default()
        };
        assert_eq!(fit_size(&size(800, 600), 144, &work), (1200, 900));
        // Twice too high: both sides are halved.
        assert_eq!(fit_size(&size(1000, 2080), 96, &work), (500, 1040));
    }
}
