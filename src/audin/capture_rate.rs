//! Some Windows RDP sessions negotiate 44.1 kHz PCM16 mono but send 220/221
//! frames every 10 ms. A known-frequency loopback confirms 22.05 kHz PCM.
//! The same sizes every 5 ms are valid 44.1 kHz. Require both size and
//! sustained cadence, never packet size or a stalled connection alone.

use std::time::{Duration, Instant};

#[derive(Default)]
pub(super) struct CaptureRate {
    start: Option<Instant>,
    packets: usize,
    frames: usize,
    pending_change: bool,
    converter: Option<Upsampler>,
}

impl CaptureRate {
    /// Called only for negotiated 44.1 kHz mono. Keep passing through during
    /// detection, without adding a jitter buffer or delaying other clients.
    pub(super) fn observe(&mut self, frames: usize, now: Instant) -> Option<&mut Upsampler> {
        if !matches!(frames, 220 | 221) {
            *self = Self::default();
            return None;
        }
        let Some(start) = self.start else {
            self.start = Some(now);
            return None;
        };
        let elapsed = now.saturating_duration_since(start);
        if elapsed > Duration::from_millis(600) {
            // Do not carry timing or filter history across a capture pause.
            *self = Self {
                start: Some(now),
                ..Self::default()
            };
            return None;
        }

        // Count only packets after the time origin. Use elapsed time to end
        // a window so batches of native 5 ms packets cannot mimic 10 ms PCM.
        self.packets += 1;
        self.frames += frames;
        if elapsed >= Duration::from_millis(200) {
            let hz = (self.frames as f64 / elapsed.as_secs_f64()).round() as usize;
            let paired = (2 * self.frames).abs_diff(441 * self.packets) <= 2;
            let change = if self.converter.is_some() {
                hz >= 35_280 // at least 80% of the native rate
            } else {
                paired && hz.abs_diff(22_050) <= 4_410 // within 20% of half rate
            };
            if change && self.pending_change {
                self.converter = if self.converter.is_none() {
                    tracing::info!(
                        hz,
                        "mic feed: detected 22050 Hz mono PCM, resampling to 44100 Hz"
                    );
                    Some(Upsampler::default())
                } else {
                    tracing::info!(hz, "mic feed: resumed native 44100 Hz mono PCM");
                    None
                };
                self.pending_change = false;
            } else {
                self.pending_change = change;
            }
            self.start = Some(now);
            self.packets = 0;
            self.frames = 0;
        }
        self.converter.as_mut()
    }
}

/// Fixed 2x interpolation. The integer phase is just a delay, the half phase
/// is a symmetric Lanczos-8 kernel. Keep the history across packet boundaries.
/// Eight input frames of delay (<0.4 ms), no allocations in the audio path.
#[derive(Default)]
pub(super) struct Upsampler {
    history: [f32; 16],
}

impl Upsampler {
    pub(super) fn push(&mut self, sample: f32) -> [f32; 2] {
        // sinc(x) * sinc(x / 8) at x = 7.5, 6.5, ..., 0.5, normalized for DC.
        const TAPS: [f32; 8] = [
            -0.002_810_408,
            0.010655367,
            -0.022272918,
            0.039246872,
            -0.06487748,
            0.10780093,
            -0.2000841,
            0.63234174,
        ];
        let h = &mut self.history;
        h.copy_within(1.., 0);
        h[15] = sample;
        let mid: f32 = TAPS
            .iter()
            .enumerate()
            .map(|(i, k)| k * (h[i] + h[15 - i]))
            .sum();
        [h[7], mid.clamp(-1.0, 1.0)]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stream(rate: &mut CaptureRate, start: Instant, n: u64, interval_ms: u64) -> bool {
        rate.observe(
            220 + n as usize % 2,
            start + Duration::from_millis(n * interval_ms),
        )
        .is_some()
    }

    #[test]
    fn requires_both_packet_shape_and_sustained_half_rate() {
        let start = Instant::now();
        let mut rate = CaptureRate::default();
        for n in 0..100 {
            assert!(!stream(&mut rate, start, n, 5), "native 5 ms packets");
        }
        for batch in [2, 8, 16, 20, 40] {
            let mut rate = CaptureRate::default();
            for n in 0..500 {
                let t = start + Duration::from_millis(n / batch * batch * 5);
                assert!(
                    rate.observe(220 + n as usize % 2, t).is_none(),
                    "batch size {batch}"
                );
            }
        }
        for (frames, ms) in [(441, 10), (441, 20), (220, 10), (221, 10)] {
            let mut rate = CaptureRate::default();
            for n in 0..120 {
                assert!(rate
                    .observe(frames, start + Duration::from_millis(n * ms))
                    .is_none());
            }
        }
        let mut rate = CaptureRate::default();
        for n in 0..120 {
            // A stalled 5 ms stream draining in a burst can make one window
            // look half-rate. The next window must confirm it.
            let ms = if (20..40).contains(&n) { 200 } else { n * 5 };
            assert!(rate
                .observe(220 + n as usize % 2, start + Duration::from_millis(ms))
                .is_none());
        }
    }

    #[test]
    fn detects_batched_half_rate_and_releases_on_native_cadence() {
        let start = Instant::now();
        let mut rate = CaptureRate::default();
        for n in 0..100 {
            // Two packets per arrival, every 20 ms.
            let t = start + Duration::from_millis(n / 2 * 20);
            assert_eq!(rate.observe(220 + n as usize % 2, t).is_some(), n >= 40);
        }
        let resumed = start + Duration::from_millis(1000);
        for n in 0..100 {
            let active = stream(&mut rate, resumed, n, 5);
            if n >= 80 {
                assert!(!active, "returned to native rate");
            }
        }
    }

    #[test]
    fn reset_on_pause_or_a_full_packet() {
        let start = Instant::now();
        for (frames, ms) in [(441, 410), (220, 1500)] {
            let mut rate = CaptureRate::default();
            for n in 0..=40 {
                assert_eq!(stream(&mut rate, start, n, 10), n == 40);
            }
            let now = start + Duration::from_millis(ms);
            assert!(rate.observe(frames, now).is_none());
            assert!(!stream(&mut rate, now, 1, 10));
        }
    }

    #[test]
    fn interpolator_preserves_dc_bounds_and_frequency() {
        let mut filter = Upsampler::default();
        for _ in 0..16 {
            filter.push(0.5);
        }
        for v in filter.push(0.5) {
            assert!((v - 0.5).abs() < 1e-6_f32);
        }
        for v in [-1.0, 1.0]
            .into_iter()
            .cycle()
            .take(64)
            .flat_map(|s| filter.push(s))
        {
            assert!((-1.0..=1.0).contains(&v));
        }
        for frequency in [721.0, 1137.0, 6500.0] {
            let mut filter = Upsampler::default();
            let tone = |n: usize| {
                (std::f64::consts::TAU * frequency * n as f64 / 44_100.).sin() as f32 * 0.8
            };
            for n in 0..2205 {
                let out = filter.push(tone(2 * n));
                if n >= 16 {
                    for (j, v) in out.iter().enumerate() {
                        assert!(
                            (*v - tone(2 * n - 16 + j)).abs() < 0.01,
                            "tone {frequency}, input {n}"
                        );
                    }
                }
            }
        }
    }
}
