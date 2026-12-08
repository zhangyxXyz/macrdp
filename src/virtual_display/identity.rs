//! Resolve WindowServer renumbering using the descriptor belonging to this
//! process. An external monitor can have exactly the same resolution.
#[derive(Clone, Copy)]
pub(super) struct Candidate {
    id: u32,
    vendor: u32,
    product: u32,
    serial: u32,
    builtin: bool,
}

pub(super) const VENDOR: u32 = u32::from_be_bytes(*b"macr");

fn choose(live: u32, product: u32, serial: u32, displays: &[Candidate]) -> Option<u32> {
    let mut owned = displays.iter().filter(|d| {
        !d.builtin && d.id != 0 && d.vendor == VENDOR && d.product == product && d.serial == serial
    });
    match (owned.next(), owned.next()) {
        (Some(d), None) => Some(d.id),
        (Some(_), Some(_)) => None,
        // Some OS versions report a virtual panel as 'unkn'. In that case
        // require confirmation from the owned CGVirtualDisplay object itself.
        _ => displays
            .iter()
            .find(|d| {
                d.id != 0
                    && d.id == live
                    && !d.builtin
                    && (d.vendor == 0 || d.vendor == u32::from_be_bytes(*b"unkn"))
            })
            .map(|d| d.id),
    }
}

#[cfg(target_os = "macos")]
pub(super) fn resolve(live: u32, product: u32, serial: u32, ids: &[u32]) -> Option<u32> {
    use core_graphics::display::CGDisplay;
    extern "C" {
        fn CGDisplayVendorNumber(id: u32) -> u32;
        fn CGDisplaySerialNumber(id: u32) -> u32;
    }
    let candidates: Vec<_> = ids
        .iter()
        .map(|&id| Candidate {
            id,
            vendor: unsafe { CGDisplayVendorNumber(id) },
            product: CGDisplay::new(id).model_number(),
            serial: unsafe { CGDisplaySerialNumber(id) },
            builtin: CGDisplay::new(id).is_builtin(),
        })
        .collect();
    choose(live, product, serial, &candidates)
}

#[cfg(test)]
mod tests {
    use super::*;
    const PRODUCT: u32 = u32::from_be_bytes(*b"macH");

    #[test]
    fn shared_serial_cannot_identify_a_different_product() {
        let serial = crate::virtual_display::stable_serial(501);
        let ours = panel(42, VENDOR, serial);
        let other = Candidate {
            id: 43,
            product: u32::from_be_bytes(*b"macT"),
            ..ours
        };
        assert_ne!(other.product, PRODUCT);
        assert_eq!(choose(43, PRODUCT, serial, &[other, ours]), Some(42));
        assert_eq!(choose(43, PRODUCT, serial, &[other]), None);
        assert_eq!(choose(42, other.product, serial, &[ours, other]), Some(43));
    }

    fn panel(id: u32, vendor: u32, serial: u32) -> Candidate {
        Candidate {
            id,
            vendor,
            product: PRODUCT,
            serial,
            builtin: false,
        }
    }
    #[test]
    fn follows_only_our_virtual_display_across_renumbering() {
        let ours = panel(23, VENDOR, 42);
        let dell = panel(22, 0x10ac, 100);
        let foreign = panel(24, VENDOR, 43);
        assert_eq!(choose(22, PRODUCT, 42, &[dell, ours, foreign]), Some(23));
        assert_eq!(choose(23, PRODUCT, 42, &[ours]), Some(23));
        assert_eq!(choose(22, PRODUCT, 42, &[dell, foreign]), None);
        assert_eq!(choose(24, PRODUCT, 42, &[foreign]), None);
        assert_eq!(choose(0, PRODUCT, 42, &[]), None);
        assert_eq!(
            choose(23, PRODUCT, 42, &[ours, panel(25, VENDOR, 42)]),
            None
        );
    }
    #[test]
    fn extra_displays_follow_their_own_serial_across_id_reuse() {
        let main = panel(17, VENDOR, 42);
        let extra = panel(29, VENDOR, 42 | (1 << 24));
        let reused = panel(21, 0x10ac, 42);
        assert_eq!(
            choose(21, PRODUCT, extra.serial, &[main, extra, reused]),
            Some(29)
        );
        assert_eq!(
            choose(21, PRODUCT, main.serial, &[main, extra, reused]),
            Some(17)
        );
        // Neither a stale live id nor the physical panel's dimensions can
        // establish ownership when an extra disappears.
        assert_eq!(choose(21, PRODUCT, extra.serial, &[main, reused]), None);
        assert_eq!(choose(main.id, PRODUCT, extra.serial, &[main]), None);
    }

    #[test]
    fn unknown_descriptor_requires_the_live_object_to_report_that_id() {
        let unknown = panel(23, u32::from_be_bytes(*b"unkn"), 0);
        assert_eq!(choose(23, PRODUCT, 42, &[unknown]), Some(23));
        assert_eq!(choose(22, PRODUCT, 42, &[unknown]), None);
        assert_eq!(
            choose(
                23,
                PRODUCT,
                42,
                &[Candidate {
                    builtin: true,
                    ..unknown
                }]
            ),
            None
        );
    }
}
