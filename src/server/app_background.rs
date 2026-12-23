//! Not in upstream RustDesk. The input of an app window in the background mode,
//! where another person works at this computer meanwhile. It goes to the window
//! as messages, see `win_background_input`, and never to the real cursor and
//! keyboard.

use crate::{
    input::*,
    platform::{
        win_app_capture::Frames,
        win_background_input::{Background, Button, Outcome},
    },
};
use base::message_proto::{key_event, ControlKey, KeyEvent, KeyboardMode, MouseEvent};
use hbb_common::{log, protobuf::EnumOrUnknown};
use std::{
    sync::{
        mpsc::{channel, Receiver, RecvTimeoutError, Sender, TryRecvError},
        Arc, Mutex,
    },
    thread::JoinHandle,
    time::{Duration, Instant},
};
use windows::Win32::UI::Input::KeyboardAndMouse::*;

// While a button is down, to end drag and drop soon after it starts, and for a
// while after the last input.
const HELD_TICK: Duration = Duration::from_millis(25);
const TELL_AGAIN: Duration = Duration::from_secs(4);

pub enum Input {
    Mouse(MouseEvent),
    // The event, and whether it is a press and a release in one.
    Key(KeyEvent, bool),
}

pub struct AppBackground {
    // None only while it is dropped.
    sender: Option<Sender<Input>>,
    thread: Option<JoinHandle<()>>,
    clicked: Arc<Mutex<Option<Instant>>>,
}

impl AppBackground {
    /// See `Background::new` for `came`. `tell` gets what the controller should
    /// know, not more often than it can be read.
    pub fn new(
        window: i64,
        came: bool,
        frames: Arc<Frames>,
        tell: impl FnMut(Outcome) + Send + 'static,
    ) -> Self {
        let (sender, receiver) = channel();
        let clicked = Arc::new(Mutex::new(None));
        let mut worker = Worker {
            input: Background::new(window, came),
            frames,
            at: (0, 0),
            offset: None,
            modifiers: Default::default(),
            clicked: clicked.clone(),
            told: Vec::new(),
            tell: Box::new(tell),
        };
        Self {
            sender: Some(sender),
            thread: Some(std::thread::spawn(move || worker.run(receiver))),
            clicked,
        }
    }

    pub fn send(&self, input: Input) {
        if let Some(sender) = &self.sender {
            if sender.send(input).is_err() {
                hbb_common::throttled_log!(
                    Duration::from_secs(60),
                    error,
                    "The input thread of the app window ended"
                );
            }
        }
    }

    /// Whether the controller has just clicked, so that what the window does
    /// now is its answer.
    pub fn was_clicked(&self) -> bool {
        self.clicked
            .lock()
            .unwrap()
            .map_or(false, |when| when.elapsed() < Duration::from_millis(1500))
    }
}

impl Drop for AppBackground {
    // Waits until nothing it has pressed is down any more.
    fn drop(&mut self) {
        self.sender.take();
        if let Some(thread) = self.thread.take() {
            if thread.join().is_err() {
                log::error!("The input thread of the app window panicked");
            }
        }
    }
}

struct Worker {
    input: Background,
    frames: Arc<Frames>,
    // In the picture.
    at: (i32, i32),
    // From the picture to the screen, where a button went down. It stays until
    // the button is up, so that a list in a menu can be dragged out of it.
    offset: Option<(i32, i32)>,
    // Shift, Ctrl and Alt, as the keys left them.
    modifiers: (bool, bool, bool),
    clicked: Arc<Mutex<Option<Instant>>>,
    told: Vec<(Outcome, Instant)>,
    tell: Box<dyn FnMut(Outcome) + Send>,
}

impl Worker {
    fn run(&mut self, receiver: Receiver<Input>) {
        let mut waiting = None;
        loop {
            let next = match waiting.take() {
                Some(input) => Ok(input),
                None if self.input.needs_tick() => receiver.recv_timeout(HELD_TICK),
                None => receiver.recv().map_err(|_| RecvTimeoutError::Disconnected),
            };
            let outcome = match next {
                Ok(mut input) => {
                    // A program can be slower than the mouse.
                    loop {
                        match receiver.try_recv() {
                            Ok(next) => {
                                if let Some(next) = merge(&mut input, next) {
                                    waiting = Some(next);
                                    break;
                                }
                            }
                            Err(TryRecvError::Empty | TryRecvError::Disconnected) => break,
                        }
                    }
                    match input {
                        Input::Mouse(event) => self.mouse(&event),
                        Input::Key(event, true) => {
                            let outcome = self.key(&event, true);
                            self.key(&event, false);
                            outcome
                        }
                        Input::Key(event, false) => self.key(&event, event.down),
                    }
                }
                Err(RecvTimeoutError::Timeout) => self.input.tick(),
                Err(RecvTimeoutError::Disconnected) => break,
            };
            self.report(outcome);
        }
    }

    fn report(&mut self, outcome: Outcome) {
        if outcome == Outcome::Done {
            return;
        }
        self.told.retain(|(_, when)| when.elapsed() < TELL_AGAIN);
        if outcome != Outcome::Minimize {
            if self.told.iter().any(|(told, _)| *told == outcome) {
                return;
            }
            self.told.push((outcome, Instant::now()));
        }
        (self.tell)(outcome);
    }

    fn mouse(&mut self, event: &MouseEvent) -> Outcome {
        let button = match event.mask >> 3 {
            MOUSE_BUTTON_LEFT => Some(Button::Left),
            MOUSE_BUTTON_RIGHT => Some(Button::Right),
            MOUSE_BUTTON_WHEEL => Some(Button::Middle),
            MOUSE_BUTTON_BACK => Some(Button::Back),
            MOUSE_BUTTON_FORWARD => Some(Button::Forward),
            _ => None,
        };
        match (event.mask & MOUSE_TYPE_MASK, button) {
            (MOUSE_TYPE_MOVE, _) => {
                self.at = (event.x, event.y);
                self.move_mouse()
            }
            (MOUSE_TYPE_DOWN, Some(button)) if !self.input.is_held() => {
                // A menu may have opened there since the last move.
                self.offset = None;
                self.move_mouse();
                self.offset = Some(self.frames.offset_at(self.at.0, self.at.1));
                *self.clicked.lock().unwrap() = Some(Instant::now());
                self.use_modifiers(&event.modifiers);
                self.input.press(button)
            }
            (MOUSE_TYPE_UP, Some(button)) => {
                let outcome = self.input.release(button);
                if !self.input.is_held() {
                    self.offset = None;
                    self.restore_modifiers();
                    *self.clicked.lock().unwrap() = Some(Instant::now());
                }
                outcome
            }
            (kind @ (MOUSE_TYPE_WHEEL | MOUSE_TYPE_TRACKPAD), _) => {
                let unit = if kind == MOUSE_TYPE_WHEEL { 120 } else { 1 };
                self.use_modifiers(&event.modifiers);
                self.input
                    .wheel(event.x.saturating_mul(-unit), event.y.saturating_mul(unit));
                self.restore_modifiers();
                Outcome::Done
            }
            // Relative moves, which need the real cursor.
            _ => Outcome::Done,
        }
    }

    fn move_mouse(&mut self) -> Outcome {
        let (x, y) = self.at;
        let (dx, dy) = self.offset.unwrap_or_else(|| self.frames.offset_at(x, y));
        let popup = self.frames.popup_at(x, y);
        self.input.move_to(x + dx, y + dy, popup)
    }

    fn use_modifiers(&mut self, modifiers: &[EnumOrUnknown<ControlKey>]) {
        let has = |a, b| modifiers.iter().any(|m| *m == a || *m == b);
        self.input.set_modifiers(
            has(ControlKey::Shift.into(), ControlKey::RShift.into()),
            has(ControlKey::Control.into(), ControlKey::RControl.into()),
            has(ControlKey::Alt.into(), ControlKey::RAlt.into()),
        );
    }

    fn restore_modifiers(&mut self) {
        let (shift, control, alt) = self.modifiers;
        self.input.set_modifiers(shift, control, alt);
    }

    // The same meaning as in `input_service::handle_key_`.
    fn key(&mut self, event: &KeyEvent, down: bool) -> Outcome {
        use key_event::Union;
        let has = |key: ControlKey| event.modifiers.contains(&key.into());
        self.input
            .set_locks(has(ControlKey::CapsLock), has(ControlKey::NumLock));
        let legacy = !matches!(
            event.mode.enum_value(),
            Ok(KeyboardMode::Map | KeyboardMode::Translate)
        );
        // The older mode names the modifiers with each key.
        if legacy && down {
            let (shift, control, alt) = self.modifiers;
            self.use_modifiers(&event.modifiers);
            let add = |input: &Background, was, key| was || input.is_down(key);
            self.input.set_modifiers(
                add(&self.input, shift, VK_SHIFT),
                add(&self.input, control, VK_CONTROL),
                add(&self.input, alt, VK_MENU),
            );
        }
        let hotkey = self.input.is_down(VK_CONTROL) || self.input.is_down(VK_MENU);
        let outcome = match &event.union {
            Some(Union::Seq(text)) if hotkey => {
                let mut outcome = Outcome::Done;
                for c in text.chars() {
                    if let Some(key) = self.key_of(c) {
                        outcome = self.virtual_key(key, down);
                        self.virtual_key(key, false);
                    }
                }
                outcome
            }
            Some(Union::Seq(text)) => self.input.text(text),
            Some(Union::Unicode(c)) => self.character(*c),
            Some(Union::Win2winHotkey(code)) => {
                self.virtual_key(VIRTUAL_KEY((code >> 16) as u16), down)
            }
            Some(Union::Chr(c)) if legacy => {
                match char::from_u32(*c).and_then(|c| self.key_of(c)) {
                    Some(key) if hotkey => self.virtual_key(key, down),
                    _ if down => self.character(*c),
                    _ => Outcome::Done,
                }
            }
            Some(Union::Chr(code)) => match code >> 16 {
                0 => self.scan_code(*code, has(ControlKey::NumLock), down),
                key => self.virtual_key(VIRTUAL_KEY(key as u16), down),
            },
            Some(Union::ControlKey(key)) => match control_key(key.enum_value_or_default()) {
                Some((key, _)) if key == VK_RETURN => {
                    let extended = event.control_key() == ControlKey::NumpadEnter;
                    self.input.key(key, 0x1c, extended, down)
                }
                Some((key, modifier)) => {
                    let outcome = self.virtual_key(key, down);
                    if legacy && modifier {
                        self.keep_modifiers();
                    }
                    outcome
                }
                None => Outcome::Done,
            },
            _ => Outcome::Done,
        };
        if legacy {
            self.restore_modifiers();
        } else {
            self.keep_modifiers();
        }
        outcome
    }

    fn keep_modifiers(&mut self) {
        self.modifiers = (
            self.input.is_down(VK_SHIFT),
            self.input.is_down(VK_CONTROL),
            self.input.is_down(VK_MENU),
        );
    }

    fn character(&mut self, c: u32) -> Outcome {
        char::from_u32(c).map_or(Outcome::Done, |c| {
            self.input.text(c.encode_utf8(&mut [0; 4]))
        })
    }

    fn key_of(&self, c: char) -> Option<VIRTUAL_KEY> {
        let mut units = [0; 2];
        let [unit] = c.encode_utf16(&mut units) else {
            return None;
        };
        let key = unsafe { VkKeyScanExW(*unit, self.input.layout()) };
        (key != -1).then_some(VIRTUAL_KEY(key as u16 & 0xff))
    }

    fn virtual_key(&mut self, key: VIRTUAL_KEY, down: bool) -> Outcome {
        let layout = Some(self.input.layout());
        let scan = unsafe { MapVirtualKeyExW(key.0 as u32, MAPVK_VK_TO_VSC_EX, layout) };
        // Windows gives the scan code of the number pad for these.
        let extended = scan >> 8 == 0xe0
            || matches!(
                key,
                VK_PRIOR
                    | VK_NEXT
                    | VK_END
                    | VK_HOME
                    | VK_LEFT
                    | VK_UP
                    | VK_RIGHT
                    | VK_DOWN
                    | VK_INSERT
                    | VK_DELETE
            );
        self.input.key(key, scan as u16 & 0xff, extended, down)
    }

    fn scan_code(&mut self, scan: u32, num_lock: bool, down: bool) -> Outcome {
        let layout = Some(self.input.layout());
        let key = match number_pad(scan) {
            Some(key) if num_lock => key,
            _ => VIRTUAL_KEY(unsafe { MapVirtualKeyExW(scan, MAPVK_VSC_TO_VK_EX, layout) } as u16),
        };
        if key.0 == 0 {
            return Outcome::Done;
        }
        self.input
            .key(key, scan as u16 & 0xff, scan >> 8 == 0xe0, down)
    }
}

// Joins an event with the next one if only their sum matters. Else gives it
// back.
fn merge(input: &mut Input, next: Input) -> Option<Input> {
    if let (Input::Mouse(a), Input::Mouse(b)) = (&mut *input, &next) {
        if a.mask == b.mask && a.modifiers == b.modifiers {
            match a.mask & MOUSE_TYPE_MASK {
                MOUSE_TYPE_MOVE => {
                    (a.x, a.y) = (b.x, b.y);
                    return None;
                }
                MOUSE_TYPE_WHEEL | MOUSE_TYPE_TRACKPAD => {
                    a.x = a.x.saturating_add(b.x);
                    a.y = a.y.saturating_add(b.y);
                    return None;
                }
                _ => {}
            }
        }
    }
    Some(next)
}

// A key of the number pad while Num Lock is on, by its scan code.
fn number_pad(scan: u32) -> Option<VIRTUAL_KEY> {
    Some(match scan {
        0x47..=0x49 => VIRTUAL_KEY(VK_NUMPAD7.0 + (scan - 0x47) as u16),
        0x4b..=0x4d => VIRTUAL_KEY(VK_NUMPAD4.0 + (scan - 0x4b) as u16),
        0x4f..=0x51 => VIRTUAL_KEY(VK_NUMPAD1.0 + (scan - 0x4f) as u16),
        0x52 => VK_NUMPAD0,
        0x53 => VK_DECIMAL,
        _ => return None,
    })
}

// The key, and whether it is a modifier. None for those that are for the whole
// computer.
fn control_key(key: ControlKey) -> Option<(VIRTUAL_KEY, bool)> {
    use ControlKey::*;
    let modifier = match key {
        Shift => Some(VK_LSHIFT),
        RShift => Some(VK_RSHIFT),
        Control => Some(VK_LCONTROL),
        RControl => Some(VK_RCONTROL),
        Alt | Option | Menu => Some(VK_LMENU),
        RAlt => Some(VK_RMENU),
        _ => None,
    };
    if let Some(key) = modifier {
        return Some((key, true));
    }
    let key = match key {
        Backspace => VK_BACK,
        Delete => VK_DELETE,
        DownArrow => VK_DOWN,
        End => VK_END,
        Escape => VK_ESCAPE,
        F1 => VK_F1,
        F2 => VK_F2,
        F3 => VK_F3,
        F4 => VK_F4,
        F5 => VK_F5,
        F6 => VK_F6,
        F7 => VK_F7,
        F8 => VK_F8,
        F9 => VK_F9,
        F10 => VK_F10,
        F11 => VK_F11,
        F12 => VK_F12,
        Home => VK_HOME,
        LeftArrow => VK_LEFT,
        PageDown => VK_NEXT,
        PageUp => VK_PRIOR,
        Return | NumpadEnter => VK_RETURN,
        RightArrow => VK_RIGHT,
        Space => VK_SPACE,
        Tab => VK_TAB,
        UpArrow => VK_UP,
        Numpad0 => VK_NUMPAD0,
        Numpad1 => VK_NUMPAD1,
        Numpad2 => VK_NUMPAD2,
        Numpad3 => VK_NUMPAD3,
        Numpad4 => VK_NUMPAD4,
        Numpad5 => VK_NUMPAD5,
        Numpad6 => VK_NUMPAD6,
        Numpad7 => VK_NUMPAD7,
        Numpad8 => VK_NUMPAD8,
        Numpad9 => VK_NUMPAD9,
        Cancel => VK_CANCEL,
        Clear => VK_CLEAR,
        Pause => VK_PAUSE,
        Insert => VK_INSERT,
        Help => VK_HELP,
        Apps => VK_APPS,
        Multiply => VK_MULTIPLY,
        Add => VK_ADD,
        Subtract => VK_SUBTRACT,
        Decimal => VK_DECIMAL,
        Divide => VK_DIVIDE,
        Equals => VK_OEM_PLUS,
        _ => return None,
    };
    Some((key, false))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mouse(kind: i32, x: i32, y: i32) -> Input {
        Input::Mouse(MouseEvent {
            mask: kind,
            x,
            y,
            ..Default::default()
        })
    }

    #[test]
    fn a_slow_program_gets_the_last_move_and_the_whole_wheel() {
        let mut input = mouse(MOUSE_TYPE_MOVE, 1, 1);
        assert!(merge(&mut input, mouse(MOUSE_TYPE_MOVE, 5, 6)).is_none());
        assert!(matches!(&input, Input::Mouse(e) if (e.x, e.y) == (5, 6)));
        // A click stays between the moves around it.
        let click = MOUSE_TYPE_DOWN | (MOUSE_BUTTON_LEFT << 3);
        assert!(merge(&mut input, mouse(click, 0, 0)).is_some());

        let mut input = mouse(MOUSE_TYPE_WHEEL, 0, -1);
        assert!(merge(&mut input, mouse(MOUSE_TYPE_WHEEL, 0, -2)).is_none());
        assert!(matches!(&input, Input::Mouse(e) if e.y == -3));
    }
}
