//! Validate the hardware *after* the last CGVirtualDisplay disappears. On
//! macOS 27 WindowServer can replace both active displays with virtual copies
//! in the very transaction that removes our last surface. The copies have
//! the original EDIDs, geometry and primary flag, but no hardware mode list.

use std::time::Duration;

#[cfg(test)]
mod tests;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Panel {
    id: u32,
    vendor: u32,
    model: u32,
    serial: u32,
}

impl Panel {
    fn matches(self, other: Self) -> bool {
        (self.vendor, self.model, self.serial) == (other.vendor, other.model, other.serial)
            && (self.id == other.id || self.serial != 0)
    }
}

#[derive(Clone, Copy, Debug)]
struct Output {
    panel: Panel,
    virtual_device: Option<bool>,
    modes: Option<bool>,
    awake: bool,
    asleep: bool,
}

impl Output {
    fn physical(self) -> bool {
        self.virtual_device != Some(true)
            && self.modes == Some(true)
            && self.panel.vendor != super::identity::VENDOR
    }
}

/// Preserve multiplicity for two identical panels, but replace a saved ID
/// when a monitor is re-registered. No numeric ID alone establishes identity.
#[derive(Default)]
pub(super) struct PhysicalOutputs {
    panels: Vec<Panel>,
}

impl PhysicalOutputs {
    /// A successful empty scan from startup says nothing about the final
    /// topology. Keep known panels across gaps, but only trust this sample
    /// for deciding whether the machine is still headless.
    fn include(&mut self, visible: Option<Vec<Output>>, retiring: u32) -> bool {
        let Some(visible) = visible else { return false };
        let mut complete = true;
        let mut current = Vec::new();
        for d in visible {
            if d.panel.id == retiring {
                complete = false;
            } else if d.panel.vendor == super::identity::VENDOR {
                continue;
            } else if d.physical() && (d.awake || d.asleep) {
                current.push(d.panel);
            } else if d.virtual_device != Some(true) || d.modes != Some(true) {
                // A hot-plug in progress, a missing mode list or a substitute.
                complete = false;
            }
        }
        for saved in &mut self.panels {
            if let Some(i) = current.iter().position(|p| saved.matches(*p)) {
                *saved = current.swap_remove(i);
            }
        }
        self.panels.extend(current);
        complete
    }
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
enum State {
    Ready,
    Waiting,
    Substitute,
}

fn classify(expected: &[Panel], outputs: &[Output], retiring: u32) -> State {
    // The first sample after objc_release can still show the previous layout.
    if outputs.iter().any(|d| d.panel.id == retiring) {
        return State::Waiting;
    }
    let mut used = vec![false; outputs.len()];
    let mut state = State::Ready;
    for target in expected {
        let matches = |d: &Output| target.matches(d.panel);
        if let Some(i) = outputs
            .iter()
            .enumerate()
            .position(|(i, d)| !used[i] && matches(d) && d.physical() && d.awake)
        {
            used[i] = true;
        } else if outputs
            .iter()
            .any(|d| matches(d) && d.virtual_device == Some(true) && d.modes != Some(true))
        {
            return State::Substitute;
        } else {
            state = State::Waiting;
        }
    }
    state
}

const STABLE: Duration = Duration::from_millis(600);

/// Require a continuous run of good readings. An enumeration failure or a
/// single returning substitute starts the interval over.
#[derive(Default)]
struct Confirmation(Option<Duration>);

impl Confirmation {
    fn observe(&mut self, elapsed: Duration, state: State) -> bool {
        if state != State::Ready {
            self.0 = None;
            return false;
        }
        elapsed.saturating_sub(*self.0.get_or_insert(elapsed)) >= STABLE
    }
}

/// One detection pass for a slow wake. Only a positive match for a
/// virtual substitute warrants a temporary registration. A missing cable
/// or an unrelated monitor must not cause a registration loop.
fn verify_release(
    mut observe: impl FnMut(Duration) -> State,
    detect: impl FnOnce(),
    refresh: impl FnOnce() -> State,
) -> State {
    if observe(Duration::from_millis(1400)) == State::Ready {
        return State::Ready;
    }
    detect();
    match observe(Duration::from_secs(7)) {
        State::Substitute => refresh(),
        result => result,
    }
}

#[cfg(target_os = "macos")]
mod native {
    use super::*;
    use crate::virtual_display::{macos::online_displays, private_api, wake_display};
    use core_graphics::display::CGDisplay;
    use std::time::Instant;

    fn outputs() -> Option<Vec<Output>> {
        let ids = online_displays().ok()?;
        Some(
            ids.into_iter()
                .map(|id| {
                    let d = CGDisplay::new(id);
                    let asleep = d.is_asleep();
                    Output {
                        panel: Panel {
                            id,
                            vendor: d.vendor_number(),
                            model: d.model_number(),
                            serial: d.serial_number(),
                        },
                        virtual_device: private_api::virtual_device(id),
                        modes: private_api::has_modes(id),
                        awake: d.is_active() && !asleep && d.display_mode().is_some(),
                        asleep,
                    }
                })
                .collect(),
        )
    }

    impl PhysicalOutputs {
        pub(in crate::virtual_display) fn prepare() -> Self {
            let mut targets = Self::default();
            targets.include_visible();
            if !targets.panels.is_empty()
                && (crate::session_lock::display_asleep(None) || targets.state(0) != State::Ready)
            {
                wake_display();
                if targets.wait(0, Duration::from_secs(8)) != State::Ready {
                    tracing::warn!("physical wake still pending before virtual registration");
                }
            }
            targets
        }

        // A host can start with only substitutes. Registering the primary
        // surface can bring the hardware back into the online list.
        pub(in crate::virtual_display) fn include_visible(&mut self) -> bool {
            self.include(outputs(), 0)
        }

        fn scan_at_release(&mut self, retiring: u32) -> bool {
            let start = Instant::now();
            loop {
                if self.include(outputs(), retiring) {
                    return true;
                }
                if start.elapsed() >= Duration::from_millis(1500) {
                    return false;
                }
                std::thread::sleep(Duration::from_millis(150));
            }
        }

        fn state(&self, retiring: u32) -> State {
            outputs().map_or(State::Waiting, |out| classify(&self.panels, &out, retiring))
        }

        /// Runs on the display coordinator. A new capture cannot acquire a
        /// display between verification and the last recovery handle's drop.
        pub(in crate::virtual_display) fn release(&mut self, handle: private_api::Handle) -> bool {
            // Pick up a monitor attached in the middle of a headless session.
            let retiring = handle.live_display_id();
            let _power = crate::display_power::DisplaySleepAssertion::during_virtual_transition();
            self.scan_at_release(0);
            if !self.panels.is_empty() {
                // An idle timer can expire between overlay restoration and the
                // last lease. Refresh user activity without unlocking the session.
                wake_display();
                if crate::session_lock::display_asleep(None) || self.state(0) != State::Ready {
                    let before = self.wait(0, Duration::from_secs(8));
                    if before != State::Ready {
                        tracing::warn!(
                            ?before,
                            "hardware wake not confirmed before virtual display release"
                        );
                    }
                }
            }
            drop(handle);
            if self.panels.is_empty() {
                // A newly attached screen may first appear during teardown.
                let complete = self.scan_at_release(retiring);
                if self.panels.is_empty() {
                    if !complete {
                        tracing::warn!("unable to verify physical display inventory");
                    }
                    return complete;
                }
                wake_display();
            }
            let state = verify_release(
                |timeout| self.wait(retiring, timeout),
                || {
                    wake_display();
                    let detected = private_api::detect_displays();
                    tracing::warn!(
                        detected,
                        "physical outputs not yet restored; probing displays"
                    );
                },
                || self.refresh_hardware(),
            );
            if state != State::Ready {
                tracing::error!(
                    ?state,
                    count = self.panels.len(),
                    "physical outputs not confirmed after virtual display release"
                );
                return false;
            }
            crate::display_power::allow_link_to_settle();
            tracing::info!(
                count = self.panels.len(),
                "physical outputs stable after virtual display release"
            );
            true
        }

        // On macOS 27, registration makes WindowServer assign hardware
        // display pipes again. Use a raw handle so its drop cannot recurse.
        fn refresh_hardware(&self) -> State {
            let bridge = objc2::rc::autoreleasepool(|_| {
                private_api::create(
                    1280,
                    720,
                    60,
                    "macrdp recovery",
                    false,
                    false,
                    (340.0, 191.0),
                    std::process::id() | 0x8000_0000,
                    Some(u32::from_be_bytes(*b"macR")),
                )
            });
            let bridge = match bridge {
                Ok(handle) => handle,
                Err(error) => {
                    tracing::warn!(%error, "could not refresh display registration");
                    return State::Substitute;
                }
            };
            let id = bridge.live_display_id();
            wake_display();
            let during = self.wait(0, Duration::from_secs(8));
            tracing::warn!(
                ?during,
                "rechecking hardware after temporary display removal"
            );
            drop(bridge);
            self.wait(id, Duration::from_secs(8))
        }

        fn wait(&self, retiring: u32, timeout: Duration) -> State {
            let start = Instant::now();
            let mut stable = Confirmation::default();
            loop {
                let state = self.state(retiring);
                let elapsed = start.elapsed();
                if stable.observe(elapsed, state) {
                    return State::Ready;
                }
                if elapsed >= timeout {
                    return if state == State::Ready {
                        State::Waiting
                    } else {
                        state
                    };
                }
                std::thread::sleep(Duration::from_millis(150));
            }
        }
    }
}
