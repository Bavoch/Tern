use super::*;
use quality::{penalty, score, Health};
use std::thread;

fn fetch(port: u16, url: &str, socks: bool) -> Option<u64> {
    let scheme = if socks { "socks5h" } else { "http" };
    let curl = PathBuf::from(std::env::var_os("SystemRoot")?).join("System32/curl.exe");
    let r = Command::new(curl)
        .creation_flags(CREATE_NO_WINDOW)
        .args([
            "-q",
            "-s",
            "--noproxy",
            "",
            "-x",
            &format!("{scheme}://127.0.0.1:{port}"),
            "--proto",
            "=https",
            "-L",
            "--max-redirs",
            "3",
            "--compressed",
            "--connect-timeout",
            "3",
            "--max-time",
            "5",
            "-o",
            "NUL",
            "-w",
            "%{http_code} %{size_download} %{time_total}",
            url,
        ])
        .output()
        .ok()?;
    let text = std::str::from_utf8(&r.stdout).ok()?;
    let mut values = text.split_whitespace();
    let code = values.next()?.parse::<u16>().ok()?;
    let size = values.next()?.parse::<u64>().ok()?;
    if !r.status.success()
        || if socks {
            code != 204
        } else {
            !(200..300).contains(&code) || size == 0
        }
    {
        return None;
    }
    Some((values.next()?.parse::<f64>().ok()? * 1000.) as u64)
}

fn sample(port: u16, full: bool) -> Option<u64> {
    thread::scope(|s| {
        let ai = s.spawn(|| {
            fetch(
                port,
                if full {
                    "https://chatgpt.com/"
                } else {
                    "https://chatgpt.com/robots.txt"
                },
                false,
            )
        });
        let git = s.spawn(|| fetch(port, "https://github.com/robots.txt", false));
        let google = fetch(port, "https://www.gstatic.com/generate_204", true);
        let samples = [ai.join().ok()??, git.join().ok()??, google?];
        Some((samples.iter().sum::<u64>() + samples.iter().max()?) / 4)
    })
}

struct Directory(PathBuf);
impl Drop for Directory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

// Candidate traffic never changes the selected route. Pass credentials only via stdin.
fn trial(node: &Value, full: bool) -> Option<u64> {
    let port = ports::candidates().skip(1).find(|p| ports::available(*p))?;
    let dir = std::env::temp_dir().join(format!("tern-probe-{:016x}", getrandom::u64().ok()?));
    fs::create_dir(&dir).ok()?;
    let dir = Directory(dir);
    let mut proxy = node.clone();
    proxy["name"] = json!("candidate");
    let cfg = json!({"mixed-port":port,"allow-lan":false,"ipv6":true,"proxies":[proxy],"rules":["MATCH,candidate"]});
    let exe = std::env::current_exe().ok()?.with_file_name("mihomo.exe");
    let (job, mut child) = unsafe { enhanced::isolated_core(exe, &dir.0, &cfg.to_string())? };
    let mut result = None;
    for _ in 0..40 {
        if enhanced::port_listener(child.id(), port) && enhanced::socks_ready(port) {
            result = sample(port, full).and_then(|ms| {
                if full {
                    sample(port, false).map(|repeat| ms.max(repeat))
                } else {
                    Some(ms)
                }
            });
            break;
        }
        if child.try_wait().ok().flatten().is_some() {
            break;
        }
        thread::sleep(Duration::from_millis(50));
    }
    drop(job);
    let _ = child.wait();
    result
}

fn selected() -> Option<String> {
    let name = api("GET", "/proxies/Route", "")?["now"]
        .as_str()?
        .to_owned();
    let a = UI.get()?.lock().ok()?;
    (a.proxy_on
        && !a.changing
        && !a.sub.working
        && (name == "Auto" || a.sub.list.iter().any(|s| group(&s.name) == name)))
    .then_some(name)
}
fn review(h: &mut Health, key: &str, port: u16) -> Option<()> {
    let path = format!("/proxies/{key}");
    let current = api("GET", &path, "")?;
    let mut baseline = None;
    if !h.pinned.is_empty() && current["now"] != h.pinned {
        h.rejected.insert(take(&mut h.pinned), now() + 180);
        h.reset_checks();
    }
    if !h.pinned.is_empty() {
        let delay = api(
            "GET",
            "/proxies/Route/delay?timeout=5000&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204",
            "",
        )
        .and_then(|v| v["delay"].as_u64())
        .unwrap_or(0);
        let check = delay > 0 && (h.web <= now() || delay > 800);
        let web = if check { sample(port, false) } else { None };
        if !h.needs_replacement(delay > 0, check.then_some(web.is_some()), now()) {
            let Some(ms) = web else { return Some(()) };
            if h.compare > now()
                || ((penalty(&h.pinned) == 0 || now() < h.cost_check) && ms <= 1000 && delay <= 500)
            {
                return Some(());
            }
            h.compare = now() + 600;
            baseline = Some(score(&h.pinned, delay, ms));
        }
    }
    let delays = api(
        "GET",
        &format!(
            "/group/{key}/delay?timeout=2500&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204"
        ),
        "",
    )?;
    let list = UI.get()?.lock().ok()?.sub.list.clone();
    let nodes = merged(&list);
    let members = current["all"]
        .as_array()?
        .iter()
        .filter_map(|v| v.as_str())
        .map(|n| {
            (
                n.to_owned(),
                delays[n].as_u64().filter(|v| *v > 0).unwrap_or(2000),
            )
        })
        .collect();
    let mut finalists = Vec::new();
    for (name, d) in h.candidates(members, now()) {
        if ports::active() != port || selected()?.as_str() != key {
            return None;
        }
        let node = nodes.iter().find(|n| n["name"] == name)?;
        if let Some(web) = trial(node, false) {
            finalists.push((score(&name, d, web), name, node));
            if finalists.len() == 2 {
                break;
            }
        } else {
            h.rejected.insert(name, now() + 180);
        }
    }
    finalists.sort_by_key(|x| x.0);
    let mut winner = None;
    for (value, name, node) in finalists {
        if baseline.is_some_and(|v| value + 150 >= v) {
            break;
        }
        let Some(web) = trial(node, true) else {
            h.rejected.insert(name, now() + 180);
            continue;
        };
        let d = delays[&name].as_u64().filter(|v| *v > 0).unwrap_or(2000);
        let cost = value.max(score(&name, d, web));
        if baseline.is_none_or(|v| cost + 150 < v) && winner.as_ref().is_none_or(|(v, _)| cost < *v)
        {
            winner = Some((cost, name));
        }
    }
    if let Some((_, name)) = winner {
        if ports::active() != port || selected()?.as_str() != key {
            return None;
        }
        let unchanged = {
            let app = UI.get()?.lock().ok()?;
            let current = &app.sub.list;
            current.len() == list.len()
                && current
                    .iter()
                    .zip(&list)
                    .all(|(a, b)| a.name == b.name && std::sync::Arc::ptr_eq(&a.nodes, &b.nodes))
        };
        if !unchanged {
            return None;
        }
        api("PUT", &path, &json!({"name":name}).to_string())?;
        if !api("GET", &path, "").is_some_and(|v| v["now"] == name) {
            if let Some(previous) = current["fixed"].as_str().filter(|s| !s.is_empty()) {
                let _ = api("PUT", &path, &json!({"name":previous}).to_string());
            } else {
                let _ = api("DELETE", &path, "");
            }
            return None;
        }
        if !h.pinned.is_empty() && baseline.is_none() {
            h.rejected.insert(h.pinned.clone(), now() + 180);
        }
        h.pinned = name;
        h.reset_checks();
        h.next = now() + 20;
        h.compare = now() + 20;
        h.cost_check = now() + 600;
        h.web = h.compare;
        let _ = UI.get()?.lock().ok()?.tx.send(String::new());
        return Some(());
    }
    if baseline.is_none() && ports::active() == port && selected()?.as_str() == key {
        if h.unreachable >= 2 && !h.pinned.is_empty() {
            api("DELETE", &path, "")?;
            h.pinned.clear();
            h.reset_checks();
        }
        h.next = now() + 10;
    }
    Some(())
}
pub fn watch() {
    let mut h = Health::default();
    let mut key = String::new();
    loop {
        thread::sleep(Duration::from_secs(1));
        let port = ports::active();
        if port == 0 {
            key.clear();
            continue;
        }
        if now() < h.next && !key.is_empty() {
            continue;
        }
        let Some(active) = selected() else {
            key.clear();
            thread::sleep(Duration::from_secs(3));
            continue;
        };
        if active != key {
            key = active;
            h = Health::default();
        }
        h.next = now() + 10;
        let _ = review(&mut h, &key, port);
    }
}
