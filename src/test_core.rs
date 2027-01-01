// Each test owns its data directory until its Mihomo process has exited.
use super::*;

pub struct TestCore {
    pub child: Child,
    _directory: Directory,
}

struct Directory(PathBuf);

impl Drop for Directory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

impl Drop for TestCore {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl TestCore {
    pub fn start(config: &str, validate: bool) -> Self {
        let path =
            std::env::temp_dir().join(format!("tern-test-{:016x}", getrandom::u64().unwrap()));
        fs::create_dir(&path).unwrap();
        let directory = Directory(path);
        let mut command =
            Command::new(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("mihomo.exe"));
        if validate {
            command.arg("-t");
        }
        let child = command
            .arg("-d")
            .arg(&directory.0)
            .args(["-f", "-"])
            .stdin(Stdio::piped())
            .spawn()
            .expect("Install mihomo.exe in the repository root");
        let mut core = Self {
            child,
            _directory: directory,
        };
        core.child
            .stdin
            .take()
            .unwrap()
            .write_all(config.as_bytes())
            .unwrap();
        core
    }
}
