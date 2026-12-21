use crate::{
    client::QualityStatus,
    ui_session_interface::{InvokeUiSession, Session},
};
use hbb_common::{log, sodiumoxide::crypto::auth};
use std::{
    ffi::c_void,
    io::{self, Write},
    net::{Ipv4Addr, TcpListener, TcpStream},
    os::fd::AsRawFd,
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

extern "C" {
    fn rd_wire_new(fd: i32, key: *const u8, width: i32, height: i32) -> *mut c_void;
    fn rd_wire_free(wire: *mut c_void);
    fn rd_read_frame(wire: *mut c_void, frame: *mut *mut c_void) -> i32;
    fn CVPixelBufferRelease(frame: *mut c_void);
}

#[derive(Default)]
struct State {
    socket: Mutex<Option<TcpStream>>,
    closed: AtomicBool,
    active: Arc<AtomicBool>,
    frames: AtomicUsize,
    bytes: AtomicUsize,
    rgb: AtomicBool,
}

pub(crate) struct Video(Arc<State>);

impl Drop for Video {
    fn drop(&mut self) {
        let mut socket = self.0.socket.lock().unwrap();
        self.0.closed.store(true, Ordering::Release);
        self.0.active.store(false, Ordering::Release);
        if let Some(stream) = socket.take() {
            let _ = stream.shutdown(std::net::Shutdown::Both);
        }
    }
}

impl Video {
    pub(crate) fn status(&self, elapsed: usize) -> Option<QualityStatus> {
        if !self.0.active.load(Ordering::Acquire) {
            return None;
        }
        let frames = self.0.frames.swap(0, Ordering::Relaxed);
        let bytes = self.0.bytes.swap(0, Ordering::Relaxed);
        let rgb = self.0.rgb.load(Ordering::Relaxed);
        Some(QualityStatus {
            speed: Some(format!("{:.2}MB/s", bytes as f64 / elapsed as f64 / 1000.0)),
            fps: [(0, (frames * 1000 / elapsed) as i32)].into(),
            chroma: Some(if rgb { "4:4:4" } else { "4:2:0" }.into()),
            raw_format: Some(if rgb { "BGRA" } else { "NV12" }),
            ..Default::default()
        })
    }

    pub(crate) fn active(&self) -> Arc<AtomicBool> {
        self.0.active.clone()
    }

    pub(crate) fn start<T: InvokeUiSession>(session: &Session<T>, display: usize) -> Option<Self> {
        Self::start_inner(session, display, None)
    }

    pub(crate) fn start_at_size<T: InvokeUiSession>(
        session: &Session<T>,
        display: usize,
        width: i32,
        height: i32,
    ) -> Option<Self> {
        Self::start_inner(session, display, Some((width, height)))
    }

    fn start_inner<T: InvokeUiSession>(
        session: &Session<T>,
        display: usize,
        requested_size: Option<(i32, i32)>,
    ) -> Option<Self> {
        let lc = session.lc.read().unwrap();
        let (host, local, rgb) = if let Some(profile) = &lc.auto_nv12 {
            (profile.host.clone(), profile.local, false)
        } else {
            (
                std::env::var("RUSTDESK_NV12_SSH").ok()?,
                std::env::var("RUSTDESK_NV12_LOCAL").ok()?.parse().ok()?,
                std::env::var("RUSTDESK_NV12_RGB").as_deref() == Ok("1"),
            )
        };
        if display != 0
            || host.is_empty()
            || host.starts_with('-')
            || !host
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"_.@-".contains(&b))
            || (lc.auto_nv12.is_none() && !crate::flutter::cv_pixel_buffer_render_enabled())
        {
            return None;
        }
        let pi = lc.peer_info.as_ref()?;
        if lc.get_toggle_option("privacy-mode") {
            return None;
        }
        if !lc.thunderbolt_selected() || pi.platform != "Mac OS" || pi.displays.len() != 1 {
            return None;
        }
        let d = pi.displays.first()?;
        let (w, h) = requested_size.unwrap_or((d.width, d.height));
        let mode = match (w, h) {
            (5120, 2880) if rgb => "session5rgb",
            (4096, 2304) if rgb => "session4096rgb",
            (3840, 2160) if rgb => "session4rgb",
            (5120, 2880) => "session5",
            (4096, 2304) => "session4096",
            (3840, 2160) => "session4",
            _ => return None,
        };
        let peer: Ipv4Addr = lc.get_id().parse().ok()?;
        drop(lc);
        let state = Arc::<State>::default();
        let video = Self(state.clone());
        let session = session.clone();
        std::thread::Builder::new()
            .name("nv12-receive".into())
            .spawn(move || {
                let result = state.receive(&host, local, peer, mode, |stream, key| {
                    let wire = unsafe { rd_wire_new(stream.as_raw_fd(), key.0.as_ptr(), w, h) };
                    if wire.is_null() {
                        return Err(io::Error::other("invalid NV12 pool"));
                    }
                    let mut frames = 0u64;
                    let mut stills = 0;
                    let start = Instant::now();
                    let rc = loop {
                        let mut frame = std::ptr::null_mut();
                        let kind = unsafe { rd_read_frame(wire, &mut frame) };
                        if kind < 0 {
                            break kind;
                        }
                        if frame.is_null() {
                            continue;
                        }
                        let submitted = !state.closed.load(Ordering::Acquire)
                            && session.ui_handler.on_cv_pixel_buffer(display, frame);
                        unsafe { CVPixelBufferRelease(frame) };
                        if !submitted {
                            break 0;
                        }
                        let rgb = kind & 0x2000 != 0;
                        let pixels = w as usize * h as usize;
                        let bytes = if rgb {
                            pixels * 4 / 12 * (kind & 0xfff).count_ones() as usize
                        } else {
                            pixels * 3 / 2
                        };
                        state.rgb.store(rgb, Ordering::Relaxed);
                        state.frames.fetch_add(1, Ordering::Relaxed);
                        state.bytes.fetch_add(bytes, Ordering::Relaxed);
                        frames += 1;
                        if rgb {
                            stills += 1;
                        }
                        if frames == 1 {
                            let _guard = state.socket.lock().unwrap();
                            if state.closed.load(Ordering::Acquire) {
                                break 0;
                            }
                            state.active.store(true, Ordering::Release);
                            // Only stop encoded video after submitting a complete frame to a texture.
                            session.capture_displays(vec![], vec![], vec![]);
                            log::info!("NV12 direct video active {w}x{h}");
                        }
                    };
                    unsafe { rd_wire_free(wire) };
                    log::info!(
                        "NV12 ended ({rc}), {frames} frames, {stills} RGB updates in {:?}",
                        start.elapsed()
                    );
                    Ok(())
                });
                if let Err(e) = result {
                    log::warn!("NV12 unavailable, keeping standard video: {e}");
                }
                if state.active.swap(false, Ordering::AcqRel)
                    && !state.closed.load(Ordering::Acquire)
                {
                    session.capture_displays(vec![display as i32], vec![], vec![]);
                    session.refresh_video(display as i32);
                }
            })
            .map_err(|e| log::warn!("NV12 thread unavailable: {e}"))
            .ok()?;
        Some(video)
    }
}

impl State {
    fn receive(
        &self,
        host: &str,
        local: Ipv4Addr,
        peer: Ipv4Addr,
        mode: &str,
        run: impl FnOnce(&TcpStream, &auth::Key) -> io::Result<()>,
    ) -> io::Result<()> {
        let listener = TcpListener::bind((local, 45921))?;
        listener.set_nonblocking(true)?;
        let key = auth::gen_key();
        let mut child = Command::new("/usr/bin/ssh")
            .args([
                "-T",
                "-o",
                "StrictHostKeyChecking=yes",
                "-o",
                "BatchMode=yes",
                "-o",
                "ConnectTimeout=5",
                host,
            ])
            .arg(format!(
                "~/.local/share/rustdesk-dev/thunderbolt/nv5/send-live.sh {local} {peer} {mode}"
            ))
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .spawn()?;
        let result = (|| {
            child
                .stdin
                .take()
                .ok_or_else(|| io::Error::other("SSH stdin"))?
                .write_all(&key.0)?;
            let deadline = Instant::now() + Duration::from_secs(10);
            while !self.closed.load(Ordering::Acquire) && Instant::now() < deadline {
                match listener.accept() {
                    Ok((mut stream, addr)) if addr.ip() == peer => {
                        drop(listener);
                        stream.set_nonblocking(false)?;
                        stream.set_nodelay(true)?;
                        stream.set_read_timeout(Some(Duration::from_secs(4)))?;
                        stream.set_write_timeout(Some(Duration::from_secs(4)))?;
                        *self.socket.lock().unwrap() = Some(stream.try_clone()?);
                        if self.closed.load(Ordering::Acquire) {
                            return Ok(());
                        }
                        stream.write_all(&auth::authenticate(mode.as_bytes(), &key).0)?;
                        return run(&stream, &key);
                    }
                    Ok(_) => continue,
                    Err(e) if e.kind() == io::ErrorKind::WouldBlock => (),
                    Err(e) => return Err(e),
                }
                if child.try_wait()?.is_some() {
                    return Err(io::Error::other("sender exited"));
                }
                std::thread::sleep(Duration::from_millis(20));
            }
            Err(io::Error::other("NV12 connection cancelled or timed out"))
        })();
        self.socket.lock().unwrap().take();
        let _ = child.kill();
        let _ = child.wait();
        result
    }
}
