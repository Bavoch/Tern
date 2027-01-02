use std::{
    fs::{File, OpenOptions},
    io::{self, Read, Write},
    os::windows::io::AsRawHandle,
    ptr::null_mut,
    sync::OnceLock,
    time::{Duration, Instant},
};
use windows_sys::Win32::System::Pipes::{GetNamedPipeServerProcessId, PeekNamedPipe};

static CHILD: OnceLock<u32> = OnceLock::new();

pub fn set_child(pid: u32) {
    let _ = CHILD.set(pid);
}

// One authenticated controller per development host, shared by its panel generations.
static NAME: OnceLock<Option<String>> = OnceLock::new();
#[cfg(debug_assertions)]
pub fn attach(pid: u32, name: String) -> Option<()> {
    let nonce = name.strip_prefix(r"\\.\pipe\tern-")?;
    if nonce.len() != 32 || !nonce.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    CHILD.set(pid).ok()?;
    NAME.set(Some(name)).ok()
}
pub fn pipe() -> Option<&'static str> {
    NAME.get_or_init(|| {
        #[cfg(debug_assertions)]
        if !crate::dev_host::supervisor() && std::env::var_os("TERN_DEV_RELOAD").is_none() {
            return None;
        }
        if !cfg!(debug_assertions) {
            return None;
        }
        let mut random = [0u8; 16];
        getrandom::fill(&mut random).ok()?;
        let nonce = u128::from_le_bytes(random);
        Some(format!(r"\\.\pipe\tern-{nonce:032x}"))
    })
    .as_deref()
}

pub fn send(path: &str, request: &[u8], timeout: Duration) -> Option<Box<dyn Read>> {
    let mut file = OpenOptions::new().read(true).write(true).open(path).ok()?;
    let mut pid = 0;
    if unsafe { GetNamedPipeServerProcessId(file.as_raw_handle(), &mut pid) } == 0
        || pid != *CHILD.get()?
    {
        return None;
    }
    file.write_all(request).ok()?;
    Some(Box::new(Response { file, timeout }))
}

struct Response {
    file: File,
    timeout: Duration,
}

impl Read for Response {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let start = Instant::now();
        loop {
            let mut available = 0;
            let ok = unsafe {
                PeekNamedPipe(
                    self.file.as_raw_handle(),
                    null_mut(),
                    0,
                    null_mut(),
                    &mut available,
                    null_mut(),
                )
            };
            if ok == 0 {
                let err = io::Error::last_os_error();
                return if err.kind() == io::ErrorKind::BrokenPipe {
                    Ok(0)
                } else {
                    Err(err)
                };
            }
            if available > 0 || buf.is_empty() {
                return self.file.read(buf);
            }
            if start.elapsed() >= self.timeout {
                return Err(io::ErrorKind::TimedOut.into());
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}
