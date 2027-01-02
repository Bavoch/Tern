use super::*;
use sha2::{Digest, Sha256};
use std::sync::atomic::{AtomicBool, Ordering};
use windows_sys::Win32::{
    NetworkManagement::IpHelper::*,
    Security::{Authorization::*, *},
    System::Services::*,
};

const NAME: &str = "TernNetworkV2";
const DEVICE: &str = "Tern";
const FAILED: &str = "增强模式启动失败，请检查其他 VPN";
const STOP_ERR: &str = "未能关闭增强模式，请重试";
const INSTALL_ERR: &str = "网络服务安装失败，请重试";
const ACCESS: u32 = SERVICE_QUERY_STATUS | SERVICE_START | SERVICE_STOP;
type Result<T> = std::result::Result<T, &'static str>;
static STOP: AtomicBool = AtomicBool::new(false);

fn bridge(port: u16) -> Value {
    // No user-controlled config, file paths or controller in the privileged process.
    json!({
        "mode":"rule","ipv6":true,"log-level":"warning","find-process-mode":"always",
        "tun":{"enable":true,"device":DEVICE,"stack":"mixed","mtu":1500,
            "auto-route":true,"auto-detect-interface":true,"strict-route":true,
            "dns-hijack":["any:53","tcp://any:53"],
            "route-exclude-address":["127.0.0.0/8","10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","169.254.0.0/16","224.0.0.0/4","::1/128","fc00::/7","fe80::/10","ff00::/8"]},
        "dns":{"enable":true,"ipv6":true,"enhanced-mode":"redir-host",
            "nameserver":["https://223.5.5.5/dns-query","https://1.1.1.1/dns-query"]},
        "proxies":[{"name":"Local","type":"socks5","server":"127.0.0.1","port":port,"udp":true}],
        "rules":["PROCESS-NAME,mihomo.exe,DIRECT","DOMAIN-SUFFIX,local,DIRECT","DOMAIN-SUFFIX,localhost,DIRECT","MATCH,Local"]
    })
}

struct Service(SC_HANDLE);
impl Drop for Service {
    fn drop(&mut self) {
        unsafe {
            CloseServiceHandle(self.0);
        }
    }
}
pub(super) struct Handle(HANDLE);
impl Drop for Handle {
    fn drop(&mut self) {
        unsafe {
            CloseHandle(self.0);
        }
    }
}
unsafe fn manager(access: u32) -> Result<Service> {
    let h = OpenSCManagerW(null(), null(), access);
    if h.is_null() {
        Err(INSTALL_ERR)
    } else {
        Ok(Service(h))
    }
}
unsafe fn open(access: u32) -> Result<Service> {
    let m = manager(SC_MANAGER_CONNECT)?;
    let h = OpenServiceW(m.0, wide(NAME).as_ptr(), access);
    if h.is_null() {
        Err(INSTALL_ERR)
    } else {
        Ok(Service(h))
    }
}
impl Service {
    unsafe fn state(&self) -> Option<u32> {
        let mut s = zeroed::<SERVICE_STATUS>();
        (QueryServiceStatus(self.0, &mut s) != 0).then_some(s.dwCurrentState)
    }
    unsafe fn stop(&self) -> Result<()> {
        for _ in 0..110 {
            match self.state() {
                Some(SERVICE_STOPPED) => return Ok(()),
                Some(SERVICE_RUNNING) => {
                    ControlService(self.0, SERVICE_CONTROL_STOP, &mut zeroed());
                }
                None => break,
                _ => {}
            }
            std::thread::sleep(Duration::from_millis(150));
        }
        Err(STOP_ERR)
    }
}
unsafe fn sid() -> Result<String> {
    let mut h = null_mut();
    if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut h) == 0 {
        return Err(INSTALL_ERR);
    }
    let token = Handle(h);
    let mut buf = [0usize; 128];
    let mut len = 0;
    if GetTokenInformation(
        token.0,
        TokenUser,
        buf.as_mut_ptr().cast(),
        size_of_val(&buf) as _,
        &mut len,
    ) == 0
    {
        return Err(INSTALL_ERR);
    }
    let user = &*buf.as_ptr().cast::<TOKEN_USER>();
    let mut p = null_mut();
    if ConvertSidToStringSidW(user.User.Sid, &mut p) == 0 {
        return Err(INSTALL_ERR);
    }
    let s = string(p);
    LocalFree(p.cast());
    Ok(s)
}
unsafe fn string(p: *const u16) -> String {
    let mut n = 0;
    while *p.add(n) != 0 {
        n += 1;
    }
    String::from_utf16_lossy(std::slice::from_raw_parts(p, n))
}
unsafe fn folder() -> Result<PathBuf> {
    let mut p = null_mut();
    if SHGetKnownFolderPath(&FOLDERID_ProgramFiles, 0, null_mut(), &mut p) < 0 {
        return Err(INSTALL_ERR);
    }
    let dir = PathBuf::from(string(p)).join(NAME);
    windows_sys::Win32::System::Com::CoTaskMemFree(p.cast());
    Ok(dir)
}
unsafe fn install(user: &str) -> Result<()> {
    if !user.starts_with("S-1-") || !user[4..].bytes().all(|c| c == b'-' || c.is_ascii_digit()) {
        return Err(INSTALL_ERR);
    }
    let sd = wide(&format!("D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;LCRPWP;;;{user})"));
    let mut desc = null_mut();
    if ConvertStringSecurityDescriptorToSecurityDescriptorW(sd.as_ptr(), 1, &mut desc, null_mut())
        == 0
    {
        return Err(INSTALL_ERR);
    }
    let source = std::env::current_exe().map_err(|_| INSTALL_ERR)?;
    let bytes = fs::read(source.with_file_name("mihomo.exe")).map_err(|_| INSTALL_ERR)?;
    if format!("{:X}", Sha256::digest(&bytes))
        != "91252A65F22B21FE9185872F38B58E793C994BD2A3749DF2327612C827EEF292"
    {
        return Err("内核版本不匹配");
    }
    let m = manager(SC_MANAGER_CREATE_SERVICE)?;
    let dir = folder()?;
    // Upgrade the stopped pre-LAN service without replacing its ACL or core.
    if let Ok(service) = open(SERVICE_ALL_ACCESS) {
        if service.state() != Some(SERVICE_STOPPED) {
            return Err(STOP_ERR);
        }
        let tmp = dir.join("TernNetwork.new");
        fs::write(&tmp, fs::read(source).map_err(|_| INSTALL_ERR)?)
            .and_then(|_| fs::rename(tmp, dir.join("TernNetwork.exe")))
            .and_then(|_| fs::write(dir.join("lan-v1"), b"1"))
            .map_err(|_| INSTALL_ERR)?;
        return Ok(());
    }
    // Only install into a freshly created directory under Program Files.
    fs::create_dir(&dir).map_err(|_| INSTALL_ERR)?;
    let exe = dir.join("TernNetwork.exe");
    let result = (|| {
        // Create with inherited Program Files permissions, never copy a portable file ACL.
        fs::write(&exe, fs::read(source).map_err(|_| INSTALL_ERR)?).map_err(|_| INSTALL_ERR)?;
        fs::write(dir.join("mihomo.exe"), bytes).map_err(|_| INSTALL_ERR)?;
        fs::write(dir.join("lan-v1"), b"1").map_err(|_| INSTALL_ERR)?;
        let cmd = wide(&format!("\"{}\" --network-service", exe.display()));
        let raw = CreateServiceW(
            m.0,
            wide(NAME).as_ptr(),
            wide("Tern Network").as_ptr(),
            SERVICE_ALL_ACCESS,
            SERVICE_WIN32_OWN_PROCESS,
            SERVICE_DEMAND_START,
            SERVICE_ERROR_NORMAL,
            cmd.as_ptr(),
            null(),
            null_mut(),
            null(),
            null(),
            null(),
        );
        if raw.is_null() {
            return Err(INSTALL_ERR);
        }
        let svc = Service(raw);
        if SetServiceObjectSecurity(svc.0, DACL_SECURITY_INFORMATION, desc) == 0 {
            DeleteService(svc.0);
            return Err(INSTALL_ERR);
        }
        Ok(())
    })();
    LocalFree(desc);
    if result.is_err() {
        let _ = fs::remove_file(dir.join("lan-v1"));
        let _ = fs::remove_file(exe);
        let _ = fs::remove_file(dir.join("mihomo.exe"));
        let _ = fs::remove_dir(dir);
    }
    result
}
unsafe fn uninstall() -> Result<()> {
    let dir = folder()?;
    let svc = open(SERVICE_ALL_ACCESS)?;
    if svc.state() != Some(SERVICE_STOPPED) || DeleteService(svc.0) == 0 {
        return Err(STOP_ERR);
    }
    drop(svc);
    for name in [
        "TernNetwork.exe",
        "mihomo.exe",
        "cache.db",
        "lan-v1",
        "TernNetwork.new",
    ] {
        let path = dir.join(name);
        if path.exists() {
            fs::remove_file(path).map_err(|_| STOP_ERR)?;
        }
    }
    fs::remove_dir(dir).map_err(|_| STOP_ERR)
}
pub unsafe fn dispatch() -> bool {
    let args: Vec<_> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("--network-service") => {
            let mut n = wide(NAME);
            let table = [
                SERVICE_TABLE_ENTRYW {
                    lpServiceName: n.as_mut_ptr(),
                    lpServiceProc: Some(service_main),
                },
                zeroed(),
            ];
            StartServiceCtrlDispatcherW(table.as_ptr());
            true
        }
        Some("--install-network") => {
            std::process::exit(if args.get(2).is_some_and(|s| install(s).is_ok()) {
                0
            } else {
                1
            })
        }
        Some("--remove-network") => std::process::exit(if uninstall().is_ok() { 0 } else { 1 }),
        _ => false,
    }
}
unsafe fn ensure() -> Result<Service> {
    if let Ok(s) = open(ACCESS) {
        if folder()?.join("lan-v1").exists() {
            return Ok(s);
        }
    }
    let file = wide(
        &std::env::current_exe()
            .map_err(|_| INSTALL_ERR)?
            .to_string_lossy(),
    );
    let params = wide(&format!("--install-network {}", sid()?));
    let verb = wide("runas");
    let mut info = SHELLEXECUTEINFOW {
        cbSize: size_of::<SHELLEXECUTEINFOW>() as _,
        fMask: SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC,
        lpVerb: verb.as_ptr(),
        lpFile: file.as_ptr(),
        lpParameters: params.as_ptr(),
        nShow: SW_HIDE,
        ..zeroed()
    };
    if ShellExecuteExW(&mut info) == 0 {
        return Err(if GetLastError() == ERROR_CANCELLED {
            "已取消授权，增强模式未开启"
        } else {
            INSTALL_ERR
        });
    }
    let h = Handle(info.hProcess);
    if WaitForSingleObject(h.0, 30000) != WAIT_OBJECT_0 {
        return Err(INSTALL_ERR);
    }
    if !folder()?.join("lan-v1").exists() {
        return Err(INSTALL_ERR);
    }
    open(ACCESS)
}

unsafe extern "system" fn control(code: u32) {
    if matches!(code, SERVICE_CONTROL_STOP | SERVICE_CONTROL_SHUTDOWN) {
        STOP.store(true, Ordering::Release)
    }
}
unsafe fn adapter() -> bool {
    let mut row = zeroed::<MIB_IF_ROW2>();
    ConvertInterfaceAliasToLuid(wide(DEVICE).as_ptr(), &mut row.InterfaceLuid) == 0
        && GetIfEntry2(&mut row) == 0
        && row.OperStatus == 1
}
unsafe fn routed() -> bool {
    let mut index = 0;
    let mut luid = zeroed();
    if ConvertInterfaceAliasToLuid(wide(DEVICE).as_ptr(), &mut luid) != 0
        || ConvertInterfaceLuidToIndex(&luid, &mut index) != 0
    {
        return false;
    }
    let mut table = null_mut();
    if GetIpForwardTable2(2, &mut table) != 0 {
        return false;
    }
    let routes = std::slice::from_raw_parts((*table).Table.as_ptr(), (*table).NumEntries as usize);
    // Auto-route may use a collection of public prefixes to exclude LAN ranges.
    let ok = routes
        .iter()
        .any(|r| r.InterfaceIndex == index && r.DestinationPrefix.PrefixLength <= 8);
    FreeMibTable(table.cast());
    ok
}
pub(super) fn socks_ready(port: u16) -> bool {
    let timeout = Duration::from_millis(450);
    let Ok(mut stream) = TcpStream::connect_timeout(&([127, 0, 0, 1], port).into(), timeout) else {
        return false;
    };
    let mut response = [0; 2];
    stream.set_read_timeout(Some(timeout)).is_ok()
        && stream.set_write_timeout(Some(timeout)).is_ok()
        && stream.write_all(&[5, 1, 0]).is_ok()
        && stream.read_exact(&mut response).is_ok()
        && response == [5, 0]
}
unsafe extern "system" fn service_main(count: u32, args: *mut *mut u16) {
    let h = RegisterServiceCtrlHandlerW(wide(NAME).as_ptr(), Some(control));
    if h.is_null() {
        return;
    }
    let report = |state, code| {
        let running = state == SERVICE_RUNNING;
        let status = SERVICE_STATUS {
            dwServiceType: SERVICE_WIN32_OWN_PROCESS,
            dwCurrentState: state,
            dwControlsAccepted: if running {
                SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN
            } else {
                0
            },
            dwWin32ExitCode: code,
            dwWaitHint: if state == SERVICE_START_PENDING {
                16000
            } else {
                0
            },
            ..zeroed()
        };
        SetServiceStatus(h, &status);
    };
    report(SERVICE_START_PENDING, 0);
    let ok = count == 4
        && run_bridge(
            string(*args.add(1)),
            string(*args.add(2)),
            string(*args.add(3)),
            || report(SERVICE_RUNNING, 0),
        )
        .is_some();
    report(
        SERVICE_STOPPED,
        if ok { 0 } else { ERROR_SERVICE_SPECIFIC_ERROR },
    );
}
pub(super) unsafe fn isolated_core(
    executable: PathBuf,
    dir: &std::path::Path,
    config: &str,
) -> Option<(Handle, Child)> {
    let job = Handle(CreateJobObjectW(null(), null()));
    let mut info = zeroed::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>();
    info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if SetInformationJobObject(
        job.0,
        JobObjectExtendedLimitInformation,
        &info as *const _ as _,
        size_of_val(&info) as _,
    ) == 0
    {
        return None;
    }
    let mut child = Command::new(executable)
        .current_dir(dir)
        .arg("-d")
        .arg(dir)
        .args(["-f", "-"])
        .creation_flags(CREATE_NO_WINDOW)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    if AssignProcessToJobObject(job.0, child.as_raw_handle()) == 0 {
        let _ = child.kill();
        return None;
    }
    child.stdin.take()?.write_all(config.as_bytes()).ok()?;
    Some((job, child))
}
unsafe fn run_bridge(
    ui: String,
    core: String,
    selected: String,
    ready: impl FnOnce(),
) -> Option<()> {
    let watch = |pid: String| {
        let h = OpenProcess(PROCESS_SYNCHRONIZE, 0, pid.parse().ok()?);
        (!h.is_null()).then_some(Handle(h))
    };
    let port = selected.parse::<u16>().ok()?;
    if !ports::candidates().any(|p| p == port) {
        return None;
    }
    let ui = watch(ui)?;
    let pid = core.parse().ok()?;
    let core = watch(core)?;
    if !bridge_ready(pid, port) {
        return None;
    }
    let alive = || {
        !STOP.load(Ordering::Acquire)
            && [ui.0, core.0]
                .iter()
                .all(|h| WaitForSingleObject(*h, 0) == WAIT_TIMEOUT)
    };
    if !alive() || adapter() {
        return None;
    }
    let dir = folder().ok()?;
    let (job, mut child) = isolated_core(dir.join("mihomo.exe"), &dir, &bridge(port).to_string())?;
    let mut notify = Some(ready);
    let deadline = std::time::Instant::now() + Duration::from_secs(12);
    let mut ticks = 0u64;
    let mut healthy = 0u64;
    let mut misses = 0;
    while alive() {
        if notify.is_some() && std::time::Instant::now() >= deadline {
            return None;
        }
        if child.try_wait().ok()?.is_some() {
            return None;
        }
        if notify.is_some() || ticks.is_multiple_of(10) {
            if adapter() && routed() && bridge_ready(pid, port) {
                misses = 0;
                healthy += 1;
                if healthy >= 4 {
                    if let Some(f) = notify.take() {
                        f();
                    }
                }
            } else {
                healthy = 0;
                misses += 1;
                if notify.is_none() && misses >= 2 {
                    return None;
                }
            }
        }
        ticks += 1;
        std::thread::sleep(Duration::from_millis(150));
    }
    drop(job);
    let _ = child.wait();
    Some(())
}

// Windows reports dual-stack wildcard sockets in the IPv6 table.
fn listener(pid: u32, port: u16, tcp: bool, shared: bool) -> bool {
    use windows_sys::Win32::Networking::WinSock::{AF_INET, AF_INET6};
    for family in [AF_INET, AF_INET6] {
        if !shared && family == AF_INET6 {
            break;
        }
        unsafe {
            let query = |buffer, size| {
                if tcp {
                    GetExtendedTcpTable(
                        buffer,
                        size,
                        0,
                        family.into(),
                        TCP_TABLE_OWNER_PID_LISTENER,
                        0,
                    )
                } else {
                    GetExtendedUdpTable(buffer, size, 0, family.into(), UDP_TABLE_OWNER_PID, 0)
                }
            };
            let mut size = 0;
            query(null_mut(), &mut size);
            size += 128;
            let mut words = vec![0u32; (size as usize).div_ceil(4)];
            if query(words.as_mut_ptr().cast(), &mut size) != 0 {
                continue;
            }
            macro_rules! owns {
                ($row:ty, $address:expr) => {{
                    let count = words[0] as usize;
                    if count > (words.len() - 1) * 4 / size_of::<$row>() {
                        return false;
                    }
                    let rows =
                        std::slice::from_raw_parts(words.as_ptr().add(1).cast::<$row>(), count);
                    rows.iter().any(|r| {
                        r.dwOwningPid == pid
                            && u16::from_be(r.dwLocalPort as u16) == port
                            && $address(r)
                    })
                }};
            }
            let ip = if shared {
                0
            } else {
                u32::from_ne_bytes([127, 0, 0, 1])
            };
            let found = match (tcp, family) {
                (true, AF_INET) => owns!(MIB_TCPROW_OWNER_PID, |r: &MIB_TCPROW_OWNER_PID| r
                    .dwLocalAddr
                    == ip),
                (false, AF_INET) => owns!(MIB_UDPROW_OWNER_PID, |r: &MIB_UDPROW_OWNER_PID| r
                    .dwLocalAddr
                    == ip),
                (true, _) => owns!(MIB_TCP6ROW_OWNER_PID, |r: &MIB_TCP6ROW_OWNER_PID| r
                    .ucLocalAddr
                    == [0; 16]),
                (false, _) => owns!(MIB_UDP6ROW_OWNER_PID, |r: &MIB_UDP6ROW_OWNER_PID| r
                    .ucLocalAddr
                    == [0; 16]),
            };
            if found {
                return true;
            }
        }
    }
    false
}
pub(super) fn udp_listener(pid: u32, port: u16) -> bool {
    listener(pid, port, false, false) || listener(pid, port, false, true)
}
pub(super) fn port_listener(pid: u32, port: u16) -> bool {
    listener(pid, port, true, false) || listener(pid, port, true, true)
}
pub(super) fn ready(pid: u32, port: u16, shared: bool) -> bool {
    listener(pid, port, true, shared) && listener(pid, port, false, shared) && socks_ready(port)
}
fn bridge_ready(pid: u32, port: u16) -> bool {
    ready(pid, port, false) || ready(pid, port, true)
}
pub fn preference() -> bool {
    fs::read(data().join("enhanced")).is_ok_and(|v| v == b"1")
}
fn save(enabled: bool) -> Result<()> {
    let tmp = data().join("enhanced.tmp");
    fs::write(&tmp, if enabled { b"1" } else { b"0" })
        .and_then(|_| fs::rename(tmp, data().join("enhanced")))
        .map_err(|_| "无法保存增强模式设置")
}
pub unsafe fn running() -> bool {
    open(SERVICE_QUERY_STATUS).is_ok_and(|s| s.state() == Some(SERVICE_RUNNING))
}
unsafe fn start(s: &Service, pid: u32) -> Result<()> {
    let port = ports::active();
    if s.state() != Some(SERVICE_STOPPED) || !bridge_ready(pid, port) {
        return Err(FAILED);
    }
    #[cfg(debug_assertions)]
    let ui = wide(&crate::dev_host::owner().to_string());
    #[cfg(not(debug_assertions))]
    let ui = wide(&std::process::id().to_string());
    let child = wide(&pid.to_string());
    let selected = wide(&port.to_string());
    if StartServiceW(
        s.0,
        3,
        [ui.as_ptr(), child.as_ptr(), selected.as_ptr()].as_ptr(),
    ) == 0
    {
        return Err(FAILED);
    }
    for _ in 0..100 {
        match s.state() {
            Some(SERVICE_RUNNING) => return Ok(()),
            Some(SERVICE_STOPPED) => return Err(FAILED),
            _ => std::thread::sleep(Duration::from_millis(150)),
        }
    }
    s.stop()?;
    Err(FAILED)
}

const PROXY_ERR: &str = "无法切换，请检查系统代理设置";
#[derive(Clone, Copy)]
struct Network {
    enabled: bool,
    active: bool,
    connected: bool,
    pid: u32,
}
impl Network {
    fn target(&self, settings: bool) -> (bool, bool) {
        // Changing a preference never implicitly connects a disconnected client.
        if settings {
            (self.connected, !self.enabled)
        } else {
            (!self.connected, self.enabled)
        }
    }
    unsafe fn apply(&mut self, settings: bool) -> Result<()> {
        let (connect, enhanced) = self.target(settings);
        let service = if enhanced && (connect || settings) {
            Some(ensure()?)
        } else {
            None
        };
        if connect && !self.connected {
            ports::activate(self.pid)?;
        }
        let port = ports::active();
        if connect && (!port_listener(self.pid, port) || !socks_ready(port)) {
            return Err("线路还未就绪，请稍后重试");
        }
        if connect && enhanced && !self.active {
            let svc = service.as_ref().unwrap();
            if let Err(e) = start(svc, self.pid) {
                if !self.connected
                    && e == FAILED
                    && port_listener(self.pid, port)
                    && !running()
                    && proxy(true).is_ok()
                {
                    return Err("增强模式不可用，已用普通模式连接");
                }
                return Err(e);
            }
            self.active = true;
            if owned() && proxy(false).is_err() {
                svc.stop()?;
                self.active = false;
                return Err(PROXY_ERR);
            }
        } else if !connect || !enhanced {
            if connect || owned() {
                proxy(connect).map_err(|_| PROXY_ERR)?;
            }
            if self.active {
                open(ACCESS).map_err(|_| STOP_ERR)?.stop()?;
                self.active = false;
            }
        }
        if settings {
            self.enabled = enhanced;
            save(enhanced)?;
        }
        Ok(())
    }
}
pub unsafe fn change(a: &mut App, w: HWND, settings: bool) {
    if a.changing {
        return;
    }
    let connected = owned() || a.tunnel;
    if a.sub.working {
        a.err = "正在更新订阅，请稍后重试".into();
        return;
    }
    if !settings && !connected && !a.ready() {
        a.err = if a.names.len() < 2 {
            "请先添加订阅"
        } else {
            "请等待线路就绪"
        }
        .into();
        return;
    }
    a.changing = true;
    let mut net = Network {
        enabled: a.enhanced,
        active: a.tunnel,
        connected,
        pid: a.child.id(),
    };
    let window = w as isize;
    std::thread::spawn(move || {
        let mut result = net.apply(settings);
        if !net.active && !owned() && ports::active() != 0 {
            if let Err(e) = ports::release(net.pid) {
                result = Err(e)
            }
        }
        let mut a = UI.get().unwrap().lock().unwrap();
        a.changing = false;
        a.enhanced = net.enabled;
        a.tunnel = net.active;
        a.proxy_on = owned() || a.tunnel;
        a.err = result.err().unwrap_or("").into();
        drop(a);
        InvalidateRect(window as _, null(), 0);
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn connection_and_preference_are_independent() {
        for enabled in [false, true] {
            for connected in [false, true] {
                let n = Network {
                    enabled,
                    connected,
                    active: enabled && connected,
                    pid: 0,
                };
                assert_eq!(n.target(true), (connected, !enabled));
                assert_eq!(n.target(false), (!connected, enabled));
            }
        }
    }
    #[test]
    fn fixed_bridge() {
        let c = bridge(ports::DEFAULT);
        assert_eq!(c["proxies"][0]["udp"], true);
        assert_eq!(c["proxies"][0]["port"], ports::DEFAULT);
        assert_eq!(c["rules"][0], "PROCESS-NAME,mihomo.exe,DIRECT");
        assert!(c.get("external-controller").is_none());
        assert_eq!(c["tun"]["auto-route"], true);
        assert_eq!(c["tun"]["dns-hijack"].as_array().unwrap().len(), 2);
    }
    #[test]
    fn validate_configs_offline() {
        let sample = Source {
            nodes: vec![
                json!({"name":"Example","type":"socks5","server":"192.0.2.1","port":1080,"udp":true}),
            ].into(),
            ..Default::default()
        };
        for s in [
            bridge(ports::DEFAULT).to_string(),
            configuration(&[sample]).1,
            configuration(&[]).1,
        ] {
            let mut core = crate::test_core::TestCore::start(&s, true);
            assert!(core.child.wait().unwrap().success());
        }
    }
}

#[cfg(test)]
mod loopback {
    use super::*;
    use crate::test_core::TestCore;
    use std::net::UdpSocket;
    fn launch(mut config: Value) -> (TestCore, u16) {
        let port = TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        config["mixed-port"] = json!(port);
        config["tun"] = json!({"enable":false});
        config["dns"] = json!({"enable":false});
        config["log-level"] = json!("debug");
        let c = TestCore::start(&config.to_string(), false);
        for _ in 0..100 {
            if port_listener(c.child.id(), port) && socks_ready(port) {
                std::thread::sleep(Duration::from_millis(500));
                return (c, port);
            }
            std::thread::sleep(Duration::from_millis(40));
        }
        panic!("no local listener")
    }
    fn connect(port: u16, op: u8, target: u16) -> (TcpStream, u16) {
        let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(4))).unwrap();
        s.write_all(&[5, 1, 0]).unwrap();
        let mut hello = [0; 2];
        s.read_exact(&mut hello).unwrap();
        assert_eq!(hello, [5, 0]);
        s.write_all(&[5, op, 0, 1, 127, 0, 0, 1, (target >> 8) as u8, target as u8])
            .unwrap();
        let mut r = [0; 10];
        s.read_exact(&mut r).unwrap();
        assert_eq!(r[1], 0);
        (s, u16::from_be_bytes([r[8], r[9]]))
    }
    #[test]
    fn tcp_udp() {
        let (_main, local) = launch(json!({"rules":["MATCH,DIRECT"]}));
        let mut cfg = bridge(ports::DEFAULT);
        cfg["proxies"][0]["port"] = json!(local);
        let (_bridge, port) = launch(cfg);
        let server = TcpListener::bind("127.0.0.1:0").unwrap();
        let target = server.local_addr().unwrap().port();
        std::thread::spawn(move || {
            let (mut client, _) = server.accept().unwrap();
            let mut msg = [0; 4];
            client.read_exact(&mut msg).unwrap();
            client.write_all(&msg).unwrap();
        });
        let (mut tcp, _) = connect(port, 1, target);
        tcp.write_all(b"Tern").unwrap();
        let mut response = [0; 4];
        tcp.read_exact(&mut response).unwrap();
        assert_eq!(&response, b"Tern");
        let udp = || {
            let s = UdpSocket::bind("127.0.0.1:0").unwrap();
            s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            s
        };
        let echo = udp();
        let client = udp();
        let target = echo.local_addr().unwrap().port();
        let (_control, relay) = connect(port, 3, client.local_addr().unwrap().port());
        let mut msg = vec![0, 0, 0, 1, 127, 0, 0, 1, (target >> 8) as u8, target as u8];
        msg.extend(b"Tern");
        client.send_to(&msg, ("127.0.0.1", relay)).unwrap();
        let mut buf = [0; 128];
        let (n, from) = echo.recv_from(&mut buf).unwrap();
        assert_eq!(&buf[..n], b"Tern");
        echo.send_to(&buf[..n], from).unwrap();
        let n = client.recv(&mut buf).unwrap();
        assert_eq!(&buf[10..n], b"Tern");
    }
}
