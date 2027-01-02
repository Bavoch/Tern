use super::*;
use std::time::{SystemTime, UNIX_EPOCH};
use windows_sys::Win32::Security::Cryptography::*;

pub fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
fn protect(bytes: &mut [u8], encrypt: bool) -> Result<Vec<u8>, String> {
    unsafe {
        let input = CRYPT_INTEGER_BLOB {
            cbData: bytes.len() as _,
            pbData: bytes.as_mut_ptr(),
        };
        let mut out = zeroed();
        let ok = if encrypt {
            CryptProtectData(
                &input,
                null(),
                null(),
                null(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out,
            )
        } else {
            CryptUnprotectData(
                &input,
                null_mut(),
                null(),
                null(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out,
            )
        };
        if ok == 0 {
            return Err("Windows 无法读写订阅凭据".into());
        }
        let v = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        LocalFree(out.pbData.cast());
        Ok(v)
    }
}
fn stage(list: &[Source]) -> Result<PathBuf, String> {
    let path = data().join("subscriptions.tmp");
    let mut bytes = serde_json::to_vec(list).map_err(|_| "无法保存订阅")?;
    fs::write(&path, protect(&mut bytes, true)?).map_err(|_| "无法保存订阅")?;
    Ok(path)
}
pub fn load() -> Result<Vec<Source>, String> {
    let dir = data();
    fs::create_dir_all(&dir).map_err(|_| "无法打开应用目录")?;
    let db = dir.join("subscriptions.dat");
    if !db.exists() {
        return Ok(vec![]);
    }
    let mut bytes = fs::read(&db).map_err(|_| "无法读取订阅")?;
    let mut list: Vec<Source> =
        serde_json::from_slice(&protect(&mut bytes, false)?).map_err(|_| "订阅数据损坏")?;
    // Older releases imported nodes.json as an addressless subscription.
    let before = list.len();
    list.retain(|source| !source.url.trim().is_empty());
    for (i, source) in list.iter_mut().enumerate() {
        source.icon.get_or_insert(i % sui::ICONS.len());
    }
    if list.len() != before {
        fs::rename(stage(&list)?, db).map_err(|_| "无法清理旧版订阅")?;
    }
    Ok(list)
}
fn fetch(url: &str) -> Result<Vec<Value>, String> {
    if !url.starts_with("https://") || url.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err("请输入完整的 HTTPS 订阅地址".into());
    }
    let mut child = Command::new("python.exe")
        .args(["-I", "-c", include_str!("../import.py")])
        .creation_flags(CREATE_NO_WINDOW)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| "找不到 Python，请检查安装")?;
    child
        .stdin
        .take()
        .unwrap()
        .write_all(url.as_bytes())
        .map_err(|_| "订阅读取失败")?;
    let output = child.wait_with_output().map_err(|_| "订阅读取失败")?;
    if !output.status.success() {
        return Err(match output.status.code() {
            Some(2) => "请安装 Python 的 PyYAML 依赖",
            Some(3) => "订阅下载失败，请检查网络和地址",
            _ => "需要包含节点的 Clash YAML 订阅",
        }
        .into());
    }
    let mut nodes: Vec<Value> =
        serde_json::from_slice(&output.stdout).map_err(|_| "订阅格式无效")?;
    clean(&mut nodes);
    if nodes.is_empty() {
        return Err("订阅中没有可用节点".into());
    }
    Ok(nodes)
}
pub enum Change {
    Save(usize, String, String, u64, usize),
    Delete(usize),
    Refresh(usize),
    RefreshAll,
}
fn commit(old: &[Source], new: &[Source]) -> Result<Vec<String>, String> {
    let path = stage(new)?;
    let dir = data();
    let conf = dir.join("config.yaml");
    let (_, prev) = configuration(old);
    let (names, next) = configuration(new);
    if prev == next {
        return fs::rename(path, dir.join("subscriptions.dat"))
            .map(|_| names)
            .map_err(|_| "无法保存订阅".into());
    }
    let apply = |s: &str| {
        api(
            "PUT",
            "/configs?force=true",
            &json!({"payload":s}).to_string(),
        )
        .is_some()
    };
    let selected =
        api("GET", "/proxies/Route", "").and_then(|v| v["now"].as_str().map(String::from));
    let restore = || {
        if let Some(name) = &selected {
            let _ = api("PUT", "/proxies/Route", &json!({"name":name}).to_string());
        }
    };
    if !apply(&next) {
        let _ = fs::remove_file(path);
        return Err("内核未接受配置，已保留原订阅".into());
    }
    let saved =
        fs::write(&conf, &next).and_then(|_| fs::rename(path, dir.join("subscriptions.dat")));
    if saved.is_err() {
        let _ = apply(&prev);
        let _ = fs::write(conf, prev);
        restore();
        return Err("保存失败，已尝试恢复原配置".into());
    }
    restore();
    Ok(names)
}
type UpdateResult = Result<(Vec<Source>, Vec<String>), String>;

pub struct Manager {
    pub list: Vec<Source>,
    pub offset: usize,
    pub index: usize,
    pub icon: usize,
    pub hours: u64,
    pub working: bool,
    pub note: String,
    pub failure: bool,
    pub confirm: bool,
    pub result: Option<UpdateResult>,
}
impl Manager {
    pub fn new(list: Vec<Source>) -> Self {
        Self {
            list,
            offset: 0,
            index: 0,
            icon: 0,
            hours: 24,
            working: false,
            note: String::new(),
            failure: false,
            confirm: false,
            result: None,
        }
    }
    pub fn start(&mut self, w: HWND, change: Change) {
        if self.working {
            return;
        }
        self.working = true;
        self.failure = false;
        self.note = "正在更新…".into();
        let old = self.list.clone();
        let win = w as isize;
        std::thread::spawn(move || {
            let mut list = old.clone();
            let mut failed = Vec::new();
            let mut partial_err = None;
            let result = (|| -> Result<Vec<String>, String> {
                match change {
                    Change::Delete(i) => {
                        list.remove(i);
                    }
                    Change::Refresh(i) => {
                        let source = &mut list[i];
                        match fetch(&source.url) {
                            Ok(nodes) => {
                                source.nodes = nodes.into();
                                source.updated = now();
                                source.retry = 0;
                            }
                            Err(e) => {
                                failed.push(i);
                                return Err(e);
                            }
                        }
                    }
                    Change::RefreshAll => {
                        let mut updated_any = false;
                        for (i, source) in list.iter_mut().enumerate() {
                            match fetch(&source.url) {
                                Ok(nodes) => {
                                    source.nodes = nodes.into();
                                    source.updated = now();
                                    source.retry = 0;
                                    updated_any = true;
                                }
                                Err(e) => {
                                    source.retry = now() + 1800;
                                    failed.push(i);
                                    partial_err = Some(e);
                                }
                            }
                        }
                        if !updated_any {
                            return Err(partial_err.take().unwrap_or_else(|| "更新失败".into()));
                        }
                    }
                    Change::Save(i, name, url, hours, icon) => {
                        if name.is_empty() {
                            return Err("请输入订阅名称".into());
                        }
                        if list
                            .iter()
                            .enumerate()
                            .any(|(j, s)| j != i && (s.name == name || s.url == url))
                        {
                            return Err("订阅名称或地址已存在".into());
                        }
                        let mut item = list.get(i).cloned().unwrap_or_default();
                        if item.url != url || i == list.len() {
                            item.nodes = fetch(&url)?.into();
                            item.updated = now();
                        }
                        item.name = name;
                        item.icon = Some(icon);
                        item.url = url;
                        item.hours = hours;
                        item.retry = 0;
                        if i == list.len() {
                            list.push(item)
                        } else {
                            list[i] = item
                        }
                    }
                }
                commit(&old, &list)
            })();
            let mut a = UI.get().unwrap().lock().unwrap();
            match result {
                Ok(names) => {
                    if let Some(e) = partial_err {
                        a.sub.list = list;
                        a.sub.result = Some(Err(e));
                    } else {
                        a.sub.result = Some(Ok((list, names)));
                    }
                }
                Err(e) => {
                    let retry_at = now() + 1800;
                    for i in failed {
                        if let Some(source) = a.sub.list.get_mut(i) {
                            source.retry = retry_at;
                        }
                    }
                    a.sub.result = Some(Err(e));
                }
            }
            drop(a);
            unsafe {
                PostMessageW(win as _, UPDATED, 0, 0);
            }
        });
    }
}
pub const UPDATED: u32 = WM_APP + 21;
