use std::time::Duration;

pub const DEFAULT: u16 = 7890;
pub fn candidates() -> impl Iterator<Item = u16> {
    std::iter::once(DEFAULT).chain(17891..=17922)
}

// Evaluated lazily on the connection worker, never while painting or restoring.
pub fn ready(
    port: u16,
    mut available: impl FnMut(u16) -> bool,
    mut wait: impl FnMut(Duration),
) -> bool {
    if available(port) {
        return true;
    }
    if port == DEFAULT {
        for _ in 0..12 {
            wait(Duration::from_millis(250));
            if available(port) {
                return true;
            }
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn connection_order() {
        for (release, backup, expected, waits) in [
            (0, None, Some(DEFAULT), 0),
            (4, Some(17891), Some(DEFAULT), 4),
            (12, Some(17891), Some(DEFAULT), 12),
            (13, Some(17893), Some(17893), 12),
            (13, None, None, 12),
        ] {
            let mut probes = Vec::new();
            let mut elapsed = Duration::ZERO;
            let selected = candidates().find(|&port| {
                ready(
                    port,
                    |p| {
                        probes.push(p);
                        (p == DEFAULT && probes.len() > release) || Some(p) == backup
                    },
                    |d| {
                        assert_eq!(d, Duration::from_millis(250));
                        elapsed += d;
                    },
                )
            });
            assert_eq!(selected, expected);
            assert_eq!(elapsed, Duration::from_millis(waits * 250));
            let mut order = vec![7890; waits as usize + 1];
            order.extend(17891..=expected.unwrap_or(17922));
            assert_eq!(probes, order);
        }
    }
}
