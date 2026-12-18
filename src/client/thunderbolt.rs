#[cfg(all(target_os = "macos", feature = "flutter", feature = "hwcodec"))]
pub(super) mod auto;
#[cfg(all(target_os = "macos", feature = "flutter", feature = "hwcodec"))]
pub(super) mod nv12;

// The launcher checks the macOS route before starting the viewer. Never apply
// its override to a relay, another session, or an ID resolved by rendezvous.
pub(super) fn selected(peer: &str, direct: Option<bool>, target: Option<&str>) -> bool {
    direct == Some(true) && target == Some(peer) && peer.parse::<std::net::Ipv4Addr>().is_ok()
}

// The existing HEVC encoder scales 4K quality units by about 0.1 Mbps.
// Stay within the server's 2000-unit ceiling, even for a hand-set environment.
pub(super) fn quality(mbps: Option<&str>) -> i32 {
    match mbps {
        Some("100") => 1000,
        Some("150") => 1500,
        Some("200") => 2000,
        _ => 500,
    }
}

// Keep decoding interdependent frames, but coalesce redundant presentations
// while catching up. Always present the tail, even if the desktop goes idle.
pub(super) fn should_present(queued: usize, elapsed: std::time::Duration) -> bool {
    queued == 0 || elapsed >= std::time::Duration::from_nanos(1_000_000_000 / 60)
}

// A refresh restarts the remote encoder. Give the FPS reduction one sampling
// interval to drain a transient backlog, unless the queue is close to full.
#[derive(Debug, Default)]
pub(super) struct Backlog {
    overloaded: bool,
}

impl Backlog {
    pub(super) fn needs_refresh(&mut self, queued: usize, limit: usize, capacity: usize) -> bool {
        let was_overloaded = self.overloaded;
        self.overloaded = queued > limit;
        self.overloaded && (was_overloaded || queued >= capacity * 3 / 4)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn bitrate_presets_keep_the_original_default_and_encoder_limit() {
        assert_eq!(quality(None), 500);
        assert_eq!(quality(Some("100")), 1000);
        assert_eq!(quality(Some("150")), 1500);
        assert_eq!(quality(Some("200")), 2000);
        assert_eq!(quality(Some("201")), 500);
    }

    #[test]
    fn refresh_only_for_sustained_or_near_full_backlog() {
        let mut queue = Backlog::default();
        assert!(!queue.needs_refresh(35, 30, 120));
        assert!(!queue.needs_refresh(0, 30, 120));
        assert!(!queue.needs_refresh(40, 30, 120));
        assert!(queue.needs_refresh(40, 30, 120));
        assert!(Backlog::default().needs_refresh(91, 30, 120));
    }

    #[test]
    fn only_explicit_direct_ip_matches() {
        let ip = "192.0.2.1";
        assert!(selected(ip, Some(true), Some(ip)));
        assert!(!selected(ip, Some(true), None));
        assert!(!selected(ip, Some(false), Some(ip)));
        assert!(!selected(ip, None, Some(ip)));
        assert!(!selected("192.0.2.2", Some(true), Some(ip)));
        assert!(!selected("123456", Some(true), Some("123456")));
    }

    #[test]
    fn backlog_does_not_starve_the_display_or_hide_the_last_frame() {
        assert!(!should_present(4, Duration::from_millis(5)));
        assert!(should_present(3, Duration::from_millis(17)));
        assert!(should_present(0, Duration::from_millis(2)));
    }
}
