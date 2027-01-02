use std::collections::HashMap;

pub fn penalty(name: &str) -> u64 {
    if name.contains("勿跑大流量") {
        return 100;
    }
    let text = name.to_lowercase();
    let mut rest = text.as_str();
    while let Some(i) = rest.find(|c: char| c.is_ascii_digit()) {
        let start = &rest[i..];
        let n = start
            .find(|c: char| !c.is_ascii_digit() && c != '.')
            .unwrap_or(start.len());
        let prefix = rest[..i].trim_end_matches([' ', ':', '：']);
        rest = &start[n..];
        let suffix = rest.trim_start();
        if prefix.ends_with("倍率")
            || suffix.starts_with(['倍', '×'])
            || suffix
                .strip_prefix('x')
                .is_some_and(|s| !s.starts_with(|c: char| c.is_ascii_alphanumeric()))
        {
            return ((start[..n].parse::<f64>().unwrap_or(1.) - 1.) * 25.).clamp(0., 100.) as u64;
        }
    }
    0
}
pub fn score(name: &str, delay: u64, web: u64) -> u64 {
    delay.saturating_add(web / 2).saturating_add(penalty(name))
}

#[derive(Default)]
pub struct Health {
    pub pinned: String,
    pub next: u64,
    pub web: u64,
    pub compare: u64,
    pub cost_check: u64,
    pub rejected: HashMap<String, u64>,
    failures: u8,
    recent_checks: Vec<(u64, bool)>,
    pub unreachable: u8,
}
impl Health {
    pub fn reset_checks(&mut self) {
        self.failures = 0;
        self.unreachable = 0;
        self.recent_checks.clear();
    }
    pub fn needs_replacement(&mut self, reachable: bool, web: Option<bool>, now: u64) -> bool {
        self.recent_checks
            .retain(|&(t, _)| t <= now && now - t <= 180);
        let ok = reachable && web != Some(false);
        if !reachable || web.is_some() {
            self.recent_checks.push((now, !ok));
            if self.recent_checks.len() > 5 {
                self.recent_checks.remove(0);
            }
        }
        self.unreachable = if reachable {
            0
        } else {
            self.unreachable.saturating_add(1)
        };
        if ok {
            if web == Some(true) {
                let unstable = self.recent_checks.iter().rev().take(3).any(|x| x.1);
                self.web = now + if unstable { 20 } else { 120 };
            }
            self.failures = 0;
            self.next = now + 20;
            return false;
        }
        self.failures = self.failures.saturating_add(1);
        self.next = now + 5;
        self.web = 0;
        self.failures >= 2 || self.recent_checks.iter().filter(|x| x.1).count() >= 3
    }
    pub fn candidates(&mut self, mut list: Vec<(String, u64)>, now: u64) -> Vec<(String, u64)> {
        self.rejected.retain(|_, end| *end > now);
        list.retain(|(name, _)| name != &self.pinned && !self.rejected.contains_key(name));
        list.sort_by_cached_key(|(name, d)| score(name, *d, 0));
        for slot in [1, 3] {
            if let Some((i, _)) = list
                .iter()
                .enumerate()
                .skip(slot)
                .min_by_key(|(_, item)| item.1)
            {
                list[slot..=i].rotate_right(1);
            }
        }
        list.truncate(4);
        list
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn intermittent_failure_and_expiry() {
        let mut h = Health::default();
        for t in [0, 25] {
            assert!(!h.needs_replacement(true, Some(false), t));
            assert!(!h.needs_replacement(true, Some(true), t + 5));
            assert_eq!(h.web, t + 25);
        }
        assert!(h.needs_replacement(true, Some(false), 50));
        assert_eq!(h.unreachable, 0);
        h.reset_checks();
        assert!(!h.needs_replacement(true, Some(false), 55));
        for t in [60, 80, 100] {
            assert!(!h.needs_replacement(true, Some(true), t));
        }
        assert_eq!(h.web, 220);
        assert!(!h.needs_replacement(true, Some(false), 221));
        assert!(!h.needs_replacement(true, Some(true), 226));
        assert!(!h.needs_replacement(true, Some(false), 246));
    }
    #[test]
    fn cost_latency_and_cooldown() {
        assert_eq!(penalty("台湾1|5x倍率"), 100);
        assert_eq!(penalty("A 倍率：1.5"), 12);
        assert_eq!(penalty("A 2倍"), 25);
        assert_eq!(penalty("A 0.5×"), 0);
        assert_eq!(penalty("A 12"), 0);
        let mut h = Health {
            pinned: "A".into(),
            ..Default::default()
        };
        h.rejected.insert("B".into(), 30);
        let names = vec![
            ("A".into(), 2),
            ("B".into(), 6),
            ("C 5x".into(), 10),
            ("D".into(), 80),
        ];
        assert_eq!(
            h.candidates(names.clone(), 5),
            vec![("D".into(), 80), ("C 5x".into(), 10)]
        );
        assert_eq!(h.candidates(names, 31)[0].0, "B");
        let group = vec![("X".into(), 90), ("Y".into(), 80), ("Z 5x".into(), 30)];
        assert_eq!(h.candidates(group, 32)[1].0, "Z 5x");
        let links = vec![
            ("one".into(), 49),
            ("two".into(), 64),
            ("three".into(), 98),
            ("four".into(), 121),
            ("five 5x".into(), 53),
            ("six 5x".into(), 65),
        ];
        let picks = h.candidates(links, 32);
        assert_eq!(picks[1].0, "five 5x");
        assert_eq!(picks[3].0, "six 5x");
        assert!(!h.needs_replacement(false, None, 10));
        assert_eq!(h.next, 15);
        assert!(!h.needs_replacement(true, Some(true), 15));
        assert!(!h.needs_replacement(false, None, 35));
        assert!(h.needs_replacement(false, None, 40));
    }
}
