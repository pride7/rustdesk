//! Not in upstream RustDesk. Lists the top-level windows of the peer and moves
//! one of them to another display, so that a controller that shows one display
//! can pull a window over from the others.

use base::message_proto::{DisplayInfo, PeerWindow};
use std::{mem, ptr};
use winapi::{
    shared::{
        minwindef::{BOOL, LPARAM, TRUE},
        windef::{HWND, POINT, RECT},
    },
    um::winuser::{
        EnumWindows, GetClassNameW, GetMonitorInfoW, GetWindow, GetWindowLongPtrW,
        GetWindowPlacement, GetWindowRect, GetWindowTextLengthW, GetWindowTextW, IsIconic,
        IsWindow, IsWindowVisible, IsZoomed, MonitorFromPoint, SetForegroundWindow,
        SetWindowPos, ShowWindow, GWL_EXSTYLE, GW_OWNER, MONITORINFO,
        MONITOR_DEFAULTTONEAREST, SWP_NOACTIVATE, SWP_NOZORDER, SWP_SHOWWINDOW, SW_MAXIMIZE,
        SW_RESTORE, WINDOWPLACEMENT, WS_EX_APPWINDOW, WS_EX_TOOLWINDOW,
    },
};
use windows::Win32::{
    Foundation::HWND as WHWND,
    Graphics::Dwm::{DwmGetWindowAttribute, DWMWA_CLOAKED},
};

const SHELL_CLASSES: [&str; 8] = [
    "Progman",
    "WorkerW",
    "Shell_TrayWnd",
    "Shell_SecondaryTrayWnd",
    "Windows.UI.Core.CoreWindow",
    "ApplicationManager_DesktopShellWindow",
    "TaskListThumbnailWnd",
    "NotifyIconOverflowWindow",
];

/// The windows a user would switch to with Alt+Tab, top first, each with the
/// index in `displays` of the display it is on (-1 for none).
pub fn list(displays: &[DisplayInfo]) -> Vec<PeerWindow> {
    let mut windows: Vec<PeerWindow> = Vec::new();
    let mut context = (&mut windows, displays);
    unsafe {
        EnumWindows(Some(enum_window), &mut context as *mut _ as LPARAM);
    }
    windows
}

unsafe extern "system" fn enum_window(hwnd: HWND, lparam: LPARAM) -> BOOL {
    let (windows, displays) = &mut *(lparam as *mut (&mut Vec<PeerWindow>, &[DisplayInfo]));
    if let Some(rect) = switchable_window_rect(hwnd) {
        let title = window_text(hwnd);
        if !title.is_empty() {
            windows.push(PeerWindow {
                id: hwnd as i64,
                title,
                display: display_of(&rect, displays),
                ..Default::default()
            });
        }
    }
    TRUE
}

// The rect of a window that shows in Alt+Tab, its restored rect when it is
// minimized or maximized.
unsafe fn switchable_window_rect(hwnd: HWND) -> Option<RECT> {
    if IsWindowVisible(hwnd) == 0 {
        return None;
    }
    let ex_style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
    let app = ex_style & WS_EX_APPWINDOW != 0;
    if ex_style & WS_EX_TOOLWINDOW != 0 && !app {
        return None;
    }
    if !app && !GetWindow(hwnd, GW_OWNER).is_null() {
        return None;
    }
    // Windows on other virtual desktops and suspended store apps are cloaked.
    let mut cloaked: u32 = 0;
    if DwmGetWindowAttribute(
        WHWND(hwnd as _),
        DWMWA_CLOAKED,
        &mut cloaked as *mut u32 as _,
        mem::size_of::<u32>() as u32,
    )
    .is_ok()
        && cloaked != 0
    {
        return None;
    }
    let mut class = [0u16; 128];
    let len = GetClassNameW(hwnd, class.as_mut_ptr(), class.len() as _);
    let class = String::from_utf16_lossy(&class[..len.max(0) as usize]);
    if SHELL_CLASSES.contains(&class.as_str()) {
        return None;
    }
    let rect = restored_rect(hwnd)?;
    if rect.right - rect.left < 60 || rect.bottom - rect.top < 40 {
        return None;
    }
    Some(rect)
}

unsafe fn restored_rect(hwnd: HWND) -> Option<RECT> {
    if IsIconic(hwnd) != 0 || IsZoomed(hwnd) != 0 {
        let mut wp: WINDOWPLACEMENT = mem::zeroed();
        wp.length = mem::size_of::<WINDOWPLACEMENT>() as u32;
        if GetWindowPlacement(hwnd, &mut wp) != 0 {
            return Some(wp.rcNormalPosition);
        }
    }
    let mut rect: RECT = mem::zeroed();
    if GetWindowRect(hwnd, &mut rect) != 0 {
        Some(rect)
    } else {
        None
    }
}

unsafe fn window_text(hwnd: HWND) -> String {
    let len = GetWindowTextLengthW(hwnd);
    if len <= 0 {
        return String::new();
    }
    let mut text = vec![0u16; len as usize + 1];
    let len = GetWindowTextW(hwnd, text.as_mut_ptr(), text.len() as _);
    String::from_utf16_lossy(&text[..len.max(0) as usize])
}

// The same test as `get_focused_display`: the display holding the center.
fn display_of(rect: &RECT, displays: &[DisplayInfo]) -> i32 {
    let x = rect.left + (rect.right - rect.left) / 2;
    let y = rect.top + (rect.bottom - rect.top) / 2;
    displays
        .iter()
        .position(|d| x >= d.x && x < d.x + d.width && y >= d.y && y < d.y + d.height)
        .map_or(-1, |i| i as i32)
}

/// Moves the window `id` onto `display`, centered in its work area and no
/// larger than it, keeps it maximized if it was, and brings it to the front.
pub fn move_to_display(id: i64, display: &DisplayInfo) -> bool {
    let hwnd = id as isize as HWND;
    unsafe {
        if IsWindow(hwnd) == 0 || switchable_window_rect(hwnd).is_none() {
            return false;
        }
        let Some(cur) = restored_rect(hwnd) else {
            return false;
        };
        let work = work_area(display);
        let work_w = work.right - work.left;
        let work_h = work.bottom - work.top;
        let w = (cur.right - cur.left).min(work_w);
        let h = (cur.bottom - cur.top).min(work_h);
        let x = work.left + (work_w - w) / 2;
        let y = work.top + (work_h - h) / 2;
        let maximized = IsZoomed(hwnd) != 0;
        if maximized || IsIconic(hwnd) != 0 {
            ShowWindow(hwnd, SW_RESTORE);
        }
        SetWindowPos(
            hwnd,
            ptr::null_mut(),
            x,
            y,
            w,
            h,
            SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW,
        );
        if maximized {
            ShowWindow(hwnd, SW_MAXIMIZE);
        }
        SetForegroundWindow(hwnd);
    }
    true
}

unsafe fn work_area(display: &DisplayInfo) -> RECT {
    let center = POINT {
        x: display.x + display.width / 2,
        y: display.y + display.height / 2,
    };
    let mut mi: MONITORINFO = mem::zeroed();
    mi.cbSize = mem::size_of::<MONITORINFO>() as u32;
    if GetMonitorInfoW(MonitorFromPoint(center, MONITOR_DEFAULTTONEAREST), &mut mi) != 0
        && mi.rcWork.right > mi.rcWork.left
        && mi.rcWork.bottom > mi.rcWork.top
    {
        return mi.rcWork;
    }
    RECT {
        left: display.x,
        top: display.y,
        right: display.x + display.width,
        bottom: display.y + display.height,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn display(x: i32, width: i32) -> DisplayInfo {
        DisplayInfo {
            x,
            y: 0,
            width,
            height: 1080,
            ..Default::default()
        }
    }

    #[test]
    fn a_window_belongs_to_the_display_holding_its_center() {
        let displays = [display(0, 1920), display(1920, 2560)];
        let rect = |left, right| RECT {
            left,
            top: 100,
            right,
            bottom: 700,
        };
        assert_eq!(display_of(&rect(100, 900), &displays), 0);
        // Mostly on the second display.
        assert_eq!(display_of(&rect(1800, 3000), &displays), 1);
        assert_eq!(display_of(&rect(-900, -100), &displays), -1);
    }
}
