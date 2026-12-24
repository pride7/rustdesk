//! Not in upstream RustDesk. The host side of app windows, see
//! `AppWindowLogin` in the protocol: which programs there are, starting one,
//! and placing its window. `win_app_capture` captures it.

use super::{
    win_app_capture::{frame_bounds, is_app_window, process_exe, Frames},
    win_app_list::window_app_id,
    win_window_pull,
};
use base::message_proto::{AppWindowSize, AppWindowTarget};
use hbb_common::{bail, log, ResultType};
use std::{
    collections::HashSet,
    mem,
    path::Path,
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
                GetAncestor, GetForegroundWindow, GetWindow, GetWindowLongPtrW, GetWindowPlacement,
                GetWindowRect, GetWindowTextW, GetWindowThreadProcessId, IsIconic, IsWindow,
                IsWindowVisible, IsZoomed, SetForegroundWindow, SetWindowPlacement, SetWindowPos,
                ShowWindowAsync, WindowFromPoint, GA_ROOT, GA_ROOTOWNER, GWL_EXSTYLE, GWL_STYLE,
                GW_HWNDPREV, HWND_NOTOPMOST, HWND_TOPMOST, SWP_ASYNCWINDOWPOS, SWP_NOACTIVATE,
                SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER, SW_RESTORE, SW_SHOWMAXIMIZED,
                SW_SHOWMINNOACTIVE, SW_SHOWNOACTIVATE, WINDOWPLACEMENT, WS_EX_TOPMOST,
                WS_MAXIMIZEBOX, WS_THICKFRAME,
            },
        },
    },
};

const LAUNCH_TIMEOUT: Duration = Duration::from_secs(30);
// After this long, a new window in front counts as the program's, whatever
// program it is of: a shortcut may start another one.
const ANY_WINDOW_AFTER: Duration = Duration::from_secs(4);
const POLL: Duration = Duration::from_millis(200);

fn handle(window: i64) -> HWND {
    HWND(window as isize as _)
}

/// The program of a window, empty for a store app, whose window belongs to a
/// program they all share.
pub fn window_exe(window: i64) -> Option<String> {
    let mut pid = 0u32;
    unsafe { GetWindowThreadProcessId(handle(window), Some(&mut pid)) };
    if pid == 0 {
        return None;
    }
    let exe = process_exe(pid)?;
    if exe.to_lowercase().ends_with(r"\applicationframehost.exe") {
        return Some(String::new());
    }
    Some(exe)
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
        .filter_map(|w| {
            let own_id = !target.app_id.is_empty()
                && window_app_id(w.id).eq_ignore_ascii_case(&target.app_id);
            let fit = if own_id {
                0
            } else {
                1 + fit(&target.path, &window_exe(w.id)?)?
            };
            Some((fit, w.id))
        })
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

// Starts the program as the user logged in.
fn launch(target: &AppWindowTarget) -> ResultType<()> {
    if !target.app_id.is_empty() {
        let id = crate::encode64(&target.app_id);
        match super::run_as_user_and_wait(vec!["--app-start", &id], 10_000) {
            Ok(0) => return Ok(()),
            Ok(_) => {}
            // It still waits for the user's consent.
            Err(e) => {
                log::info!("Starting the program takes long: {}", e);
                return Ok(());
            }
        }
    }
    let path = &target.path;
    if !path.to_lowercase().ends_with(".exe") || path.contains('"') || !Path::new(path).is_file() {
        bail!("The program is not installed");
    }
    super::run_exe_in_cur_session(path, vec![], true)?;
    Ok(())
}

/// Open and visible, maybe minimized. A program that closes to the tray hides
/// its window instead of closing it.
pub fn is_open(window: i64) -> bool {
    unsafe { IsWindow(Some(handle(window))).as_bool() && IsWindowVisible(handle(window)).as_bool() }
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
        let resizable =
            GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & (WS_THICKFRAME.0 | WS_MAXIMIZEBOX.0) != 0;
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
            let _ = ShowWindowAsync(hwnd, SW_SHOWNOACTIVATE);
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
            hbb_common::throttled_log!(
                Duration::from_secs(5),
                warn,
                "Failed to resize the window: {}",
                e
            );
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

fn is_topmost(window: HWND) -> bool {
    unsafe { GetWindowLongPtrW(window, GWL_EXSTYLE) as u32 & WS_EX_TOPMOST.0 != 0 }
}

fn put_after(window: HWND, after: HWND) {
    let flags = SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS;
    unsafe {
        let _ = SetWindowPos(window, Some(after), 0, 0, 0, 0, flags);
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
    // What was made topmost, lowest first, and the window in front then.
    raised: Vec<isize>,
    raised_over: isize,
}

impl Shown {
    pub fn new(window: i64, frames: Arc<Frames>) -> Self {
        Self {
            window,
            frames,
            held: None,
            last: (0, 0),
            raised: Vec::new(),
            raised_over: 0,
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
    pub fn is_reachable(&mut self) -> bool {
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
        if self.comes_to(point) {
            return true;
        }
        // A popup that is always on top covers even the window in front.
        self.raise();
        self.comes_to(point)
    }

    fn comes_to(&self, point: POINT) -> bool {
        let started = Instant::now();
        while started.elapsed() < Duration::from_millis(150) {
            if self.owns(unsafe { WindowFromPoint(point) }) {
                return true;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        false
    }

    fn raise(&mut self) {
        let own = handle(self.window);
        // With what the program has over the window, in the same order.
        let mut windows = vec![own];
        let mut above = own;
        // Not endless if the order changes meanwhile.
        for _ in 0..1000 {
            above = match unsafe { GetWindow(above, GW_HWNDPREV) } {
                Ok(window) if !window.is_invalid() => window,
                _ => break,
            };
            if unsafe { IsWindowVisible(above) }.as_bool() && self.owns(above) {
                windows.push(above);
            }
        }
        for window in windows {
            if !is_topmost(window) {
                self.raised.push(window.0 as isize);
            }
            put_after(window, HWND_TOPMOST);
        }
        self.raised_over = unsafe { GetForegroundWindow() }.0 as isize;
    }

    /// Now and then. A window that comes to the front, such as one the program
    /// opens, must not stay under a raised one.
    pub fn lower_behind_front(&mut self) {
        if self.raised.is_empty() {
            return;
        }
        let front = unsafe { GetForegroundWindow() };
        if self.owns(front) {
            self.raised_over = 0;
        } else if !front.is_invalid() && front.0 as isize != self.raised_over {
            self.lower(if is_topmost(front) {
                HWND_NOTOPMOST
            } else {
                front
            });
        }
    }

    fn lower(&mut self, after: HWND) {
        for window in std::mem::take(&mut self.raised) {
            put_after(HWND(window as _), after);
        }
    }

    pub fn release(&mut self) {
        self.held = None;
    }

    /// Before a key. False when another window keeps the keyboard.
    pub fn focus(&self) -> bool {
        if self.owns(unsafe { GetForegroundWindow() }) {
            return true;
        }
        bring_to_front(self.window);
        let front = unsafe { GetForegroundWindow() };
        // There is none while it changes.
        front.is_invalid() || self.owns(front)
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

impl Drop for Shown {
    fn drop(&mut self) {
        self.lower(HWND_NOTOPMOST);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_window_is_found_for_a_program_that_is_started_by_another() {
        let discord = r"C:\Users\a\AppData\Local\Discord\Update.exe";
        let exe = r"C:\Users\a\AppData\Local\Discord\app-1.0\Discord.exe";
        assert_eq!(fit(discord, exe), Some(2));
        assert_eq!(
            fit(
                r"C:\Windows\System32\notepad.exe",
                r"C:\Program Files\WindowsApps\N\Notepad.exe"
            ),
            Some(1)
        );
        // Not every program next to one in a folder of Windows.
        assert_eq!(
            fit(r"C:\Windows\explorer.exe", r"C:\Windows\System32\cmd.exe"),
            None
        );
    }

    #[test]
    fn a_click_reaches_the_window_under_a_popup_that_is_always_on_top() {
        use winapi::um::{
            winnt::GENERIC_ALL,
            winuser::{CloseDesktop, CreateDesktopW, SetThreadDesktop},
        };
        use windows::{
            core::w,
            Win32::UI::WindowsAndMessaging::{
                CreateWindowExW, DestroyWindow, WINDOW_EX_STYLE, WS_POPUP, WS_VISIBLE,
            },
        };
        // Nobody sees the windows on a desktop of its own.
        let name = format!("rustdesk-test-{}", std::process::id());
        let wide: Vec<u16> = name.encode_utf16().chain([0]).collect();
        let test = std::thread::spawn(move || unsafe {
            let null = std::ptr::null_mut();
            let desktop = CreateDesktopW(
                wide.as_ptr(),
                null as _,
                null as _,
                0,
                GENERIC_ALL,
                null as _,
            );
            assert!(SetThreadDesktop(desktop) != 0);
            let open = |style: WINDOW_EX_STYLE| {
                let (class, visible) = (w!("Button"), WS_POPUP | WS_VISIBLE);
                CreateWindowExW(
                    style, class, None, visible, 0, 0, 300, 200, None, None, None, None,
                )
                .unwrap()
            };
            let app = open(Default::default());
            let popup = open(WS_EX_TOPMOST);
            let frames = Frames::create(&name, 4).unwrap();
            let mut shown = Shown::new(app.0 as i64, Arc::new(frames));
            shown.move_to(100, 100);
            let point = POINT { x: 100, y: 100 };
            assert_eq!(WindowFromPoint(point), popup);
            assert!(shown.press());
            assert_eq!(WindowFromPoint(point), app);
            // Not longer than the controller shows it.
            drop(shown);
            assert_eq!(WindowFromPoint(point), popup);
            let _ = DestroyWindow(popup);
            let _ = DestroyWindow(app);
            desktop as usize
        });
        let desktop = test.join().unwrap();
        unsafe { CloseDesktop(desktop as _) };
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
