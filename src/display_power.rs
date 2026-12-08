//! Idle display sleep can remove the only ScreenCaptureKit source in Detach.
//! Hold an IOKit assertion for the served RDP connection, including any
//! reactivation that rebuilds capture within that connection.

use std::net::SocketAddr;
use std::time::Duration;

use core_foundation::{
    base::TCFType,
    string::{CFString, CFStringRef},
};
use ironrdp_server::{ConnectionHandler, ConnectionInfo, PostConnectionAction, ServerError};

#[link(name = "IOKit", kind = "framework")]
extern "C" {
    fn IOPMAssertionCreateWithName(
        assertion_type: CFStringRef,
        level: u32,
        name: CFStringRef,
        id: *mut u32,
    ) -> libc::c_int;
    fn IOPMAssertionRelease(id: u32) -> libc::c_int;
    fn IOPMAssertionCreateWithDescription(
        assertion_type: CFStringRef,
        name: CFStringRef,
        details: CFStringRef,
        reason: CFStringRef,
        bundle: CFStringRef,
        timeout: f64,
        timeout_action: CFStringRef,
        id: *mut u32,
    ) -> libc::c_int;
}

/// A locked Mac can reach its display idle deadline just as the display
/// link finishes training. Allow the monitor time to show the lock screen.
/// IOKit owns the timeout and releases this assertion even on reconnect.
pub(crate) fn allow_link_to_settle() {
    let kind = CFString::new("PreventUserIdleDisplaySleep");
    let name = CFString::new("macrdp physical display link settling");
    let action = CFString::new("TimeoutActionRelease");
    let mut id = 0;
    let status = unsafe {
        IOPMAssertionCreateWithDescription(
            kind.as_concrete_TypeRef(),
            name.as_concrete_TypeRef(),
            std::ptr::null(),
            std::ptr::null(),
            std::ptr::null(),
            12.0,
            action.as_concrete_TypeRef(),
            &mut id,
        )
    };
    if status != 0 {
        tracing::warn!(status, "could not grant display link settling time");
    }
}

pub(crate) const ASSERTION_NAME: &str = "macrdp active Detach session";
const ASSERTION_LEVEL_ON: u32 = 255; // kIOPMAssertionLevelOn

pub(crate) struct DisplaySleepAssertion(u32);

impl DisplaySleepAssertion {
    fn acquire(name: &str) -> Result<Self, libc::c_int> {
        let assertion_type = CFString::new("PreventUserIdleDisplaySleep");
        let name = CFString::new(name);
        let mut id = 0;
        // IOKit borrows both strings for this call and writes the ID on success.
        let status = unsafe {
            IOPMAssertionCreateWithName(
                assertion_type.as_concrete_TypeRef(),
                ASSERTION_LEVEL_ON,
                name.as_concrete_TypeRef(),
                &mut id,
            )
        };
        if status == 0 {
            Ok(Self(id))
        } else {
            Err(status)
        }
    }

    pub(crate) fn during_detach_restore() -> Option<Self> {
        match Self::acquire("macrdp Detach display restoration") {
            Ok(assertion) => Some(assertion),
            Err(status) => {
                tracing::warn!(
                    status,
                    "could not prevent idle display sleep during Detach restore"
                );
                None
            }
        }
    }

    /// The connection hook can already be gone when the last capture
    /// lease is retired. Cover native registration and final verification
    /// without keeping an idle server's displays on.
    pub(crate) fn during_virtual_transition() -> Option<Self> {
        Self::acquire("macrdp virtual display transition")
            .map_err(|status| {
                tracing::warn!(
                    status,
                    "could not inhibit display sleep during a virtual display change"
                )
            })
            .ok()
    }
}

impl Drop for DisplaySleepAssertion {
    fn drop(&mut self) {
        // The guard owns the successful creation's one reference.
        let status = unsafe { IOPMAssertionRelease(self.0) };
        if status != 0 {
            tracing::warn!(status, "could not release Detach session display assertion");
        }
    }
}

/// The accept loop serves one session at a time. A preempting client receives
/// connection info only after the previous session's disconnect hook has run.
#[derive(Default)]
pub struct DetachDisplaySleepHook(Option<DisplaySleepAssertion>);

impl ConnectionHandler for DetachDisplaySleepHook {
    fn on_connection_info(&mut self, _: &ConnectionInfo) {
        match DisplaySleepAssertion::acquire(ASSERTION_NAME) {
            Ok(assertion) => self.0 = Some(assertion),
            Err(status) => {
                tracing::warn!(
                    status,
                    "could not prevent idle display sleep during Detach session"
                );
            }
        }
    }

    fn on_disconnected(
        &mut self,
        _: SocketAddr,
        _: Duration,
        _: Option<&ServerError>,
    ) -> PostConnectionAction {
        self.0 = None;
        PostConnectionAction::Continue
    }
}
