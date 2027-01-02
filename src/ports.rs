use super::*;
use std::net::UdpSocket;
use std::sync::atomic::{AtomicU16, Ordering};

mod policy;
pub use policy::{candidates, DEFAULT};
static SHARING: OnceLock<std::sync::atomic::AtomicBool> = OnceLock::new();
pub fn sharing() -> bool {
    SHARING
        .get_or_init(|| {
            std::sync::atomic::AtomicBool::new(
                fs::read(data().join("sharing")).is_ok_and(|v| v == b"1"),
            )
        })
        .load(Ordering::Acquire)
}
pub fn sharing_address() -> String {
    let port = active();
    // A UDP connect selects an interface without sending a packet. Private
    // destinations bypass the enhanced adapter's default route.
    for host in ["192.168.1.1:80", "10.0.0.1:80", "172.16.0.1:80"] {
        if let Ok(socket) = UdpSocket::bind("0.0.0.0:0") {
            if socket.connect(host).is_ok() {
                if let Ok(std::net::SocketAddr::V4(addr)) = socket.local_addr() {
                    if addr.ip().is_private() {
                        return format!("HTTP / SOCKS5   {}:{port}", addr.ip());
                    }
                }
            }
        }
    }
    format!("HTTP / SOCKS5   本机局域网地址，端口 {port}")
}
fn apply_sharing(pid: u32, port: u16, enabled: bool) -> bool {
    if port == 0 {
        return true;
    }
    if !patch(port, enabled) {
        return false;
    }
    for _ in 0..15 {
        if enhanced::ready(pid, port, enabled) {
            return true;
        }
        std::thread::sleep(Duration::from_millis(60));
    }
    false
}
pub fn toggle_sharing(a: &mut App, w: HWND) {
    if a.changing || a.sub.working {
        a.err = "正在更新配置，请稍后重试".into();
        return;
    }
    a.changing = true;
    let pid = a.child.id();
    let window = w as isize;
    let old = sharing();
    std::thread::spawn(move || {
        let port = active();
        let tmp = data().join("sharing.tmp");
        let change = || {
            fs::write(&tmp, if old { b"0" } else { b"1" }).map_err(|_| "无法保存共享设置")?;
            if !apply_sharing(pid, port, !old) {
                return Err("无法切换共享，请检查端口占用");
            }
            fs::rename(&tmp, data().join("sharing")).map_err(|_| "无法保存共享设置")?;
            SHARING.get().unwrap().store(!old, Ordering::Release);
            Ok(())
        };
        let mut result = change();
        if result.is_err() && !apply_sharing(pid, port, old) {
            result = Err("无法恢复共享设置，请退出并重启 Tern");
            let _ = release(pid);
        }
        let mut a = UI.get().unwrap().lock().unwrap();
        a.changing = false;
        a.err = result.err().unwrap_or("").into();
        drop(a);
        unsafe {
            InvalidateRect(window as _, null(), 0);
        }
    });
}

static ACTIVE: AtomicU16 = AtomicU16::new(0);
static CONTROL: OnceLock<u16> = OnceLock::new();
#[cfg(debug_assertions)]
pub fn attach(pid: u32, port: u16) -> Option<()> {
    if port != 0 && !(candidates().any(|p| p == port) && enhanced::ready(pid, port, sharing())) {
        return None;
    }
    ACTIVE.store(port, Ordering::Release);
    Some(())
}
pub fn active() -> u16 {
    ACTIVE.load(Ordering::Acquire)
}
pub fn address(port: u16) -> String {
    format!("127.0.0.1:{port}")
}
pub fn controller() -> u16 {
    CONTROL.get().copied().unwrap_or(19091)
}
pub fn init() -> Result<(), String> {
    let port = (19091..=19122)
        .find(|p| TcpListener::bind(address(*p)).is_ok())
        .ok_or("没有可用的本地控制端口")?;
    CONTROL.set(port).map_err(|_| "请勿重复启动".into())
}
pub fn label() -> String {
    match active() {
        0 => String::new(),
        DEFAULT => address(DEFAULT),
        port => format!("7890 已占用，当前端口 {port}"),
    }
}
pub fn available(port: u16) -> bool {
    TcpListener::bind(address(port)).is_ok() && UdpSocket::bind(address(port)).is_ok()
}
fn patch(port: u16, shared: bool) -> bool {
    api(
        "PATCH",
        "/configs",
        &json!({"mixed-port":port,"allow-lan":shared}).to_string(),
    )
    .is_some()
}
pub fn activate(pid: u32) -> Result<(), &'static str> {
    select(pid, candidates())
}
fn select(pid: u32, choices: impl Iterator<Item = u16>) -> Result<(), &'static str> {
    if active() != 0 {
        release(pid)?;
    }
    for port in choices.filter(|p| policy::ready(*p, available, std::thread::sleep)) {
        if !patch(port, sharing()) {
            let _ = patch(0, false);
            return Err("无法设置代理端口，请重试");
        }
        for _ in 0..15 {
            if enhanced::ready(pid, port, sharing()) {
                ACTIVE.store(port, Ordering::Release);
                return Ok(());
            }
            std::thread::sleep(Duration::from_millis(60));
        }
        if !patch(0, false) {
            return Err("代理端口重置失败，请重启 Tern");
        }
    }
    Err("没有可用的代理端口，请关闭其他代理后重试")
}
pub fn release(pid: u32) -> Result<(), &'static str> {
    let port = active();
    if port == 0 {
        return Ok(());
    }
    if patch(0, false) {
        for _ in 0..15 {
            if !enhanced::port_listener(pid, port) && !enhanced::udp_listener(pid, port) {
                ACTIVE.store(0, Ordering::Release);
                return Ok(());
            }
            std::thread::sleep(Duration::from_millis(50));
        }
    }
    Err("端口未能释放，请退出并重启 Tern")
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_core::TestCore;
    #[test]
    fn port_order() {
        let mut p = candidates();
        assert_eq!(p.next(), Some(7890));
        assert_eq!(p.next(), Some(17891));
        assert!(p.all(|port| port > 17891 && port < 19091));
    }
    #[test]
    fn occupied_tcp_udp_and_reconnect() {
        let tcp = TcpListener::bind("127.0.0.1:0").unwrap();
        let preferred = tcp.local_addr().unwrap().port();
        let udp = UdpSocket::bind("127.0.0.1:0").unwrap();
        let second = udp.local_addr().unwrap().port();
        let temporary = TcpListener::bind("127.0.0.1:0").unwrap();
        let third = temporary.local_addr().unwrap().port();
        let ctl = TcpListener::bind("127.0.0.1:0").unwrap();
        CONTROL.set(ctl.local_addr().unwrap().port()).unwrap();
        let mut config: Value = serde_json::from_str(&configuration(&[]).1).unwrap();
        config["lan-allowed-ips"] = json!(["127.0.0.0/8", "::1/128"]);
        let config = config.to_string();
        drop(ctl);
        let guard = TestCore::start(&config, false);
        let pid = guard.child.id();
        for _ in 0..100 {
            if api("GET", "/version", "").is_some() {
                break;
            }
            std::thread::sleep(Duration::from_millis(60));
        }
        assert!(api("GET", "/version", "").is_some());
        assert_eq!(active(), 0);
        drop(temporary);
        assert!(select(pid, [preferred, second].into_iter()).is_err());
        assert_eq!(active(), 0);
        select(pid, [preferred, second, third].into_iter()).unwrap();
        assert_eq!(active(), third);
        for shared in [true, false] {
            assert!(apply_sharing(pid, third, shared));
            assert!(!enhanced::ready(pid, third, !shared));
            assert!(!enhanced::ready(std::process::id(), third, shared));
            assert_eq!(active(), third);
        }
        let reload = configuration(&[]).1;
        assert_eq!(
            serde_json::from_str::<Value>(&reload).unwrap()["mixed-port"],
            third
        );
        assert!(api(
            "PUT",
            "/configs?force=true",
            &json!({"payload":reload}).to_string()
        )
        .is_some());
        assert!(enhanced::socks_ready(third));
        release(pid).unwrap();
        assert_eq!(active(), 0);
        assert!(available(third));
        drop(tcp);
        select(pid, [preferred, second, third].into_iter()).unwrap();
        assert_eq!(active(), preferred);
        release(pid).unwrap();
        assert!(available(preferred));
        drop(udp);
    }
}
