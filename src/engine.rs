pub mod quality;
use serde_json::{json, Value};
use std::hash::{DefaultHasher, Hash, Hasher};
#[derive(serde::Serialize, serde::Deserialize, Clone, Default)]
pub struct Source {
    pub name: String,
    #[serde(default)]
    pub icon: Option<usize>,
    pub url: String,
    pub nodes: std::sync::Arc<[Value]>,
    pub hours: u64,
    pub updated: u64,
    #[serde(default)]
    pub retry: u64,
}

fn deadline(s: &Source) -> Option<u64> {
    if s.url.is_empty() || s.hours == 0 {
        return None;
    }
    Some(
        s.updated
            .saturating_add(s.hours.saturating_mul(3600))
            .max(s.retry),
    )
}

pub fn due(s: &Source, t: u64) -> bool {
    deadline(s).is_some_and(|at| at <= t)
}

pub fn refresh_ms(list: &[Source], t: u64) -> Option<u32> {
    list.iter().filter_map(deadline).min().map(|at| {
        // Keep the existing one-minute retry when editing or busy, and recheck after wake.
        let seconds = at.saturating_sub(t);
        if seconds == 0 {
            60000
        } else {
            seconds.min(3600) as u32 * 1000
        }
    })
}

pub fn clean(nodes: &mut Vec<Value>) {
    nodes.retain(|n| {
        n["name"].as_str().is_some_and(|s| {
            !s.trim().is_empty()
                && !["剩余流量", "距离下次", "套餐到期", "如果可用", "建议每天"]
                    .iter()
                    .any(|a| s.starts_with(a))
        }) && n["server"].is_string()
            && n["type"].is_string()
    });
}
pub fn merged(list: &[Source]) -> Vec<Value> {
    let mut used: std::collections::HashSet<String> = [
        "Auto",
        "Route",
        "DIRECT",
        "REJECT",
        "GLOBAL",
        "PASS",
        "COMPATIBLE",
        "REJECT-DROP",
        "#test",
    ]
    .into_iter()
    .map(String::from)
    .collect();
    used.extend(list.iter().map(|s| group(&s.name)));
    let mut suffixes = std::collections::HashMap::new();
    let mut out = Vec::with_capacity(list.iter().map(|s| s.nodes.len()).sum());
    for s in list {
        for n in s.nodes.iter() {
            let mut n = n.clone();
            let raw = n["name"].as_str().unwrap_or_default();
            if !used.insert(raw.to_owned()) {
                let base = format!("{raw} · {}", s.name);
                let next = suffixes.entry(base.clone()).or_insert(1usize);
                loop {
                    let name = if *next == 1 {
                        base.clone()
                    } else {
                        format!("{base} ({next})")
                    };
                    *next += 1;
                    if used.insert(name.clone()) {
                        n["name"] = Value::String(name);
                        break;
                    }
                }
            }
            out.push(n);
        }
    }
    out
}

pub fn group(name: &str) -> String {
    let mut h = DefaultHasher::new();
    name.hash(&mut h);
    format!("Auto-{:016x}", h.finish())
}
fn groups(config: &mut Value, list: &[Source], names: &[String]) {
    // Copy the fixed group settings before attaching the full node list.
    let template = config["proxy-groups"][1].clone();
    config["proxy-groups"][1]["proxies"] = json!(names);
    let mut start = 0;
    for source in list {
        let end = start + source.nodes.len();
        if start != end {
            let id = group(&source.name);
            let mut g = template.clone();
            g["name"] = json!(id);
            g["proxies"] = json!(&names[start..end]);
            config["proxy-groups"].as_array_mut().unwrap().push(g);
            config["proxy-groups"][0]["proxies"]
                .as_array_mut()
                .unwrap()
                .push(json!(id));
        }
        start = end;
    }
}

pub fn latency(state: &Snapshot, name: &str) -> Option<u64> {
    let node = state.proxies.get(name)?;
    if node.alive == Some(false) {
        Some(0)
    } else {
        node.history
    }
}

pub fn rank_nodes(names: &mut [String], state: &Snapshot) {
    // The first entry is Mihomo's Auto group, never a concrete node.
    if names.len() < 3 {
        return;
    }
    names[1..].sort_by_cached_key(|name| {
        latency(state, name)
            .filter(|ms| *ms > 0)
            .unwrap_or(u64::MAX)
    });
}

#[derive(serde::Deserialize, PartialEq, Default)]
#[serde(default)]
struct ProxyInfo {
    now: String,
    alive: Option<bool>,
    #[serde(rename = "all", deserialize_with = "has_members")]
    group: bool,
    #[serde(deserialize_with = "latest")]
    history: Option<u64>,
}
#[derive(serde::Deserialize, PartialEq)]
struct Sample {
    delay: u64,
}
#[derive(serde::Deserialize, Default, PartialEq)]
pub struct Snapshot {
    proxies: std::collections::HashMap<String, ProxyInfo>,
}
impl Snapshot {
    pub fn is_empty(&self) -> bool {
        self.proxies.is_empty()
    }
    pub fn selected(&self, group: &str) -> &str {
        self.proxies.get(group).map_or("", |p| p.now.as_str())
    }
}

// Group membership is already in the catalog. Avoid retaining a second copy.
fn has_members<'de, D: serde::Deserializer<'de>>(d: D) -> Result<bool, D::Error> {
    use serde::Deserialize;
    Ok(Option::<serde::de::IgnoredAny>::deserialize(d)?.is_some())
}

pub fn actual(v: &Snapshot) -> &str {
    // Tern builds Route -> node or Route -> automatic group -> node.
    let selected = v.selected("Route");
    let next = v.selected(selected);
    let name = if next.is_empty() { selected } else { next };
    match v.proxies.get(name) {
        Some(node) if !node.group && node.now.is_empty() && !matches!(name, "Route" | "Auto") => {
            name
        }
        _ => "",
    }
}

pub fn make_config(
    list: &[Source],
    port: u16,
    sharing: bool,
    address: &str,
    key: &str,
    pipe: Option<&str>,
) -> (Vec<String>, String) {
    let nodes = merged(list);
    let names: Vec<String> = nodes
        .iter()
        .map(|n| n["name"].as_str().unwrap().to_string())
        .collect();
    let mut options = Vec::with_capacity(names.len() + 1);
    options.push("Auto".into());
    options.extend_from_slice(&names);
    let mut config = json!({"mixed-port":port,"allow-lan":sharing,"bind-address":"*","lan-allowed-ips":["127.0.0.0/8","::1/128","10.0.0.0/8","172.16.0.0/12","192.168.0.0/16"],"external-controller":address,"secret":key,"log-level":"warning","mode":"rule","ipv6":true,
 "proxies":null,"proxy-groups":[{"name":"Route","type":"select","proxies":options},{"name":"Auto","type":"url-test","url":"https://www.gstatic.com/generate_204","interval":300,"tolerance":60,"lazy":true}],
 "rules":["DOMAIN-SUFFIX,localhost,DIRECT","DOMAIN-SUFFIX,local,DIRECT","IP-CIDR,127.0.0.0/8,DIRECT,no-resolve","IP-CIDR,10.0.0.0/8,DIRECT,no-resolve","IP-CIDR,172.16.0.0/12,DIRECT,no-resolve","IP-CIDR,192.168.0.0/16,DIRECT,no-resolve","IP-CIDR6,::1/128,DIRECT,no-resolve","MATCH,Route"]});
    if let Some(pipe) = pipe {
        config
            .as_object_mut()
            .unwrap()
            .remove("external-controller");
        config["external-controller-pipe"] = json!(pipe);
    }
    groups(&mut config, list, &names);
    if nodes.is_empty() {
        config["proxy-groups"] = json!([{"name":"Route","type":"select","proxies":["REJECT"]}]);
    }
    config["proxies"] = Value::Array(nodes);
    (options, config.to_string())
}

// Consume the whole array to validate each sample, retaining only the latency the UI uses.
fn latest<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<u64>, D::Error> {
    struct Last;
    impl<'de> serde::de::Visitor<'de> for Last {
        type Value = Option<u64>;
        fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
            f.write_str("delay history or null")
        }
        fn visit_unit<E>(self) -> Result<Self::Value, E> {
            Ok(None)
        }
        fn visit_seq<A: serde::de::SeqAccess<'de>>(
            self,
            mut seq: A,
        ) -> Result<Self::Value, A::Error> {
            let mut last = None;
            while let Some(sample) = seq.next_element::<Sample>()? {
                last = Some(sample.delay)
            }
            Ok(last)
        }
    }
    d.deserialize_any(Last)
}
#[test]
#[ignore = "release benchmark"]
fn benchmark_nodes() {
    use std::{hint::black_box, time::Instant};
    let list = vec![Source {
        name: "local".into(),
        nodes: vec![json!({"name":"A","server":"127.0.0.1","type":"http","port":9}); 1000].into(),
        ..Default::default()
    }];
    let history = vec![json!({"delay": 12}); 10];
    let proxies: serde_json::Map<String, Value> = (0..1000)
        .map(|i| (i.to_string(), json!({"history":history})))
        .collect();
    let bytes = serde_json::to_vec(&json!({"proxies":proxies})).unwrap();
    for _ in 0..6 {
        let start = Instant::now();
        let config = black_box(make_config(
            &list,
            0,
            false,
            "localhost:19091",
            "mock",
            None,
        ));
        let ready = Instant::now();
        let state = black_box(serde_json::from_slice::<Snapshot>(&bytes).unwrap());
        let done = Instant::now();
        assert_eq!(config.0.len(), 1001);
        assert_eq!(latency(&state, "999"), Some(12));
        println!(
            "BENCH config_us={} snapshot_us={}",
            (ready - start).as_micros(),
            (done - ready).as_micros()
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn source_roundtrip_and_collisions() {
        let names = ["A", "A · X", "A", "A", "Auto", "#test", "A · X (4)", "A"];
        let nodes: Vec<_> = names
            .iter()
            .map(|n| json!({"name":n,"type":"http","server":"127.0.0.1","port":9}))
            .collect();
        let raw = json!({"name":"X","nodes":nodes,"url":"https://example.invalid","hours":6,"updated":100});
        let source: Source = serde_json::from_value(raw.clone()).unwrap();
        assert_eq!(
            serde_json::to_value(&source).unwrap()["nodes"],
            raw["nodes"]
        );
        let copy = source.clone();
        assert!(std::sync::Arc::ptr_eq(&source.nodes, &copy.nodes));
        let (opts, text) = make_config(&[copy], 0, false, "localhost:19091", "mock", None);
        assert_eq!(
            opts,
            [
                "Auto",
                "A",
                "A · X",
                "A · X (2)",
                "A · X (3)",
                "Auto · X",
                "#test · X",
                "A · X (4)",
                "A · X (5)"
            ]
        );
        let config: Value = serde_json::from_str(&text).unwrap();
        assert_eq!(config["proxy-groups"][2]["proxies"], json!(&opts[1..]));
        assert_eq!(source.nodes[2]["name"], "A");
    }
    #[test]
    fn sharing_keeps_control_local_and_limits_clients() {
        for enabled in [false, true] {
            let (_, text) = make_config(&[], 7890, enabled, "127.0.0.1:19091", "mock", None);
            let config: Value = serde_json::from_str(&text).unwrap();
            assert_eq!(config["allow-lan"], enabled);
            assert_eq!(config["external-controller"], "127.0.0.1:19091");
            assert_eq!(
                config["lan-allowed-ips"],
                json!([
                    "127.0.0.0/8",
                    "::1/128",
                    "10.0.0.0/8",
                    "172.16.0.0/12",
                    "192.168.0.0/16"
                ])
            );
        }
    }
    #[test]
    fn preserves_empty_and_pipe_modes() {
        let (_, text) = make_config(&[], 0, false, "localhost:19091", "mock", Some("pipe"));
        let config: Value = serde_json::from_str(&text).unwrap();
        assert!(config.get("external-controller").is_none());
        assert_eq!(config["external-controller-pipe"], "pipe");
        assert_eq!(config["proxy-groups"][0]["proxies"], json!(["REJECT"]));
    }
    #[test]
    fn latency_keeps_only_last_and_ranks_stably() {
        let mut value = json!({"proxies":{"Route":{"now":"Auto"},"Auto":{"now":"a"},"a":{"history":[{"delay":4},{"delay":21}]},"b":{"history":[{"delay":0}]},"c":{"history":null},"d":{"history":[]},"e":{"history":[{"delay":10}]}}});
        let state: Snapshot = serde_json::from_value(value.clone()).unwrap();
        assert_eq!(actual(&state), "a");
        assert_eq!(latency(&state, "a"), Some(21));
        assert_eq!(latency(&state, "b"), Some(0));
        assert_eq!(latency(&state, "c"), None);
        assert_eq!(latency(&state, "d"), None);
        let mut names = ["Auto", "a", "b", "c", "d", "e"].map(String::from);
        rank_nodes(&mut names, &state);
        assert_eq!(names, ["Auto", "e", "a", "b", "c", "d"]);
        value["proxies"]["a"]["history"][0]["delay"] = json!(999);
        assert!(state == serde_json::from_value(value).unwrap());
    }
    #[test]
    fn incomplete_route_has_no_actual_node() {
        for proxies in [
            json!({"Route":{"now":"missing"}}),
            json!({"Route":{"now":"Auto"},"Auto":{}}),
            json!({"Route":{"now":"group"},"group":{"all":["a"]}}),
            json!({"Route":{"now":"Auto"},"Auto":{"now":"Route"}}),
        ] {
            let state = serde_json::from_value(json!({"proxies":proxies})).unwrap();
            assert_eq!(actual(&state), "");
        }
    }
    #[test]
    fn failed_probe_overrides_stale_history() {
        let state = serde_json::from_value(json!({"proxies":{
            "Route":{"now":"a"}, "a":{"alive":false,"history":[{"delay":12}]},
            "b":{"alive":true,"history":[{"delay":35}]}
        }}))
        .unwrap();
        assert_eq!(actual(&state), "a");
        assert_eq!(latency(&state, "a"), Some(0));
        let mut names = ["Auto", "a", "b"].map(String::from);
        rank_nodes(&mut names, &state);
        assert_eq!(names, ["Auto", "b", "a"]);
    }
    #[test]
    fn disabled_due_and_retry() {
        let mut list = [Source::default()];
        assert_eq!(refresh_ms(&list, 10), None);
        list[0].url = "https://example.invalid".into();
        assert_eq!(refresh_ms(&list, 10), None);
        list[0].hours = 6;
        assert_eq!(refresh_ms(&list, 0), Some(3600000));
        assert_eq!(refresh_ms(&list, 21598), Some(2000));
        assert!(due(&list[0], 21600));
        list[0].retry = 23400;
        assert!(!due(&list[0], 21600));
        assert_eq!(refresh_ms(&list, 21600), Some(1800000));
        assert_eq!(refresh_ms(&list, 23400), Some(60000));
    }
}
