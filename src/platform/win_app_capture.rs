//! Not in upstream RustDesk. Captures one window with its menus and dialogs.
//! Windows.Graphics.Capture does not work for the SYSTEM account the server
//! runs as, so a helper process does the capture as the logged-in user and
//! hands the pictures over in shared memory.
//!
//! The picture is always as large as the window. A menu or dialog that sticks
//! out is drawn moved inside, and `Frames::to_screen` undoes that move for the
//! mouse, so the size of the video does not change when one opens.

use hbb_common::{anyhow::anyhow, bail, log, ResultType};
use scrap::{Frame, PixelBuffer, TraitCapturer};
use std::{
    collections::{HashMap, HashSet},
    ffi::c_void,
    io, mem, ptr, slice,
    sync::{
        atomic::{AtomicI32, AtomicU32, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};
use windows::{
    core::{factory, Interface, BOOL, HSTRING, PWSTR},
    Foundation::TypedEventHandler,
    Graphics::{
        Capture::{Direct3D11CaptureFramePool, GraphicsCaptureItem, GraphicsCaptureSession},
        DirectX::{Direct3D11::IDirect3DDevice, DirectXPixelFormat},
        SizeInt32,
    },
    Win32::{
        Foundation::{
            CloseHandle, GetLastError, ERROR_ALREADY_EXISTS, ERROR_INVALID_PARAMETER, HANDLE,
            HMODULE, HWND, INVALID_HANDLE_VALUE, LPARAM, RECT, TRUE,
        },
        Graphics::{
            Direct3D::{D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP},
            Direct3D11::{
                D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11Texture2D, D3D11_BOX,
                D3D11_CPU_ACCESS_READ, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_MAPPED_SUBRESOURCE,
                D3D11_MAP_READ, D3D11_SDK_VERSION, D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING,
            },
            Dwm::{DwmGetWindowAttribute, DWMWA_CLOAKED, DWMWA_EXTENDED_FRAME_BOUNDS},
            Dxgi::IDXGIDevice,
            Gdi::{
                CreateCompatibleDC, CreateDIBSection, DeleteDC, DeleteObject, EnumDisplayMonitors,
                GdiFlush, GetDC, ReleaseDC, SelectObject, BITMAPINFO, BITMAPINFOHEADER,
                DIB_RGB_COLORS, HDC, HMONITOR,
            },
        },
        Storage::Xps::{PrintWindow, PRINT_WINDOW_FLAGS},
        System::{
            Memory::{
                CreateFileMappingW, MapViewOfFile, OpenFileMappingW, UnmapViewOfFile, VirtualQuery,
                FILE_MAP_ALL_ACCESS, MEMORY_BASIC_INFORMATION, MEMORY_MAPPED_VIEW_ADDRESS,
                PAGE_READWRITE,
            },
            Threading::{
                CreateEventW, OpenEventW, OpenProcess, QueryFullProcessImageNameW, SetEvent,
                WaitForMultipleObjects, WaitForSingleObject, EVENT_ALL_ACCESS, PROCESS_NAME_WIN32,
                PROCESS_QUERY_LIMITED_INFORMATION,
            },
            WinRT::{
                Direct3D11::{CreateDirect3D11DeviceFromDXGIDevice, IDirect3DDxgiInterfaceAccess},
                Graphics::Capture::IGraphicsCaptureItemInterop,
                RoInitialize, RO_INIT_MULTITHREADED,
            },
        },
        UI::{
            HiDpi::{SetProcessDpiAwarenessContext, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2},
            WindowsAndMessaging::{
                EnumWindows, GetAncestor, GetClassNameW, GetDesktopWindow, GetForegroundWindow,
                GetWindow, GetWindowLongPtrW, GetWindowRect, GetWindowThreadProcessId, IsIconic,
                IsWindow, IsWindowVisible, GA_ROOTOWNER, GWL_EXSTYLE, GW_OWNER, WS_EX_APPWINDOW,
                WS_EX_LAYERED, WS_EX_NOREDIRECTIONBITMAP, WS_EX_TOOLWINDOW, WS_EX_TRANSPARENT,
            },
        },
    },
};

const MAGIC: u32 = 0x5037_4157;
const PIXELS_AT: usize = 4096;
const MAX_POPUPS: usize = 16;
// Some hardware encoders refuse smaller pictures.
const MIN_SIDE: usize = 160;
const POPUP_INTERVAL: Duration = Duration::from_millis(50);

pub const STATE_RUNNING: u32 = 1;
pub const STATE_GONE: u32 = 2;
pub const STATE_FAILED: u32 = 3;

// Shared with the other process, hence only atomics. `seq` counts the pictures
// written and `taken` the last one the server is done with; the helper writes
// only while they are equal, so the pixels need no lock.
#[repr(C)]
struct Header {
    magic: AtomicU32,
    state: AtomicU32,
    beat: AtomicU32,
    stop: AtomicU32,
    resend: AtomicU32,
    // Another person works at the computer.
    background: AtomicU32,
    seq: AtomicU32,
    taken: AtomicU32,
    width: AtomicU32,
    height: AtomicU32,
    left: AtomicI32,
    top: AtomicI32,
    // Odd while the list is being written.
    popup_version: AtomicU32,
    popup_count: AtomicU32,
    // Left, top, width, height on the screen, how far it is drawn moved in x
    // and y, and the window.
    popups: [[AtomicI32; 7]; MAX_POPUPS],
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Popup {
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
    pub dx: i32,
    pub dy: i32,
    pub window: i32,
}

pub struct Frames {
    map: HANDLE,
    view: *mut u8,
    capacity: usize,
    ready: HANDLE,
    free: HANDLE,
}

// The handles and the view belong to the process, not to a thread.
unsafe impl Send for Frames {}
unsafe impl Sync for Frames {}

impl Frames {
    pub(super) fn create(name: &str, capacity: usize) -> ResultType<Self> {
        let size = PIXELS_AT + capacity;
        unsafe {
            let map = CreateFileMappingW(
                INVALID_HANDLE_VALUE,
                None,
                PAGE_READWRITE,
                (size as u64 >> 32) as u32,
                size as u32,
                &object_name(name, "map"),
            )?;
            if GetLastError() == ERROR_ALREADY_EXISTS {
                let _ = CloseHandle(map);
                bail!("The shared memory exists already");
            }
            let frames = Self::with_view(
                map,
                CreateEventW(None, false, false, &object_name(name, "ready")),
                CreateEventW(None, false, false, &object_name(name, "free")),
            )?;
            frames.header().magic.store(MAGIC, Ordering::Release);
            Ok(frames)
        }
    }

    /// Opens what the helper created. The name is random, and only the user
    /// whose window it shows and SYSTEM can open it.
    pub fn open(name: &str) -> ResultType<Self> {
        unsafe {
            let map = OpenFileMappingW(FILE_MAP_ALL_ACCESS.0, false, &object_name(name, "map"))?;
            let frames = Self::with_view(
                map,
                OpenEventW(EVENT_ALL_ACCESS, false, &object_name(name, "ready")),
                OpenEventW(EVENT_ALL_ACCESS, false, &object_name(name, "free")),
            )?;
            if frames.header().magic.load(Ordering::Acquire) != MAGIC {
                bail!("The capture helper is not ready");
            }
            Ok(frames)
        }
    }

    unsafe fn with_view(
        map: HANDLE,
        ready: windows::core::Result<HANDLE>,
        free: windows::core::Result<HANDLE>,
    ) -> ResultType<Self> {
        let view = MapViewOfFile(map, FILE_MAP_ALL_ACCESS, 0, 0, 0);
        let mut frames = Self {
            map,
            view: view.Value as _,
            capacity: 0,
            ready: HANDLE::default(),
            free: HANDLE::default(),
        };
        if frames.view.is_null() {
            bail!("Failed to map the shared memory: {:?}", GetLastError());
        }
        frames.ready = ready?;
        frames.free = free?;
        let mut info = MEMORY_BASIC_INFORMATION::default();
        VirtualQuery(
            Some(frames.view as _),
            &mut info,
            mem::size_of::<MEMORY_BASIC_INFORMATION>(),
        );
        if info.RegionSize <= PIXELS_AT {
            bail!("The shared memory is too small");
        }
        frames.capacity = info.RegionSize - PIXELS_AT;
        Ok(frames)
    }

    fn header(&self) -> &Header {
        unsafe { &*(self.view as *const Header) }
    }

    pub fn state(&self) -> u32 {
        self.header().state.load(Ordering::Acquire)
    }

    /// Changes all the time while the helper is alive.
    pub fn beat(&self) -> u32 {
        self.header().beat.load(Ordering::Relaxed)
    }

    pub fn stop(&self) {
        self.header().stop.store(1, Ordering::Release);
        unsafe {
            let _ = SetEvent(self.free);
        }
    }

    fn release(&self) {
        let h = self.header();
        h.taken
            .store(h.seq.load(Ordering::Acquire), Ordering::Release);
        unsafe {
            let _ = SetEvent(self.free);
        }
    }

    pub fn wait(&self, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        loop {
            let h = self.header();
            if h.seq.load(Ordering::Acquire) != h.taken.load(Ordering::Acquire) {
                return true;
            }
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return false;
            }
            unsafe {
                WaitForSingleObject(self.ready, left.as_millis().max(1) as u32);
            }
        }
    }

    // What the other process wrote is not to be trusted, so the size is
    // checked against the memory there is.
    pub fn size(&self) -> Option<(usize, usize)> {
        let h = self.header();
        let width = h.width.load(Ordering::Acquire) as usize;
        let height = h.height.load(Ordering::Acquire) as usize;
        let bytes = width.checked_mul(height)?.checked_mul(4)?;
        (bytes > 0 && bytes <= self.capacity).then_some((width, height))
    }

    fn popups(&self) -> Vec<Popup> {
        let h = self.header();
        for _ in 0..50 {
            let version = h.popup_version.load(Ordering::Acquire);
            let count = (h.popup_count.load(Ordering::Acquire) as usize).min(MAX_POPUPS);
            let list = h.popups[..count]
                .iter()
                .map(|p| {
                    let v = |i: usize| p[i].load(Ordering::Acquire);
                    Popup {
                        left: v(0),
                        top: v(1),
                        width: v(2),
                        height: v(3),
                        dx: v(4),
                        dy: v(5),
                        window: v(6),
                    }
                })
                .collect();
            if version % 2 == 0 && version == h.popup_version.load(Ordering::Acquire) {
                return list;
            }
            std::hint::spin_loop();
        }
        Vec::new()
    }

    fn set_popups(&self, popups: &[Popup]) {
        let h = self.header();
        h.popup_version.fetch_add(1, Ordering::AcqRel);
        for (slot, p) in h.popups.iter().zip(popups) {
            let values = [p.left, p.top, p.width, p.height, p.dx, p.dy, p.window];
            for (slot, value) in slot.iter().zip(values) {
                slot.store(value, Ordering::Release);
            }
        }
        h.popup_count
            .store(popups.len().min(MAX_POPUPS) as u32, Ordering::Release);
        h.popup_version.fetch_add(1, Ordering::AcqRel);
    }

    pub fn set_background(&self, on: bool) {
        self.header().background.store(on as u32, Ordering::Release);
    }

    /// The popup drawn at a point of the picture.
    pub fn popup_at(&self, x: i32, y: i32) -> Option<i64> {
        let h = self.header();
        let sx = x + h.left.load(Ordering::Acquire);
        let sy = y + h.top.load(Ordering::Acquire);
        self.popups()
            .iter()
            .find(|p| {
                let (left, top) = (p.left + p.dx, p.top + p.dy);
                sx >= left && sx < left + p.width && sy >= top && sy < top + p.height
            })
            .map(|p| p.window as i64)
    }

    pub fn has_popup(&self, window: i32) -> bool {
        self.popups().iter().any(|p| p.window == window)
    }

    /// How far a point of the picture is from the same point on the screen.
    pub fn offset_at(&self, x: i32, y: i32) -> (i32, i32) {
        let h = self.header();
        let origin = (
            h.left.load(Ordering::Acquire),
            h.top.load(Ordering::Acquire),
        );
        offset_at(&self.popups(), origin, x, y)
    }
}

impl Drop for Frames {
    fn drop(&mut self) {
        unsafe {
            if !self.view.is_null() {
                let _ = UnmapViewOfFile(MEMORY_MAPPED_VIEW_ADDRESS {
                    Value: self.view as *mut c_void,
                });
            }
            for handle in [self.map, self.ready, self.free] {
                if !handle.is_invalid() {
                    let _ = CloseHandle(handle);
                }
            }
        }
    }
}

fn object_name(name: &str, part: &str) -> HSTRING {
    HSTRING::from(format!(r"Local\{name}-{part}"))
}

// `popups` is top first.
fn offset_at(popups: &[Popup], origin: (i32, i32), x: i32, y: i32) -> (i32, i32) {
    let (sx, sy) = (x + origin.0, y + origin.1);
    for p in popups {
        let (left, top) = (p.left + p.dx, p.top + p.dy);
        if sx >= left && sx < left + p.width && sy >= top && sy < top + p.height {
            return (origin.0 - p.dx, origin.1 - p.dy);
        }
    }
    origin
}

// How far to move `start..start + len` so that it lies in `min..max`. What is
// longer than that is aligned with its start.
fn move_inside(start: i32, len: i32, min: i32, max: i32) -> i32 {
    let mut moved = start;
    if moved + len > max {
        moved = max - len;
    }
    if moved < min {
        moved = min;
    }
    moved - start
}

// How far to move each popup, top first, so that it lies in the picture. One
// over another moves along with it, and never moves the one below: a menu must
// stay where the mouse is when its submenu opens.
fn moves(popups: &[RECT], picture: &RECT) -> Vec<(i32, i32)> {
    let touch = |a: &RECT, b: &RECT| {
        a.left <= b.right && b.left <= a.right && a.top <= b.bottom && b.top <= a.bottom
    };
    let mut moves = vec![(0, 0); popups.len()];
    for (i, popup) in popups.iter().enumerate().rev() {
        // A menu can be two windows, one with a row of icons above the other.
        let (top, bottom) = popups
            .iter()
            .filter(|p| p.left == popup.left && p.right == popup.right && touch(p, popup))
            .fold((popup.top, popup.bottom), |(top, bottom), p| {
                (top.min(p.top), bottom.max(p.bottom))
            });
        let (top, bottom) = if bottom - top <= picture.bottom - picture.top {
            (top, bottom)
        } else {
            (popup.top, popup.bottom)
        };
        let (dx, dy) = (i + 1..popups.len())
            .find(|below| touch(&popups[*below], popup))
            .map_or((0, 0), |below| moves[below]);
        let width = popup.right - popup.left;
        moves[i] = (
            dx + move_inside(popup.left + dx, width, picture.left, picture.right),
            dy + move_inside(top + dy, bottom - top, picture.top, picture.bottom),
        );
    }
    moves
}

/// Reads the helper's pictures for the video service.
pub struct AppCapturer {
    frames: Arc<Frames>,
    width: usize,
    height: usize,
    // The picture waited for in `new` has not been handed out yet.
    pending: bool,
}

impl AppCapturer {
    pub fn new(frames: Arc<Frames>) -> ResultType<Self> {
        frames.header().resend.store(1, Ordering::Release);
        frames.release();
        if !frames.wait(Duration::from_secs(3)) {
            bail!("The window gives no picture");
        }
        let Some((width, height)) = frames.size() else {
            bail!("The window has no valid size");
        };
        Ok(Self {
            frames,
            width,
            height,
            pending: true,
        })
    }

    pub fn size(&self) -> (usize, usize) {
        (self.width, self.height)
    }
}

impl TraitCapturer for AppCapturer {
    fn frame<'a>(&'a mut self, timeout: Duration) -> io::Result<Frame<'a>> {
        if !mem::take(&mut self.pending) {
            self.frames.release();
            if !self.frames.wait(timeout) {
                return Err(io::ErrorKind::WouldBlock.into());
            }
        }
        if self.frames.size() != Some((self.width, self.height)) {
            return Err(io::Error::new(
                io::ErrorKind::Other,
                "SWITCH, the window has another size",
            ));
        }
        let pixels = unsafe {
            slice::from_raw_parts(
                self.frames.view.add(PIXELS_AT),
                self.width * self.height * 4,
            )
        };
        Ok(Frame::PixelBuffer(PixelBuffer::with_BGRA(
            pixels,
            self.width,
            self.height,
        )))
    }

    // Keeps the encoder on pictures in memory, and the service from trying
    // another way to capture.
    fn is_gdi(&self) -> bool {
        true
    }

    fn set_gdi(&mut self) -> bool {
        true
    }

    #[cfg(feature = "vram")]
    fn device(&self) -> scrap::AdapterDevice {
        scrap::AdapterDevice::default()
    }

    #[cfg(feature = "vram")]
    fn set_output_texture(&mut self, _texture: bool) {}
}

/// `--app-window <name> <window> <pid of the server>`
pub fn run_helper(args: &[String]) -> ResultType<()> {
    let (Some(name), Some(window), Some(server)) = (
        args.first(),
        args.get(1).and_then(|a| a.parse::<isize>().ok()),
        args.get(2).and_then(|a| a.parse::<u32>().ok()),
    ) else {
        bail!("Invalid arguments");
    };
    unsafe {
        // The manifest sets it already, except in a test build.
        let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        let _ = RoInitialize(RO_INIT_MULTITHREADED);
        let (width, height) = largest_monitor();
        let frames = Frames::create(name, width * height * 4)?;
        let res = capture(&frames, HWND(window as _), server);
        let state = if res.is_ok() {
            STATE_GONE
        } else {
            STATE_FAILED
        };
        frames.header().state.store(state, Ordering::Release);
        if res.is_err() {
            // Long enough for the server to see why it ended.
            std::thread::sleep(Duration::from_secs(1));
        }
        res
    }
}

// The widest and the highest a monitor is, with some room for borders.
unsafe fn largest_monitor() -> (usize, usize) {
    unsafe extern "system" fn add(_: HMONITOR, _: HDC, rect: *mut RECT, max: LPARAM) -> BOOL {
        let (r, max) = (&*rect, &mut *(max.0 as *mut (usize, usize)));
        let side = |a: i32, b: i32| (b - a).max(0) as usize + 64;
        max.0 = max.0.max(side(r.left, r.right));
        max.1 = max.1.max(side(r.top, r.bottom));
        TRUE
    }
    let mut max = (1920, 1080);
    let _ = EnumDisplayMonitors(None, None, Some(add), LPARAM(&mut max as *mut _ as isize));
    max
}

fn is_running(pid: u32) -> bool {
    unsafe {
        match OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) {
            Ok(process) => {
                let _ = CloseHandle(process);
                true
            }
            // Access is denied for a server that runs as SYSTEM.
            Err(e) => e.code() != ERROR_INVALID_PARAMETER.to_hresult(),
        }
    }
}

unsafe fn capture(frames: &Frames, window: HWND, server: u32) -> ResultType<()> {
    let header = frames.header();
    let arrived = CreateEventW(None, false, false, None)?;
    let mut source = Source::new(window, arrived);
    let mut popups = Popups::new(window);
    let mut last_popups: Vec<PopupImage> = Vec::new();
    let mut next_popups = Instant::now();
    let mut next_server_check = Instant::now();
    let mut dirty = false;
    header.state.store(STATE_RUNNING, Ordering::Release);
    loop {
        header.beat.fetch_add(1, Ordering::Relaxed);
        if header.stop.load(Ordering::Acquire) != 0 || !IsWindow(Some(window)).as_bool() {
            return Ok(());
        }
        if next_server_check <= Instant::now() {
            if !is_running(server) {
                return Ok(());
            }
            next_server_check = Instant::now() + Duration::from_secs(2);
        }
        dirty |= source.poll()?;
        if next_popups <= Instant::now() {
            let started = Instant::now();
            if header.background.load(Ordering::Acquire) != 0 {
                popups.leave_out_front();
            }
            let images = popups.capture();
            dirty |= images != last_popups;
            last_popups = images;
            next_popups = Instant::now() + POPUP_INTERVAL.max(started.elapsed() * 3);
        }
        let free = header.seq.load(Ordering::Acquire) == header.taken.load(Ordering::Acquire);
        if free {
            dirty |= header.resend.swap(0, Ordering::AcqRel) != 0;
            if dirty && publish(frames, &mut source, window, &last_popups)? {
                dirty = false;
            }
        }
        WaitForMultipleObjects(&[arrived, frames.free], false, 15);
    }
}

unsafe fn publish(
    frames: &Frames,
    source: &mut Source,
    window: HWND,
    images: &[PopupImage],
) -> ResultType<bool> {
    let Some((content_w, content_h)) = source.size() else {
        return Ok(false);
    };
    let width = (content_w.max(MIN_SIDE) + 1) & !1;
    let height = ((content_h.max(MIN_SIDE) + 1) & !1).min(frames.capacity / 4 / width) & !1;
    if height == 0 {
        return Ok(false);
    }
    let pixels = slice::from_raw_parts_mut(frames.view.add(PIXELS_AT), width * height * 4);
    let row = width * 4;
    let copied = content_w.min(width) * 4;
    source.read(|y, line| {
        if y < height {
            let at = y * row;
            pixels[at..at + copied].copy_from_slice(&line[..copied]);
            pixels[at + copied..at + row].fill(0);
        }
    })?;
    if content_h < height {
        pixels[content_h * row..].fill(0);
    }

    let bounds = frame_bounds(window);
    let picture = RECT {
        right: bounds.left + width as i32,
        bottom: bounds.top + height as i32,
        ..bounds
    };
    let rects: Vec<RECT> = images.iter().map(|image| image.rect).collect();
    let placed: Vec<Popup> = images
        .iter()
        .zip(moves(&rects, &picture))
        .map(|(image, (dx, dy))| Popup {
            left: image.rect.left,
            top: image.rect.top,
            width: image.rect.right - image.rect.left,
            height: image.rect.bottom - image.rect.top,
            dx,
            dy,
            window: image.window as i32,
        })
        .collect();
    // The topmost is first in the list and drawn last.
    for (image, p) in images.iter().zip(&placed).rev() {
        image.draw(
            pixels,
            width,
            height,
            p.left + p.dx - bounds.left,
            p.top + p.dy - bounds.top,
        );
    }

    let header = frames.header();
    header.width.store(width as u32, Ordering::Release);
    header.height.store(height as u32, Ordering::Release);
    header.left.store(bounds.left, Ordering::Release);
    header.top.store(bounds.top, Ordering::Release);
    frames.set_popups(&placed);
    header.seq.fetch_add(1, Ordering::AcqRel);
    let _ = SetEvent(frames.ready);
    Ok(true)
}

/// The window as it is seen, without the invisible borders for resizing.
pub fn frame_bounds(window: HWND) -> RECT {
    let mut rect = RECT::default();
    unsafe {
        if DwmGetWindowAttribute(
            window,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            &mut rect as *mut _ as _,
            mem::size_of::<RECT>() as u32,
        )
        .is_err()
        {
            let _ = GetWindowRect(window, &mut rect);
        }
    }
    rect
}

// How the window itself is captured.
enum Source {
    Wgc(Wgc),
    // Windows before 10 1903, where nothing else captures a covered window.
    Print {
        window: HWND,
        image: Option<Image>,
        next: Instant,
    },
}

impl Source {
    fn new(window: HWND, arrived: HANDLE) -> Self {
        match unsafe { Wgc::new(window, arrived) } {
            Ok(wgc) => Self::Wgc(wgc),
            Err(e) => {
                log::warn!("Windows.Graphics.Capture failed, use PrintWindow: {}", e);
                Self::Print {
                    window,
                    image: None,
                    next: Instant::now(),
                }
            }
        }
    }

    // Whether there is a new picture.
    unsafe fn poll(&mut self) -> ResultType<bool> {
        match self {
            Self::Wgc(wgc) => wgc.poll(),
            Self::Print {
                window,
                image,
                next,
            } => {
                if *next > Instant::now() || IsIconic(*window).as_bool() {
                    return Ok(false);
                }
                let started = Instant::now();
                let new = print_window(*window, frame_bounds(*window));
                *next = Instant::now() + POPUP_INTERVAL.max(started.elapsed());
                if new.is_none() || new == *image {
                    return Ok(false);
                }
                *image = new;
                Ok(true)
            }
        }
    }

    fn size(&self) -> Option<(usize, usize)> {
        match self {
            Self::Wgc(wgc) => wgc.latest.as_ref().map(|(_, w, h)| (*w, *h)),
            Self::Print { image, .. } => image.as_ref().map(|i| (i.width, i.height)),
        }
    }

    unsafe fn read(&self, mut line: impl FnMut(usize, &[u8])) -> ResultType<()> {
        match self {
            Self::Wgc(wgc) => {
                let Some((texture, width, height)) = &wgc.latest else {
                    return Ok(());
                };
                let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
                wgc.context
                    .Map(texture, 0, D3D11_MAP_READ, 0, Some(&mut mapped))?;
                for y in 0..*height {
                    line(
                        y,
                        slice::from_raw_parts(
                            (mapped.pData as *const u8).add(y * mapped.RowPitch as usize),
                            width * 4,
                        ),
                    );
                }
                wgc.context.Unmap(texture, 0);
            }
            Self::Print { image, .. } => {
                if let Some(image) = image {
                    for (y, pixels) in image.pixels.chunks_exact(image.width * 4).enumerate() {
                        line(y, pixels);
                    }
                }
            }
        }
        Ok(())
    }
}

struct Wgc {
    window: HWND,
    arrived: HANDLE,
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    pool: Direct3D11CaptureFramePool,
    session: GraphicsCaptureSession,
    // A copy the CPU can read, and its size.
    latest: Option<(ID3D11Texture2D, usize, usize)>,
}

impl Wgc {
    unsafe fn new(window: HWND, arrived: HANDLE) -> ResultType<Self> {
        if !GraphicsCaptureSession::IsSupported()? {
            bail!("not supported");
        }
        let (mut device, mut context) = (None, None);
        for driver in [D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP] {
            if D3D11CreateDevice(
                None,
                driver,
                HMODULE::default(),
                D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                None,
                D3D11_SDK_VERSION,
                Some(&mut device),
                None,
                Some(&mut context),
            )
            .is_ok()
            {
                break;
            }
        }
        let device: ID3D11Device = device.ok_or_else(|| anyhow!("no Direct3D device"))?;
        let context = context.ok_or_else(|| anyhow!("no Direct3D context"))?;
        let winrt_device: IDirect3DDevice =
            CreateDirect3D11DeviceFromDXGIDevice(&device.cast::<IDXGIDevice>()?)?.cast()?;
        let interop = factory::<GraphicsCaptureItem, IGraphicsCaptureItemInterop>()?;
        let item: GraphicsCaptureItem = interop.CreateForWindow(window)?;
        // As large as the window can get on a monitor. A frame is cut to the size of the pool, and
        // a window that does not change sends no other one after the pool is made larger.
        let (size, (width, height)) = (item.Size()?, largest_monitor());
        let size = SizeInt32 {
            Width: size.Width.max(width as i32),
            Height: size.Height.max(height as i32),
        };
        let pool = Direct3D11CaptureFramePool::CreateFreeThreaded(
            &winrt_device,
            DirectXPixelFormat::B8G8R8A8UIntNormalized,
            2,
            size,
        )?;
        let event = arrived.0 as isize;
        pool.FrameArrived(&TypedEventHandler::new(move |_, _| {
            let _ = SetEvent(HANDLE(event as _));
            Ok(())
        }))?;
        let session = pool.CreateCaptureSession(&item)?;
        // Not on every Windows version; there a border shows on the peer.
        let _ = session.SetIsBorderRequired(false);
        let _ = session.SetIsCursorCaptureEnabled(false);
        session.StartCapture()?;
        Ok(Self {
            window,
            arrived,
            device,
            context,
            pool,
            session,
            latest: None,
        })
    }

    unsafe fn poll(&mut self) -> ResultType<bool> {
        let mut latest = None;
        while let Ok(frame) = self.pool.TryGetNextFrame() {
            latest = Some(frame);
        }
        let Some(frame) = latest else {
            return Ok(false);
        };
        let size = frame.ContentSize()?;
        let texture: ID3D11Texture2D = frame
            .Surface()?
            .cast::<IDirect3DDxgiInterfaceAccess>()?
            .GetInterface()?;
        let mut desc = D3D11_TEXTURE2D_DESC::default();
        texture.GetDesc(&mut desc);
        let (width, height) = (size.Width.max(1) as u32, size.Height.max(1) as u32);
        if width > desc.Width || height > desc.Height {
            // The first frame of a new session comes at once.
            *self = Self::new(self.window, self.arrived)?;
            return Ok(false);
        }
        (desc.Width, desc.Height) = (width, height);
        let reusable = self.latest.take().filter(|(copy, _, _)| {
            let mut d = D3D11_TEXTURE2D_DESC::default();
            copy.GetDesc(&mut d);
            (d.Width, d.Height) == (desc.Width, desc.Height)
        });
        let copy = match reusable {
            Some((copy, _, _)) => copy,
            None => {
                desc.Usage = D3D11_USAGE_STAGING;
                desc.BindFlags = 0;
                desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
                desc.MiscFlags = 0;
                let mut copy = None;
                self.device.CreateTexture2D(&desc, None, Some(&mut copy))?;
                match copy {
                    Some(copy) => copy,
                    None => return Ok(false),
                }
            }
        };
        let content = D3D11_BOX {
            left: 0,
            top: 0,
            front: 0,
            right: width,
            bottom: height,
            back: 1,
        };
        self.context
            .CopySubresourceRegion(&copy, 0, 0, 0, 0, &texture, 0, Some(&content));
        self.latest = Some((copy, width as usize, height as usize));
        frame.Close()?;
        Ok(true)
    }
}

impl Drop for Wgc {
    fn drop(&mut self) {
        let _ = self.session.Close();
        let _ = self.pool.Close();
    }
}

#[derive(PartialEq)]
struct Image {
    width: usize,
    height: usize,
    pixels: Vec<u8>,
}

impl Image {
    // A menu that Direct3D draws comes out black where it is clear, around its
    // round corners. Makes the black that reaches an edge clear again, and the
    // menu solid, as there is no blur here for what is behind it.
    fn clear_black_edges(&mut self) -> bool {
        let (w, h) = (self.width, self.height);
        let mut next: Vec<usize> = (0..w * h)
            .filter(|i| i % w == 0 || i % w == w - 1 || i / w == 0 || i / w == h - 1)
            .collect();
        let mut cleared = false;
        while let Some(i) = next.pop() {
            let pixel = &mut self.pixels[i * 4..i * 4 + 4];
            if *pixel != [0, 0, 0, 255] {
                continue;
            }
            pixel[3] = 0;
            cleared = true;
            let (x, y) = (i % w, i / w);
            if x > 0 {
                next.push(i - 1);
            }
            if x + 1 < w {
                next.push(i + 1);
            }
            if y > 0 {
                next.push(i - w);
            }
            if y + 1 < h {
                next.push(i + w);
            }
        }
        for pixel in self.pixels.chunks_exact_mut(4) {
            let alpha = pixel[3] as u32;
            if (128..255).contains(&alpha) {
                for color in &mut pixel[..3] {
                    *color = (*color as u32 * 255 / alpha).min(255) as u8;
                }
                pixel[3] = 255;
            }
        }
        cleared
    }
}

// The part of the window inside `bounds`, which is on the screen.
unsafe fn print_window(window: HWND, bounds: RECT) -> Option<Image> {
    let mut rect = RECT::default();
    GetWindowRect(window, &mut rect).ok()?;
    let (w, h) = (rect.right - rect.left, rect.bottom - rect.top);
    if w <= 0 || h <= 0 || w > 16384 || h > 16384 {
        return None;
    }
    let info = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: w,
            biHeight: -h,
            biPlanes: 1,
            biBitCount: 32,
            ..Default::default()
        },
        ..Default::default()
    };
    let screen = GetDC(None);
    let dc = CreateCompatibleDC(Some(screen));
    let mut bits: *mut c_void = ptr::null_mut();
    let mut image = None;
    if let Ok(bitmap) = CreateDIBSection(Some(dc), &info, DIB_RGB_COLORS, &mut bits, None, 0) {
        let old = SelectObject(dc, bitmap.into());
        // PW_RENDERFULLCONTENT
        if PrintWindow(window, dc, PRINT_WINDOW_FLAGS(2)).as_bool() && !bits.is_null() {
            let _ = GdiFlush();
            let pixels = slice::from_raw_parts(bits as *const u8, w as usize * h as usize * 4);
            let left = (bounds.left - rect.left).clamp(0, w) as usize;
            let top = (bounds.top - rect.top).clamp(0, h) as usize;
            let right = (bounds.right - rect.left).clamp(left as i32, w) as usize;
            let bottom = (bounds.bottom - rect.top).clamp(top as i32, h) as usize;
            let mut cropped = Vec::with_capacity((right - left) * (bottom - top) * 4);
            for y in top..bottom {
                let at = y * w as usize * 4;
                cropped.extend_from_slice(&pixels[at + left * 4..at + right * 4]);
            }
            if !cropped.is_empty() {
                image = Some(Image {
                    width: right - left,
                    height: bottom - top,
                    pixels: cropped,
                });
            }
        }
        SelectObject(dc, old);
        let _ = DeleteObject(bitmap.into());
    }
    let _ = DeleteDC(dc);
    ReleaseDC(None, screen);
    image
}

#[derive(PartialEq)]
struct PopupImage {
    window: isize,
    rect: RECT,
    image: Image,
    // Its pixels have alpha, as those of a menu's shadow.
    blended: bool,
}

impl PopupImage {
    fn draw(&self, pixels: &mut [u8], width: usize, height: usize, x: i32, y: i32) {
        let row = self.image.width * 4;
        for (line, source) in self.image.pixels.chunks_exact(row).enumerate() {
            let y = y + line as i32;
            if y < 0 || y >= height as i32 {
                continue;
            }
            let skip = (-x).max(0) as usize;
            let left = x.max(0) as usize;
            if skip >= self.image.width || left >= width {
                return;
            }
            let count = (self.image.width - skip).min(width - left);
            let at = (y as usize * width + left) * 4;
            let source = &source[skip * 4..(skip + count) * 4];
            let target = &mut pixels[at..at + count * 4];
            if !self.blended {
                target.copy_from_slice(source);
                continue;
            }
            for (t, s) in target.chunks_exact_mut(4).zip(source.chunks_exact(4)) {
                let rest = 255 - s[3] as u32;
                for i in 0..3 {
                    t[i] = (s[i] as u32 + t[i] as u32 * rest / 255).min(255) as u8;
                }
            }
        }
    }
}

// Finds the menus, lists, tips and dialogs that belong to the window.
struct Popups {
    window: HWND,
    exe: String,
    // The program's other windows that were open before. One it opens later,
    // such as a picture viewer, is shown over the window.
    others: HashSet<isize>,
    // The one in front, and for how many rounds.
    front: (isize, u32),
    exes: HashMap<u32, String>,
}

impl Popups {
    fn new(window: HWND) -> Self {
        let mut popups = Self {
            window,
            exe: String::new(),
            others: HashSet::new(),
            front: (0, 0),
            exes: HashMap::new(),
        };
        popups.exe = popups.exe_of(window);
        for other in top_windows() {
            if other != window && is_app_window(other) && popups.exe_of(other) == popups.exe {
                popups.others.insert(other.0 as isize);
            }
        }
        popups
    }

    fn exe_of(&mut self, window: HWND) -> String {
        let mut pid = 0;
        unsafe { GetWindowThreadProcessId(window, Some(&mut pid)) };
        self.exes
            .entry(pid)
            .or_insert_with(|| process_exe(pid).unwrap_or_default().to_lowercase())
            .clone()
    }

    // In the background mode the other person can open more windows of the
    // program too. Those stay in front, while one that comes there because of
    // the controller is put back at once, see `win_background_input`.
    fn leave_out_front(&mut self) {
        let front = unsafe { GetAncestor(GetForegroundWindow(), GA_ROOTOWNER) };
        let id = front.0 as isize;
        self.front = if id == self.front.0 {
            (id, self.front.1.saturating_add(1))
        } else {
            (id, 1)
        };
        if self.front.1 >= 3 && front != self.window && is_app_window(front) {
            self.others.insert(id);
        }
    }

    fn belongs(&mut self, window: HWND, near: &RECT) -> bool {
        let mut root = unsafe { GetAncestor(window, GA_ROOTOWNER) };
        // The list of a drop-down box is a child of the desktop.
        if root == unsafe { GetDesktopWindow() } {
            root = window;
        }
        if root == self.window {
            return true;
        }
        if self.exe.is_empty() || self.exe_of(root) != self.exe {
            return false;
        }
        if is_app_window(root) {
            return !self.others.contains(&(root.0 as isize));
        }
        let r = frame_bounds(window);
        !is_shell(window)
            && r.left < near.right
            && r.right > near.left
            && r.top < near.bottom
            && r.bottom > near.top
    }

    fn capture(&mut self) -> Vec<PopupImage> {
        let own = frame_bounds(self.window);
        let near = RECT {
            left: own.left - 200,
            top: own.top - 200,
            right: own.right + 200,
            bottom: own.bottom + 200,
        };
        let mut images = Vec::new();
        for window in top_windows() {
            // Those below the window are hidden by it.
            if window == self.window || images.len() == MAX_POPUPS {
                break;
            }
            let ex_style = unsafe { GetWindowLongPtrW(window, GWL_EXSTYLE) } as u32;
            // Clicks go through those, such as shadows.
            if ex_style & WS_EX_TRANSPARENT.0 != 0 || !self.belongs(window, &near) {
                continue;
            }
            let rect = frame_bounds(window);
            if rect.right - rect.left < 4 || rect.bottom - rect.top < 4 {
                continue;
            }
            let Some(mut image) = (unsafe { print_window(window, rect) }) else {
                continue;
            };
            let cleared = ex_style & WS_EX_NOREDIRECTIONBITMAP.0 != 0
                && !is_app_window(window)
                && image.clear_black_edges();
            if cleared && image.pixels.chunks_exact(4).all(|p| p[3] == 0) {
                continue;
            }
            let blended = (cleared || ex_style & WS_EX_LAYERED.0 != 0)
                && image.pixels.chunks_exact(4).any(|p| p[3] != 0)
                && image.pixels.chunks_exact(4).any(|p| p[3] != 255);
            images.push(PopupImage {
                window: window.0 as isize,
                rect: RECT {
                    right: rect.left + image.width as i32,
                    bottom: rect.top + image.height as i32,
                    ..rect
                },
                image,
                blended,
            });
        }
        images
    }
}

// Visible windows, top first.
fn top_windows() -> Vec<HWND> {
    unsafe extern "system" fn add(window: HWND, list: LPARAM) -> BOOL {
        if IsWindowVisible(window).as_bool() && !IsIconic(window).as_bool() {
            let mut cloaked = 0u32;
            let _ = DwmGetWindowAttribute(
                window,
                DWMWA_CLOAKED,
                &mut cloaked as *mut _ as _,
                mem::size_of::<u32>() as u32,
            );
            if cloaked == 0 {
                (*(list.0 as *mut Vec<HWND>)).push(window);
            }
        }
        TRUE
    }
    let mut windows = Vec::new();
    unsafe {
        let _ = EnumWindows(Some(add), LPARAM(&mut windows as *mut _ as isize));
    }
    windows
}

/// Whether the window has a button in the taskbar.
pub fn is_app_window(window: HWND) -> bool {
    unsafe {
        let ex_style = GetWindowLongPtrW(window, GWL_EXSTYLE) as u32;
        ex_style & WS_EX_APPWINDOW.0 != 0
            || (ex_style & WS_EX_TOOLWINDOW.0 == 0
                && GetWindow(window, GW_OWNER).map_or(true, |owner| owner.is_invalid()))
    }
}

// Parts of the desktop, which belong to the same program as the folders.
fn is_shell(window: HWND) -> bool {
    let mut class = [0u16; 128];
    let len = unsafe { GetClassNameW(window, &mut class) };
    let class = String::from_utf16_lossy(&class[..len.max(0) as usize]);
    [
        "Shell_",
        "Progman",
        "WorkerW",
        "Xaml",
        "Windows.UI.",
        "TopLevelWindowForOverflow",
    ]
    .iter()
    .any(|prefix| class.starts_with(prefix))
}

pub fn process_exe(pid: u32) -> Option<String> {
    unsafe {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_menu_that_sticks_out_is_drawn_inside_and_clicked_where_it_is() {
        // The window is at (100, 50), 800 x 600; the menu sticks out 100 to
        // the right and 50 below.
        let dx = move_inside(800, 200, 100, 900);
        let dy = move_inside(400, 300, 50, 650);
        assert_eq!((dx, dy), (-100, -50));
        let menu = Popup {
            left: 800,
            top: 400,
            width: 200,
            height: 300,
            dx,
            dy,
            window: 1,
        };
        // The menu's corner is drawn at (600, 300) of the picture.
        let (ox, oy) = offset_at(&[menu], (100, 50), 600, 300);
        assert_eq!((600 + ox, 300 + oy), (800, 400));
        // Beside the menu the window is clicked.
        assert_eq!(offset_at(&[menu], (100, 50), 599, 300), (100, 50));
        // Larger than the window: its start stays in view.
        assert_eq!(move_inside(50, 2000, 100, 900), 50);
    }

    #[test]
    fn a_menu_stays_together_and_where_it_is_when_a_submenu_opens() {
        let rect = |left, top, width, height| RECT {
            left,
            top,
            right: left + width,
            bottom: top + height,
        };
        let picture = rect(0, 0, 900, 600);
        let (menu, icons) = (rect(350, 515, 280, 365), rect(350, 455, 280, 80));
        let elsewhere = rect(100, 590, 50, 30);
        assert_eq!(
            moves(&[elsewhere, menu, icons], &picture),
            [(0, -20), (0, -280), (0, -280)]
        );
        let submenu = rect(605, 785, 235, 155);
        assert_eq!(
            moves(&[submenu, menu, icons], &picture),
            [(0, -340), (0, -280), (0, -280)]
        );
        // With no room beside it, the submenu covers the menu.
        let submenu = rect(700, 640, 235, 100);
        assert_eq!(
            moves(&[submenu, rect(430, 515, 280, 365)], &picture),
            [(-35, -280), (0, -280)]
        );
    }

    #[test]
    fn a_popup_partly_outside_the_picture_is_cut() {
        let popup = PopupImage {
            window: 1,
            rect: RECT::default(),
            image: Image {
                width: 2,
                height: 2,
                pixels: (1..=16).collect(),
            },
            blended: false,
        };
        let mut pixels = vec![0u8; 2 * 2 * 4];
        popup.draw(&mut pixels, 2, 2, -1, 1);
        assert_eq!(pixels, [0, 0, 0, 0, 0, 0, 0, 0, 5, 6, 7, 8, 0, 0, 0, 0]);
    }

    #[test]
    fn a_menu_is_clear_around_it_and_not_in_it() {
        let (black, white) = ([0, 0, 0, 255], [255; 4]);
        let mut image = Image {
            width: 5,
            height: 5,
            pixels: (0..25)
                .flat_map(|i| {
                    let ring = i % 5 == 0 || i % 5 == 4 || i < 5 || i >= 20;
                    if ring || i == 12 {
                        black
                    } else {
                        white
                    }
                })
                .collect(),
        };
        assert!(image.clear_black_edges());
        let alpha: Vec<_> = image.pixels.chunks_exact(4).map(|p| p[3]).collect();
        assert_eq!(alpha.iter().filter(|a| **a == 0).count(), 16);
        assert_eq!(alpha[12], 255);
    }
}
