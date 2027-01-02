#![windows_subsystem = "windows"]
mod connection_layout;
mod controller;
#[cfg(debug_assertions)]
mod dev_host;
mod enhanced;
mod monitor;
mod ports;
mod subscription_ui;
mod subscriptions;
mod tabs;
#[cfg(test)]
mod test_core;
mod tooltip;
use connection_layout::ConnectionLayout;
use serde_json::{json, Value};
use std::{
    fs,
    io::{Read, Write},
    mem::*,
    net::{TcpListener, TcpStream},
    os::windows::{io::AsRawHandle, process::CommandExt},
    path::PathBuf,
    process::{Child, Command, Stdio},
    ptr::*,
    sync::{mpsc::*, Mutex, OnceLock},
    time::Duration,
};
use subscription_ui as sui;
use subscriptions::*;
use tern_engine::*;
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    Networking::WinInet::*,
    System::{JobObjects::*, LibraryLoader::*, Registry::*, Threading::*},
    UI::{HiDpi::*, Shell::*, WindowsAndMessaging::*},
};
fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}
fn data() -> PathBuf {
    static DIR: OnceLock<PathBuf> = OnceLock::new();
    DIR.get_or_init(|| {
        let root = PathBuf::from(std::env::var_os("LOCALAPPDATA").unwrap());
        let current = root.join("TernProxy");
        if !current.exists() {
            for name in ["RoamProxy", "LumeProxy"] {
                let legacy = root.join(name);
                if legacy.is_dir() {
                    return legacy;
                }
            }
        }
        current
    })
    .clone()
}
static MANAGED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
static KEY: OnceLock<String> = OnceLock::new();
fn configuration(list: &[Source]) -> (Vec<String>, String) {
    let mut b = [0u8; 32];
    let key = KEY.get_or_init(|| {
        getrandom::fill(&mut b).unwrap();
        b.iter().map(|x| format!("{x:02x}")).collect()
    });
    make_config(
        list,
        ports::active(),
        ports::sharing(),
        &ports::address(ports::controller()),
        key,
        controller::pipe(),
    )
}
fn core(list: &[Source]) -> Result<(Child, Vec<String>), String> {
    let dir = data();
    if controller::pipe().is_none() {
        ports::init()?;
    }
    let (options, config) = configuration(list);
    fs::write(dir.join("config.yaml"), config).map_err(|_| "无法写入本地配置")?;
    let mut c = Command::new(
        std::env::current_exe()
            .unwrap()
            .with_file_name("mihomo.exe"),
    )
    .arg("-d")
    .arg(&dir)
    .creation_flags(CREATE_NO_WINDOW)
    .stdout(Stdio::null())
    .stderr(Stdio::null())
    .spawn()
    .map_err(|_| "无法启动 mihomo.exe")?;
    unsafe {
        let job = CreateJobObjectW(null(), null());
        let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = zeroed();
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if SetInformationJobObject(
            job,
            JobObjectExtendedLimitInformation,
            &info as *const _ as _,
            size_of_val(&info) as _,
        ) == 0
            || AssignProcessToJobObject(job, c.as_raw_handle()) == 0
        {
            let _ = c.kill();
            return Err("无法托管内核进程".into());
        }
    }
    controller::set_child(c.id());
    Ok((c, options))
}
fn request(method: &str, path: &str, body: &str) -> Option<Box<dyn Read>> {
    let controller = ports::address(ports::controller());
    let timeout = Duration::from_secs(match path {
        "/traffic" => 4,
        p if p.starts_with("/group/") => 30,
        _ => 8,
    });
    let request = format!("{method} {path} HTTP/1.0\r\nHost: {controller}\r\nAuthorization: Bearer {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", KEY.get()?, body.len());
    if let Some(pipe) = controller::pipe() {
        return controller::send(pipe, request.as_bytes(), timeout);
    }
    let mut tcp =
        TcpStream::connect_timeout(&controller.parse().ok()?, Duration::from_millis(400)).ok()?;
    tcp.set_read_timeout(Some(timeout)).ok()?;
    tcp.write_all(request.as_bytes()).ok()?;
    Some(Box::new(tcp))
}
fn api(method: &str, path: &str, body: &str) -> Option<Value> {
    read_json(method, path, body)
}
fn read_json<T: serde::de::DeserializeOwned>(method: &str, path: &str, body: &str) -> Option<T> {
    let mut tcp = request(method, path, body)?;
    let mut buf = String::new();
    tcp.read_to_string(&mut buf).ok()?;
    let (head, s) = buf.split_once("\r\n\r\n")?;
    if !head.starts_with("HTTP/1.0 2") && !head.starts_with("HTTP/1.1 2") {
        return None;
    }
    if s.trim().is_empty() {
        serde_json::from_str("null").ok()
    } else {
        serde_json::from_str(s).ok()
    }
}
unsafe fn registry(name: &str, set: Option<&str>) -> Result<String, ()> {
    let mut k = null_mut();
    let n = wide(name);
    if RegOpenKeyExW(
        HKEY_CURRENT_USER,
        wide(r"Software\Microsoft\Windows\CurrentVersion\Internet Settings").as_ptr(),
        0,
        if set.is_some() {
            KEY_SET_VALUE
        } else {
            KEY_QUERY_VALUE
        },
        &mut k,
    ) != 0
    {
        return Err(());
    }
    let mut buf = [0u16; 2048];
    let mut len = 4096;
    let mut typ = 0;
    let code = if let Some(v) = set {
        if name == "ProxyEnable" {
            let x: u32 = if v == "1" { 1 } else { 0 };
            RegSetValueExW(k, n.as_ptr(), 0, REG_DWORD, &x as *const _ as _, 4)
        } else {
            let s = wide(v);
            RegSetValueExW(
                k,
                n.as_ptr(),
                0,
                REG_SZ,
                s.as_ptr() as _,
                (s.len() * 2) as _,
            )
        }
    } else {
        RegQueryValueExW(
            k,
            n.as_ptr(),
            null(),
            &mut typ,
            buf.as_mut_ptr() as _,
            &mut len,
        )
    };
    RegCloseKey(k);
    if code == ERROR_FILE_NOT_FOUND {
        return Ok(String::new());
    }
    if code != 0 {
        return Err(());
    }
    Ok(if typ == REG_DWORD {
        buf[0].to_string()
    } else {
        String::from_utf16_lossy(&buf[..len as usize / 2])
            .trim_end_matches('\0')
            .to_string()
    })
}
const RUN_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
// Reuse a previous installation's Run slot to avoid duplicate login launches.
unsafe fn startup_name() -> &'static str {
    for name in ["TernProxy", "RoamProxy", "LumeProxy"] {
        let mut bytes = 0;
        if RegGetValueW(
            HKEY_CURRENT_USER,
            wide(RUN_KEY).as_ptr(),
            wide(name).as_ptr(),
            RRF_RT_REG_SZ,
            null_mut(),
            null_mut(),
            &mut bytes,
        ) == ERROR_SUCCESS
        {
            return name;
        }
    }
    "TernProxy"
}
const STARTUP_ARG: &str = "--startup";

fn startup_command() -> Result<Vec<u16>, ()> {
    let exe = std::env::current_exe().map_err(|_| ())?;
    let path = exe.to_str().ok_or(())?;
    Ok(wide(&format!("\"{path}\" {STARTUP_ARG}")))
}

unsafe fn startup_enabled() -> Result<bool, ()> {
    let mut value = [0u16; 512];
    let mut bytes = size_of_val(&value) as u32;
    match RegGetValueW(
        HKEY_CURRENT_USER,
        wide(RUN_KEY).as_ptr(),
        wide(startup_name()).as_ptr(),
        RRF_RT_REG_SZ,
        null_mut(),
        value.as_mut_ptr().cast(),
        &mut bytes,
    ) {
        ERROR_FILE_NOT_FOUND => Ok(false),
        ERROR_SUCCESS => Ok(value[..bytes as usize / 2] == startup_command()?[..]),
        _ => Err(()),
    }
}

unsafe fn toggle_startup() -> Result<(), ()> {
    let key = wide(RUN_KEY);
    let name = wide(startup_name());
    let enabled = startup_enabled()?;
    let status = if enabled {
        RegDeleteKeyValueW(HKEY_CURRENT_USER, key.as_ptr(), name.as_ptr())
    } else {
        let cmd = startup_command()?;
        if cmd.len() > 260 {
            return Err(());
        }
        RegSetKeyValueW(
            HKEY_CURRENT_USER,
            key.as_ptr(),
            name.as_ptr(),
            REG_SZ,
            cmd.as_ptr().cast(),
            (cmd.len() * 2) as u32,
        )
    };
    if status == ERROR_SUCCESS && startup_enabled()? != enabled {
        Ok(())
    } else {
        Err(())
    }
}

unsafe fn owned() -> bool {
    let port = ports::active();
    port != 0
        && MANAGED.load(std::sync::atomic::Ordering::Acquire)
        && registry("ProxyServer", None).as_deref() == Ok(ports::address(port).as_str())
        && registry("ProxyEnable", None).as_deref() == Ok("1")
}
unsafe fn recover_proxy() {
    // A prior crash can leave a system proxy pointing at a dead local socket.
    // Never reclaim an address that another client is using.
    let path = data().join("previous.json");
    let Ok(bytes) = fs::read(&path) else { return };
    let Ok(record) = serde_json::from_slice::<Vec<String>>(&bytes) else {
        return;
    };
    let server = match record.len() {
        2 => ports::address(17891),
        3 => record[2].clone(),
        _ => return,
    };
    let Some(port) = ports::candidates().find(|p| ports::address(*p) == server) else {
        return;
    };
    let Ok(current) = registry("ProxyServer", None) else {
        return;
    };
    if current != server || !ports::available(port) {
        let _ = fs::remove_file(path);
        return;
    }
    let Ok(enabled) = registry("ProxyEnable", None) else {
        return;
    };
    if restore_proxy(&record, &enabled).is_ok() {
        let _ = fs::remove_file(path);
        notify_proxy();
    }
}
unsafe fn restore_proxy(old: &[String], enabled: &str) -> Result<(), ()> {
    registry(
        "ProxyEnable",
        Some(if enabled == "1" { &old[1] } else { "0" }),
    )?;
    registry("ProxyServer", Some(&old[0]))?;
    Ok(())
}
unsafe fn proxy(on: bool) -> Result<(), ()> {
    use std::sync::atomic::Ordering;
    let path = data().join("previous.json");
    let port = ports::active();
    if !on && !MANAGED.load(Ordering::Acquire) {
        return Ok(());
    }
    let server = ports::address(port);
    let prev = registry("ProxyServer", None)?;
    let enabled = registry("ProxyEnable", None)?;
    if on {
        if port == 0 {
            return Err(());
        }
        if owned() {
            return Ok(());
        }
        if !registry("AutoConfigURL", None)?.is_empty() {
            return Err(());
        }
        // Never restore a now-unserved loopback address as an enabled proxy.
        let restore = if prev == server { "0" } else { &enabled };
        fs::write(&path, json!([prev, restore, server]).to_string()).map_err(|_| ())?;
        registry("ProxyServer", Some(&server))?;
        if registry("ProxyEnable", Some("1")).is_err() {
            let _ = registry("ProxyServer", Some(&prev));
            return Err(());
        }
        MANAGED.store(true, Ordering::Release);
    } else {
        if prev == server {
            let old: Vec<String> =
                serde_json::from_slice(&fs::read(&path).map_err(|_| ())?).map_err(|_| ())?;
            if old.len() != 3 || old[2] != server {
                return Err(());
            }
            restore_proxy(&old, &enabled)?;
        }
        MANAGED.store(false, Ordering::Release);
        let _ = fs::remove_file(path);
    }
    notify_proxy();
    Ok(())
}
unsafe fn notify_proxy() {
    for opt in [39, 37] {
        InternetSetOptionW(null_mut(), opt, null(), 0);
    }
}

static UI: OnceLock<Mutex<App>> = OnceLock::new();
#[derive(PartialEq)]
enum Batch {
    Idle,
    Running,
    Refresh,
    Failed,
}

fn test_nodes(group: String) {
    let result = api(
        "GET",
        &format!(
            "/group/{group}/delay?timeout=5000&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204"
        ),
        "",
    );
    let mut a = UI.get().unwrap().lock().unwrap();
    a.batch = if result.is_some_and(|v| v.is_object()) {
        Batch::Refresh
    } else {
        Batch::Failed
    };
    let _ = a.tx.send(String::new());
}

fn node_label(name: &str) -> &str {
    name.trim_start_matches(|c| {
        matches!(c, '\u{1f1e6}'..='\u{1f1ff}' | '\u{fe0f}') || char::is_whitespace(c)
    })
}
#[derive(Clone, Copy, PartialEq)]
enum Page {
    Home,
    Nodes,
    Settings,
    Subscriptions,
    Editor,
}
enum CoreHandle {
    Owned(Child),
    #[cfg(debug_assertions)]
    Remote(u32),
}
impl CoreHandle {
    fn id(&self) -> u32 {
        match self {
            Self::Owned(c) => c.id(),
            #[cfg(debug_assertions)]
            Self::Remote(pid) => *pid,
        }
    }
    fn stopped(&mut self) -> bool {
        match self {
            Self::Owned(c) => matches!(c.try_wait(), Ok(Some(_))),
            #[cfg(debug_assertions)]
            Self::Remote(pid) => unsafe {
                let handle = OpenProcess(PROCESS_SYNCHRONIZE, 0, *pid);
                if handle.is_null() {
                    return true;
                }
                let stopped = WaitForSingleObject(handle, 0) == WAIT_OBJECT_0;
                CloseHandle(handle);
                stopped
            },
        }
    }
    fn close(&mut self) {
        match self {
            Self::Owned(c) => {
                let _ = c.kill();
            }
            #[cfg(debug_assertions)]
            Self::Remote(_) => {}
        }
    }
}
struct App {
    sub: Manager,
    catalog: tabs::Catalog,
    child: CoreHandle,
    names: Vec<String>,
    page: Page,
    start: usize,
    rows: usize,
    wheel: i32,
    hover: i32,
    tx: Sender<String>,
    state: Snapshot,
    proxy_on: bool,
    enhanced: bool,
    changing: bool,
    tunnel: bool,
    err: String,
    testing: bool,
    // Last painted latency label and button positions, shared by hit testing and animation.
    connection_layout: std::cell::Cell<ConnectionLayout>,
    batch: Batch,
    check_delays: bool,
    pressed: Option<String>,
    delay: String,
    up: String,
    down: String,
    scale: f32,
}
fn speed(x: f64) -> String {
    if x >= 1048576. {
        format!("{:.1} MB/s", x / 1048576.)
    } else {
        format!("{:.1} KB/s", x / 1024.)
    }
}
#[derive(serde::Deserialize)]
struct Rate {
    up: u64,
    down: u64,
}
fn active_page(window: isize) -> Option<Page> {
    if unsafe { IsWindowVisible(window as _) } == 0 {
        return None;
    }
    Some(UI.get()?.lock().unwrap().page)
}
// A single short-lived reader. No connection metadata is requested or retained.
fn start_traffic(window: isize) {
    use std::sync::atomic::{AtomicBool, Ordering};
    static ACTIVE: AtomicBool = AtomicBool::new(false);
    if ACTIVE.swap(true, Ordering::AcqRel) {
        return;
    }
    std::thread::spawn(move || {
        let _ = traffic(window);
        ACTIVE.store(false, Ordering::Release);
    });
}
fn traffic(window: isize) -> Option<()> {
    use std::io::{BufRead, BufReader};
    let socket = request("GET", "/traffic", "")?;
    let mut reader = BufReader::new(socket);
    let mut line = String::with_capacity(128);
    reader.read_line(&mut line).ok()?;
    if !line.contains(" 200 ") {
        return None;
    }
    loop {
        line.clear();
        if reader.read_line(&mut line).ok()? == 0 {
            return None;
        }
        if line.trim().is_empty() {
            break;
        }
    }
    let mut last = None;
    while active_page(window) == Some(Page::Home) {
        line.clear();
        if reader.read_line(&mut line).ok()? == 0 {
            break;
        }
        if active_page(window) != Some(Page::Home) {
            break;
        }
        let rate: Rate = serde_json::from_str(&line).ok()?;
        if last == Some((rate.up, rate.down)) {
            continue;
        }
        last = Some((rate.up, rate.down));
        let up = speed(rate.up as f64);
        let down = speed(rate.down as f64);
        let mut a = UI.get()?.lock().ok()?;
        if a.up == up && a.down == down {
            continue;
        }
        a.up = up;
        a.down = down;
        let dirty = a.band(116, 176);
        drop(a);
        unsafe {
            InvalidateRect(window as _, &dirty, 0);
        }
    }
    Some(())
}
fn worker(rx: Receiver<String>, window: isize) {
    loop {
        let page = active_page(window);
        let cmd = {
            let wait = match page {
                Some(Page::Home) => {
                    if !UI.get().unwrap().lock().unwrap().state.is_empty() {
                        6
                    } else {
                        1
                    }
                }
                Some(Page::Nodes) => 3,
                _ => 0,
            };
            if wait == 0 {
                let Ok(c) = rx.recv() else { break };
                c
            } else {
                match rx.recv_timeout(Duration::from_secs(wait)) {
                    Ok(x) => x,
                    Err(RecvTimeoutError::Disconnected) => break,
                    _ => String::new(),
                }
            }
        };
        let page = active_page(window);
        let finished = UI.get().unwrap().lock().unwrap().batch == Batch::Refresh;
        if cmd.is_empty() && !finished && !matches!(page, Some(Page::Nodes | Page::Home)) {
            continue;
        }
        if page == Some(Page::Home) {
            start_traffic(window)
        }
        let mut err = String::new();
        let test = cmd == "#test";
        if !test
            && !cmd.is_empty()
            && api("PUT", "/proxies/Route", &json!({"name":cmd}).to_string()).is_none()
        {
            err = "切换失败，请重试".into()
        }
        let delay = if test {
            Some(api("GET","/proxies/Route/delay?timeout=5000&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204","").and_then(|v|v["delay"].as_u64()).filter(|x|*x>0).map(|d|format!("{d} ms")).unwrap_or("超时".into()))
        } else {
            None
        };
        let snapshot = read_json::<Snapshot>("GET", "/proxies", "").filter(|s| !s.is_empty());
        let mut a = UI.get().unwrap().lock().unwrap();
        let Some(state) = snapshot else {
            // A transient controller failure does not invalidate earlier measurements.
            if finished {
                a.batch = Batch::Failed;
            }
            if let Some(d) = delay {
                a.testing = false;
                a.delay = d;
            }
            drop(a);
            if finished || test {
                unsafe {
                    InvalidateRect(window as _, null(), 0);
                }
            }
            continue;
        };
        let on = unsafe { owned() } || a.tunnel;
        let changed = a.state != state;
        let visible_change = if a.page == Page::Home {
            a.current() != actual(&state)
                || a.state.selected("Route") != state.selected("Route")
                || latency(&a.state, a.current()) != latency(&state, actual(&state))
        } else {
            changed
        };
        let redraw = visible_change || a.proxy_on != on || finished || test || !err.is_empty();
        a.proxy_on = on;
        if a.current() != actual(&state) {
            a.delay.clear()
        }
        if finished {
            a.batch = Batch::Idle;
            a.start = 0;
            a.wheel = 0;
            a.delay.clear();
        }
        if (changed || finished) && a.page == Page::Nodes && !state.is_empty() && !a.busy() {
            rank_nodes(&mut a.names, &state);
        }
        if changed {
            a.state = state;
        }
        if let Some(d) = delay {
            a.testing = false;
            a.delay = d
        }
        if !err.is_empty() {
            a.err = err
        }
        if a.check_delays && a.page == Page::Nodes && !a.busy() && a.ready() {
            unsafe {
                PostMessageW(window as _, CHECK_DELAYS, 0, 0);
            }
        }
        drop(a);
        if redraw && matches!(active_page(window), Some(Page::Home | Page::Nodes)) {
            unsafe {
                InvalidateRect(window as _, null(), 0);
            }
        }
    }
}

const SPEED_TIMER: usize = 3;
const REFRESH_TIMER: usize = 2;

unsafe fn schedule_refresh(w: HWND, sources: &[Source]) {
    KillTimer(w, REFRESH_TIMER);
    if let Some(ms) = refresh_ms(sources, now()) {
        SetTimer(w, REFRESH_TIMER, ms, None);
    }
}
#[cfg(debug_assertions)]
const DEV_RELOAD_TIMER: usize = 4;
const WIDTH: i32 = 360;
const HEIGHT: i32 = LIST_TOP + 12 * ROW + LIST_PAD;
const SWITCH_TOP: i32 = 182;
const SWITCH_HEIGHT: i32 = 44;
const SWITCH_Y: i32 = SWITCH_TOP + SWITCH_HEIGHT / 2;
const SWITCH_BOTTOM: i32 = SWITCH_TOP + SWITCH_HEIGHT;
const FOOTER_HEIGHT: i32 = 48;
const FOOTER_Y: i32 = SWITCH_BOTTOM + FOOTER_HEIGHT / 2;
fn page_height(page: Page) -> i32 {
    if page == Page::Home {
        SWITCH_BOTTOM + FOOTER_HEIGHT
    } else {
        HEIGHT
    }
}
const LIST_TOP: i32 = 92;
const LIST_PAD: i32 = 8;
const ROW: i32 = 34;
const MAX_LIST_ROWS: usize = ((HEIGHT - LIST_TOP - LIST_PAD) / ROW) as usize;
const INK: u32 = 0xf4f4f4;
const GRAY: u32 = 0xb5b5b5;
const MUTED: u32 = 0x929292;
const BG: u32 = 0x181818;
fn rgb(c: u32) -> u32 {
    c.swap_bytes() >> 8
}
// Owned by the UI thread, released whenever the tray panel is hidden.
struct Frame {
    dc: HDC,
    bitmap: HBITMAP,
    old: HGDIOBJ,
    bits: *mut u32,
    width: i32,
    height: i32,
}
impl Frame {
    unsafe fn new(target: HDC, width: i32, height: i32) -> Option<Self> {
        let mut info: BITMAPINFO = zeroed();
        info.bmiHeader = BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as _,
            biWidth: width,
            biHeight: -height,
            biPlanes: 1,
            biBitCount: 32,
            ..zeroed()
        };
        let mut bits = null_mut();
        let bitmap = CreateDIBSection(target, &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
        if bitmap.is_null() {
            return None;
        }
        let dc = CreateCompatibleDC(target);
        if dc.is_null() {
            DeleteObject(bitmap);
            return None;
        }
        let old = SelectObject(dc, bitmap);
        Some(Self {
            dc,
            bitmap,
            old,
            bits: bits.cast(),
            width,
            height,
        })
    }
}
impl Drop for Frame {
    fn drop(&mut self) {
        unsafe {
            SelectObject(self.dc, self.old);
            DeleteObject(self.bitmap);
            DeleteDC(self.dc);
        }
    }
}
type FontKey = (i32, bool, u8);
thread_local! {
    static FRAME: std::cell::RefCell<Option<Frame>> = const { std::cell::RefCell::new(None) };
    static FONTS: std::cell::RefCell<Vec<(FontKey, HFONT)>> = const { std::cell::RefCell::new(Vec::new()) };
}
fn cached_font(key: FontKey, create: impl FnOnce() -> HFONT) -> HFONT {
    FONTS.with_borrow_mut(|fonts| {
        if let Some((_, f)) = fonts.iter().find(|(k, _)| *k == key) {
            return *f;
        }
        let f = create();
        fonts.push((key, f));
        f
    })
}
thread_local! {
    static TITLE_ICON: std::cell::Cell<(i32, HICON)> = const { std::cell::Cell::new((0, null_mut())) };
}
fn release_graphics() {
    let (_, icon) = TITLE_ICON.replace((0, null_mut()));
    if !icon.is_null() {
        unsafe {
            DestroyIcon(icon);
        }
    }
    FRAME.with_borrow_mut(|f| *f = None);
    FONTS.with_borrow_mut(|fonts| {
        for (_, f) in fonts.drain(..) {
            unsafe {
                DeleteObject(f);
            }
        }
    });
}
unsafe fn product_icon(size: i32) -> HICON {
    let png: &[u8] = match size {
        ..=24 => include_bytes!("../assets/title-24.png"),
        25..=30 => include_bytes!("../assets/title-30.png"),
        31..=36 => include_bytes!("../assets/title-36.png"),
        37..=42 => include_bytes!("../assets/title-42.png"),
        43..=48 => include_bytes!("../assets/title-48.png"),
        49..=60 => include_bytes!("../assets/title-60.png"),
        61..=72 => include_bytes!("../assets/title-72.png"),
        _ => include_bytes!("../assets/title-96.png"),
    };
    CreateIconFromResourceEx(png.as_ptr(), png.len() as u32, 1, 0x30000, size, size, 0)
}

struct Paint<'a>(HDC, f32, Option<&'a Frame>);
impl Paint<'_> {
    unsafe fn title_icon(&self) -> bool {
        let size = self.px(24);
        let (cached, mut icon) = TITLE_ICON.get();
        if cached != size || icon.is_null() {
            icon = product_icon(size);
            if icon.is_null() {
                return false;
            }
            let (_, old) = TITLE_ICON.replace((size, icon));
            if !old.is_null() {
                DestroyIcon(old);
            }
        }
        DrawIconEx(
            self.0,
            self.px(20),
            self.px(12),
            icon,
            size,
            size,
            0,
            null_mut(),
            DI_NORMAL,
        ) != 0
    }
    fn px(&self, n: i32) -> i32 {
        (n as f32 * self.1).round() as i32
    }
    unsafe fn rect(&self, x: i32, y: i32, w: i32, h: i32, r: i32, c: u32) {
        let brush = GetStockObject(DC_BRUSH);
        SetDCBrushColor(self.0, rgb(c));
        let old = SelectObject(self.0, brush);
        let pen = SelectObject(self.0, GetStockObject(NULL_PEN));
        RoundRect(
            self.0,
            self.px(x),
            self.px(y),
            self.px(x + w) + 1,
            self.px(y + h) + 1,
            self.px(r * 2),
            self.px(r * 2),
        );
        SelectObject(self.0, old);
        SelectObject(self.0, pen);
    }
    unsafe fn card(&self, x: i32, y: i32, w: i32, h: i32, hover: bool) {
        self.rect(x, y, w, h, 13, if hover { 0x404040 } else { 0x303030 });
        self.rect(
            x + 1,
            y + 1,
            w - 2,
            h - 2,
            12,
            if hover { 0x303030 } else { 0x232323 },
        );
    }
    unsafe fn icon(&self, glyph: char, x: i32, y: i32, size: i32, color: u32) {
        let font = cached_font((self.px(size), false, 2), || {
            CreateFontW(
                -self.px(size),
                0,
                0,
                0,
                400,
                0,
                0,
                0,
                1,
                0,
                0,
                4,
                0,
                wide("Segoe MDL2 Assets").as_ptr(),
            )
        });
        let old = SelectObject(self.0, font);
        SetTextColor(self.0, rgb(color));
        SetBkMode(self.0, TRANSPARENT as _);
        let mut r = RECT {
            left: self.px(x - 14),
            right: self.px(x + 14),
            top: self.px(y - 14),
            bottom: self.px(y + 14),
        };
        DrawTextW(
            self.0,
            [glyph as u16].as_ptr(),
            1,
            &mut r,
            DT_VCENTER | DT_CENTER | DT_SINGLELINE,
        );
        SelectObject(self.0, old);
    }
    unsafe fn surface(&self, x: i32, y: i32, w: i32, h: i32, selected: bool) {
        self.rect(x, y, w, h, 10, if selected { 0x454545 } else { 0x383838 });
        self.rect(
            x + 1,
            y + 1,
            w - 2,
            h - 2,
            9,
            if selected { 0x303030 } else { 0x292929 },
        );
    }
    unsafe fn dot(&self, x: i32, y: i32, r: f32, c: u32) {
        self.stroke(x, y, x, y, r, c)
    }
    // Draw short, rounded strokes with a one-device-pixel antialias fringe.
    unsafe fn stroke(&self, x: i32, y: i32, u: i32, v: i32, r: f32, c: u32) {
        self.stroke_f([x as f32, y as f32, u as f32, v as f32], r, c);
    }
    unsafe fn stroke_f(&self, line: [f32; 4], radius: f32, c: u32) {
        let Some(frame) = self.2 else { return };
        GdiFlush();
        let [a, b, d, e] = line.map(|z| z * self.1);
        let r = radius * self.1;
        let (dx, dy) = (d - a, e - b);
        for j in (b.min(e) - r - 1.) as i32..=(b.max(e) + r + 1.) as i32 {
            for i in (a.min(d) - r - 1.) as i32..=(a.max(d) + r + 1.) as i32 {
                let (qx, qy) = (i as f32 + 0.5 - a, j as f32 + 0.5 - b);
                let t = ((qx * dx + qy * dy) / (dx * dx + dy * dy).max(0.01)).clamp(0., 1.);
                let alpha = (r + 0.5 - (qx - t * dx).hypot(qy - t * dy)).clamp(0., 1.);
                if alpha == 0. {
                    continue;
                }
                if i < 0 || j < 0 || i >= frame.width || j >= frame.height {
                    continue;
                }
                let pixel = frame
                    .bits
                    .add(j as usize * frame.width as usize + i as usize);
                let mut out = c;
                if alpha < 1. {
                    let base = *pixel;
                    let blend = |s: u32| {
                        ((((base >> s) & 255) as f32 * (1. - alpha)
                            + ((out >> s) & 255) as f32 * alpha)
                            .round() as u32)
                            << s
                    };
                    out = blend(0) | blend(8) | blend(16);
                }
                *pixel = out;
            }
        }
    }
    unsafe fn icon_arc(&self, x: i32, y: i32, start: f32, sweep: f32, color: u32) {
        let point = |i: usize| {
            let (sin, cos) = (start + sweep * i as f32 / 24.).sin_cos();
            (x as f32 + 7.5 * cos, y as f32 + 7.5 * sin)
        };
        let mut prev = point(0);
        for i in 1..=24 {
            let next = point(i);
            self.stroke_f([prev.0, prev.1, next.0, next.1], 0.75, color);
            prev = next;
        }
    }
    unsafe fn settings_path(&self, x: i32, y: i32, points: &[(f32, f32)]) {
        for pair in points.windows(2) {
            let (a, b) = pair[0];
            let (u, v) = pair[1];
            self.stroke_f(
                [x as f32 + a, y as f32 + b, x as f32 + u, y as f32 + v],
                0.75,
                0xd1d1d1,
            );
        }
    }
    unsafe fn startup_icon(&self, x: i32, y: i32) {
        use std::f32::consts::TAU;
        self.icon_arc(x, y, -0.16 * TAU, 0.82 * TAU, 0xd1d1d1);
        self.settings_path(x, y, &[(0., -8.), (0., -1.)]);
    }
    unsafe fn subscriptions_icon(&self, x: i32, y: i32) {
        let path = |points: &[(f32, f32)]| self.settings_path(x, y, points);
        path(&[(-4., -7.5), (4., -7.5)]);
        path(&[(-6., -4.5), (6., -4.5)]);
        path(&[
            (-6., -1.5),
            (6., -1.5),
            (7.4, -0.9),
            (8., 0.5),
            (8., 5.),
            (7.4, 6.4),
            (6., 7.),
            (-6., 7.),
            (-7.4, 6.4),
            (-8., 5.),
            (-8., 0.5),
            (-7.4, -0.9),
            (-6., -1.5),
        ]);
        path(&[(-4., 2.75), (0., 2.75)]);
    }
    unsafe fn sharing_icon(&self, x: i32, y: i32) {
        self.settings_path(x, y, &[(-6., 3.), (-6., 0.), (6., 0.), (6., 3.)]);
        self.settings_path(x, y, &[(0., -3.), (0., 0.)]);
        for (dx, dy) in [(0, -6), (-6, 6), (6, 6)] {
            self.rect(x + dx - 2, y + dy - 2, 5, 5, 1, 0xd1d1d1);
        }
    }
    unsafe fn enhanced_icon(&self, x: i32, y: i32) {
        self.settings_path(
            x,
            y,
            &[
                (0., -8.5),
                (7.5, -5.5),
                (7.5, -0.5),
                (7., 2.),
                (5.5, 4.5),
                (3., 6.8),
                (0., 8.5),
                (-3., 6.8),
                (-5.5, 4.5),
                (-7., 2.),
                (-7.5, -0.5),
                (-7.5, -5.5),
                (0., -8.5),
            ],
        );
        self.settings_path(x, y, &[(1., -4.5), (-2.5, 0.), (2.5, 0.), (-1., 4.)]);
    }
    unsafe fn info_icon(&self, x: i32, y: i32, hover: bool) {
        use std::f32::consts::TAU;
        let color = if hover { INK } else { GRAY };
        let point = |i: usize| {
            let (sin, cos) = (TAU * i as f32 / 24.).sin_cos();
            (x as f32 + 6. * cos, y as f32 + 6. * sin)
        };
        let mut prev = point(0);
        for i in 1..=24 {
            let next = point(i);
            self.stroke_f([prev.0, prev.1, next.0, next.1], 0.65, color);
            prev = next;
        }
        self.dot(x, y - 3, 0.75, color);
        self.stroke_f(
            [x as f32, y as f32 - 0.5, x as f32, y as f32 + 3.2],
            0.7,
            color,
        );
    }
    unsafe fn rate_icon(&self, x: i32, y: i32, down: bool, color: u32) {
        self.icon_arc(x, y, 0., std::f32::consts::TAU, color);
        let dy = if down { 1 } else { -1 };
        self.stroke(x, y - 4 * dy, x, y + 4 * dy, 0.7, color);
        for dx in [-3, 3] {
            self.stroke(x + dx, y + dy, x, y + 4 * dy, 0.7, color);
        }
    }
    unsafe fn speed_button(&self, x: i32, y: i32, hover: bool, busy: bool, failed: bool) {
        if hover && !busy {
            self.surface(x - 16, y - 16, 32, 32, true);
        }
        use std::f32::consts::TAU;
        let color = if failed {
            0xffaa80
        } else if hover || busy {
            INK
        } else {
            0xd1d1d1
        };
        let (start, sweep, cy) = if busy {
            static CLOCK: OnceLock<std::time::Instant> = OnceLock::new();
            let elapsed = CLOCK.get_or_init(std::time::Instant::now).elapsed();
            (
                TAU * (elapsed.as_millis() % 800) as f32 / 800.,
                TAU * 0.75,
                y,
            )
        } else {
            (TAU * 0.4, TAU * 0.7, y + 1)
        };
        self.icon_arc(x, cy, start, sweep, color);
        if !busy {
            self.stroke(x, cy + 1, x + 3, cy - 3, 0.85, color);
            self.dot(x, cy + 1, 1.35, color);
        }
    }
    unsafe fn mark(&self, x: i32, y: i32, kind: i32, c: u32) {
        let lines = match kind {
            0 => [(-5, -5, 5, 5), (-5, 5, 5, -5)],
            2 => [(-5, 0, -2, 3), (-2, 3, 5, -4)],
            d => [(-2 * d, -5, 3 * d, 0), (3 * d, 0, -2 * d, 5)],
        };
        for (a, b, u, v) in lines {
            self.stroke(x + a, y + b, x + u, y + v, 0.85, c)
        }
    }
    unsafe fn switch(&self, y: i32, on: bool) {
        self.stroke(308, y, 324, y, 10., if on { 0xe9e9e9 } else { 0x535353 });
        self.dot(
            if on { 324 } else { 308 },
            y,
            7.,
            if on { 0x181818 } else { 0xf4f4f4 },
        );
    }

    unsafe fn text_font(&self, s: &str, size: i32, bold: bool) -> HFONT {
        CreateFontW(
            -self.px(size),
            0,
            0,
            0,
            if bold { 600 } else { 400 },
            0,
            0,
            0,
            1,
            0,
            0,
            5,
            0,
            wide(if s.is_ascii() {
                "Segoe UI Variable Text"
            } else {
                "Microsoft YaHei UI"
            })
            .as_ptr(),
        )
    }
    unsafe fn label_width(&self, s: &str, size: i32, bold: bool) -> i32 {
        let font = cached_font((self.px(size), bold, s.is_ascii() as u8), || {
            self.text_font(s, size, bold)
        });
        let old = SelectObject(self.0, font);
        let text = wide(s);
        let mut extent = SIZE::default();
        GetTextExtentPoint32W(self.0, text.as_ptr(), (text.len() - 1) as i32, &mut extent);
        SelectObject(self.0, old);
        (extent.cx as f32 / self.1).ceil() as i32 + 2
    }
    unsafe fn label(
        &self,
        s: &str,
        (x, y, w): (i32, i32, i32),
        size: i32,
        bold: bool,
        c: u32,
        right: bool,
    ) {
        let f = cached_font((self.px(size), bold, s.is_ascii() as u8), || {
            self.text_font(s, size, bold)
        });
        let old = SelectObject(self.0, f);
        SetTextColor(self.0, rgb(c));
        SetBkMode(self.0, TRANSPARENT as _);
        let mut rect = RECT {
            left: self.px(x),
            right: self.px(x + w),
            top: self.px(y - 18),
            bottom: self.px(y + 18),
        };
        DrawTextW(
            self.0,
            wide(s).as_ptr(),
            -1,
            &mut rect,
            DT_VCENTER
                | DT_SINGLELINE
                | DT_NOPREFIX
                | DT_END_ELLIPSIS
                | if right { DT_RIGHT } else { 0 },
        );
        SelectObject(self.0, old);
    }
}
impl App {
    unsafe fn start_batch(&mut self, w: HWND) {
        self.check_delays = false;
        self.batch = Batch::Running;
        SetTimer(w, SPEED_TIMER, 30, None);
        let group = self.names[0].clone();
        std::thread::spawn(move || test_nodes(group));
    }
    fn busy(&self) -> bool {
        matches!(self.batch, Batch::Running | Batch::Refresh)
    }
    fn row_name(&self, row: usize) -> Option<&String> {
        self.names.get(self.start + row)
    }
    fn current(&self) -> &str {
        actual(&self.state)
    }
    fn ready(&self) -> bool {
        self.names.len() > 1 && !self.current().is_empty()
    }
    fn ping(&self, n: &str) -> String {
        latency(&self.state, n)
            .map(|x| {
                if x == 0 {
                    "超时".into()
                } else {
                    format!("{x} ms")
                }
            })
            .unwrap_or("—".into())
    }
    fn scroll(&mut self, delta: i32) {
        self.wheel += delta;
        let lines = self.wheel / 40;
        self.wheel %= 40;
        self.start = self
            .start
            .saturating_add_signed(-lines as isize)
            .min(self.names.len().saturating_sub(self.rows));
    }
    fn hit(&self, x: i32, y: i32) -> i32 {
        if y < 48 {
            return if x >= 314 {
                1
            } else if self.page != Page::Home && x < 90 {
                2
            } else if self.page == Page::Home && x >= 278 {
                9
            } else if self.page == Page::Nodes && x >= 278 {
                8
            } else if self.page == Page::Subscriptions && !self.sub.list.is_empty() && x >= 278 {
                21
            } else if self.page == Page::Subscriptions && self.sub.list.len() > 1 && x >= 242 {
                25
            } else {
                0
            };
        }
        if matches!(self.page, Page::Editor | Page::Subscriptions)
            || (self.page == Page::Settings && y >= 120)
        {
            return sui::hit(self, x, y);
        }
        if self.page == Page::Settings {
            return if (12..348).contains(&x) && (48..112).contains(&y) {
                5
            } else {
                -1
            };
        }
        if self.page == Page::Nodes {
            if (49..79).contains(&y) {
                return self.tab_hit(x);
            }
            return if (LIST_TOP..LIST_TOP + ROW * self.rows as i32).contains(&y) {
                10 + (y - LIST_TOP) / ROW
            } else {
                -1
            };
        }
        match y {
            48..=109 => self.connection_layout.get().hit(x, y),
            SWITCH_TOP..SWITCH_BOTTOM if (12..=347).contains(&x) => 4,
            _ if x >= 280 && (FOOTER_Y - 17..FOOTER_Y + 17).contains(&y) => 7,
            _ => -1,
        }
    }

    unsafe fn paint_connection(&self, g: &Paint) {
        let h = self.hover;
        // Connection and latency share a surface but keep separate click targets.
        g.card(12, 48, 336, 62, false);
        g.icon('\u{E774}', 37, 79, 22, 0x91baff);
        let name = if self.names.len() == 1 {
            "添加订阅"
        } else if self.ready() {
            node_label(self.current())
        } else {
            "等待节点…"
        };
        let delay = if self.testing {
            "检测中…".into()
        } else if self.delay.is_empty() {
            self.ping(self.current())
        } else {
            self.delay.clone()
        };
        let delay_width = g.label_width(&delay, 14, true).min(78);
        let layout = ConnectionLayout::new(g.label_width(name, 14, false), delay_width);
        self.connection_layout.set(layout);
        if h == 2 {
            g.surface(
                ConnectionLayout::LEFT,
                ConnectionLayout::TOP,
                layout.right() - ConnectionLayout::LEFT,
                ConnectionLayout::HEIGHT,
                false,
            );
        }
        g.label(
            name,
            (ConnectionLayout::NAME_X, 79, layout.name_width),
            14,
            false,
            INK,
            false,
        );
        g.mark(layout.right() - 12, 79, 1, GRAY);
        let delay_x = layout.delay_x;
        let button_x = layout.button_x;
        g.label(
            &delay,
            (delay_x, 79, delay_width),
            14,
            true,
            if delay == "超时" { 0xffaa80 } else { INK },
            false,
        );
        g.speed_button(button_x, 79, h == 3, self.testing || self.busy(), false);
    }
    unsafe fn paint_rates(&self, g: &Paint) {
        for (x, label, value, down, color) in [
            (12, "下载", &self.down, true, 0x70e1c0),
            (184, "上传", &self.up, false, 0xb59af7),
        ] {
            g.card(x, 118, 164, 56, false);
            g.rate_icon(x + 22, 135, down, color);
            g.label(label, (x + 36, 135, 92), 12, false, GRAY, false);
            let (num, unit) = value.split_once(' ').unwrap_or((value, ""));
            g.label(num, (x + 15, 157, 86), 17, true, INK, false);
            g.label(unit, (x + 94, 157, 54), 12, false, GRAY, true);
        }
    }
    unsafe fn paint_switch(&self, g: &Paint, on: bool) {
        let h = self.hover;
        g.card(12, SWITCH_TOP, 336, SWITCH_HEIGHT, h == 4);
        g.icon('\u{E839}', 36, SWITCH_Y, 16, 0xd1d1d1);
        g.label(
            if self.changing {
                "正在切换…"
            } else {
                "开启代理"
            },
            (56, SWITCH_Y, 164),
            14,
            false,
            INK,
            false,
        );
        g.switch(SWITCH_Y, on);
    }
    fn band(&self, top: i32, bottom: i32) -> RECT {
        let px = |v: i32| (v as f32 * self.scale).round() as i32;
        RECT {
            left: px(10),
            right: px(350),
            top: px(top),
            bottom: px(bottom),
        }
    }
    unsafe fn redraw_hover(&self, w: HWND, old: i32) {
        if self.page != Page::Home {
            InvalidateRect(w, null(), 0);
            return;
        }
        for id in [old, self.hover] {
            let area = match id {
                2 | 3 => self.band(47, 112),
                4 => self.band(SWITCH_TOP - 1, SWITCH_BOTTOM + 2),
                1 | 7 | 9 => {
                    InvalidateRect(w, null(), 0);
                    return;
                }
                _ => continue,
            };
            InvalidateRect(w, &area, 0);
        }
    }
    fn spinner(&self) -> Option<(i32, i32, u32, RECT)> {
        let (x, y, bg) = match self.page {
            Page::Home if self.testing || self.busy() => (
                self.connection_layout.get().button_x,
                79,
                if self.hover == 2 { 0x303030 } else { 0x232323 },
            ),
            Page::Nodes if self.busy() => (296, 24, BG),
            _ => return None,
        };
        let px = |v: i32| (v as f32 * self.scale).round() as i32;
        let area = RECT {
            left: px(x - 11),
            top: px(y - 11),
            right: px(x + 11),
            bottom: px(y + 11),
        };
        Some((x, y, bg, area))
    }
    unsafe fn paint_dirty(&self, g: &Paint, dirty: RECT) {
        if let Some((x, y, bg, area)) = self.spinner() {
            if dirty.left >= area.left
                && dirty.top >= area.top
                && dirty.right <= area.right
                && dirty.bottom <= area.bottom
            {
                g.rect(x - 11, y - 11, 22, 22, 0, bg);
                return g.speed_button(x, y, false, true, false);
            }
        }
        if self.page == Page::Home {
            let fits = |b: RECT| {
                dirty.left >= b.left
                    && dirty.right <= b.right
                    && dirty.top >= b.top
                    && dirty.bottom <= b.bottom
            };
            if fits(self.band(47, 112)) {
                return self.paint_connection(g);
            }
            if fits(self.band(116, 176)) {
                return self.paint_rates(g);
            }
            if fits(self.band(SWITCH_TOP - 1, SWITCH_BOTTOM + 2)) {
                return self.paint_switch(g, self.proxy_on);
            }
        }
        self.paint(g, self.proxy_on)
    }
    unsafe fn paint(&self, g: &Paint, on: bool) {
        let h = self.hover;
        let height = page_height(self.page);
        g.rect(0, 0, WIDTH, height, 16, 0x444444);
        g.rect(1, 1, WIDTH - 2, height - 2, 15, BG);

        if h == 1 {
            g.surface(316, 8, 32, 32, false)
        }
        g.mark(332, 24, 0, if h == 1 { INK } else { GRAY });
        if self.page != Page::Home {
            if h == 2 {
                g.surface(10, 8, 66, 32, false)
            }
            g.mark(24, 24, -1, GRAY);
            g.label("返回", (37, 24, 42), 13, false, GRAY, false);
            if matches!(self.page, Page::Editor | Page::Subscriptions) {
                sui::paint(self, g);
                return;
            }
            if self.page == Page::Settings {
                g.card(12, 120, 336, 52, h == 20);
                g.subscriptions_icon(36, 146);
                g.label("订阅管理", (56, 146, 152), 14, false, INK, false);
                g.label(
                    &format!("{} 条", self.sub.list.len()),
                    (214, 146, 89),
                    13,
                    false,
                    GRAY,
                    true,
                );
                g.mark(326, 146, 1, GRAY);
                g.label("设置", (165, 24, 80), 15, true, INK, false);
                g.card(12, 48, 336, 64, h == 5);
                g.startup_icon(36, 80);
                g.label("开机自启动", (56, 69, 180), 14, false, INK, false);
                g.label(
                    "登录后自动启动到系统托盘",
                    (56, 91, 224),
                    12,
                    false,
                    GRAY,
                    false,
                );
                g.card(12, 180, 336, 64, h == 6);
                g.enhanced_icon(36, 212);
                g.label("增强模式", (56, 212, 62), 14, false, INK, false);
                g.info_icon(130, 212, h == 26);
                g.switch(212, self.enhanced);
                if self.changing {
                    g.label("正在切换，请稍候…", (22, 266, 316), 12, false, GRAY, false);
                } else if !self.err.is_empty() {
                    g.label(&self.err, (22, 266, 316), 12, false, 0xff6058, false);
                } else if !self.enhanced {
                    g.label(
                        "首次开启需要 Windows 管理员授权",
                        (22, 266, 316),
                        12,
                        false,
                        MUTED,
                        false,
                    );
                } else if on && !self.tunnel {
                    g.label(
                        "当前使用普通模式，重新连接时重试",
                        (22, 266, 316),
                        12,
                        false,
                        MUTED,
                        false,
                    );
                } else if !on {
                    g.label("下次连接时生效", (22, 266, 316), 12, false, MUTED, false);
                }
                g.card(12, 288, 336, 64, h == 27);
                g.sharing_icon(36, 320);
                g.label("局域网共享", (56, 309, 180), 14, false, INK, false);
                g.label(
                    "同网设备可免密使用，仅在可信网络开启",
                    (56, 331, 230),
                    12,
                    false,
                    GRAY,
                    false,
                );
                g.switch(320, ports::sharing());
                if ports::sharing() && on {
                    g.label(
                        &ports::sharing_address(),
                        (22, 374, 316),
                        12,
                        false,
                        GRAY,
                        false,
                    );
                }
                match startup_enabled() {
                    Ok(v) => g.switch(80, v),
                    Err(()) => g.label("无法读取", (247, 80, 85), 13, false, GRAY, true),
                }
                return;
            }
            self.paint_tabs(g);
            g.label("选择节点", (148, 24, 100), 15, true, INK, false);
            g.speed_button(296, 24, h == 8, self.busy(), self.batch == Batch::Failed);
            for i in 0..self.rows {
                let Some(n) = self.row_name(i) else { break };
                let is_auto = self.start + i == 0;
                let y = LIST_TOP + ROW / 2 + ROW * i as i32;
                let sel = self.state.selected("Route") == n;
                let hovered = h == 10 + i as i32;
                if sel {
                    let fill = if hovered { 0x345d88 } else { 0x274c75 };
                    g.rect(10, y - 16, 340, 32, 10, fill);
                } else if is_auto {
                    g.card(10, LIST_TOP - 2, 340, ROW + 4, hovered);
                } else if hovered {
                    g.surface(10, y - 16, 340, 32, false);
                }
                if sel {
                    g.mark(26, y, 2, INK)
                } else if is_auto {
                    g.icon('\u{E945}', 26, y, 15, 0xffd166)
                }
                let title = if is_auto {
                    "自动优选"
                } else if self.catalog.scope == 0 {
                    node_label(n)
                } else {
                    node_label(n.split(" · ").next().unwrap_or(n))
                };
                let text_x = if let Some(&icon) = self.catalog.icons.get(n) {
                    g.source_icon(icon, 48, y, 15);
                    64
                } else {
                    42
                };
                g.label(title, (text_x, y, 248 - text_x), 14, sel, INK, false);
                let node = if is_auto { self.state.selected(n) } else { n };
                let color = match latency(&self.state, node) {
                    Some(0) => 0xff453a,
                    Some(_) => 0x34c759,
                    None => MUTED,
                };
                g.dot(334, y, 3., color);
                let d = match latency(&self.state, node) {
                    Some(_) => self.ping(node),
                    None if self.busy() && !self.check_delays => "测速中".into(),
                    None if self.batch == Batch::Failed => "无结果".into(),
                    None => "未测".into(),
                };
                g.label(
                    &d,
                    (250, y, 73),
                    13,
                    false,
                    if sel {
                        INK
                    } else if d == "超时" {
                        MUTED
                    } else {
                        GRAY
                    },
                    true,
                );
            }
            if self.rows < self.names.len() {
                let track = ROW * self.rows as i32;
                let thumb = (track * self.rows as i32 / self.names.len() as i32).max(20);
                let offset =
                    (track - thumb) * self.start as i32 / (self.names.len() - self.rows) as i32;
                g.rect(353, LIST_TOP + offset, 3, thumb, 2, 0x646464);
            }
            return;
        }

        let title_x = if g.title_icon() { 52 } else { 20 };
        g.label("Tern", (title_x, 24, 112 - title_x), 17, true, INK, false);
        if h == 9 {
            g.surface(280, 8, 32, 32, false)
        }
        g.icon('\u{E713}', 296, 24, 17, if h == 9 { INK } else { GRAY });
        self.paint_connection(g);
        self.paint_rates(g);
        self.paint_switch(g, on);
        let port_label = ports::label();
        g.label(
            if self.err.is_empty() {
                &port_label
            } else {
                &self.err
            },
            (20, FOOTER_Y, 254),
            12,
            false,
            if self.err.is_empty() { MUTED } else { 0xff6058 },
            false,
        );
        if h == 7 {
            g.surface(281, FOOTER_Y - 14, 67, 28, false)
        }
        let fg = if h == 7 { INK } else { GRAY };
        g.icon('\u{E7E8}', 296, FOOTER_Y, 13, fg);
        g.label("退出", (307, FOOTER_Y, 30), 12, false, fg, true);
    }
}

const TRAY: u32 = WM_APP + 10;
const CHECK_DELAYS: u32 = WM_APP + 25;
const TRAY_ID: u32 = 1;

unsafe fn pointer_on_tray(w: HWND) -> bool {
    let id = NOTIFYICONIDENTIFIER {
        cbSize: size_of::<NOTIFYICONIDENTIFIER>() as u32,
        hWnd: w,
        uID: TRAY_ID,
        ..zeroed()
    };
    let mut bounds = zeroed();
    let mut point = zeroed();
    Shell_NotifyIconGetRect(&id, &mut bounds) == 0
        && GetCursorPos(&mut point) != 0
        && PtInRect(&bounds, point) != 0
}

unsafe fn tray(w: HWND, op: u32) {
    let mut n: NOTIFYICONDATAW = zeroed();
    n.cbSize = size_of_val(&n) as _;
    n.hWnd = w;
    n.uID = TRAY_ID;
    n.uFlags = NIF_MESSAGE | NIF_TIP | NIF_ICON;
    n.uCallbackMessage = TRAY;
    let tip = wide("Tern · Mihomo");
    n.szTip[..tip.len()].copy_from_slice(&tip);
    if op == NIM_DELETE {
        Shell_NotifyIconW(op, &n);
        return;
    }
    let icon = product_icon(GetSystemMetrics(SM_CXSMICON));
    n.hIcon = if icon.is_null() {
        LoadIconW(null_mut(), IDI_APPLICATION)
    } else {
        icon
    };
    Shell_NotifyIconW(op, &n);
    if !icon.is_null() {
        DestroyIcon(n.hIcon);
    }
}
unsafe fn round_panel(w: HWND, width: i32, height: i32, scale: f32) {
    let rad = (32. * scale) as i32;
    SetWindowRgn(
        w,
        CreateRoundRectRgn(0, 0, width + 1, height + 1, rad, rad),
        1,
    );
}
unsafe fn resize_panel(w: HWND, page: Page, scale: f32) {
    let mut r: RECT = zeroed();
    if GetWindowRect(w, &mut r) == 0 {
        return;
    }
    let width = r.right - r.left;
    let height = (page_height(page) as f32 * scale).round() as i32;
    let mut top = r.bottom - height;
    let mut info: MONITORINFO = zeroed();
    info.cbSize = size_of::<MONITORINFO>() as _;
    if GetMonitorInfoW(MonitorFromWindow(w, MONITOR_DEFAULTTONEAREST), &mut info) != 0 {
        let area = info.rcWork;
        if r.top - area.top < area.bottom - r.bottom {
            top = r.top;
        }
        top = top.clamp(area.top, (area.bottom - height).max(area.top));
    }
    if SetWindowPos(
        w,
        null_mut(),
        r.left,
        top,
        width,
        height,
        SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS,
    ) != 0
    {
        round_panel(w, width, height, scale);
    }
}

unsafe fn navigate(w: HWND, page: Page) {
    tooltip::hide(w);
    let mut a = UI.get().unwrap().lock().unwrap();
    let previous = a.page;
    a.page = page;
    a.check_delays = page == Page::Nodes;
    a.pressed = None;
    a.hover = -1;
    a.wheel = 0;
    if a.page == Page::Nodes {
        a.rows = MAX_LIST_ROWS.min(a.names.len());
        if previous != Page::Nodes {
            let App { names, state, .. } = &mut *a;
            rank_nodes(names, state);
        }
        let index = a
            .names
            .iter()
            .position(|n| n == a.state.selected("Route"))
            .unwrap_or(0);
        a.start = if previous == Page::Nodes {
            0
        } else {
            index
                .saturating_sub(a.rows / 2)
                .min(a.names.len().saturating_sub(a.rows))
        };
    }
    let scale = a.scale;
    drop(a);
    if page_height(previous) != page_height(page) {
        resize_panel(w, page, scale);
    }
    if previous != page || page == Page::Nodes {
        let _ = UI.get().unwrap().lock().unwrap().tx.send(String::new());
    }
    if previous == Page::Editor {
        sui::remove_fields(w);
    }
    if page == Page::Editor {
        sui::fields(w)
    }
    InvalidateRect(w, null(), 0);
}

unsafe extern "system" fn proc(w: HWND, m: u32, k: WPARAM, l: LPARAM) -> LRESULT {
    let Some(ui) = UI.get() else {
        return DefWindowProcW(w, m, k, l);
    };
    match m {
        CHECK_DELAYS => {
            let mut a = ui.lock().unwrap();
            if a.check_delays && a.page == Page::Nodes && !a.busy() && a.ready() {
                a.check_delays = false;
                if a.names
                    .iter()
                    .skip(1)
                    .any(|n| latency(&a.state, n).is_none())
                {
                    a.start_batch(w);
                    InvalidateRect(w, null(), 0);
                }
            }
        }
        WM_TIMER if k == tooltip::TIMER => tooltip::show(w),
        0x02A3 => {
            tooltip::hide(w);
            ui.lock().unwrap().hover = -1;
            InvalidateRect(w, null(), 0);
        }
        UPDATED => {
            sui::finish(w);
            schedule_refresh(w, &ui.lock().unwrap().sub.list);
        }
        WM_CTLCOLOREDIT | WM_CTLCOLORSTATIC => {
            let dc = k as HDC;
            SetTextColor(dc, rgb(INK));
            SetBkColor(dc, rgb(BG));
            SetDCBrushColor(dc, rgb(BG));
            return GetStockObject(DC_BRUSH) as _;
        }
        WM_SHOWWINDOW => {
            if k == 0 {
                tooltip::hide(w);
                KillTimer(w, SPEED_TIMER);
                release_graphics()
            }
            PostMessageW(w, WM_APP + 24, 0, 0);
            return DefWindowProcW(w, m, k, l);
        }
        n if n == WM_APP + 24 => {
            let mut a = ui.lock().unwrap();
            if IsWindowVisible(w) != 0 {
                a.proxy_on = owned() || a.tunnel;
                if a.testing || a.busy() {
                    SetTimer(w, SPEED_TIMER, 30, None);
                }
            }
            let _ = a.tx.send(String::new());
            if IsWindowVisible(w) != 0 {
                InvalidateRect(w, null(), 0);
            }
        }
        WM_ERASEBKGND => return 1,
        WM_PAINT => {
            let mut ps = zeroed();
            let dc = BeginPaint(w, &mut ps);
            let mut r = zeroed();
            GetClientRect(w, &mut r);
            FRAME.with_borrow_mut(|cache| {
                if cache
                    .as_ref()
                    .is_none_or(|f| f.width != r.right || f.height != r.bottom)
                {
                    *cache = Frame::new(dc, r.right, r.bottom);
                }
                let Some(f) = cache.as_ref() else { return };
                {
                    let a = ui.lock().unwrap();
                    a.paint_dirty(&Paint(f.dc, a.scale, Some(f)), ps.rcPaint);
                }
                let d = ps.rcPaint;
                BitBlt(
                    dc,
                    d.left,
                    d.top,
                    d.right - d.left,
                    d.bottom - d.top,
                    f.dc,
                    d.left,
                    d.top,
                    SRCCOPY,
                );
            });
            EndPaint(w, &ps);
        }
        WM_MOUSEMOVE | WM_LBUTTONDOWN | WM_LBUTTONUP | WM_MOUSEWHEEL => {
            if m != WM_MOUSEMOVE {
                tooltip::hide(w);
            }
            if m == WM_LBUTTONDOWN {
                // Changing focus can synchronously dispatch messages to the parent.
                // Do this before taking the UI lock.
                sui::focus_at(w, l);
            }
            let mut a = ui.lock().unwrap();
            let hit = a.hit(
                ((l as i16) as f32 / a.scale) as i32,
                (((l >> 16) as i16) as f32 / a.scale) as i32,
            );
            if m == WM_MOUSEMOVE {
                if a.hover == -1 {
                    use windows_sys::Win32::UI::Input::KeyboardAndMouse::*;
                    let mut t = TRACKMOUSEEVENT {
                        cbSize: size_of::<TRACKMOUSEEVENT>() as u32,
                        dwFlags: TME_LEAVE,
                        hwndTrack: w,
                        dwHoverTime: 0,
                    };
                    TrackMouseEvent(&mut t);
                }
                if a.hover == hit {
                    return 0;
                }
                let prev = a.hover;
                a.hover = hit;
                SetCursor(LoadCursorW(
                    null_mut(),
                    if hit > 0 { IDC_HAND } else { IDC_ARROW },
                ));
                a.redraw_hover(w, prev);
                let page = a.page;
                drop(a);
                tooltip::hover(w, page, hit);
                return 0;
            } else if m == WM_LBUTTONDOWN {
                if a.page == Page::Editor {
                    windows_sys::Win32::UI::Input::KeyboardAndMouse::SetFocus(w);
                }
                a.pressed = if a.page == Page::Nodes && (10..1000).contains(&hit) {
                    a.row_name((hit - 10) as usize).cloned()
                } else {
                    None
                };
                if hit == 0 {
                    drop(a);
                    SendMessageW(w, WM_NCLBUTTONDOWN, HTCAPTION as _, l);
                    return 0;
                }
            } else {
                if m == WM_MOUSEWHEEL {
                    if a.page == Page::Subscriptions {
                        a.sub.offset = a
                            .sub
                            .offset
                            .saturating_add_signed(-((k >> 16) as i16).signum() as isize)
                            .min(a.sub.list.len().saturating_sub(sui::VISIBLE));
                        drop(a);
                        InvalidateRect(w, null(), 0);
                        return 0;
                    }
                    if a.page == Page::Nodes {
                        let mut pt = POINT {
                            x: l as i16 as _,
                            y: (l >> 16) as i16 as _,
                        };
                        ScreenToClient(w, &mut pt);
                        if pt.y as f32 / a.scale < 84. && a.catalog.overflow {
                            a.shift_tabs(-((k >> 16) as i16).signum() as isize);
                        } else {
                            a.scroll((k >> 16) as i16 as i32);
                        }
                        drop(a);
                        InvalidateRect(w, null(), 0);
                    }
                    return 0;
                }
                let id = hit;
                if id < 0 || (a.changing && id != 1 && id != 2) {
                    return 0;
                }
                a.err.clear();
                if (matches!(a.page, Page::Subscriptions | Page::Editor) && id >= 2)
                    || (a.page == Page::Settings && id == 20)
                {
                    drop(a);
                    sui::action(w, id);
                    return 0;
                }
                if a.page == Page::Nodes {
                    if id >= 1000 {
                        let scope = (id - 1000) as usize;
                        if scope == a.catalog.scope {
                            return 0;
                        }
                        a.select_source(scope);
                        drop(a);
                        navigate(w, Page::Nodes);
                        return 0;
                    }
                    if id == 6 || id == 7 {
                        a.shift_tabs(if id == 6 { -1 } else { 1 });
                        drop(a);
                        InvalidateRect(w, null(), 0);
                        return 0;
                    }
                }
                match id {
                    1 => {
                        drop(a);
                        ShowWindow(w, SW_HIDE);
                        return 0;
                    }
                    2 | 9 => {
                        let page = if a.page != Page::Home {
                            Page::Home
                        } else if id == 9 {
                            Page::Settings
                        } else if a.names.len() == 1 {
                            Page::Subscriptions
                        } else {
                            Page::Nodes
                        };
                        drop(a);
                        navigate(w, page);
                        return 0;
                    }
                    8 if a.ready() && !a.busy() => a.start_batch(w),
                    3 if a.ready() && !a.testing && !a.busy() => {
                        a.testing = true;
                        SetTimer(w, SPEED_TIMER, 30, None);
                        let _ = a.tx.send("#test".into());
                    }
                    27 if a.page == Page::Settings => ports::toggle_sharing(&mut a, w),
                    4 | 6 => enhanced::change(&mut a, w, id == 6),
                    5 => {
                        if toggle_startup().is_err() {
                            a.err = "无法更改开机自启动设置".into()
                        }
                    }
                    7 => {
                        if a.sub.working {
                            a.err = "正在更新订阅，请稍后退出".into();
                            return 0;
                        }
                        if proxy(false).is_err() {
                            a.err = "代理恢复失败，请检查系统设置".into()
                        } else {
                            drop(a);
                            DestroyWindow(w);
                            return 0;
                        }
                    }
                    10.. => {
                        let pressed = a.pressed.take();
                        if let Some(n) = a
                            .row_name(id as usize - 10)
                            .filter(|n| Some(*n) == pressed.as_ref())
                        {
                            let _ = a.tx.send(n.clone());
                            a.delay.clear();
                            drop(a);
                            navigate(w, Page::Home);
                            return 0;
                        }
                    }
                    _ => {}
                }
            }
            drop(a);
            InvalidateRect(w, null(), 0);
        }
        WM_ACTIVATE if k as u16 == WA_INACTIVE as u16 => {
            // Explorer may take focus before delivering the tray button-up.
            // Leave that click to the toggle below so it cannot reopen the panel.
            if IsWindowVisible(w) != 0 && !pointer_on_tray(w) && !ui.lock().unwrap().changing {
                ShowWindow(w, SW_HIDE);
            }
            return DefWindowProcW(w, m, k, l);
        }
        TRAY if l as u32 == WM_LBUTTONUP && IsWindowVisible(w) != 0 => {
            ShowWindow(w, SW_HIDE);
        }
        TRAY if l as u32 == WM_LBUTTONUP || l as u32 == WM_RBUTTONUP => {
            ShowWindow(w, SW_SHOW);
            SetForegroundWindow(w);
        }
        WM_KEYDOWN if k == 27 && ui.lock().unwrap().page != Page::Home => {
            sui::action(w, 2);
        }
        WM_CLOSE | WM_KEYDOWN if m == WM_CLOSE || k == 27 => {
            ShowWindow(w, SW_HIDE);
        }
        #[cfg(debug_assertions)]
        WM_TIMER if k == DEV_RELOAD_TIMER => {
            if std::env::current_exe().is_ok_and(|p| p.with_file_name("Tern.pending").is_file()) {
                let a = ui.lock().unwrap();
                if a.changing || a.sub.working || a.page == Page::Editor || a.testing || a.busy() {
                    return 0;
                }
                dev_host::request_reload(a.tunnel);
                drop(a);
                DestroyWindow(w);
            }
        }
        WM_TIMER if k == SPEED_TIMER => {
            let a = ui.lock().unwrap();
            if !a.testing && !a.busy() {
                KillTimer(w, SPEED_TIMER);
                // A failed batch can finish without changing the latency snapshot.
                InvalidateRect(w, null(), 0);
            } else if IsWindowVisible(w) != 0 {
                if let Some((_, _, _, area)) = a.spinner() {
                    InvalidateRect(w, &area, 0);
                }
            }
        }
        WM_TIMECHANGE | WM_POWERBROADCAST => {
            if m == WM_TIMECHANGE || k == PBT_APMRESUMEAUTOMATIC as usize {
                PostMessageW(w, WM_TIMER, REFRESH_TIMER, 0);
            }
            return DefWindowProcW(w, m, k, l);
        }
        WM_TIMER if k == REFRESH_TIMER => {
            let mut a = ui.lock().unwrap();
            if !a.changing && !a.sub.working && a.page != Page::Editor && !a.busy() {
                let time = now();
                if let Some(i) = a.sub.list.iter().position(|s| due(s, time)) {
                    a.sub.start(w, Change::Refresh(i));
                }
            }
            schedule_refresh(w, &a.sub.list);
        }
        WM_TIMER if k == 1 => {
            let mut a = ui.lock().unwrap();
            if a.child.stopped() {
                if owned() {
                    let _ = proxy(false);
                }
                a.tunnel = false;
                a.state = Snapshot::default();
                a.proxy_on = owned();
                KillTimer(w, 1);
                a.err = "连接服务已停止，请退出后重启".into();
                InvalidateRect(w, null(), 0);
            } else if a.tunnel && !a.changing && !enhanced::running() {
                a.tunnel = false;
                a.proxy_on = proxy(true).is_ok() && owned();
                a.err = if a.proxy_on {
                    "增强模式中断，已切换为普通模式"
                } else {
                    "增强模式中断，请重新连接"
                }
                .into();
                InvalidateRect(w, null(), 0);
            }
        }
        WM_ENDSESSION if k != 0 => {
            let _ = proxy(false);
        }
        WM_DESTROY => {
            release_graphics();
            tray(w, NIM_DELETE);
            ui.lock().unwrap().child.close();
            PostQuitMessage(0);
        }
        _ => return DefWindowProcW(w, m, k, l),
    }
    0
}
fn main() {
    if unsafe { enhanced::dispatch() } {
        return;
    }
    let startup = std::env::args_os().skip(1).any(|arg| arg == STARTUP_ARG);
    unsafe {
        SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_SYSTEM_AWARE);
        let class = wide("TernProxyPanel");
        let old = FindWindowW(class.as_ptr(), null());
        if !old.is_null() {
            if !startup {
                ShowWindow(old, SW_SHOW);
                SetForegroundWindow(old);
            }
            return;
        }
        if ["RoamProxyPanel", "LumeProxyPanel"]
            .iter()
            .any(|name| !FindWindowW(wide(name).as_ptr(), null()).is_null())
        {
            if !startup {
                MessageBoxW(
                    null_mut(),
                    wide("请先退出旧版 Roam 或 Lume，再打开 Tern。").as_ptr(),
                    wide("Tern").as_ptr(),
                    MB_ICONINFORMATION,
                );
            }
            return;
        }
        #[cfg(debug_assertions)]
        let attached = dev_host::attached();
        #[cfg(not(debug_assertions))]
        let attached = false;
        if !attached {
            recover_proxy();
        }
        let list = match subscriptions::load() {
            Ok(v) => v,
            Err(_) if attached => std::process::exit(1),
            Err(e) => {
                MessageBoxW(
                    null_mut(),
                    wide(&e).as_ptr(),
                    wide("Tern").as_ptr(),
                    MB_ICONERROR,
                );
                return;
            }
        };
        #[cfg(debug_assertions)]
        let session = if attached {
            Some(dev_host::attach(&list).unwrap_or_else(|| std::process::exit(1)))
        } else {
            None
        };
        #[cfg(not(debug_assertions))]
        let session = None;
        let (child, names, tunnel) = match session {
            Some(s) => s,
            None => match core(&list) {
                Ok((child, names)) => {
                    #[cfg(debug_assertions)]
                    if dev_host::supervisor() {
                        let _ = dev_host::run(child);
                        return;
                    }
                    (CoreHandle::Owned(child), names, false)
                }
                Err(e) => {
                    MessageBoxW(
                        null_mut(),
                        wide(&e).as_ptr(),
                        wide("Tern").as_ptr(),
                        MB_ICONERROR,
                    );
                    return;
                }
            },
        };
        let (tx, rx) = channel();
        let scale = GetDpiForSystem() as f32 / 96.;
        UI.set(Mutex::new(App {
            catalog: tabs::Catalog::new(names.clone(), &list, scale),
            sub: Manager::new(list),
            child,
            names,
            page: Page::Home,
            start: 0,
            rows: 0,
            wheel: 0,
            hover: -1,
            tx,
            state: Snapshot::default(),
            proxy_on: owned() || tunnel,
            enhanced: enhanced::preference(),
            changing: false,
            tunnel,
            err: String::new(),
            testing: false,
            connection_layout: std::cell::Cell::default(),
            batch: Batch::Idle,
            check_delays: false,
            pressed: None,
            delay: String::new(),
            up: "—".into(),
            down: "—".into(),
            scale,
        }))
        .ok();
        let h = GetModuleHandleW(null());
        let wc = WNDCLASSW {
            lpfnWndProc: Some(proc),
            hIcon: product_icon(GetSystemMetrics(SM_CXICON)),
            hInstance: h,
            lpszClassName: class.as_ptr(),
            ..zeroed()
        };
        RegisterClassW(&wc);
        let mut r: RECT = zeroed();
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &mut r as *mut _ as _, 0);
        let width = (WIDTH as f32 * scale).round() as i32;
        let height = (page_height(Page::Home) as f32 * scale).round() as i32;
        let w = CreateWindowExW(
            WS_EX_TOOLWINDOW,
            class.as_ptr(),
            wide("Tern").as_ptr(),
            WS_POPUP | WS_SYSMENU | WS_CLIPCHILDREN,
            r.right - width - 18,
            r.bottom - height - 18,
            width,
            height,
            null_mut(),
            null_mut(),
            h,
            null(),
        );
        if w.is_null() {
            if attached {
                std::process::exit(1);
            }
            return;
        }
        round_panel(w, width, height, scale);
        tooltip::init(w);
        tray(w, NIM_ADD);
        SetTimer(w, 1, 3000, None);
        schedule_refresh(w, &UI.get().unwrap().lock().unwrap().sub.list);
        #[cfg(debug_assertions)]
        if attached {
            SetTimer(w, DEV_RELOAD_TIMER, 500, None);
        }
        if !startup {
            ShowWindow(w, SW_SHOW);
            SetForegroundWindow(w);
        }
        let id = w as isize;
        std::thread::spawn(move || worker(rx, id));
        std::thread::spawn(monitor::watch);
        let mut msg = zeroed();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            if sui::key(w, &msg) {
                continue;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        #[cfg(debug_assertions)]
        if attached {
            std::process::exit(dev_host::exit_code());
        }
    }
}
