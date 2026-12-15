//! Ctrl+C: stop the capture cleanly instead of being killed on the spot.
//!
//! Killed on the spot, the program would leave PresentMon running and its
//! unfiltered CSV (every program on screen) on disk. With [`install`], Ctrl+C
//! (and Ctrl+Break on Windows) only sets a flag; the capture loop sees it,
//! stops, and the normal clean-up runs (PresentMon is closed, the unfiltered
//! file deleted).

use std::sync::atomic::{AtomicBool, Ordering};

static INTERRUPTED: AtomicBool = AtomicBool::new(false);

/// True once Ctrl+C was pressed (after [`install`]).
pub fn requested() -> bool {
    INTERRUPTED.load(Ordering::SeqCst)
}

/// Catch Ctrl+C from now on. Returns false if the OS refused.
pub fn install() -> bool {
    imp::install()
}

#[cfg(unix)]
mod imp {
    use super::{Ordering, INTERRUPTED};

    extern "C" fn on_signal(_signal: libc::c_int) {
        // Only an atomic store: safe inside a signal handler.
        INTERRUPTED.store(true, Ordering::SeqCst);
    }

    pub fn install() -> bool {
        let handler: extern "C" fn(libc::c_int) = on_signal;
        // SAFETY: the handler only stores to an atomic.
        unsafe { libc::signal(libc::SIGINT, handler as libc::sighandler_t) != libc::SIG_ERR }
    }
}

#[cfg(windows)]
mod imp {
    use super::{Ordering, INTERRUPTED};
    use windows_sys::Win32::Foundation::BOOL;
    use windows_sys::Win32::System::Console::{
        SetConsoleCtrlHandler, CTRL_BREAK_EVENT, CTRL_C_EVENT,
    };

    unsafe extern "system" fn on_ctrl(kind: u32) -> BOOL {
        if kind == CTRL_C_EVENT || kind == CTRL_BREAK_EVENT {
            INTERRUPTED.store(true, Ordering::SeqCst);
            1 // handled: the process keeps running and cleans up
        } else {
            0 // closing the window, logging off: the default
        }
    }

    pub fn install() -> bool {
        // SAFETY: registers a handler that only stores to an atomic.
        unsafe { SetConsoleCtrlHandler(Some(on_ctrl), 1) != 0 }
    }
}

#[cfg(not(any(unix, windows)))]
mod imp {
    pub fn install() -> bool {
        false
    }
}

#[cfg(all(test, unix))]
mod tests {
    #[test]
    fn ctrl_c_sets_the_flag_instead_of_ending_the_process() {
        assert!(super::install());
        assert!(!super::requested());
        // SAFETY: raise only delivers SIGINT to this process, now handled.
        assert_eq!(unsafe { libc::raise(libc::SIGINT) }, 0);
        assert!(super::requested());
    }
}
