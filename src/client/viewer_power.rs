use hbb_common::tokio::sync::watch;
use std::sync::OnceLock;

extern "C" {
    fn RDObserveViewerDisplay(changed: extern "C" fn(bool));
}

static DISPLAY: OnceLock<watch::Sender<bool>> = OnceLock::new();

extern "C" fn changed(awake: bool) {
    if let Some(display) = DISPLAY.get() {
        display.send_replace(awake);
    }
}

pub(super) fn subscribe() -> watch::Receiver<bool> {
    static REGISTERED: std::sync::Once = std::sync::Once::new();
    // Stay paused until AppKit supplies the initial state on the main queue.
    let display = DISPLAY.get_or_init(|| watch::channel(false).0);
    REGISTERED.call_once(|| unsafe { RDObserveViewerDisplay(changed) });
    display.subscribe()
}
