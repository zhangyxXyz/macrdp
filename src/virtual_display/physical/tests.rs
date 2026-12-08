use super::*;

fn panel(id: u32, serial: u32) -> Panel {
    Panel {
        id,
        vendor: 0x10ac,
        model: 0x41c0,
        serial,
    }
}

fn live(panel: Panel) -> Output {
    Output {
        panel,
        virtual_device: Some(false),
        modes: Some(true),
        awake: true,
        asleep: false,
    }
}

fn substitute(panel: Panel, id: u32) -> Output {
    Output {
        panel: Panel { id, ..panel },
        virtual_device: Some(true),
        modes: Some(false),
        awake: true,
        asleep: false,
    }
}

#[test]
fn release_can_replace_both_dells_with_active_copies_of_their_edids() {
    let targets = [panel(1, 11), panel(2, 22)];
    let [a, b] = targets.map(live);
    let retiring = substitute(panel(111, 33), 111);
    let copies = [substitute(a.panel, 112), substitute(b.panel, 113)];
    // The pre-release layout can still be visible on the first poll.
    assert_eq!(classify(&targets, &[a, b, retiring], 111), State::Waiting);
    assert_eq!(classify(&targets, &copies, 111), State::Substitute);
    assert_eq!(classify(&targets, &[a, copies[1]], 111), State::Substitute);
    assert_eq!(classify(&targets, &[b, a], 111), State::Ready);
}

#[test]
fn missing_asleep_or_modeless_panel_cannot_complete_a_pair() {
    let targets = [panel(1, 11), panel(2, 22)];
    let [a, b] = targets.map(live);
    assert_eq!(classify(&targets, &[a], 0), State::Waiting);
    for incomplete in [
        Output { awake: false, ..b },
        Output { modes: None, ..b },
        Output {
            modes: Some(false),
            ..b
        },
        Output {
            virtual_device: Some(true),
            ..b
        },
    ] {
        assert_eq!(classify(&targets, &[a, incomplete], 0), State::Waiting);
    }
    // An unavailable private virtual-device query alone does not overrule
    // a valid mode list, but our own display can never be a physical target.
    assert!(Output {
        virtual_device: None,
        ..b
    }
    .physical());
    assert!(!live(Panel {
        vendor: super::super::identity::VENDOR,
        ..b.panel
    })
    .physical());
}

#[test]
fn serial_follows_renumbering_but_a_recycled_id_is_not_a_match() {
    let target = panel(1, 11);
    for other in [
        panel(1, 22),
        Panel {
            vendor: 12,
            ..target
        },
        Panel {
            model: 34,
            ..target
        },
    ] {
        assert_eq!(classify(&[target], &[live(other)], 0), State::Waiting);
    }
    assert_eq!(classify(&[target], &[live(panel(9, 11))], 0), State::Ready);
}

#[test]
fn identical_monitors_without_serial_numbers_require_their_original_ids() {
    let targets = [panel(1, 0), panel(2, 0)];
    let [a, b] = targets.map(live);
    assert_eq!(
        classify(&targets, &[a, live(panel(3, 0))], 0),
        State::Waiting
    );
    assert_eq!(classify(&targets, &[b, a], 0), State::Ready);
}

#[test]
fn one_output_cannot_confirm_two_panels_with_the_same_serial() {
    let targets = [panel(1, 11), panel(2, 11)];
    let a = live(panel(7, 11));
    assert_eq!(classify(&targets, &[a], 0), State::Waiting);
    assert_eq!(
        classify(&targets, &[a, live(panel(8, 11))], 0),
        State::Ready
    );
}

#[test]
fn enumeration_gap_or_recurring_substitute_restarts_stability_window() {
    for interruption in [State::Waiting, State::Substitute] {
        let mut confirm = Confirmation::default();
        let tick = Duration::from_millis(1);
        assert!(!confirm.observe(Duration::ZERO, State::Ready));
        assert!(!confirm.observe(STABLE - tick, State::Ready));
        assert!(!confirm.observe(STABLE, interruption));
        assert!(!confirm.observe(STABLE + tick, State::Ready));
        assert!(!confirm.observe(STABLE * 2, State::Ready));
        assert!(confirm.observe(STABLE * 2 + tick, State::Ready));
    }
}

#[test]
fn no_physical_displays_is_a_valid_headless_session() {
    assert_eq!(classify(&[], &[], 111), State::Ready);
}

#[test]
fn headless_hotplug_and_re_registration_preserve_physical_inventory() {
    let mut saved = PhysicalOutputs::default();
    assert!(saved.include(Some(vec![]), 0));
    assert!(saved.panels.is_empty());
    let pair = |a, b| Some(vec![live(panel(a, 11)), live(panel(b, 22))]);
    assert!(saved.include(pair(1, 2), 0));
    assert!(saved.include(pair(7, 8), 0));
    assert_eq!(saved.panels, [panel(7, 11), panel(8, 22)]);
    assert!(!saved.include(None, 0));
    assert!(saved.include(Some(vec![live(panel(7, 11))]), 0));
    assert_eq!(saved.panels.len(), 2);
    assert!(saved.include(Some(vec![live(panel(7, 11)), live(panel(9, 11))]), 0));
    assert_eq!(saved.panels.len(), 3);
}

#[test]
fn headless_release_requires_a_fresh_inventory_after_removal() {
    let mut saved = PhysicalOutputs::default();
    let ours = live(Panel {
        vendor: super::super::identity::VENDOR,
        ..panel(111, 33)
    });
    assert!(saved.include(Some(vec![ours]), 0));
    assert!(!saved.include(None, 111));
    assert!(!saved.include(Some(vec![ours]), 111));
    assert!(saved.panels.is_empty());
    assert!(saved.include(Some(vec![]), 111));
}

#[test]
fn hotplug_without_modes_is_not_a_confirmed_headless_topology() {
    let mut saved = PhysicalOutputs::default();
    assert!(saved.include(Some(vec![]), 0));
    let d = live(panel(7, 11));
    for pending in [
        Output { modes: None, ..d },
        Output { awake: false, ..d },
        substitute(d.panel, 8),
    ] {
        assert!(!saved.include(Some(vec![pending]), 111));
        assert!(saved.panels.is_empty());
    }
    assert!(saved.include(
        Some(vec![Output {
            awake: false,
            asleep: true,
            ..d
        }]),
        111
    ));
    assert_eq!(saved.panels, [d.panel]);
}

/// Run on a monitor-free host, or from a fresh process while another
/// session has detached the physical monitors. The test itself must not
/// alter the host's physical display configuration.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires a locked Mac with no physical displays online"]
fn headless_registration_live() {
    use crate::virtual_display::{screen_authentication_is_required, VirtualDisplay};
    use core_graphics::display::CGDisplay;
    assert_eq!(screen_authentication_is_required(), Some(true));
    for _ in 0..2 {
        let mut targets = PhysicalOutputs::default();
        assert!(targets.include_visible(), "display inventory unavailable");
        assert!(
            targets.panels.is_empty(),
            "requires physical outputs offline"
        );
        let mut vd = VirtualDisplay::new(3840, 2160, 60, true, 2).unwrap();
        vd.resize(3840, 2160, 2).unwrap();
        let active = CGDisplay::active_displays().unwrap();
        assert!(active.contains(&vd.display_id()));
        assert_eq!(vd.mode_px(), (3840, 2160));
        assert_eq!(vd.size_pts(), (1920.0, 1080.0));
        assert!(crate::virtual_display::is_hidpi_virtual_display(
            vd.display_id()
        ));
        assert!(vd.finish(), "headless release was not verified");
    }
    assert_eq!(screen_authentication_is_required(), Some(true));
}

/// Reproduce the sleep edge on a locked, otherwise idle Mac with real
/// monitors. Never issue a sleep request from the normal test suite.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "puts attached monitors to sleep with a live virtual display; locked Mac only"]
fn sleep_before_last_release_live() {
    use crate::virtual_display::{screen_authentication_is_required, VirtualDisplay};
    use core_graphics::display::CGDisplay;
    use std::time::Instant;
    assert_eq!(screen_authentication_is_required(), Some(true));
    let targets = PhysicalOutputs::prepare();
    assert!(!targets.panels.is_empty(), "requires physical displays");
    let vd = VirtualDisplay::new(1920, 1080, 60, false, 1).unwrap();
    assert_eq!(screen_authentication_is_required(), Some(true));
    assert!(std::process::Command::new("/usr/bin/pmset")
        .arg("displaysleepnow")
        .status()
        .unwrap()
        .success());
    let start = Instant::now();
    while !targets
        .panels
        .iter()
        .all(|p| CGDisplay::new(p.id).is_asleep())
    {
        assert!(
            start.elapsed() < Duration::from_secs(10),
            "sleep was not observed"
        );
        std::thread::sleep(Duration::from_millis(100));
    }
    assert!(vd.finish(), "outputs failed to return after display sleep");
    assert_eq!(screen_authentication_is_required(), Some(true));
}

#[test]
fn only_persistent_hardware_substitutes_trigger_registration() {
    use std::cell::Cell;
    for (first, after_probe, final_state, probes, registrations) in [
        (State::Ready, State::Waiting, State::Ready, 0, 0),
        (State::Waiting, State::Ready, State::Ready, 1, 0),
        (State::Substitute, State::Ready, State::Ready, 1, 0),
        (State::Waiting, State::Waiting, State::Waiting, 1, 0),
        (State::Substitute, State::Substitute, State::Ready, 1, 1),
        (State::Waiting, State::Substitute, State::Substitute, 1, 1),
    ] {
        let probed = Cell::new(0);
        let mut registered = 0;
        let actual = verify_release(
            |_| {
                if probed.get() == 0 {
                    first
                } else {
                    after_probe
                }
            },
            || probed.set(probed.get() + 1),
            || {
                registered += 1;
                final_state
            },
        );
        assert_eq!(
            (actual, probed.get(), registered),
            (final_state, probes, registrations)
        );
    }
}
