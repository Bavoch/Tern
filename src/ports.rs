use super::*;
use std::net::UdpSocket;
use std::sync::atomic::{AtomicU16, Ordering};

mod policy;
pub use policy::{candidates, DEFAULT};
static ACTIVE: AtomicU16 = AtomicU16::new(0);
static CONTROL: OnceLock<u16> = OnceLock::new();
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
fn patch(port: u16) -> bool {
    api("PATCH", "/configs", &json!({"mixed-port":port}).to_string()).is_some()
}
pub fn activate(pid: u32) -> Result<(), &'static str> {
    select(pid, candidates())
}
fn select(pid: u32, choices: impl Iterator<Item = u16>) -> Result<(), &'static str> {
    if active() != 0 {
        release(pid)?;
    }
    for port in choices.filter(|p| policy::ready(*p, available, std::thread::sleep)) {
        if !patch(port) {
            let _ = patch(0);
            return Err("无法设置代理端口，请重试");
        }
        for _ in 0..15 {
            if enhanced::port_listener(pid, port)
                && enhanced::udp_listener(pid, port)
                && enhanced::socks_ready(port)
            {
                ACTIVE.store(port, Ordering::Release);
                return Ok(());
            }
            std::thread::sleep(Duration::from_millis(60));
        }
        if !patch(0) {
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
    if patch(0) {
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
    struct ChildGuard(Child);
    impl Drop for ChildGuard {
        fn drop(&mut self) {
            let _ = self.0.kill();
            let _ = self.0.wait();
        }
    }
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
        let dir = std::env::current_dir()
            .unwrap()
            .parent()
            .unwrap()
            .join("work/test-ports");
        fs::create_dir_all(&dir).unwrap();
        let config = configuration(&[]).1;
        drop(ctl);
        let mut guard = ChildGuard(
            Command::new(std::env::current_dir().unwrap().join("mihomo.exe"))
                .arg("-d")
                .arg(&dir)
                .args(["-f", "-"])
                .stdin(Stdio::piped())
                .spawn()
                .unwrap(),
        );
        guard
            .0
            .stdin
            .take()
            .unwrap()
            .write_all(config.as_bytes())
            .unwrap();
        let pid = guard.0.id();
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
