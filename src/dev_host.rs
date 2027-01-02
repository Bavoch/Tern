// Debug only. The supervisor owns the Job and the only long-lived Mihomo child.
// UI generations receive a private pipe endpoint via stdin, never in argv.
use super::*;
use std::{path::Path, thread, time::SystemTime};

const RELOAD: i32 = 74;
const RELOAD_TUNNEL: i32 = 75;
const RELOAD_MANAGED: i32 = 76;
static HOST: OnceLock<u32> = OnceLock::new();
static RELOADING: OnceLock<i32> = OnceLock::new();

pub fn supervisor() -> bool {
    std::env::current_exe().is_ok_and(|p| p.ends_with("target/pandago/debug/Tern.exe"))
}
pub fn attached() -> bool {
    std::env::args_os().any(|s| s == "--dev-panel")
}
pub fn owner() -> u32 {
    HOST.get().copied().unwrap_or_else(std::process::id)
}
pub fn request_reload(tunnel: bool) {
    let _ = RELOADING.set(if tunnel {
        RELOAD_TUNNEL
    } else if MANAGED.load(std::sync::atomic::Ordering::Acquire) {
        RELOAD_MANAGED
    } else {
        RELOAD
    });
}
pub fn exit_code() -> i32 {
    RELOADING.get().copied().unwrap_or(0)
}

#[derive(serde::Serialize, serde::Deserialize)]
struct Session {
    host: u32,
    pid: u32,
    pipe: String,
    key: String,
    tunnel: bool,
    managed: bool,
}

pub fn attach(list: &[Source]) -> Option<(CoreHandle, Vec<String>, bool)> {
    let session: Session = serde_json::from_reader(std::io::stdin().take(4096)).ok()?;
    HOST.set(session.host).ok()?;
    KEY.set(session.key).ok()?;
    controller::attach(session.pid, session.pipe)?;
    let mut config = None;
    for _ in 0..20 {
        config = api("GET", "/configs", "");
        if config.is_some() {
            break;
        }
        thread::sleep(Duration::from_millis(100));
    }
    let config = config?;
    let port = u16::try_from(config["mixed-port"].as_u64()?).ok()?;
    ports::attach(session.pid, port)?;
    MANAGED.store(
        session.managed && port != 0,
        std::sync::atomic::Ordering::Release,
    );
    Some((
        CoreHandle::Remote(session.pid),
        configuration(list).0,
        session.tunnel && port != 0,
    ))
}

fn inputs(root: &Path) -> Vec<(PathBuf, SystemTime, u64)> {
    fn add(path: PathBuf, result: &mut Vec<(PathBuf, SystemTime, u64)>) {
        let Ok(m) = path.symlink_metadata() else {
            return;
        };
        if m.is_dir() {
            if let Ok(dir) = path.read_dir() {
                for item in dir.flatten() {
                    add(item.path(), result)
                }
            }
        } else if m.is_file() {
            if let Ok(time) = m.modified() {
                result.push((path, time, m.len()))
            }
        }
    }
    let mut result = Vec::new();
    for name in ["src", "assets", "Cargo.toml", "Cargo.lock"] {
        add(root.join(name), &mut result)
    }
    result.sort();
    result
}
fn watch(dir: PathBuf) {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let mut last = inputs(root);
    let pending = dir.join("Tern.pending");
    loop {
        thread::sleep(Duration::from_millis(400));
        if inputs(root) == last {
            continue;
        }
        // Invalidate a superseded generation while the editor is still open.
        let _ = fs::remove_file(&pending);
        thread::sleep(Duration::from_millis(250));
        last = inputs(root);
        let result = Command::new("cargo")
            .current_dir(root)
            .args([
                "build",
                "--locked",
                "--bin",
                "Tern",
                "--target-dir",
                "target/panel-build",
            ])
            .creation_flags(CREATE_NO_WINDOW)
            .output();
        let Ok(result) = result else { continue };
        let _ = fs::write(dir.join("panel-build.log"), result.stderr);
        if !result.status.success() || inputs(root) != last {
            continue;
        }
        let temp = dir.join("Tern.staged");
        if fs::copy(root.join("target/panel-build/debug/Tern.exe"), &temp).is_ok() {
            let _ = fs::rename(temp, &pending);
        }
    }
}

pub fn run(mut core: Child) -> Option<()> {
    let exe = std::env::current_exe().ok()?;
    let dir = exe.parent()?.to_owned();
    let pending = dir.join("Tern.pending");
    if pending.exists() {
        fs::remove_file(&pending).ok()?;
    }
    let panels = [dir.join("TernPanelA.exe"), dir.join("TernPanelB.exe")];
    let mut slot = 0;
    fs::copy(&exe, &panels[slot]).ok()?;
    let mut session = Session {
        host: std::process::id(),
        pid: core.id(),
        pipe: controller::pipe()?.into(),
        key: KEY.get()?.clone(),
        tunnel: false,
        managed: false,
    };
    for _ in 0..80 {
        if api("GET", "/version", "").is_some() {
            break;
        }
        if core.try_wait().ok()?.is_some() {
            return None;
        }
        thread::sleep(Duration::from_millis(100));
    }
    thread::spawn(move || watch(dir));
    let mut rollback = false;
    loop {
        let status = (|| {
            let mut panel = Command::new(&panels[slot])
                .arg("--dev-panel")
                .stdin(Stdio::piped())
                .spawn()
                .ok()?;
            serde_json::to_writer(panel.stdin.take()?, &session).ok()?;
            panel.wait().ok()?.code()
        })();
        match status {
            Some(0) => break,
            Some(RELOAD | RELOAD_TUNNEL | RELOAD_MANAGED) => {
                session.tunnel = status == Some(RELOAD_TUNNEL);
                session.managed = status == Some(RELOAD_MANAGED);
                let next = 1 - slot;
                if fs::rename(&pending, &panels[next]).is_ok() {
                    slot = next;
                    rollback = true;
                } else {
                    let _ = fs::remove_file(&pending);
                }
            }
            _ if rollback => {
                slot = 1 - slot;
                rollback = false;
            }
            _ => break,
        }
    }
    let _ = core.kill();
    let _ = core.wait();
    unsafe {
        recover_proxy();
    }
    Some(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn panel_generation() {
        if std::env::var_os("TERN_PANEL_TEST_CHILD").is_none() {
            return;
        }
        let (mut handle, _, _) = attach(&[]).expect("attach panel");
        assert!(!handle.stopped());
        assert!(enhanced::port_listener(handle.id(), ports::active()));
        assert!(api("GET", "/version", "").is_some());
        handle.close();
    }

    fn random() -> u128 {
        let mut bytes = [0; 16];
        getrandom::fill(&mut bytes).unwrap();
        u128::from_le_bytes(bytes)
    }
    #[test]
    fn reconnect_without_replacing_core() {
        let port = ports::candidates()
            .skip(1)
            .find(|p| ports::available(*p))
            .unwrap();
        let pipe = format!(r"\\.\pipe\tern-{:032x}", random());
        let key = format!("{:032x}", random());
        let (_, config) = make_config(&[], port, false, "", &key, Some(&pipe));
        let core = test_core::TestCore::start(&config, false);
        let session = Session {
            host: std::process::id(),
            pid: core.child.id(),
            pipe,
            key,
            tunnel: false,
            managed: false,
        };
        for _ in 0..100 {
            if enhanced::port_listener(session.pid, port) && enhanced::socks_ready(port) {
                break;
            }
            thread::sleep(Duration::from_millis(50));
        }
        assert!(enhanced::port_listener(session.pid, port));
        for _ in 0..2 {
            let mut panel = Command::new(std::env::current_exe().unwrap())
                .args(["--exact", "dev_host::tests::panel_generation"])
                .env("TERN_PANEL_TEST_CHILD", "1")
                .stdin(Stdio::piped())
                .spawn()
                .unwrap();
            serde_json::to_writer(panel.stdin.take().unwrap(), &session).unwrap();
            assert!(panel.wait().unwrap().success());
            assert!(enhanced::port_listener(session.pid, port));
            assert!(enhanced::socks_ready(port));
        }
    }
}
