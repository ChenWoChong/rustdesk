use std::time::{Duration, Instant};

// Compensate for a late wakeup without issuing a burst after a slow encode.
pub(super) fn deadline(previous: Option<Instant>, now: Instant, period: Duration) -> Instant {
    let late = previous
        .map(|t| now.saturating_duration_since(t))
        .unwrap_or_default();
    if late <= period / 8 {
        now + (period - late)
    } else {
        now + period
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn late_wakeups_do_not_accumulate_or_trigger_catch_up_bursts() {
        let start = Instant::now();
        let period = Duration::from_millis(16);
        let mut next = deadline(None, start, period);
        for _ in 0..59 {
            next = deadline(Some(next), next + Duration::from_millis(1), period);
        }
        assert_eq!(next, start + period * 60);
        let stalled = next + period * 3;
        assert_eq!(deadline(Some(next), stalled, period), stalled + period);
    }
}
