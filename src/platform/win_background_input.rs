//! Not in upstream RustDesk. Works in a window that stays behind the others:
//! mouse and keys go to it as messages, so the cursor and the keyboard of
//! whoever sits at this computer are left alone.
//!
//! Programs differ in what they do with such messages. Word and Excel follow
//! the real cursor while a selection is dragged, so there it is made with Shift
//! and clicks. WPF and XAML take no mouse messages, see
//! `win_background_elements`. And drag and drop ends at the real cursor, in
//! whatever program is there, so it is cancelled as soon as it starts.

use super::win_background_elements::Elements;
use hbb_common::log;
use std::{
    collections::HashSet,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    thread::JoinHandle,
    time::{Duration, Instant},
};
use windows::{
    core::w,
    Win32::{
        Foundation::{COLORREF, HWND, LPARAM, LRESULT, POINT, RECT, WPARAM},
        System::{
            SystemInformation::GetTickCount,
            Threading::{AttachThreadInput, GetCurrentThreadId},
        },
        UI::{
            Accessibility::NotifyWinEvent,
            HiDpi::{
                GetWindowDpiAwarenessContext, PhysicalToLogicalPointForPerMonitorDPI,
                SetThreadDpiAwarenessContext,
            },
            Input::KeyboardAndMouse::*,
            WindowsAndMessaging::*,
        },
    },
};

const MENU_CLASS: &str = "#32768";
// The window OLE gives the mouse to during drag and drop.
const DROP_CLASS: &str = "CLIPBRDWNDCLASS";
const MN_GETHMENU: u32 = 0x01e1;
const MN_SELECTITEM: u32 = 0x01e5;
const SETTLE_MS: u32 = 200;
const SELECT_INTERVAL: Duration = Duration::from_millis(60);

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Button {
    Left,
    Right,
    Middle,
    Back,
    Forward,
}

impl Button {
    // Its down message, those for up and double click follow, its flag in
    // mouse messages, its number in them, and its key.
    fn codes(self) -> (u32, u32, u32, VIRTUAL_KEY) {
        match self {
            Self::Left => (WM_LBUTTONDOWN, 0x01, 0, VK_LBUTTON),
            Self::Right => (WM_RBUTTONDOWN, 0x02, 0, VK_RBUTTON),
            Self::Middle => (WM_MBUTTONDOWN, 0x10, 0, VK_MBUTTON),
            Self::Back => (WM_XBUTTONDOWN, 0x20, 1, VK_XBUTTON1),
            Self::Forward => (WM_XBUTTONDOWN, 0x40, 2, VK_XBUTTON2),
        }
    }
}

/// What the controller has to know about its input.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Outcome {
    Done,
    /// The program takes no clicks from here at this place.
    NoClick,
    /// Drag and drop was cancelled.
    NoDrop,
    /// The other person works in another window of the same program. It has one
    /// focus for all of them, so what is sent now would end up there.
    SameProgram,
    /// The window's own minimize button was clicked. It is not minimized.
    Minimize,
}

#[derive(PartialEq)]
enum Kind {
    // The program gets the mouse as it is.
    Sent,
    // Text or cells are selected with Shift and clicks.
    Select { moved: bool, sent: Instant },
    // A button of the frame, by its hit test code.
    Frame(u32),
    Menu,
    // WPF and XAML.
    Element,
    Ignored,
}

struct Held {
    button: Button,
    window: HWND,
    from: POINT,
    kind: Kind,
}

pub struct Background {
    window: HWND,
    // The app window or the popup of it that has the mouse, and where.
    top: HWND,
    at: POINT,
    held: Option<Held>,
    clicked: Option<(Instant, HWND, POINT, Button)>,
    // Where the last click went, for the keys.
    typing: HWND,
    keys: [u8; 256],
    // The program's thread, while it is told that keys are down.
    attached: Option<u32>,
    // None in it if there is no UI Automation.
    elements: Option<Option<Elements>>,
    front: Arc<Front>,
    keeping: Option<JoinHandle<()>>,
}

// Window handles are only numbers here.
unsafe impl Send for Background {}

impl Background {
    /// With `came` the window has just opened, or was used in front until now.
    /// Then it goes behind and the window below it gets the keyboard.
    pub fn new(window: i64, came: bool) -> Self {
        let window = HWND(window as isize as _);
        let front = Arc::new(Front::new(window));
        let keeper = front.clone();
        let keeping = std::thread::spawn(move || keeper.run(came));
        Self {
            window,
            top: window,
            at: POINT::default(),
            held: None,
            clicked: None,
            typing: window,
            keys: [0; 256],
            attached: None,
            elements: None,
            front,
            keeping: Some(keeping),
        }
    }

    /// The mouse is at a point of the screen, over `popup` or the app window.
    pub fn move_to(&mut self, x: i32, y: i32, popup: Option<i64>) -> Outcome {
        self.at = POINT { x, y };
        if self.held.is_none() {
            self.top = popup.map_or(self.window, |p| HWND(p as isize as _));
            if class_of(self.top) == MENU_CLASS {
                self.select_menu_item();
            } else if let Some((window, HTCLIENT)) = child_at(self.top, self.at) {
                if !takes_no_mouse(window) {
                    self.send_mouse(window, WM_MOUSEMOVE, 0);
                }
            }
            return Outcome::Done;
        }
        self.drag()
    }

    fn drag(&mut self) -> Outcome {
        let at = self.at;
        let Some(held) = self.held.as_mut() else {
            return Outcome::Done;
        };
        let window = held.window;
        match &mut held.kind {
            Kind::Menu => {
                self.select_menu_item();
            }
            Kind::Sent => {
                self.send_mouse(window, WM_MOUSEMOVE, 0);
                return self.cancel_drop();
            }
            Kind::Select { moved, sent } => {
                let far = (at.x - held.from.x).abs() > 4 || (at.y - held.from.y).abs() > 4;
                if (*moved || far) && sent.elapsed() > SELECT_INTERVAL {
                    let first = !*moved;
                    (*moved, *sent) = (true, Instant::now());
                    let from = held.from;
                    self.extend_selection(window, first.then_some(from));
                }
            }
            Kind::Frame(_) | Kind::Element | Kind::Ignored => {}
        }
        Outcome::Done
    }

    /// Whether `tick` has to be called in short intervals.
    pub fn needs_tick(&self) -> bool {
        self.held.is_some() || self.attached.is_some()
    }

    pub fn tick(&mut self) -> Outcome {
        match &self.held {
            Some(Held {
                kind: Kind::Sent, ..
            }) => return self.cancel_drop(),
            Some(_) => return Outcome::Done,
            None => {}
        }
        // Attached to this process, which has more rights, the program gets no
        // input from tools of the other person, such as the screen keyboard.
        let front = Some(thread_of(unsafe { GetForegroundWindow() }));
        if !self.keys.iter().any(|state| state & 0x80 != 0)
            && (self.attached == front || !self.front.is_expected(3))
        {
            self.attach(None);
        }
        Outcome::Done
    }

    pub fn is_held(&self) -> bool {
        self.held.is_some()
    }

    pub fn press(&mut self, button: Button) -> Outcome {
        if self.held.is_some() {
            return Outcome::Done;
        }
        self.front.expect();
        let mut held = Held {
            button,
            window: self.top,
            from: self.at,
            kind: Kind::Ignored,
        };
        let mut outcome = Outcome::Done;
        if class_of(self.top) == MENU_CLASS {
            held.kind = Kind::Menu;
        } else if let Some((window, hit)) = child_at(self.top, self.at) {
            held.window = window;
            let element = hit == HTCLIENT && takes_no_mouse(window);
            if element && button != Button::Left {
                outcome = Outcome::NoClick;
            } else if !self.activate(self.top) {
                outcome = Outcome::SameProgram;
            } else if element {
                self.typing = window;
                held.kind = Kind::Element;
            } else {
                held.kind = self.press_in(window, hit, button);
            }
        }
        self.held = Some(held);
        outcome
    }

    // Programs come to the front when they are clicked and are not active, and
    // take no text then. This makes the window the active one of its thread,
    // which changes nothing for the thread the other person works in.
    fn activate(&mut self, window: HWND) -> bool {
        let thread = thread_of(window);
        let front = unsafe { GetForegroundWindow() };
        if self.front.owns(front) && idle() > Duration::from_secs(5) {
            // In front it follows the real mouse while a button is down. The
            // other person does not work in it, so it can go behind.
            self.attach(None);
            leave_front(self.window);
            settle(window);
        } else if self.front.owns(front) || thread == thread_of(front) {
            return false;
        }
        let owner = |w| unsafe { GetAncestor(w, GA_ROOTOWNER) };
        if owner(thread_info(thread).hwndActive) == owner(window) {
            return true;
        }
        if self.attach(Some(thread)) {
            let _ = unsafe { SetActiveWindow(window) };
        }
        settle(window);
        true
    }

    fn press_in(&mut self, window: HWND, hit: u32, button: Button) -> Kind {
        let (down, flag, number, key) = button.codes();
        if !matches!(hit, HTCLIENT | HTHSCROLL | HTVSCROLL) {
            return Kind::Frame(hit);
        }
        self.typing = window;
        if hit == HTCLIENT {
            // Windows tells it at once that the mouse has left, as the real one
            // is elsewhere. That must not come while the button is down.
            self.send_mouse(window, WM_MOUSEMOVE, 0);
            settle(window);
        }
        let selects = button == Button::Left && is_office_document(window);
        if !selects {
            self.keys[key.0 as usize] = 0x80;
        }
        self.sync_keys(window);
        if hit != HTCLIENT {
            // A scroll bar that is no window of its own.
            if button == Button::Left {
                let point = lparam(logical(window, self.at));
                post(window, WM_NCLBUTTONDOWN, hit as usize, point);
            }
            return Kind::Sent;
        }
        let double = self.is_double_click(window, button);
        let takes_double =
            unsafe { GetClassLongPtrW(window, GCL_STYLE) } as u32 & CS_DBLCLKS.0 != 0;
        let message = if double && takes_double {
            down + 2
        } else {
            down
        };
        self.send_mouse(window, message, flag | (number << 16));
        if selects {
            Kind::Select {
                moved: false,
                sent: Instant::now(),
            }
        } else {
            Kind::Sent
        }
    }

    fn is_double_click(&mut self, window: HWND, button: Button) -> bool {
        let double = self.clicked.take().map_or(false, |(when, last, at, b)| {
            let near =
                |a: i32, b: i32, size| (a - b).abs() <= unsafe { GetSystemMetrics(size) } / 2;
            b == button
                && last == window
                && when.elapsed().as_millis() < unsafe { GetDoubleClickTime() } as u128
                && near(at.x, self.at.x, SM_CXDOUBLECLK)
                && near(at.y, self.at.y, SM_CYDOUBLECLK)
        });
        if !double {
            self.clicked = Some((Instant::now(), window, self.at, button));
        }
        double
    }

    fn elements(&mut self) -> Option<&Elements> {
        self.elements
            .get_or_insert_with(|| {
                Elements::new()
                    .map_err(|err| log::warn!("No UI Automation: {err}"))
                    .ok()
            })
            .as_ref()
    }

    pub fn release(&mut self, button: Button) -> Outcome {
        if self.held.as_ref().map_or(true, |h| h.button != button) {
            return Outcome::Done;
        }
        self.front.expect();
        // The program may still be busy with the last move and start to drag.
        let mut outcome = Outcome::Done;
        if matches!(&self.held, Some(h) if h.kind == Kind::Sent) {
            let window = self.held.as_ref().map_or(self.window, |h| h.window);
            let settled = settle(window) || settle(window);
            outcome = self.cancel_drop();
            if !settled {
                post(window, WM_CANCELMODE, 0, 0);
            }
        }
        let Some(held) = self.held.take() else {
            return outcome;
        };
        let (down, _, number, key) = button.codes();
        self.keys[key.0 as usize] = 0;
        self.sync_keys(held.window);
        match held.kind {
            Kind::Sent | Kind::Select { moved: false, .. } => {
                self.send_mouse(held.window, down + 1, number << 16);
                if button == Button::Left && is_windows_forms_button(held.window) {
                    self.click_covered(held.window);
                }
            }
            Kind::Select { .. } => self.extend_selection(held.window, None),
            Kind::Frame(hit) => {
                if button == Button::Left && child_at(self.top, self.at) == Some((held.window, hit))
                {
                    match hit {
                        HTCLOSE => post(self.top, WM_SYSCOMMAND, SC_CLOSE as usize, 0),
                        HTMINBUTTON if self.top == self.window => return Outcome::Minimize,
                        HTMAXBUTTON => {
                            let zoomed = unsafe { IsZoomed(self.top) }.as_bool();
                            let command = if zoomed { SC_RESTORE } else { SC_MAXIMIZE };
                            post(self.top, WM_SYSCOMMAND, command as usize, 0);
                        }
                        HTMENU => self.open_menu_bar(held.window),
                        _ => {}
                    }
                }
            }
            Kind::Menu => self.choose_menu_item(),
            Kind::Element => {
                let double = self.is_double_click(held.window, button);
                let to = self.at;
                // To give something the focus brings its window to the front.
                let locked = unsafe { LockSetForegroundWindow(LSFW_LOCK) }.is_ok();
                let window = self.window;
                let clicked = self.elements().map_or(false, |e| {
                    e.click(window, held.window, held.from, to, double)
                });
                if locked {
                    let _ = unsafe { LockSetForegroundWindow(LSFW_UNLOCK) };
                }
                if !clicked {
                    outcome = Outcome::NoClick;
                }
            }
            Kind::Ignored => {}
        }
        outcome
    }

    // Such a button ignores the mouse if another window is over it.
    fn click_covered(&self, window: HWND) {
        let at = logical(window, self.at);
        let over = as_seen_by(window, || unsafe { WindowFromPoint(at) });
        let below = child_at(self.top, self.at).map(|(window, _)| window);
        if over != window && below == Some(window) {
            post(window, BM_CLICK, 0, 0);
        }
    }

    /// Up and to the right are positive, one notch is 120.
    pub fn wheel(&mut self, x: i32, y: i32) {
        let Some((mut window, _)) = child_at(self.top, self.at) else {
            return;
        };
        if takes_no_mouse(window) {
            self.front.expect();
            let at = self.at;
            if let Some(elements) = self.elements() {
                elements.wheel(window, at, y);
            }
            return;
        }
        let mut speck = None;
        if let Some(outer) = chromium_of(window) {
            // The child window for the page takes it twice.
            window = outer;
            speck = Some(Speck::new(self.at));
        }
        for (message, delta) in [(WM_MOUSEWHEEL, y), (WM_MOUSEHWHEEL, x)] {
            if delta != 0 {
                let delta = delta.clamp(-12000, 12000) as i16 as u16;
                let wparam = self.mouse_flags() | ((delta as u32) << 16);
                let point = lparam(logical(window, self.at));
                post(window, message, wparam as usize, point);
            }
        }
        if speck.is_some() {
            // It may answer before it takes what was posted.
            std::thread::sleep(Duration::from_millis(20));
            settle(window);
        }
    }

    /// Whether Shift, Ctrl and Alt are down.
    pub fn set_modifiers(&mut self, shift: bool, control: bool, alt: bool) {
        for (down, key, left, right) in [
            (shift, VK_SHIFT, VK_LSHIFT, VK_RSHIFT),
            (control, VK_CONTROL, VK_LCONTROL, VK_RCONTROL),
            (alt, VK_MENU, VK_LMENU, VK_RMENU),
        ] {
            if down != self.is_down(key) {
                let state = if down { 0x80 } else { 0 };
                self.keys[key.0 as usize] = state;
                self.keys[left.0 as usize] = state;
                self.keys[right.0 as usize] = 0;
            }
        }
        self.sync_keys(self.typing);
    }

    pub fn set_locks(&mut self, caps: bool, num: bool) {
        self.keys[VK_CAPITAL.0 as usize] = caps as u8;
        self.keys[VK_NUMLOCK.0 as usize] = num as u8;
    }

    pub fn is_down(&self, key: VIRTUAL_KEY) -> bool {
        self.keys[key.0 as usize] & 0x80 != 0
    }

    /// The keyboard layout of the program, for the keys of characters.
    pub fn layout(&self) -> HKL {
        unsafe { GetKeyboardLayout(thread_of(self.key_window())) }
    }

    pub fn key(&mut self, key: VIRTUAL_KEY, scan: u16, extended: bool, down: bool) -> Outcome {
        // Those that are not for one program, but for the whole computer.
        if matches!(
            key,
            VK_LWIN | VK_RWIN | VK_SNAPSHOT | VK_SLEEP | VK_CAPITAL | VK_NUMLOCK | VK_SCROLL
        ) || (VK_BROWSER_BACK.0..=VK_LAUNCH_APP2.0).contains(&key.0)
        {
            return Outcome::Done;
        }
        self.front.expect();
        if !self.activate(self.window_of_keys()) {
            return Outcome::SameProgram;
        }
        let window = self.key_window();
        let was_down = self.is_down(key);
        let alt = self.is_down(VK_MENU);
        let (plain, sided) = match key {
            VK_LSHIFT | VK_RSHIFT | VK_SHIFT => (VK_SHIFT, key),
            VK_LCONTROL | VK_RCONTROL | VK_CONTROL => (VK_CONTROL, key),
            VK_LMENU | VK_RMENU | VK_MENU => (VK_MENU, key),
            _ => (key, key),
        };
        let state = if down { 0x80 } else { 0 };
        self.keys[plain.0 as usize] = state;
        self.keys[sided.0 as usize] = state;
        self.sync_keys(window);
        let system =
            (alt || (plain == VK_MENU && down)) && !self.is_down(VK_CONTROL) || key == VK_F10;
        let message = match (system, down) {
            (false, true) => WM_KEYDOWN,
            (false, false) => WM_KEYUP,
            (true, true) => WM_SYSKEYDOWN,
            (true, false) => WM_SYSKEYUP,
        };
        let mut flags = 1 | ((scan as u32 & 0xff) << 16) | ((extended as u32) << 24);
        flags |= ((alt || (plain == VK_MENU && down)) as u32) << 29;
        flags |= ((was_down || !down) as u32) << 30;
        flags |= (!down as u32) << 31;
        post(window, message, plain.0 as usize, flags as i32 as isize);
        // The character of a key comes to the end of the program's queue once
        // it has taken the key, and Shift must not be let go before that.
        if down {
            settle(window);
        }
        Outcome::Done
    }

    pub fn text(&mut self, text: &str) -> Outcome {
        self.front.expect();
        if !self.activate(self.window_of_keys()) {
            return Outcome::SameProgram;
        }
        let window = self.key_window();
        self.sync_keys(window);
        for (i, unit) in text.replace("\r\n", "\r").encode_utf16().enumerate() {
            let unit = if unit == b'\n' as u16 {
                b'\r' as u16
            } else {
                unit
            };
            post(window, WM_CHAR, unit as usize, 1);
            // A queue takes 10,000 messages.
            if i % 500 == 499 {
                settle(window);
            }
        }
        settle(window);
        Outcome::Done
    }

    // The app window, or the dialog or other window of it that was clicked last
    // or blocks it.
    fn window_of_keys(&self) -> HWND {
        unsafe {
            let last = GetAncestor(self.typing, GA_ROOT);
            if last != self.window && self.front.owns(last) && IsWindowVisible(last).as_bool() {
                return last;
            }
            GetWindow(self.window, GW_ENABLEDPOPUP)
                .ok()
                .filter(|_| !IsWindowEnabled(self.window).as_bool())
                .unwrap_or(self.window)
        }
    }

    // What has the focus in the app, or was clicked last.
    fn key_window(&self) -> HWND {
        let top = self.window_of_keys();
        // The content of a store app is a window of another program.
        let core = w!("Windows.UI.Core.CoreWindow");
        if let Ok(content) = unsafe { FindWindowExW(Some(top), None, core, None) } {
            return content;
        }
        let info = thread_info(thread_of(top));
        if info.flags.contains(GUI_INMENUMODE) && self.front.owns(info.hwndMenuOwner) {
            return info.hwndMenuOwner;
        }
        if self.front.owns(info.hwndFocus) {
            return info.hwndFocus;
        }
        if unsafe { GetAncestor(self.typing, GA_ROOT) } == top {
            self.typing
        } else {
            top
        }
    }

    fn send_mouse(&self, window: HWND, message: u32, more: u32) {
        let wparam = self.mouse_flags() | more;
        let point = lparam(client(window, self.at));
        post(window, message, wparam as usize, point);
    }

    fn mouse_flags(&self) -> u32 {
        let mut flags = 0;
        for (key, flag) in [
            (VK_LBUTTON, 0x01),
            (VK_RBUTTON, 0x02),
            (VK_SHIFT, 0x04),
            (VK_CONTROL, 0x08),
            (VK_MBUTTON, 0x10),
            (VK_XBUTTON1, 0x20),
            (VK_XBUTTON2, 0x40),
        ] {
            if self.is_down(key) {
                flags |= flag;
            }
        }
        flags
    }

    // Ends the click that began the selection, then puts its end to the mouse.
    fn extend_selection(&mut self, window: HWND, from: Option<POINT>) {
        if let Some(from) = from {
            let at = std::mem::replace(&mut self.at, from);
            self.send_mouse(window, WM_LBUTTONUP, 0);
            settle(window);
            self.at = at;
        }
        let keys = self.keys;
        self.set_modifiers(true, self.is_down(VK_CONTROL), self.is_down(VK_MENU));
        self.sync_keys(window);
        self.send_mouse(window, WM_LBUTTONDOWN, 0x01);
        self.send_mouse(window, WM_LBUTTONUP, 0);
        settle(window);
        self.keys = keys;
        self.sync_keys(window);
    }

    fn select_menu_item(&self) -> Option<i32> {
        unsafe {
            let menu = HMENU(ask(self.top, MN_GETHMENU, 0, 0)? as _);
            let at = logical(self.top, self.at);
            let item = as_seen_by(self.top, || MenuItemFromPoint(None, menu, at));
            if item >= 0 {
                ask(self.top, MN_SELECTITEM, item as usize, 0);
                return Some(item);
            }
        }
        None
    }

    // With the keys, as Windows looks for the real mouse once the menu is open.
    fn open_menu_bar(&self, window: HWND) {
        let at = logical(window, self.at);
        let item = as_seen_by(window, || unsafe {
            MenuItemFromPoint(Some(window), GetMenu(window), at)
        });
        if item < 0 {
            return;
        }
        if thread_info(thread_of(window))
            .flags
            .contains(GUI_INMENUMODE)
        {
            post(window, WM_CANCELMODE, 0, 0);
            settle(window);
        }
        post(window, WM_SYSCOMMAND, SC_KEYMENU as usize, 0);
        for key in std::iter::repeat(VK_RIGHT)
            .take(item as usize)
            .chain([VK_DOWN])
        {
            post(window, WM_KEYDOWN, key.0 as usize, 0x01000001);
        }
    }

    fn choose_menu_item(&mut self) {
        if self.select_menu_item().is_none() {
            return;
        }
        // The menu takes its keys from its thread, whatever window they are for.
        let info = thread_info(thread_of(self.top));
        let window = if info.hwndMenuOwner.is_invalid() {
            self.window
        } else {
            info.hwndMenuOwner
        };
        post(window, WM_KEYDOWN, VK_RETURN.0 as usize, 0x001c0001);
        post(
            window,
            WM_KEYUP,
            VK_RETURN.0 as usize,
            0xc01c0001u32 as i32 as isize,
        );
    }

    // Ends drag and drop without a drop, if the program has started it. Until
    // it is over the button must count as down, else it drops at once.
    fn cancel_drop(&mut self) -> Outcome {
        let Some(window) = self.held.as_ref().map(|h| h.window) else {
            return Outcome::Done;
        };
        let thread = thread_of(window);
        let is_dragging = || class_of(thread_info(thread).hwndCapture) == DROP_CLASS;
        let started = Instant::now();
        let mut found = false;
        while started.elapsed() < Duration::from_secs(3) {
            if is_dragging() {
                found = true;
                let capture = thread_info(thread).hwndCapture;
                post(capture, WM_KEYDOWN, VK_ESCAPE.0 as usize, 0x00010001);
                std::thread::sleep(Duration::from_millis(10));
            } else if !found || (settle(window) && !is_dragging()) {
                // A move it had not seen yet can start the next one.
                break;
            }
        }
        if !found {
            return Outcome::Done;
        }
        // It has ended for the program, so it gets nothing more of it.
        if let Some(held) = self.held.as_mut() {
            held.kind = Kind::Ignored;
        }
        Outcome::NoDrop
    }

    // What a thread has active, and which keys and buttons are down for it, can
    // only be changed from one that is attached to it. Each time threads are
    // attached or detached, Windows loses the keys on their way to whatever
    // program is in front. So it stays attached for a while, see `tick`, and
    // changes that while the other person presses nothing.
    fn attach(&mut self, thread: Option<u32>) -> bool {
        if self.attached == thread {
            return true;
        }
        let own = unsafe { GetCurrentThreadId() };
        let started = Instant::now();
        while idle() < Duration::from_millis(20) && started.elapsed().as_millis() < 200 {
            std::thread::sleep(Duration::from_millis(1));
        }
        if let Some(last) = self.attached.take() {
            let _ = unsafe { AttachThreadInput(own, last, false) };
        }
        self.attached = thread.filter(|t| unsafe { AttachThreadInput(own, *t, true) }.as_bool());
        self.attached == thread
    }

    // Programs ask Windows which keys and buttons are down.
    fn sync_keys(&mut self, window: HWND) {
        const KEYS: [VIRTUAL_KEY; 18] = [
            VK_LBUTTON,
            VK_RBUTTON,
            VK_MBUTTON,
            VK_XBUTTON1,
            VK_XBUTTON2,
            VK_SHIFT,
            VK_LSHIFT,
            VK_RSHIFT,
            VK_CONTROL,
            VK_LCONTROL,
            VK_RCONTROL,
            VK_MENU,
            VK_LMENU,
            VK_RMENU,
            VK_LWIN,
            VK_RWIN,
            VK_CAPITAL,
            VK_NUMLOCK,
        ];
        let thread = thread_of(window);
        if self.attached != Some(thread) {
            let needed = thread != 0 && KEYS.iter().any(|k| self.is_down(*k));
            if !needed || !self.attach(Some(thread)) {
                return;
            }
        }
        unsafe {
            let mut state = [0u8; 256];
            if GetKeyboardState(&mut state).is_ok() {
                for key in KEYS {
                    state[key.0 as usize] = self.keys[key.0 as usize];
                }
                let _ = SetKeyboardState(&state);
            }
        }
    }
}

impl Drop for Background {
    fn drop(&mut self) {
        // Nothing may stay pressed.
        if let Some(button) = self.held.as_ref().map(|h| h.button) {
            self.release(button);
        }
        self.keys.fill(0);
        self.attach(None);
        self.front.stop.store(true, Ordering::Relaxed);
        if let Some(keeping) = self.keeping.take() {
            let _ = keeping.join();
        }
    }
}

/// Chromium draws nothing in a window that is covered, unless Windows shows
/// thumbnails of the windows. It learns that from the events of the window with
/// them, so this is one of that class that is never seen.
struct Thumbnail(HWND);

unsafe extern "system" fn default_procedure(
    window: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    DefWindowProcW(window, message, wparam, lparam)
}

impl Thumbnail {
    fn new() -> Self {
        let class = WNDCLASSW {
            lpfnWndProc: Some(default_procedure),
            lpszClassName: w!("TaskListThumbnailWnd"),
            ..Default::default()
        };
        let window = unsafe {
            // Fails if it is there already, from an earlier session.
            RegisterClassW(&class);
            CreateWindowExW(
                WINDOW_EX_STYLE::default(),
                class.lpszClassName,
                None,
                WINDOW_STYLE::default(),
                0,
                0,
                0,
                0,
                Some(HWND_MESSAGE),
                None,
                None,
                None,
            )
        };
        if let Err(err) = &window {
            log::warn!("Covered windows of Chromium are not drawn: {err}");
        }
        Self(window.unwrap_or_default())
    }

    fn tell(&self, event: u32) {
        if !self.0.is_invalid() {
            unsafe { NotifyWinEvent(event, self.0, OBJID_WINDOW.0, 0) };
        }
    }
}

impl Drop for Thumbnail {
    fn drop(&mut self) {
        self.tell(EVENT_OBJECT_HIDE);
        let _ = unsafe { DestroyWindow(self.0) };
    }
}

/// Chromium drops the wheel if a window of another program is at the mouse. But
/// it knows a mouse driver that has a window of its own there, so this is one
/// like that: a pixel that cannot be seen.
struct Speck(Option<HWND>);

impl Speck {
    fn new(at: POINT) -> Self {
        let class = WNDCLASSW {
            lpfnWndProc: Some(default_procedure),
            lpszClassName: w!("Syn Visual Class"),
            ..Default::default()
        };
        let window = unsafe {
            // Fails if it is there already.
            RegisterClassW(&class);
            CreateWindowExW(
                WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST,
                class.lpszClassName,
                w!("SynTrackCursorWindowClass"),
                WS_POPUP,
                at.x,
                at.y,
                1,
                1,
                None,
                None,
                None,
                None,
            )
        };
        if let Ok(window) = window {
            unsafe {
                let _ = SetLayeredWindowAttributes(window, COLORREF(0), 1, LWA_ALPHA);
                let _ = ShowWindow(window, SW_SHOWNOACTIVATE);
            }
        }
        Self(window.ok())
    }
}

impl Drop for Speck {
    fn drop(&mut self) {
        if let Some(window) = self.0 {
            let _ = unsafe { DestroyWindow(window) };
        }
    }
}

/// Keeps the program from coming to the front when it is clicked. If it does,
/// gives the keyboard back to the other person and puts the window back.
struct Front {
    window: HWND,
    // Windows of the program that opened because of what it was sent.
    opened: Mutex<Vec<isize>>,
    stop: AtomicBool,
    expected: Mutex<Option<Instant>>,
    locked: AtomicBool,
}

unsafe impl Send for Front {}
unsafe impl Sync for Front {}

impl Front {
    fn new(window: HWND) -> Self {
        Self {
            window,
            opened: Default::default(),
            stop: AtomicBool::new(false),
            expected: Mutex::new(None),
            locked: AtomicBool::new(false),
        }
    }

    fn owns(&self, window: HWND) -> bool {
        belongs(window, self.window)
            || self
                .opened
                .lock()
                .unwrap()
                .iter()
                .any(|own| belongs(window, HWND(*own as _)))
    }

    // The program may come to the front soon because of what it is sent.
    fn expect(&self) {
        *self.expected.lock().unwrap() = Some(Instant::now());
        // Windows lets every program do so once nobody has used the computer
        // for some minutes. It must not be locked for one the other person
        // opens, and there is no need to while that person is active.
        if idle() > Duration::from_secs(2) && unsafe { LockSetForegroundWindow(LSFW_LOCK) }.is_ok()
        {
            self.locked.store(true, Ordering::Relaxed);
        }
    }

    fn unlock(&self) {
        if self.locked.swap(false, Ordering::Relaxed) {
            let _ = unsafe { LockSetForegroundWindow(LSFW_UNLOCK) };
        }
    }

    fn is_expected(&self, seconds: u64) -> bool {
        self.expected
            .lock()
            .unwrap()
            .map_or(false, |when| when.elapsed() < Duration::from_secs(seconds))
    }

    fn run(&self, came: bool) {
        let pressed = |keys: &[VIRTUAL_KEY]| {
            keys.iter()
                .any(|k| unsafe { GetAsyncKeyState(k.0 as i32) } < 0)
        };
        // What the other person works in, and the window right above ours.
        let front = Some(unsafe { GetForegroundWindow() }).filter(|w| !self.owns(*w));
        let (mut last, mut above) = (front.unwrap_or_default(), HWND::default());
        let (mut clicked, mut switched) = (None::<Instant>, None::<Instant>);
        let recent = |when: Option<Instant>, ms| {
            when.map_or(false, |w| w.elapsed() < Duration::from_millis(ms))
        };
        let process = process_of(self.window);
        let mut known: HashSet<isize> = super::win_window_pull::list(&[])
            .iter()
            .map(|w| w.id as isize)
            .collect();
        if came {
            last = leave_front(self.window);
            self.expect();
        }
        let thumbnail = chromium_of(self.window).map(|_| Thumbnail::new());
        let mut shown = None::<Instant>;
        while !self.stop.load(Ordering::Relaxed) {
            std::thread::sleep(Duration::from_millis(10));
            if let Some(thumbnail) = thumbnail.as_ref().filter(|_| !recent(shown, 1000)) {
                thumbnail.tell(EVENT_OBJECT_SHOW);
                shown = Some(Instant::now());
            }
            if !self.is_expected(1) || idle() < Duration::from_millis(500) {
                self.unlock();
            }
            if pressed(&[VK_LBUTTON, VK_RBUTTON, VK_MBUTTON]) {
                clicked = Some(Instant::now());
            }
            if pressed(&[VK_MENU, VK_LWIN, VK_RWIN]) {
                switched = Some(Instant::now());
            }
            let now = unsafe { GetForegroundWindow() };
            if now.is_invalid() {
                continue;
            }
            if !self.owns(now) {
                let theirs = || {
                    let class = class_of(last);
                    (process_of(last) == process && idle() < Duration::from_secs(10))
                        || class.starts_with("Shell_")
                        || class.starts_with("Windows.UI.Core.")
                        || recent(switched, 3000)
                };
                if process_of(now) == process
                    && self.is_expected(3)
                    && !known.contains(&(now.0 as isize))
                    && !theirs()
                {
                    self.opened.lock().unwrap().push(now.0 as isize);
                    continue;
                }
                known.insert(now.0 as isize);
                last = now;
                above = unsafe { GetWindow(self.window, GW_HWNDPREV) }.unwrap_or_default();
                continue;
            }
            let usable = unsafe {
                IsWindowVisible(last).as_bool() && !IsIconic(last).as_bool() && last != now
            };
            // Clicking it, or its button in the taskbar, is up to that person.
            let on_purpose = recent(switched, 1000)
                || recent(clicked, 600) && {
                    let mut cursor = POINT::default();
                    let _ = unsafe { GetCursorPos(&mut cursor) };
                    self.owns(unsafe { WindowFromPoint(cursor) })
                        || class_of(last).starts_with("Shell_")
                };
            if !usable || on_purpose || !self.is_expected(5) {
                last = HWND::default();
                continue;
            }
            self.unlock();
            give_front(last);
            unsafe {
                let below = if IsWindow(Some(above)).as_bool() && !self.owns(above) {
                    above
                } else {
                    HWND_BOTTOM
                };
                let _ = SetWindowPos(self.window, Some(below), 0, 0, 0, 0, KEEP);
                if now != self.window {
                    let _ = SetWindowPos(now, Some(below), 0, 0, 0, 0, KEEP);
                }
            }
        }
        self.unlock();
    }
}

const KEEP: SET_WINDOW_POS_FLAGS =
    SET_WINDOW_POS_FLAGS(SWP_NOMOVE.0 | SWP_NOSIZE.0 | SWP_NOACTIVATE.0 | SWP_ASYNCWINDOWPOS.0);

// Makes a window the one that has the keyboard.
fn give_front(window: HWND) {
    unsafe {
        let own = GetCurrentThreadId();
        let front = thread_of(GetForegroundWindow());
        // Only the thread that has the keyboard may give it away.
        let attached = front != 0 && AttachThreadInput(own, front, true).as_bool();
        let _ = SetForegroundWindow(window);
        if attached {
            let _ = AttachThreadInput(own, front, false);
        }
    }
}

/// Puts a window that has just opened below all others, and gives the keyboard
/// to the one it was opened over.
pub fn put_behind(window: i64) {
    leave_front(HWND(window as isize as _));
}

pub fn is_in_front(window: i64) -> bool {
    belongs(unsafe { GetForegroundWindow() }, HWND(window as isize as _))
}

/// RustDesk shows who connects in a window that comes to the front. If it does
/// so in the next seconds, gives the keyboard back.
pub fn leave_front_after_connecting(app_name: String) {
    std::thread::spawn(move || {
        let started = Instant::now();
        // A click may be on that window, which is up to the other person.
        while started.elapsed() < Duration::from_secs(8)
            && unsafe { GetAsyncKeyState(VK_LBUTTON.0 as i32) } >= 0
        {
            std::thread::sleep(Duration::from_millis(10));
            let front = unsafe { GetForegroundWindow() };
            let style = unsafe { GetWindowLongPtrW(front, GWL_EXSTYLE) } as u32;
            if style & WS_EX_TOPMOST.0 != 0
                && class_of(front) == "FLUTTER_RUNNER_WIN32_WINDOW"
                && title_of(front).contains(&app_name)
            {
                give_front(next_window(front));
            }
        }
    });
}

fn next_window(window: HWND) -> HWND {
    unsafe {
        super::win_window_pull::list(&[])
            .iter()
            .map(|w| HWND(w.id as isize as _))
            .find(|w| !belongs(*w, window) && !IsIconic(*w).as_bool())
            .unwrap_or_else(|| GetShellWindow())
    }
}

fn leave_front(window: HWND) -> HWND {
    unsafe {
        let next = next_window(window);
        if belongs(GetForegroundWindow(), window) {
            give_front(next);
        }
        let _ = SetWindowPos(window, Some(HWND_BOTTOM), 0, 0, 0, 0, KEEP);
        next
    }
}

// Since the last real key or mouse event.
fn idle() -> Duration {
    let mut info = LASTINPUTINFO {
        cbSize: std::mem::size_of::<LASTINPUTINFO>() as u32,
        ..Default::default()
    };
    unsafe {
        let _ = GetLastInputInfo(&mut info);
        Duration::from_millis(GetTickCount().wrapping_sub(info.dwTime) as u64)
    }
}

fn belongs(window: HWND, own: HWND) -> bool {
    !window.is_invalid()
        && unsafe {
            GetAncestor(window, GA_ROOT) == own || GetAncestor(window, GA_ROOTOWNER) == own
        }
}

fn process_of(window: HWND) -> u32 {
    let mut process = 0;
    unsafe { GetWindowThreadProcessId(window, Some(&mut process)) };
    process
}

fn thread_of(window: HWND) -> u32 {
    unsafe { GetWindowThreadProcessId(window, None) }
}

fn thread_info(thread: u32) -> GUITHREADINFO {
    let mut info = GUITHREADINFO {
        cbSize: std::mem::size_of::<GUITHREADINFO>() as u32,
        ..Default::default()
    };
    unsafe {
        let _ = GetGUIThreadInfo(thread, &mut info);
    }
    info
}

fn class_of(window: HWND) -> String {
    if window.is_invalid() {
        return String::new();
    }
    let mut class = [0u16; 128];
    let len = unsafe { GetClassNameW(window, &mut class) };
    String::from_utf16_lossy(&class[..len.max(0) as usize])
}

fn title_of(window: HWND) -> String {
    let mut title = [0u16; 128];
    let len = unsafe { GetWindowTextW(window, &mut title) };
    String::from_utf16_lossy(&title[..len.max(0) as usize])
}

// The outermost window of Chromium that a window is in. It can be in one of
// another program that shows web pages.
fn chromium_of(window: HWND) -> Option<HWND> {
    let mut found = None;
    let mut window = window;
    while !window.is_invalid() {
        if class_of(window).starts_with("Chrome_WidgetWin_") {
            found = Some(window);
        }
        if unsafe { GetWindowLongPtrW(window, GWL_STYLE) } as u32 & WS_CHILD.0 == 0 {
            break;
        }
        window = unsafe { GetAncestor(window, GA_PARENT) };
    }
    found
}

fn is_office_document(window: HWND) -> bool {
    matches!(class_of(window).as_str(), "_WwG" | "EXCEL7")
}

// One that Windows Forms draws itself, a check box too.
fn is_windows_forms_button(window: HWND) -> bool {
    let style = unsafe { GetWindowLongPtrW(window, GWL_STYLE) } as i32;
    style & BS_TYPEMASK == BS_OWNERDRAW && class_of(window).starts_with("WindowsForms10.BUTTON")
}

// WPF and XAML.
fn takes_no_mouse(window: HWND) -> bool {
    let mut window = window;
    while !window.is_invalid() {
        let class = class_of(window);
        if [
            "HwndWrapper[",
            "Windows.UI.Core.CoreWindow",
            "Windows.UI.Composition.",
            "Windows.UI.Input.",
            "Microsoft.UI.",
        ]
        .iter()
        .any(|prefix| class.starts_with(prefix))
        {
            return true;
        }
        if unsafe { GetWindowLongPtrW(window, GWL_STYLE) } as u32 & WS_CHILD.0 == 0 {
            break;
        }
        window = unsafe { GetAncestor(window, GA_PARENT) };
    }
    false
}

// Windows converts the points in messages between threads that see the screen
// in different scales. These are already as the window sees them.
fn as_seen_by<T>(window: HWND, send: impl FnOnce() -> T) -> T {
    unsafe {
        let old = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(window));
        let res = send();
        SetThreadDpiAwarenessContext(old);
        res
    }
}

fn post(window: HWND, message: u32, wparam: usize, lparam: isize) {
    as_seen_by(window, || unsafe {
        let _ = PostMessageW(Some(window), message, WPARAM(wparam), LPARAM(lparam));
    });
}

fn ask(window: HWND, message: u32, wparam: usize, lparam: isize) -> Option<usize> {
    let mut answer = 0;
    let res = as_seen_by(window, || unsafe {
        SendMessageTimeoutW(
            window,
            message,
            WPARAM(wparam),
            LPARAM(lparam),
            SMTO_ABORTIFHUNG,
            SETTLE_MS,
            Some(&mut answer),
        )
    });
    (res.0 != 0).then_some(answer)
}

// Waits until the program has dealt with what was posted. A thread answers when
// it looks for its next message, so the second answer comes after the last one
// posted is done. Office and WPF also answer while they still have some
// waiting; it took Office 25 ms at most. False if it takes too long.
fn settle(window: HWND) -> bool {
    let root = class_of(unsafe { GetAncestor(window, GA_ROOT) });
    let slow = matches!(root.as_str(), "OpusApp" | "XLMAIN" | "PPTFrameClass")
        || root.starts_with("HwndWrapper[");
    (0..if slow { 3 } else { 2 }).all(|_| {
        if slow {
            std::thread::sleep(Duration::from_millis(10));
        }
        ask(window, WM_NULL, 0, 0).is_some()
    })
}

fn lparam(point: POINT) -> isize {
    (((point.y as i16 as u16 as u32) << 16) | point.x as i16 as u16 as u32) as i32 as isize
}

// A point of the screen as the window sees it: one that knows nothing of
// scaling lives on a screen of 96 dpi.
fn logical(window: HWND, point: POINT) -> POINT {
    let mut point = point;
    unsafe {
        let _ = PhysicalToLogicalPointForPerMonitorDPI(Some(window), &mut point);
    }
    point
}

fn client(window: HWND, point: POINT) -> POINT {
    let mut point = logical(window, point);
    as_seen_by(window, || unsafe {
        let _ = windows::Win32::Graphics::Gdi::ScreenToClient(window, &mut point);
    });
    point
}

// A title bar drawn by Windows has wider buttons than the hit test code says.
fn title_button(window: HWND, point: POINT, hit: u32) -> u32 {
    if hit == HTCLIENT || client(window, point).y >= 0 {
        return hit;
    }
    let mut info = TITLEBARINFOEX {
        cbSize: std::mem::size_of::<TITLEBARINFOEX>() as u32,
        ..Default::default()
    };
    ask(
        window,
        WM_GETTITLEBARINFOEX,
        0,
        &mut info as *mut _ as isize,
    );
    let at = logical(window, point);
    let over = |rect: &RECT| {
        at.x >= rect.left && at.x < rect.right && at.y >= rect.top && at.y < rect.bottom
    };
    // The others are the title bar itself, one that is not used, and help.
    let buttons = [(2, HTMINBUTTON), (3, HTMAXBUTTON), (5, HTCLOSE)];
    if let Some((i, button)) = buttons.iter().find(|(i, _)| over(&info.rgrect[*i])) {
        return if info.rgstate[*i] == 0 {
            *button
        } else {
            HTCAPTION
        };
    }
    let drawn = info.rgrect[5].right > info.rgrect[5].left;
    if drawn && matches!(hit, HTMINBUTTON | HTMAXBUTTON | HTCLOSE) {
        HTCAPTION
    } else {
        hit
    }
}

// The window that gets the mouse at a point, whatever covers it, and its hit
// test code there. None if a dialog blocks it.
fn child_at(top: HWND, point: POINT) -> Option<(HWND, u32)> {
    unsafe {
        if !IsWindow(Some(top)).as_bool() || !IsWindowEnabled(top).as_bool() {
            return None;
        }
        let hit = |window| {
            let point = lparam(logical(window, point));
            ask(window, WM_NCHITTEST, 0, point).map(|hit| hit as u32)
        };
        let (mut window, mut code) = (top, title_button(top, point, hit(top)?));
        while code == HTCLIENT || window == top {
            let mut next = GetWindow(window, GW_CHILD).ok();
            let mut found = None;
            while let Some(child) = next {
                let mut rect = RECT::default();
                let _ = GetWindowRect(child, &mut rect);
                let inside = point.x >= rect.left
                    && point.x < rect.right
                    && point.y >= rect.top
                    && point.y < rect.bottom;
                if inside && IsWindowVisible(child).as_bool() && IsWindowEnabled(child).as_bool() {
                    match hit(child) {
                        Some(code) if code as i32 != HTTRANSPARENT => {
                            found = Some((child, code));
                            break;
                        }
                        _ => {}
                    }
                }
                next = GetWindow(child, GW_HWNDNEXT).ok();
            }
            match found {
                Some(child) => (window, code) = child,
                None => break,
            }
        }
        Some((window, code))
    }
}
