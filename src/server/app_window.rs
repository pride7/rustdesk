//! Not in upstream RustDesk. A connection that shows one window of this
//! computer and never its desktop, see `AppWindowLogin` in the protocol.
//!
//! A thread per connection opens the window, starts the helper that captures
//! it, watches both, and puts the window back when the connection ends.

use super::{
    app_background::{AppBackground, Input},
    connection::ConnInner,
    service::Subscriber,
    video_service::{self, VideoSource},
    ServerPtrWeak,
};
use crate::platform::{
    win_app_capture::{AppCapturer, Frames, STATE_RUNNING},
    win_app_list,
    win_app_window::{self, Placement, Shown},
    win_background_input::{is_in_front, leave_front_after_connecting, put_behind, Outcome},
    windows::{desktop_changed, run_as_user},
};
use base::message_proto::{
    app_window_state::State, AppWindowSize, AppWindowState, AppWindowTarget, AppWindowTargets,
    DisplayInfo, KeyEvent, Message, Misc, MouseEvent, OpenAppWindow,
};
use hbb_common::{bail, log, ResultType};
use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{channel, Receiver, RecvTimeoutError, Sender},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

const TICK: Duration = Duration::from_millis(200);
// A program that signs in opens its main window after the sign-in window has
// closed.
const NEXT_WINDOW_TIMEOUT: Duration = Duration::from_secs(8);
const HELPER_TIMEOUT: Duration = Duration::from_secs(10);

lazy_static::lazy_static! {
    // What the video service of a connection captures.
    static ref FRAMES: Mutex<HashMap<i32, Arc<Frames>>> = Default::default();
    // For the input of the connections that show an app window.
    static ref SHARED: Mutex<HashMap<i32, Arc<Shared>>> = Default::default();
}

pub fn create_capturer(conn_id: i32) -> ResultType<AppCapturer> {
    let frames = FRAMES.lock().unwrap().get(&conn_id).cloned();
    match frames {
        Some(frames) => AppCapturer::new(frames),
        None => bail!("No app window is open"),
    }
}

enum Command {
    Open(OpenAppWindow),
    Resize(AppWindowSize),
    Background(bool),
}

#[derive(Default)]
struct Shared {
    shown: Mutex<Option<Shown>>,
    // Takes the input in the background mode, while a window is shown.
    background: Mutex<Option<AppBackground>>,
    // The desktop does not take input, so none may go to what covers it.
    paused: AtomicBool,
    closed: AtomicBool,
    listing: AtomicBool,
}

pub struct AppWindowSession {
    conn_id: i32,
    conn: ConnInner,
    shared: Arc<Shared>,
    commands: Sender<Command>,
}

/// Turns a point of the app window into one of the screen. False when the
/// event must not reach the desktop. Other connections are not changed.
/// It may wait for the window to come to the front.
pub fn accept_mouse(conn_id: i32, event: &mut MouseEvent) -> bool {
    let shared = SHARED.lock().unwrap().get(&conn_id).cloned();
    shared.map_or(true, |shared| shared.accept_mouse(event))
}

/// The same for touch gestures, which carry no position.
pub fn accept_pointer(conn_id: i32) -> bool {
    let shared = SHARED.lock().unwrap().get(&conn_id).cloned();
    shared.map_or(true, |shared| {
        shared.background.lock().unwrap().is_none() && shared.accept_key(true)
    })
}

impl Shared {
    fn accept_mouse(&self, event: &mut MouseEvent) -> bool {
        use crate::input::{
            MOUSE_TYPE_DOWN, MOUSE_TYPE_MASK, MOUSE_TYPE_MOVE, MOUSE_TYPE_MOVE_RELATIVE,
            MOUSE_TYPE_UP,
        };
        if let Some(background) = self.background.lock().unwrap().as_ref() {
            let up = event.mask & MOUSE_TYPE_MASK == MOUSE_TYPE_UP;
            if up || !self.paused.load(Ordering::Relaxed) {
                background.send(Input::Mouse(event.clone()));
            }
            return false;
        }
        let mut lock = self.shown.lock().unwrap();
        let Some(shown) = lock.as_mut() else {
            return false;
        };
        let paused = self.paused.load(Ordering::Relaxed);
        match event.mask & MOUSE_TYPE_MASK {
            MOUSE_TYPE_MOVE => {
                (event.x, event.y) = shown.move_to(event.x, event.y);
                !paused
            }
            MOUSE_TYPE_DOWN => !paused && shown.press(),
            // Always, so that no button stays down.
            MOUSE_TYPE_UP => {
                shown.release();
                true
            }
            MOUSE_TYPE_MOVE_RELATIVE => !paused,
            // The wheel.
            _ => !paused && shown.is_reachable(),
        }
    }

    fn accept_key(&self, down: bool) -> bool {
        if !down {
            return true;
        }
        let lock = self.shown.lock().unwrap();
        match lock.as_ref() {
            Some(shown) => !self.paused.load(Ordering::Relaxed) && shown.focus(),
            None => false,
        }
    }
}

impl AppWindowSession {
    pub fn new(conn: ConnInner, server: ServerPtrWeak) -> Self {
        let conn_id = conn.id();
        let (commands, receiver) = channel();
        let shared = Arc::new(Shared::default());
        let keeper = Keeper {
            conn: conn.clone(),
            server,
            shared: shared.clone(),
            size: None,
            background: false,
            running: None,
            lost: None,
            state: State::Opening,
        };
        SHARED.lock().unwrap().insert(conn_id, shared.clone());
        std::thread::spawn(move || keeper.run(receiver));
        Self {
            conn_id,
            conn,
            shared,
            commands,
        }
    }

    fn command(&self, command: Command) {
        if self.commands.send(command).is_err() {
            log::error!("The app window's thread ended");
        }
    }

    // In a thread of its own, so that a window can be opened meanwhile.
    pub fn list(&self) {
        if self.shared.listing.swap(true, Ordering::Relaxed) {
            return;
        }
        let (mut conn, shared) = (self.conn.clone(), self.shared.clone());
        std::thread::spawn(move || {
            let mut sent = false;
            let read = win_app_list::read(
                || shared.closed.load(Ordering::Relaxed),
                |targets| {
                    sent = true;
                    send_list(&mut conn, targets);
                },
            );
            if let Err(e) = read {
                log::warn!("Failed to list the programs: {}", e);
                if !sent {
                    send_list(&mut conn, Vec::new());
                }
            }
            shared.listing.store(false, Ordering::Relaxed);
        });
    }

    pub fn open(&self, open: OpenAppWindow) {
        self.command(Command::Open(open));
    }

    pub fn resize(&self, size: AppWindowSize) {
        self.command(Command::Resize(size));
    }

    pub fn set_background(&self, on: bool) {
        self.command(Command::Background(on));
    }

    /// Before a key or its release. False when it must not reach the desktop.
    pub fn accept_key(&self, event: &KeyEvent, press: bool) -> bool {
        let down = event.down || press;
        if let Some(background) = self.shared.background.lock().unwrap().as_ref() {
            if !down || !self.shared.paused.load(Ordering::Relaxed) {
                background.send(Input::Key(event.clone(), press));
            }
            return false;
        }
        let shared = SHARED.lock().unwrap().get(&self.conn_id).cloned();
        shared.map_or(false, |shared| shared.accept_key(down))
    }
}

impl Drop for AppWindowSession {
    fn drop(&mut self) {
        if let Some(shared) = SHARED.lock().unwrap().remove(&self.conn_id) {
            shared.closed.store(true, Ordering::Relaxed);
        }
    }
}

struct Running {
    target: AppWindowTarget,
    window: i64,
    // None for a program started for the controller, which has no place to go
    // back to.
    placement: Option<Placement>,
    frames: Arc<Frames>,
    title: String,
    beat: (u32, Instant),
}

struct Keeper {
    conn: ConnInner,
    server: ServerPtrWeak,
    shared: Arc<Shared>,
    size: Option<AppWindowSize>,
    background: bool,
    running: Option<Running>,
    // Since when the window is gone, and what to look for again.
    lost: Option<(Instant, AppWindowTarget)>,
    state: State,
}

impl Keeper {
    fn run(mut self, commands: Receiver<Command>) {
        loop {
            match commands.recv_timeout(TICK) {
                Ok(Command::Open(open)) => {
                    self.stop();
                    self.lost = None;
                    if open.size.is_some() {
                        self.size = open.size.into_option();
                    }
                    self.set_state(State::Opening, "", "");
                    let target = open.target.unwrap_or_default();
                    let shared = self.shared.clone();
                    let opened =
                        win_app_window::open(&target, || shared.closed.load(Ordering::Relaxed))
                            .and_then(|(window, started)| {
                                self.start(target, window, !started, started)
                            });
                    self.report(opened);
                }
                Ok(Command::Resize(size)) => {
                    if let Some(running) = &self.running {
                        win_app_window::resize(running.window, &size);
                    }
                    self.size = Some(size);
                }
                Ok(Command::Background(on)) => self.set_background(on),
                Err(RecvTimeoutError::Timeout) => self.watch(),
                Err(RecvTimeoutError::Disconnected) => break,
            }
        }
        self.stop();
    }

    fn report(&mut self, opened: ResultType<()>) {
        if let Err(e) = opened {
            log::warn!("Failed to open the app window: {}", e);
            self.set_state(State::Failed, "", &e.to_string());
        }
    }

    fn set_background(&mut self, on: bool) {
        if self.background == on {
            return;
        }
        self.background = on;
        if on {
            leave_front_after_connecting(crate::get_app_name());
        }
        let Some(running) = &self.running else {
            return;
        };
        let (window, frames) = (running.window, running.frames.clone());
        if on {
            // The old one may have put the window above all others.
            *self.shared.shown.lock().unwrap() = Some(Shown::new(window, frames.clone()));
            self.start_background(window, true, frames);
        } else {
            self.stop_background();
            frames.set_background(false);
            win_app_window::bring_to_front(window);
        }
    }

    // `came` as in `AppBackground::new`.
    fn start_background(&mut self, window: i64, came: bool, frames: Arc<Frames>) {
        let mut conn = self.conn.clone();
        frames.set_background(true);
        let background = AppBackground::new(window, came, frames, move |outcome| {
            let (state, error) = match outcome {
                Outcome::Done => return,
                Outcome::Minimize => (State::Minimized, ""),
                Outcome::NoClick => (State::NotInBackground, "click"),
                Outcome::NoDrop => (State::NotInBackground, "drop"),
                Outcome::SameProgram => (State::NotInBackground, "same_program"),
            };
            send_state(&mut conn, state, "", error);
        });
        *self.shared.background.lock().unwrap() = Some(background);
    }

    fn stop_background(&mut self) {
        let background = self.shared.background.lock().unwrap().take();
        // Not with the lock held: it waits for its thread.
        drop(background);
    }

    // Shows `window` to the controller. `came` when it has just opened.
    fn start(
        &mut self,
        target: AppWindowTarget,
        window: i64,
        put_back: bool,
        came: bool,
    ) -> ResultType<()> {
        let placement = put_back.then(|| Placement::of(window)).flatten();
        let was_minimized = win_app_window::is_minimized(window);
        if was_minimized {
            win_app_window::unminimize(window);
            std::thread::sleep(TICK);
        }
        // Not one the other person works in already.
        if self.background && (came || was_minimized) {
            put_behind(window);
        }
        if let Some(size) = &self.size {
            win_app_window::resize(window, size);
        }
        if !self.background {
            win_app_window::bring_to_front(window);
        }
        let frames = Arc::new(start_helper(window)?);
        let title = win_app_window::title(window);
        self.running = Some(Running {
            target,
            window,
            placement,
            title: title.clone(),
            beat: (frames.beat(), Instant::now()),
            frames: frames.clone(),
        });
        FRAMES
            .lock()
            .unwrap()
            .insert(self.conn.id(), frames.clone());
        // The picture may only come once the desktop is back.
        if frames.wait(Duration::from_secs(3)) {
            if let Some(size) = frames.size() {
                self.send_size(size);
            }
        }
        if self.background {
            self.start_background(window, came, frames.clone());
        }
        *self.shared.shown.lock().unwrap() = Some(Shown::new(window, frames));
        self.set_state(State::Shown, &title, "");
        if let Some(server) = self.server.upgrade() {
            server.write().unwrap().add_app_window(self.conn.clone());
        }
        Ok(())
    }

    fn stop(&mut self) {
        *self.shared.shown.lock().unwrap() = None;
        self.stop_background();
        FRAMES.lock().unwrap().remove(&self.conn.id());
        if let Some(server) = self.server.upgrade() {
            let service = server.write().unwrap().remove_app_window(self.conn.id());
            // Not with the lock held: it waits for the service's thread.
            if let Some(service) = service {
                service.join();
            }
        }
        if let Some(running) = self.running.take() {
            running.frames.stop();
            if let Some(placement) = running.placement {
                placement.restore(running.window);
                // Unless the other person has begun to use it.
                if self.background && !is_in_front(running.window) {
                    put_behind(running.window);
                }
            }
        }
    }

    fn watch(&mut self) {
        let paused = desktop_changed();
        self.shared.paused.store(paused, Ordering::Relaxed);
        if let Some((since, target)) = self.lost.take() {
            if let Some(window) = win_app_window::find(&target) {
                let opened = self.start(target, window, true, true);
                self.report(opened);
            } else if since.elapsed() > NEXT_WINDOW_TIMEOUT {
                self.set_state(State::Closed, "", "");
            } else {
                self.lost = Some((since, target));
            }
            return;
        }
        let Some(running) = self.running.as_mut() else {
            return;
        };
        let window = running.window;
        if !win_app_window::is_open(window) {
            let target = AppWindowTarget {
                window: 0,
                ..running.target.clone()
            };
            // Nothing to put back: the window is gone.
            running.placement = None;
            self.stop();
            self.lost = Some((Instant::now(), target));
            self.set_state(State::Opening, "", "");
            return;
        }
        let beat = running.frames.beat();
        if beat != running.beat.0 {
            running.beat = (beat, Instant::now());
        }
        if running.frames.state() != STATE_RUNNING || running.beat.1.elapsed() > HELPER_TIMEOUT {
            log::warn!("The capture helper of the app window ended, start it again");
            let (target, placement) = (running.target.clone(), running.placement.take());
            self.stop();
            let opened = self.start(target, window, false, false);
            if let Some(running) = self.running.as_mut() {
                running.placement = placement;
            }
            self.report(opened);
            return;
        }
        if win_app_window::is_minimized(window) {
            let theirs = matches!(
                self.shared.background.lock().unwrap().as_ref(),
                Some(background) if !background.was_clicked()
            );
            if !theirs {
                self.set_state(State::Minimized, "", "");
            }
            win_app_window::unminimize(window);
            if self.background {
                put_behind(window);
            }
            return;
        }
        if let Some(shown) = self.shared.shown.lock().unwrap().as_mut() {
            shown.lower_behind_front();
        }
        let title = win_app_window::title(window);
        let state = if paused { State::Paused } else { State::Shown };
        if title != running.title || state != self.state {
            running.title = title.clone();
            self.set_state(state, &title, "");
        }
    }

    fn set_state(&mut self, state: State, title: &str, error: &str) {
        self.state = state;
        send_state(&mut self.conn, state, title, error);
    }

    fn send_size(&mut self, size: (usize, usize)) {
        if let Some(msg) = size_msg(size.0, size.1) {
            self.conn.send(Arc::new(msg));
        }
    }
}

fn send_state(conn: &mut ConnInner, state: State, title: &str, error: &str) {
    let mut misc = Misc::new();
    misc.set_app_window_state(AppWindowState {
        state: state.into(),
        title: title.to_owned(),
        error: error.to_owned(),
        ..Default::default()
    });
    let mut msg = Message::new();
    msg.set_misc(misc);
    conn.send(Arc::new(msg));
}

fn send_list(conn: &mut ConnInner, targets: Vec<AppWindowTarget>) {
    let mut misc = Misc::new();
    misc.set_app_windows(AppWindowTargets {
        targets,
        ..Default::default()
    });
    let mut msg = Message::new();
    msg.set_misc(misc);
    conn.send(Arc::new(msg));
}

/// Tells the controller the size of the window, its display 0.
pub fn size_msg(width: usize, height: usize) -> Option<Message> {
    video_service::make_display_changed_msg(
        0,
        Some(display(width as i32, height as i32)),
        VideoSource::AppWindow,
    )
}

pub fn display(width: i32, height: i32) -> DisplayInfo {
    DisplayInfo {
        width,
        height,
        online: true,
        scale: 1.,
        ..Default::default()
    }
}

fn start_helper(window: i64) -> ResultType<Frames> {
    let name = format!("app-window-{}", uuid::Uuid::new_v4());
    run_as_user(vec![
        "--app-window",
        &name,
        &window.to_string(),
        &std::process::id().to_string(),
    ])?;
    let started = Instant::now();
    let mut error = None;
    while started.elapsed() < HELPER_TIMEOUT {
        std::thread::sleep(Duration::from_millis(50));
        match Frames::open(&name) {
            Ok(frames) if frames.state() == STATE_RUNNING => return Ok(frames),
            Ok(frames) if frames.state() != 0 => bail!("The window cannot be captured"),
            Ok(_) => {}
            Err(e) => error = Some(e),
        }
    }
    bail!("The capture helper did not start: {:?}", error)
}
