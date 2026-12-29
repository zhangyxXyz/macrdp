//! Forward macOS system audio to the RDP client via the RDPSND SVC.
//!
//! We tap the same display ScreenCaptureKit gives us video for, but with a
//! second SCStream configured for audio output (`captures_audio = true`,
//! `SCStreamOutputType::Audio`). SCK delivers 32-bit float PCM at the
//! configured sample rate; we convert to 16-bit signed PCM interleaved and
//! ship via `RdpsndServerMessage::Wave`.

use std::sync::{
    atomic::{AtomicBool, AtomicU64, Ordering},
    Arc, Mutex,
};

use ironrdp_rdpsnd::pdu::{AudioFormat, WaveFormat};
use ironrdp_rdpsnd::server::{NegotiatedFormat, RdpsndError, RdpsndServerHandler};
// Only the macOS capture path ships waves via the unified ServerEvent fallback;
// on the Linux cross-compile stub this name is unused.
#[cfg(target_os = "macos")]
use ironrdp_rdpsnd::server::RdpsndServerMessage;
use ironrdp_server::{AudioWave, ServerEvent, ServerEventSender, SoundServerFactory};
use tokio::sync::mpsc;
use tracing::{debug, info, warn};

// ScreenCaptureKit only honors 8000/16000/24000/48000 Hz, so we capture at
// 48 kHz. The advertised RDPSND format, however, is 44.1 kHz: Windows audio
// endpoints are commonly 44.1 native, and feeding clients at that rate lets
// them play directly without internal resampling, which is what was causing
// the ~20% over-feed / drift on mstsc. The capture loop resamples 48 -> 44.1
// before handing PCM to the client.
const SCK_SAMPLE_RATE: u32 = 48000;
const SAMPLE_RATE: u32 = 44100;
const CHANNELS: u16 = 2;
const BITS_PER_SAMPLE: u16 = 16;

static SHUTTING_DOWN: AtomicBool = AtomicBool::new(false);
/// Retire capture before slow physical-display shutdown. Private tap teardown
/// normally follows on the next 250ms tick; process exit also releases its HAL objects.
pub fn shutdown() {
    SHUTTING_DOWN.store(true, Ordering::SeqCst);
}
#[cfg(target_os = "macos")]
fn capture_is_current(generation: &AtomicU64, mine: u64) -> bool {
    !SHUTTING_DOWN.load(Ordering::SeqCst) && generation.load(Ordering::SeqCst) == mine
}

/// First-use failure can be a TCC denial and must not trigger another prompt.
/// After capture has started, route changes may temporarily make HAL unavailable.
/// Open and read failures share five retries (250/500/1000/2000/4000ms). Only
/// valid stereo samples replenish the budget, never a successful open alone.
#[cfg(any(target_os = "macos", test))]
#[derive(Default)]
struct TapRecovery {
    started: bool,
    reopen_failures: u32,
}
#[cfg(any(target_os = "macos", test))]
#[derive(Debug, PartialEq, Eq)]
enum TapRecoveryAction {
    Cancelled,
    Stop,
    RetryAfter(u64),
}
#[cfg(any(target_os = "macos", test))]
impl TapRecovery {
    fn opened(&mut self) {
        self.started = true;
    }
    fn received_samples(&mut self, left: &[f32], right: &[f32]) {
        if !left.is_empty()
            && left.len() == right.len()
            && left.iter().chain(right).all(|sample| sample.is_finite())
        {
            self.reopen_failures = 0;
        }
    }
    fn retry_after_failure(&mut self, current: bool) -> TapRecoveryAction {
        if !current {
            return TapRecoveryAction::Cancelled;
        }
        if !self.started {
            return TapRecoveryAction::Stop;
        }
        self.reopen_failures = self.reopen_failures.saturating_add(1);
        if self.reopen_failures <= 5 {
            TapRecoveryAction::RetryAfter(250 << (self.reopen_failures - 1))
        } else {
            TapRecoveryAction::Stop
        }
    }
}

/// None selects the original ScreenCaptureKit path. Only All may take a
/// global tap. A named route never falls back when its device goes offline.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CaptureRoute {
    Default,
    All,
    Device(String),
}

impl CaptureRoute {
    pub(crate) fn scope(&self) -> &'static str {
        match self {
            Self::Default => "default",
            Self::All => "all",
            Self::Device(_) => "device",
        }
    }
}

type Sender = Arc<Mutex<Option<mpsc::UnboundedSender<ServerEvent>>>>;
type AudioSender = Arc<Mutex<Option<mpsc::Sender<AudioWave>>>>;

// Session-scoped diagnostics; never infer audible playback from capture start.
#[derive(Default)]
struct AudioStatus {
    generation: u64,
    phase: &'static str,
    remote_only: Option<bool>,
    capture_scope: Option<&'static str>,
    last_error: Option<String>,
    peak: Option<f32>,
}
fn audio_status() -> &'static Mutex<AudioStatus> {
    static STATUS: std::sync::OnceLock<Mutex<AudioStatus>> = std::sync::OnceLock::new();
    STATUS.get_or_init(|| Mutex::new(AudioStatus::default()))
}
pub fn status() -> serde_json::Value {
    let s = audio_status().lock().unwrap_or_else(|e| e.into_inner());
    serde_json::json!({"phase": if s.phase.is_empty() { "idle" } else { s.phase },
        "remote_only": s.remote_only, "capture_scope": s.capture_scope, "last_error": s.last_error,
        "source_peak_last_window": s.peak})
}
fn update_status(generation: u64, update: impl FnOnce(&mut AudioStatus)) {
    let mut s = audio_status().lock().unwrap_or_else(|e| e.into_inner());
    if s.generation == generation {
        update(&mut s);
    }
}
struct StatusGuard(u64);
impl Drop for StatusGuard {
    fn drop(&mut self) {
        update_status(self.0, |s| {
            if s.phase != "failed" {
                s.phase = "idle";
                s.peak = None;
            }
        });
    }
}

#[derive(Debug)]
pub struct MacRdpsnd {
    sender: Sender,
    /// Dedicated bounded channel for Wave PDUs. Set by ironrdp-server
    /// via `set_audio_sender`. When present, the capture loop sends
    /// every Wave directly here, bypassing the unified `ServerEvent`
    /// stream. The server reads it in its own arm of the connection's
    /// select loop, so a sustained inbound cliprdr stream (e.g., large
    /// `--lazy-paste` Windows→Mac transfer) or a backlog of other server
    /// events does not starve audio output.
    audio_sender: AudioSender,
    // Monotonic capture-loop generation, shared with every backend this
    // factory builds. mstsc's cert-prompt reconnect makes ironrdp build a
    // second backend (and thus a second capture loop) while the first may
    // still be alive; both would feed the shared `sender` and the client
    // would receive ~2x the audio. Each `start()` claims a new generation;
    // older capture loops observe the bump and exit, so at most one runs.
    generation: Arc<AtomicU64>,
    /// Shared "client minimized / SuppressOutput" flag, same Arc the
    /// vendor server flips and capture.rs reads. `None` disables the
    /// audio mute (e.g., test/Linux-stub builds without server plumbing).
    display_suppressed: Option<crate::capture::SuppressedFlag>,
    /// When true (default) and `display_suppressed` is set, the capture
    /// loop stops emitting Wave PDUs while the client is minimized so
    /// the client's audio renderer drains naturally. Pass
    /// `--no-mute-on-minimize` on the CLI to flip this off.
    mute_on_minimize: bool,
    route: Option<CaptureRoute>,
    /// When true (`--enable-aac`), advertise AAC-LC ahead of PCM so clients
    /// that decode it negotiate compressed audio (~11x smaller than PCM).
    /// PCM stays in the list as the automatic fallback.
    enable_aac: bool,
    /// Target AAC bitrate in bits/sec (`--aac-bitrate`, default 128_000).
    /// Used both to size the advertised format and to configure the encoder.
    aac_bitrate: u32,
    /// Weak ownership lets audio follow the video surface without extending
    /// its lifetime through disconnect or a pending physical restore.
    virtual_display: Option<crate::display_session::WeakDisplay>,
}

impl MacRdpsnd {
    pub fn new(
        display_suppressed: Option<crate::capture::SuppressedFlag>,
        mute_on_minimize: bool,
        route: Option<CaptureRoute>,
        enable_aac: bool,
        aac_bitrate: u32,
        virtual_display: Option<crate::display_session::WeakDisplay>,
    ) -> Self {
        Self {
            sender: Arc::new(Mutex::new(None)),
            audio_sender: Arc::new(Mutex::new(None)),
            generation: Arc::new(AtomicU64::new(0)),
            display_suppressed,
            mute_on_minimize,
            route,
            enable_aac,
            aac_bitrate,
            virtual_display,
        }
    }
}

impl ServerEventSender for MacRdpsnd {
    fn set_sender(&mut self, sender: mpsc::UnboundedSender<ServerEvent>) {
        *self.sender.lock().unwrap() = Some(sender);
    }
}

impl SoundServerFactory for MacRdpsnd {
    fn build_backend(&self) -> Box<dyn RdpsndServerHandler> {
        // AAC first so the negotiation in `start()` (first server format the
        // client also accepts) prefers it; PCM stays as the fallback for
        // clients without AAC decode.
        let formats = server_audio_formats(self.enable_aac, self.aac_bitrate);
        Box::new(MacRdpsndBackend {
            sender: self.sender.clone(),
            audio_sender: self.audio_sender.clone(),
            generation: self.generation.clone(),
            my_gen: 0,
            formats,
            display_suppressed: self.display_suppressed.clone(),
            mute_on_minimize: self.mute_on_minimize,
            route: self.route.clone(),
            aac_bitrate: self.aac_bitrate,
            virtual_display: self.virtual_display.clone(),
        })
    }

    fn set_audio_sender(&mut self, audio_sender: mpsc::Sender<AudioWave>) {
        *self.audio_sender.lock().unwrap() = Some(audio_sender);
    }
}

/// The server audio format list, ordered by our preference (AAC ahead of PCM
/// when `enable_aac`), exactly as `build_backend` advertises on the static
/// RDPSND channel. Exposed so the UDP-multitransport lossy audio DVC
/// (`AUDIO_PLAYBACK_LOSSY_DVC`) can advertise the *same* list it will encode in.
pub fn server_audio_formats(enable_aac: bool, aac_bitrate: u32) -> Vec<AudioFormat> {
    if enable_aac {
        vec![aac_format(aac_bitrate), pcm_format()]
    } else {
        vec![pcm_format()]
    }
}

fn pcm_format() -> AudioFormat {
    let block_align = (CHANNELS as u32) * (BITS_PER_SAMPLE as u32 / 8);
    AudioFormat {
        format: WaveFormat::PCM,
        n_channels: CHANNELS,
        n_samples_per_sec: SAMPLE_RATE,
        n_avg_bytes_per_sec: SAMPLE_RATE * block_align,
        n_block_align: block_align as u16,
        bits_per_sample: BITS_PER_SAMPLE,
        data: None,
    }
}

/// AAC-LC `AUDIO_FORMAT` for `WAVE_FORMAT_AAC_MS` (0xA106).
///
/// Mirrors what FreeRDP's server advertises: `cbSize = 0` (no HEAACWAVEINFO /
/// AudioSpecificConfig blob — `data: None`), `n_block_align = 4`,
/// `bits_per_sample = 16`, with `n_avg_bytes_per_sec` set to the target
/// bitrate/8 so the client sizes its buffers. The wire payload is raw AAC-LC
/// access units (see `src/aac.rs`). `bitrate` is bits/sec.
fn aac_format(bitrate: u32) -> AudioFormat {
    let block_align = (CHANNELS as u32) * (BITS_PER_SAMPLE as u32 / 8);
    AudioFormat {
        format: WaveFormat::AAC_MS,
        n_channels: CHANNELS,
        n_samples_per_sec: SAMPLE_RATE,
        n_avg_bytes_per_sec: bitrate / 8,
        n_block_align: block_align as u16,
        bits_per_sample: BITS_PER_SAMPLE,
        data: None,
    }
}

#[derive(Debug)]
struct MacRdpsndBackend {
    sender: Sender,
    audio_sender: AudioSender,
    generation: Arc<AtomicU64>,
    // Generation claimed by this backend's capture loop, 0 until `start()`.
    my_gen: u64,
    formats: Vec<AudioFormat>,
    /// Shared with the vendor server's SuppressOutput handler — see
    /// [`MacRdpsnd::display_suppressed`].
    display_suppressed: Option<crate::capture::SuppressedFlag>,
    /// Default-on opt-out via `--no-mute-on-minimize`.
    mute_on_minimize: bool,
    route: Option<CaptureRoute>,
    /// Target AAC bitrate (bits/sec); only consulted when the negotiated
    /// format is `WAVE_FORMAT_AAC_MS`.
    aac_bitrate: u32,
    /// Display the audio SCStream binds to — see [`MacRdpsnd::virtual_display`].
    virtual_display: Option<crate::display_session::WeakDisplay>,
}

// Note: format negotiation (server-preference selection + the client-list
// `wFormatNo` index arithmetic that used to live in a local `choose_audio_format`)
// is now owned by ironrdp-rdpsnd (PR #1359): the crate hands `choose_format` the
// mutually-supported formats in our preference order, each carrying the correct
// `wFormatNo`, so the load-bearing "wFormatNo indexes the CLIENT's list" rule is
// enforced upstream. macrdp only picks the top entry (see `choose_format`).

impl RdpsndServerHandler for MacRdpsndBackend {
    fn get_formats(&self) -> &[AudioFormat] {
        &self.formats
    }

    fn choose_format<'a>(
        &mut self,
        common: &'a [NegotiatedFormat],
    ) -> Option<&'a NegotiatedFormat> {
        // `common` is the mutually-supported formats in OUR preference order (AAC
        // ahead of PCM — see `server_audio_formats`), each already carrying the
        // client-list `wFormatNo` the crate stamps onto every wave. So the top entry
        // is our preferred client-accepted format; the crate owns the index arithmetic
        // `choose_audio_format` used to. `common` is never empty here — the crate skips
        // this call when server and client share no format.
        common.first()
    }

    fn start(&mut self, format: &NegotiatedFormat) -> Result<(), Box<dyn RdpsndError>> {
        if SHUTTING_DOWN.load(Ordering::SeqCst) {
            return Ok(());
        }
        // `format` is the one `choose_format` just returned; the crate stamps its
        // wFormatNo onto every wave, so we only need to know whether to encode AAC or
        // ship PCM.
        let use_aac = format.format().format == WaveFormat::AAC_MS;
        debug!(
            use_aac,
            "rdpsnd audio streaming starting (format negotiated by the crate)"
        );

        // Claim a fresh generation. Any capture loop from a previous
        // connection sees the bump on its next iteration and exits, so it
        // never feeds the shared event channel alongside this one.
        self.my_gen = self.generation.fetch_add(1, Ordering::SeqCst) + 1;
        *audio_status().lock().unwrap_or_else(|e| e.into_inner()) = AudioStatus {
            generation: self.my_gen,
            phase: "starting",
            remote_only: Some(self.route.is_some()),
            capture_scope: self.route.as_ref().map(CaptureRoute::scope),
            ..AudioStatus::default()
        };

        let sender = self.sender.clone();
        let audio_sender = self.audio_sender.clone();
        let generation = self.generation.clone();
        let my_gen = self.my_gen;
        let display_suppressed = self.display_suppressed.clone();
        let mute_on_minimize = self.mute_on_minimize;
        let route = self.route.clone();
        let aac_bitrate = self.aac_bitrate;
        // A virtual display may exist before SCK can enumerate it. Resolve
        // READY in capture_loop instead of capturing its provisional ID here.
        let virtual_display = self.virtual_display.clone();
        // Dedicated OS thread at USER_INTERACTIVE QoS for the entire
        // capture / resample / channel-send pipeline. Tokio workers ride
        // USER_INITIATED (see main.rs::boost_thread_qos) which a cargo
        // build can preempt for hundreds of ms; that starved capture and
        // produced multi-second audio gaps. A dedicated OS thread at the
        // highest QoS class keeps the SCK pump and rubato resample running
        // even under heavy local CPU load. One thread per connection;
        // the generation counter retires stale loops on reconnect.
        std::thread::Builder::new()
            .name(format!("macrdp-audio-{my_gen}"))
            .spawn(move || {
                let _status = StatusGuard(my_gen);
                #[cfg(target_os = "macos")]
                boost_audio_qos();
                let rt = match tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                {
                    Ok(rt) => rt,
                    Err(e) => {
                        update_status(my_gen, |s| {
                            s.phase = "failed";
                            s.last_error = Some(e.to_string());
                        });
                        warn!("audio: failed to build dedicated runtime: {e}");
                        return;
                    }
                };
                rt.block_on(async move {
                    if let Err(e) = capture_loop(
                        sender,
                        audio_sender,
                        generation,
                        my_gen,
                        display_suppressed,
                        mute_on_minimize,
                        route,
                        use_aac,
                        aac_bitrate,
                        virtual_display,
                    )
                    .await
                    {
                        update_status(my_gen, |s| {
                            s.phase = "failed";
                            s.last_error = Some(e.to_string());
                        });
                        warn!("audio capture loop ended: {e}");
                    }
                });
            })
            .expect("spawn audio capture thread");
        Ok(())
    }

    fn stop(&mut self) {
        if self.my_gen == 0 {
            return;
        }
        // Retire our capture loop, but only if it is still the active one — a
        // newer connection may have already superseded us.
        let _ = self.generation.compare_exchange(
            self.my_gen,
            self.my_gen + 1,
            Ordering::SeqCst,
            Ordering::SeqCst,
        );
    }
}

impl Drop for MacRdpsndBackend {
    fn drop(&mut self) {
        self.stop();
    }
}

/// Promote the calling thread to `QOS_CLASS_USER_INTERACTIVE` (0x21).
/// Reserved for the audio capture thread spawned in `MacRdpsndBackend::start`.
/// USER_INTERACTIVE is the same class WindowServer uses for its event loop,
/// so the scheduler keeps us runnable even when a parallel cargo build pins
/// every other thread; the audio pipeline then never starves long enough
/// for the vendor-server lag tracker to declare a writer stall.
#[cfg(target_os = "macos")]
fn boost_audio_qos() {
    use std::os::raw::{c_int, c_uint};
    const QOS_CLASS_USER_INTERACTIVE: c_uint = 0x21;
    unsafe extern "C" {
        fn pthread_set_qos_class_self_np(qos_class: c_uint, relative_priority: c_int) -> c_int;
    }
    unsafe {
        let _ = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    }
}
#[cfg(target_os = "macos")]
enum CaptureStream {
    Screen(screencapturekit::async_api::AsyncSCStream, bool),
    Tap(crate::audio_tap::Tap),
}
#[cfg(target_os = "macos")]
impl CaptureStream {
    async fn next(&mut self) -> anyhow::Result<Option<(Vec<f32>, Vec<f32>)>> {
        match self {
            Self::Tap(tap) => tap.next().await.map(Some),
            Self::Screen(stream, logged) => loop {
                let Some(sample) = stream.next().await else {
                    return Ok(None);
                };
                if !*logged {
                    *logged = true;
                    if let Some(fd) = sample.format_description() {
                        let rate = fd.audio_sample_rate().unwrap_or(0.0);
                        let channels = fd.audio_channel_count().unwrap_or(0);
                        info!(rate, channels, "SCK audio format");
                        if rate != 0.0 && (rate - f64::from(SCK_SAMPLE_RATE)).abs() > 1.0 {
                            warn!(
                                rate,
                                "SCK delivered rate differs from the requested 48 kHz input"
                            );
                        }
                    }
                }
                if let Some(list) = sample.audio_buffer_list() {
                    return Ok(Some(float_list_to_planar_f32_stereo(&list)));
                }
            },
        }
    }
    fn stop_capture(&self) {
        if let Self::Screen(stream, _) = self {
            let _ = stream.stop_capture();
        }
    }
}
#[cfg(target_os = "macos")]
impl Drop for CaptureStream {
    fn drop(&mut self) {
        self.stop_capture();
    }
}

/// Re-enumerate on each SCStream open, including restarts after a display
/// renumber. If video owns a virtual display, audio requires that same source.
#[cfg(target_os = "macos")]
async fn open_screen_audio(
    virtual_display: Option<&crate::display_session::WeakDisplay>,
    is_current: impl Fn() -> bool,
) -> anyhow::Result<(CaptureStream, usize)> {
    use anyhow::{anyhow, Context};
    use screencapturekit::async_api::AsyncSCStream;
    use screencapturekit::prelude::{
        CMTime, SCContentFilter, SCStreamConfiguration, SCStreamOutputType,
    };
    // Audio can start before video. Do not let it independently trigger
    // ScreenCaptureKit's permission prompt on each reconnect.
    anyhow::ensure!(
        crate::permissions::screen_allowed(),
        "Screen Recording permission is not granted"
    );
    let display = if let Some(weak) = virtual_display {
        let shared = weak.upgrade().context("video display manager retired")?;
        tokio::time::timeout(std::time::Duration::from_secs(30), async {
            loop {
                anyhow::ensure!(is_current(), "audio session retired");
                if crate::display_session::audio_ready() {
                    let content = crate::capture::shareable_content_for_displays()
                        .await
                        .map_err(|e| {
                            crate::capture::screen_recording_denied(anyhow!(
                                "SCShareableContent for audio: {e:?}"
                            ))
                        })?;
                    let displays = content.displays();
                    let ids: Vec<_> = displays.iter().map(|d| d.display_id()).collect();
                    let id = shared.lock().unwrap().resolve_ready_audio(&ids);
                    if let Some(d) = displays.into_iter().find(|d| Some(d.display_id()) == id) {
                        return Ok::<_, anyhow::Error>(d);
                    }
                }
                tokio::time::sleep(std::time::Duration::from_millis(100)).await;
            }
        })
        .await
        .context("owned virtual display unavailable for audio within 30 seconds")??
    } else {
        let content = tokio::time::timeout(
            std::time::Duration::from_secs(8),
            crate::capture::shareable_content_for_displays(),
        )
        .await
        .context("audio display enumeration exceeded 8 seconds")?
        .map_err(|e| {
            crate::capture::screen_recording_denied(anyhow!("SCShareableContent for audio: {e:?}"))
        })?;
        content
            .displays()
            .into_iter()
            .next()
            .context("no displays for audio capture")?
    };
    anyhow::ensure!(is_current(), "audio session retired");
    let bound_display_id = display.display_id();
    tracing::debug!(
        bound_display_id,
        "audio: SCStream content filter bound to display"
    );
    let filter = SCContentFilter::create()
        .with_display(&display)
        .with_excluding_windows(&[])
        .build();
    // SCK always captures video too. This stream only reads audio, so
    // avoid capturing and dropping full-size images at the refresh rate.
    let min_frame_interval = CMTime::new(1, 1);
    let config = SCStreamConfiguration::new()
        .with_captures_audio(true)
        .with_sample_rate(SCK_SAMPLE_RATE as i32)
        .with_channel_count(CHANNELS as i32)
        .with_width(2)
        .with_height(2)
        .with_minimum_frame_interval(&min_frame_interval);
    let stream = AsyncSCStream::new(&filter, &config, 2, SCStreamOutputType::Audio);
    stream.start_capture().map_err(|e| {
        crate::capture::screen_recording_denied(anyhow!("ScreenCaptureKit start_capture: {e:?}"))
    })?;
    Ok((
        CaptureStream::Screen(stream, false),
        SCK_SAMPLE_RATE as usize,
    ))
}

#[cfg(target_os = "macos")]
#[allow(clippy::too_many_arguments)]
async fn capture_loop(
    sender: Sender,
    audio_sender: AudioSender,
    generation: Arc<AtomicU64>,
    my_gen: u64,
    display_suppressed: Option<crate::capture::SuppressedFlag>,
    mute_on_minimize: bool,
    route: Option<CaptureRoute>,
    use_aac: bool,
    aac_bitrate: u32,
    virtual_display: Option<crate::display_session::WeakDisplay>,
) -> anyhow::Result<()> {
    use anyhow::{anyhow, Context};
    use rubato::Resampler;

    let mut input_buf: [Vec<f32>; 2] = [
        Vec::with_capacity(RESAMPLE_CHUNK * 2),
        Vec::with_capacity(RESAMPLE_CHUNK * 2),
    ];
    // Reused per resampler invocation so the hot path doesn't allocate two
    // Vecs per chunk (`drain(..N).collect()` did at ~46 chunks/sec).
    let mut chunk: [Vec<f32>; 2] = [vec![0.0; RESAMPLE_CHUNK], vec![0.0; RESAMPLE_CHUNK]];

    // Sender is lazily resolved on first emit, then cached. Resolving at the
    // top of capture_loop instead breaks Microsoft Remote Desktop for Mac:
    // that client appears to call `set_sender` *after* `start()`, so an
    // up-front grab returns None and exits silently. The old per-emit lock
    // worked because SCK's first sample takes ~21 ms to arrive, leaving a
    // window for set_sender to populate the Mutex. Lazy-resolve here gives
    // the same robustness without paying for a lock on every wave.
    let mut s: Option<mpsc::UnboundedSender<ServerEvent>> = None;
    let mut audio_s: Option<mpsc::Sender<AudioWave>> = None;

    // AAC encoder, present only when the client negotiated WAVE_FORMAT_AAC_MS
    // (`--enable-aac` and the client advertised AAC decode). Built up front so
    // a failure surfaces immediately rather than mid-stream; if the encoder
    // can't be created we end the loop (no audio) instead of shipping raw PCM
    // bytes the client would try to decode as AAC.
    let mut aac_encoder = if use_aac {
        Some(
            crate::aac::AacEncoder::new(SAMPLE_RATE, CHANNELS, aac_bitrate)
                .context("init AAC encoder")?,
        )
    } else {
        None
    };
    if use_aac {
        info!(bitrate = aac_bitrate, "AAC-LC audio encoding enabled");
    }

    // Shallow queue: SCK's async buffer is a drop-oldest ring of this depth.
    // Each slot is ~20 ms of audio, so 2 caps capture-side staleness at ~40 ms
    // while leaving one slot of headroom against scheduler jitter. Lower would
    // trade dropouts for marginal latency; the real backlog is downstream.
    // Restart bookkeeping. Over a long session ScreenCaptureKit can stop
    // delivering audio samples (the async stream yields `None`) or transiently
    // fail to (re)start; without recovery that left the connection permanently
    // silent while video — a separate SCStream — kept running. We rebuild the
    // stream with capped exponential backoff instead of exiting. `my_gen` is
    // unchanged across restarts, so the generation guard still retires this
    // loop on reconnect and there is no double-capture risk.
    const RESTART_BACKOFF_BASE_MS: u64 = 250;
    const RESTART_BACKOFF_MAX_MS: u64 = 5000;
    let mut consecutive_failures: u32 = 0;
    let remote_only = route.is_some();
    let mut waiting_for_output = false;
    let mut tap_recovery = TapRecovery::default();
    // Capped exponential backoff for capture (re)start failures (250ms→5s).
    let backoff_ms = |failures: u32| {
        RESTART_BACKOFF_MAX_MS.min(RESTART_BACKOFF_BASE_MS << failures.saturating_sub(1).min(5))
    };

    let start_instant = std::time::Instant::now();

    // Per-reader debounce for the mute-on-minimize gate (mirrors
    // `capture.rs`'s `suppressed_since`). `None` while the shared
    // SuppressOutput flag is `false`; set to `Some(Instant::now())` the
    // first chunk we read `true`. The gate only engages once that's
    // been stable for `SUPPRESS_DEBOUNCE` (1 s) so brief flaps under
    // heavy CPU/IO (e.g., mstsc backing off to drain backlog during a
    // cargo build) don't oscillate the mute and cause stutter.
    const SUPPRESS_DEBOUNCE: std::time::Duration = std::time::Duration::from_secs(1);
    let mut suppressed_since: Option<std::time::Instant> = None;

    // Capture diagnostics do not prove client audibility; peak distinguishes
    // actual signal from a healthy-looking stream of zero samples.
    let mut samples_received: u64 = 0;
    let mut source_peak: f32;
    let mut last_rate_log = std::time::Instant::now();
    // Output-side counters. If output samples don't match 44.1 kHz × elapsed
    // (after warm-up), the resampler is producing less audio than it should.
    let mut output_samples: u64 = 0;
    let mut waves_emitted: u64 = 0;
    // Encoded bytes actually shipped per window. Logged as `wire_kbps` so the
    // compression is directly visible: raw PCM sits at ~1411 kbps, AAC-LC at
    // roughly `--aac-bitrate` (~128). The clearest in-log proof `--enable-aac`
    // is doing what it claims.
    let mut bytes_emitted: u64 = 0;
    // Resampled chunks not sent because they were digital silence (see
    // `SilenceGate`), per rate-log window.
    let mut silent_skipped: u64 = 0;
    let mut silence_gate = SilenceGate::default();
    // A stream that delivers only zeros while the Mac plays sound is stale
    // (see `audio_stale`); kept across rebuilds so the backoff holds.
    let mut stale = crate::audio_stale::StaleSilence::default();
    let mut first_audible_logged = false;

    'reconnect: loop {
        if !capture_is_current(&generation, my_gen) {
            debug!(my_gen, "audio capture loop superseded; exiting");
            break 'reconnect;
        }

        // (Re)build the audio SCStream. On a start_capture error, back off and
        // retry rather than ending the loop — a transient failure mid-session
        // must not silence the rest of the connection.
        let opened = if let Some(route) = &route {
            crate::audio_tap::Tap::open(route).map(|tap| {
                let rate = tap.rate as usize;
                (CaptureStream::Tap(tap), rate)
            })
        } else {
            crate::AUDIO_STREAM_BUILDS.fetch_add(1, Ordering::Relaxed);
            open_screen_audio(virtual_display.as_ref(), || {
                capture_is_current(&generation, my_gen)
            })
            .await
        };
        let (mut stream, input_rate) = match opened {
            Ok(opened) => {
                if remote_only {
                    tap_recovery.opened();
                }
                opened
            }
            Err(e) => {
                if !capture_is_current(&generation, my_gen) {
                    break 'reconnect;
                }
                // An offline output is not a failed tap. Resolve the same route
                // until it returns, without opening a tap or requesting TCC.
                if e.is::<crate::audio_tap::RouteUnavailable>() {
                    if !waiting_for_output {
                        waiting_for_output = true;
                        warn!(my_gen, "waiting for audio output: {e}");
                        update_status(my_gen, |s| {
                            s.phase = "waiting_for_output";
                            s.last_error = Some(e.to_string());
                            s.peak = None;
                        });
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                    continue 'reconnect;
                }
                consecutive_failures = consecutive_failures.saturating_add(1);
                let backoff = if remote_only {
                    // No repeated first-use permission prompt, no audible SCK
                    // fallback, and no permanent silence on the first transient
                    // HAL error during an already-running session's route change.
                    match tap_recovery.retry_after_failure(capture_is_current(&generation, my_gen))
                    {
                        TapRecoveryAction::Cancelled => break 'reconnect,
                        TapRecoveryAction::Stop => return Err(e),
                        TapRecoveryAction::RetryAfter(delay) => delay,
                    }
                } else {
                    backoff_ms(consecutive_failures)
                };
                update_status(my_gen, |s| {
                    s.phase = "recovering";
                    s.last_error = Some(e.to_string());
                    s.peak = None;
                });
                warn!(
                    attempt = consecutive_failures,
                    backoff_ms = backoff,
                    "audio capture start failed; retrying: {e}"
                );
                tokio::time::sleep(std::time::Duration::from_millis(backoff)).await;
                continue 'reconnect;
            }
        };
        if !capture_is_current(&generation, my_gen) {
            break 'reconnect;
        }
        waiting_for_output = false;
        let mut resampler = new_resampler(input_rate)?;
        source_peak = 0.0;
        debug!(my_gen, "audio capture started");
        // A fresh format line per (re)start doubles as a "stream healthy again"
        // marker in the log.
        info!(input_rate, remote_only, "audio capture source ready");
        update_status(my_gen, |s| {
            s.phase = "capturing";
            s.peak = None;
            s.last_error = None;
        });
        // Drop any partial pre-gap chunk so we don't stitch samples across the
        // restart discontinuity.
        input_buf[0].clear();
        input_buf[1].clear();

        loop {
            if !capture_is_current(&generation, my_gen) {
                debug!(my_gen, "audio capture loop superseded; exiting");
                stream.stop_capture();
                break 'reconnect;
            }
            // Manual A/V resync hotkey (Ctrl+Alt+Shift+R, set in input.rs via
            // crate::RESYNC_AUDIO): rebuild the SCK stream now. The brief capture
            // gap lets the client's downstream audio backlog (audiodg) drain and
            // re-baselines the server-side wave timing — the same effect a
            // minimize→unminimize achieves. This is a deliberate resync, not a
            // failure, so reset the backoff and rebuild immediately.
            // Started while the display setup re-moded or arranged the
            // displays (crate::REBIND_AUDIO, set by capture.rs): a stream bound
            // before that can go on delivering only zeros (live 2026-11-30),
            // so bind again to the settled display.
            if crate::REBIND_AUDIO.swap(false, Ordering::Relaxed) && !remote_only {
                // The outer loop resolves a fresh filter from the owned display.
                consecutive_failures = 0;
                info!(
                    my_gen,
                    "audio started during the display setup: rebinding it to the settled display"
                );
                continue 'reconnect;
            }
            if crate::RESYNC_AUDIO.swap(false, Ordering::Relaxed) {
                stream.stop_capture();
                consecutive_failures = 0;
                info!(
                    my_gen,
                    "manual A/V resync (Ctrl+Alt+Shift+R): rebuilding audio capture stream"
                );
                continue 'reconnect;
            }
            // Both sources dequeue only on Ready. Silence is not an error;
            // the tick still observes disconnect and the resync hotkey.
            let sample =
                match tokio::time::timeout(std::time::Duration::from_millis(250), stream.next())
                    .await
                {
                    Err(_) => continue,
                    Ok(Ok(Some(sample))) => sample,
                    ended => {
                        let error = match ended {
                            Ok(Err(error)) => error,
                            _ => anyhow!("audio capture source ended"),
                        };
                        stream.stop_capture();
                        drop(stream); // Release local muting BEFORE any backoff.
                        if !capture_is_current(&generation, my_gen) {
                            break 'reconnect;
                        }
                        if error.is::<crate::audio_tap::RouteChanged>() {
                            info!(my_gen, "audio output changed, rebinding remote playback");
                            continue 'reconnect;
                        }
                        consecutive_failures = consecutive_failures.saturating_add(1);
                        let backoff = if remote_only {
                            match tap_recovery
                                .retry_after_failure(capture_is_current(&generation, my_gen))
                            {
                                TapRecoveryAction::Cancelled => break 'reconnect,
                                TapRecoveryAction::Stop => {
                                    return Err(
                                        error.context("remote-only audio recovery exhausted")
                                    );
                                }
                                TapRecoveryAction::RetryAfter(delay) => delay,
                            }
                        } else {
                            backoff_ms(consecutive_failures)
                        };
                        update_status(my_gen, |s| {
                            s.phase = "recovering";
                            s.last_error = Some(error.to_string());
                            s.peak = None;
                        });
                        warn!(
                            attempt = consecutive_failures,
                            backoff_ms = backoff,
                            "audio source ended; rebuilding capture: {error}"
                        );
                        tokio::time::sleep(std::time::Duration::from_millis(backoff)).await;
                        continue 'reconnect;
                    }
                };
            if !capture_is_current(&generation, my_gen) {
                break 'reconnect;
            }
            consecutive_failures = 0;
            let (in_left, in_right) = sample;
            if remote_only {
                tap_recovery.received_samples(&in_left, &in_right);
            }
            for value in in_left.iter().chain(&in_right) {
                if value.is_finite() {
                    source_peak = source_peak.max(value.abs());
                }
            }
            let all_zero = in_left.iter().chain(in_right.iter()).all(|&s| s == 0.0);
            if !all_zero && !first_audible_logged {
                first_audible_logged = true;
                info!(
                    my_gen,
                    after_ms = start_instant.elapsed().as_millis() as u64,
                    stale_rebuilds = stale.rebuilds(),
                    "audio: first audible samples from the capture stream"
                );
            }
            // Only ScreenCaptureKit binds to a display. Reopening a private
            // tap on silence would briefly release its local mute.
            if !remote_only
                && stale.observe(
                    std::time::Instant::now(),
                    all_zero,
                    crate::audio_stale::output_playing,
                )
            {
                warn!(
                    my_gen,
                    attempt = stale.rebuilds(),
                    "audio capture delivered only silence while the Mac is playing sound; \
                     rebinding the capture stream"
                );
                continue 'reconnect;
            }
            input_buf[0].extend_from_slice(&in_left);
            input_buf[1].extend_from_slice(&in_right);

            // Track actual delivery rate. One sample = one frame (per channel),
            // so left-channel count is what we compare against SCK_SAMPLE_RATE.
            samples_received += in_left.len() as u64;
            if last_rate_log.elapsed() >= std::time::Duration::from_secs(5) {
                let elapsed = last_rate_log.elapsed().as_secs_f64();
                let measured_in = samples_received as f64 / elapsed;
                let measured_out = output_samples as f64 / elapsed;
                let measured_waves = waves_emitted as f64 / elapsed;
                let expected_in = input_rate as f64;
                let expected_out = f64::from(SAMPLE_RATE);
                let avg_wave_samples = if waves_emitted > 0 {
                    output_samples as f64 / waves_emitted as f64
                } else {
                    0.0
                };
                let avg_wave_ms = if waves_emitted > 0 {
                    avg_wave_samples / f64::from(SAMPLE_RATE) * 1000.0
                } else {
                    0.0
                };
                // FFT resampling may emit empty chunks; count actual nonempty
                // waves instead of assuming one wave per input callback.
                let expected_waves = if avg_wave_samples > 0.0 {
                    expected_out / avg_wave_samples
                } else {
                    0.0
                };
                let wire_kbps = bytes_emitted as f64 * 8.0 / elapsed / 1000.0;
                update_status(my_gen, |s| s.peak = Some(source_peak));
                debug!(
                    source_peak,
                    in_rate = measured_in,
                    in_expected = expected_in,
                    out_rate = measured_out,
                    out_expected = expected_out,
                    waves_per_sec = measured_waves,
                    waves_expected = expected_waves,
                    avg_wave_samples,
                    avg_wave_ms,
                    wire_kbps,
                    silent_skipped,
                    codec = if use_aac { "aac" } else { "pcm" },
                    model_wave_ms = RESAMPLE_CHUNK as f64 * 1000.0 / expected_in,
                    "audio capture rates"
                );
                source_peak = 0.0;
                samples_received = 0;
                output_samples = 0;
                waves_emitted = 0;
                bytes_emitted = 0;
                silent_skipped = 0;
                last_rate_log = std::time::Instant::now();
            }

            while input_buf[0].len() >= RESAMPLE_CHUNK && input_buf[1].len() >= RESAMPLE_CHUNK {
                // Mute-on-minimize gate (default-on; opt out with
                // `--no-mute-on-minimize`). When the client has sent
                // `SuppressOutput { None }` (mstsc is minimized), drop incoming
                // audio at the source — mstsc's audio renderer drains naturally,
                // and on refocus fresh waves resume in sync with the freshly
                // IDR'd video. Without this, audio kept flowing during minimize
                // accumulates in audiodg.exe's buffer (invisible to the server)
                // and plays out late on refocus, leaving audio drifted by however
                // long was spent minimized. We drain the input buffer here so it
                // doesn't grow unbounded across a long minimize; the cheap drain
                // also avoids the rubato resample + channel send below.
                //
                // **Debounced** (see `SUPPRESS_DEBOUNCE` and the matching gate
                // in `capture.rs`): mstsc emits transient
                // `SuppressOutput`→`RefreshRectangle` pairs under wire pressure
                // (tens of ms each), and reacting to them thrashes the mute and
                // causes audible stutter. Only honor the flag after it's been
                // steady-`true` for >= 1 s.
                if mute_on_minimize {
                    if let Some(flag) = display_suppressed.as_ref() {
                        if flag.load() {
                            let started =
                                *suppressed_since.get_or_insert_with(std::time::Instant::now);
                            if started.elapsed() >= SUPPRESS_DEBOUNCE {
                                input_buf[0].drain(..RESAMPLE_CHUNK);
                                input_buf[1].drain(..RESAMPLE_CHUNK);
                                continue;
                            }
                        } else {
                            suppressed_since = None;
                        }
                    }
                }

                chunk[0].copy_from_slice(&input_buf[0][..RESAMPLE_CHUNK]);
                chunk[1].copy_from_slice(&input_buf[1][..RESAMPLE_CHUNK]);
                let resampled = resampler
                    .process(&chunk, None)
                    .map_err(|e| anyhow!("rubato resample: {e}"))?;
                input_buf[0].drain(..RESAMPLE_CHUNK);
                input_buf[1].drain(..RESAMPLE_CHUNK);
                // Per-call output sample count (one channel; planar so all
                // channels have the same len). Counted before pcm.is_empty so
                // we capture empties too.
                output_samples += resampled[0].len() as u64;
                let pcm = planar_f32_to_interleaved_i16(&resampled);
                if pcm.is_empty() {
                    continue;
                }

                // SCK delivers buffers even when nothing plays. Sending digital
                // silence as PCM costs ~1.4 Mbps on an idle session, so skip
                // it. The resampler
                // still sees every input chunk, so the sound that follows has no
                // seam; its timestamp is wall-clock time, and the client plays
                // it as soon as it arrives (its queue ran empty in the gap).
                // Ported from macrdp-v1 2e842a7, relicensed by the author.
                // The first `SILENCE_TAIL_CHUNKS` silent chunks after a sound
                // still go out (see there).
                match silence_gate.decide(is_silent(&pcm)) {
                    GateDecision::Send => {}
                    GateDecision::Resume => debug!("audio: sound again, waves resumed"),
                    GateDecision::Pause => {
                        debug!("audio: digital silence, waves paused");
                        silent_skipped += 1;
                        continue;
                    }
                    GateDecision::Skip => {
                        silent_skipped += 1;
                        continue;
                    }
                }

                // The wave(s) to ship for this resampled chunk. PCM emits exactly
                // one wave with the bytes as-is (`None` duration → the dispatcher
                // derives playback time from byte length). AAC feeds the chunk to
                // the encoder, which returns zero or more raw access units (it
                // buffers internally to 1024-frame packets, with a one-time
                // priming delay at stream start); each AU carries an explicit
                // duration so the vendored audio-lag model gets a real playback
                // time instead of dividing the compressed byte count by 176.4.
                let waves: Vec<(Vec<u8>, Option<f64>)> = if let Some(enc) = aac_encoder.as_mut() {
                    let dur = crate::aac::packet_duration_ms(enc.sample_rate());
                    match enc.encode(&pcm) {
                        Ok(aus) => aus.into_iter().map(|au| (au, Some(dur))).collect(),
                        Err(e) => {
                            warn!("AAC encode failed: {e}");
                            Vec::new()
                        }
                    }
                } else {
                    vec![(pcm, None)]
                };

                for (data, duration_ms) in waves {
                    if !capture_is_current(&generation, my_gen) {
                        break 'reconnect;
                    }
                    waves_emitted += 1;
                    bytes_emitted += data.len() as u64;
                    let ts_ms = start_instant.elapsed().as_millis() as u32;

                    // Lazy resolve both senders on first need. If set_sender /
                    // set_audio_sender haven't populated their Mutexes yet, retry
                    // next iteration — at 48 kHz / 960 samples this is 20 ms
                    // later.
                    if audio_s.is_none() {
                        audio_s = audio_sender.lock().unwrap().clone();
                    }
                    if let Some(audio_ref) = audio_s.as_ref() {
                        // Bounded channel: send().await applies backpressure if
                        // the server's audio arm is behind, but if we're at
                        // capacity we'd rather drop this wave at the SCK level
                        // than block the capture loop (which would back up the
                        // SCK ring buffer and lose newer audio anyway). Use
                        // try_send: on Full, log+drop; on Closed, exit.
                        match audio_ref.try_send((data, ts_ms, duration_ms)) {
                            Ok(()) => {}
                            Err(mpsc::error::TrySendError::Full(_)) => {
                                debug!(
                                    "audio channel full; dropping wave (server audio arm behind)"
                                );
                            }
                            Err(mpsc::error::TrySendError::Closed(_)) => return Ok(()),
                        }
                    } else {
                        // Audio sender not wired (older server build / non-macrdp
                        // host). Fall back to the unified ServerEvent channel.
                        // Note: this path can't carry an explicit duration, so AAC
                        // over it would mistime — but our vendored server always
                        // wires the audio sender, so AAC never takes this branch.
                        if s.is_none() {
                            s = sender.lock().unwrap().clone();
                        }
                        let Some(s_ref) = s.as_ref() else { continue };
                        if s_ref
                            .send(ServerEvent::Rdpsnd(RdpsndServerMessage::Wave(data, ts_ms)))
                            .is_err()
                        {
                            return Ok(());
                        }
                    }
                }
            }
        }
    }

    debug!(my_gen, "audio capture loop exiting");
    Ok(())
}

#[cfg(not(target_os = "macos"))]
#[allow(clippy::too_many_arguments)]
async fn capture_loop(
    _sender: Sender,
    _audio_sender: AudioSender,
    _generation: Arc<AtomicU64>,
    _my_gen: u64,
    _display_suppressed: Option<crate::capture::SuppressedFlag>,
    _mute_on_minimize: bool,
    _route: Option<CaptureRoute>,
    _use_aac: bool,
    _aac_bitrate: u32,
    _virtual_display: Option<crate::display_session::WeakDisplay>,
) -> anyhow::Result<()> {
    Ok(())
}

/// Normalize an SCK audio buffer list to planar stereo `f32` at the SCK rate.
/// Handles both planar (one buffer per channel) and interleaved (single buffer
/// with `number_channels` channels) layouts; a mono source is duplicated. The
/// result feeds the rubato resampler.
#[cfg(target_os = "macos")]
fn float_list_to_planar_f32_stereo(
    list: &screencapturekit::cm::AudioBufferList,
) -> (Vec<f32>, Vec<f32>) {
    let Some(first) = list.get(0) else {
        return (Vec::new(), Vec::new());
    };

    if list.num_buffers() >= 2 {
        // Planar: one mono buffer per channel. Channel 0 -> L, channel 1 -> R.
        let left = bytes_to_f32(first.data());
        let right = list
            .get(1)
            .map(|b| bytes_to_f32(b.data()))
            .unwrap_or_else(|| left.clone());
        let n = left.len().min(right.len());
        return (left[..n].to_vec(), right[..n].to_vec());
    }

    // Single buffer: interleaved across `number_channels`, or mono.
    match first.number_channels {
        0 | 1 => {
            let mono = bytes_to_f32(first.data());
            (mono.clone(), mono)
        }
        n => deinterleave_first_two_channels(first.data(), n as usize),
    }
}

/// Pull the first two channels out of an interleaved float32 buffer.
#[cfg(target_os = "macos")]
fn deinterleave_first_two_channels(bytes: &[u8], channels: usize) -> (Vec<f32>, Vec<f32>) {
    let frame_bytes = channels * 4;
    if frame_bytes == 0 {
        return (Vec::new(), Vec::new());
    }
    let frames = bytes.len() / frame_bytes;
    let mut left = Vec::with_capacity(frames);
    let mut right = Vec::with_capacity(frames);
    for f in 0..frames {
        let base = f * frame_bytes;
        left.push(read_f32_le(&bytes[base..base + 4]));
        right.push(read_f32_le(&bytes[base + 4..base + 8]));
    }
    (left, right)
}

#[cfg(target_os = "macos")]
fn bytes_to_f32(bytes: &[u8]) -> Vec<f32> {
    bytes.chunks_exact(4).map(read_f32_le).collect()
}

#[cfg(target_os = "macos")]
fn read_f32_le(b: &[u8]) -> f32 {
    f32::from_bits(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
}

/// Interleave two planar float32 channels into a 16-bit LE stereo PCM payload.
#[cfg(target_os = "macos")]
fn planar_f32_to_interleaved_i16(planar: &[Vec<f32>]) -> Vec<u8> {
    if planar.len() < 2 {
        return Vec::new();
    }
    let frames = planar[0].len().min(planar[1].len());
    let mut out = Vec::with_capacity(frames * 4);
    for (lf, rf) in planar[0].iter().zip(planar[1].iter()).take(frames) {
        out.extend_from_slice(&float_to_i16(*lf).to_le_bytes());
        out.extend_from_slice(&float_to_i16(*rf).to_le_bytes());
    }
    out
}

/// Resampler input chunk in frames at 48 kHz: one SCK audio buffer (960
/// frames, 20 ms). A chunk waits until its last frame has arrived, so a chunk
/// larger than the SCK buffer holds part of a buffer back until the next one
/// (it was 1024: up to one more 20 ms buffer).
#[cfg(any(target_os = "macos", test))]
const RESAMPLE_CHUNK: usize = 960;

/// FFT sub-chunks per chunk. The FFT resampler delays its output by about half
/// a sub-chunk: 1 sub-chunk of 1024 frames gave 514 output frames (11.7 ms);
/// 3 sub-chunks of 320 give 147 (3.3 ms). Measured with rubato 0.16.2.
#[cfg(any(target_os = "macos", test))]
const RESAMPLE_SUB_CHUNKS: usize = 3;

/// Convert SCK or Core Audio tap samples to the negotiated rate.
#[cfg(any(target_os = "macos", test))]
fn new_resampler(input_rate: usize) -> anyhow::Result<rubato::FftFixedIn<f32>> {
    rubato::FftFixedIn::<f32>::new(
        input_rate,
        SAMPLE_RATE as usize,
        RESAMPLE_CHUNK,
        RESAMPLE_SUB_CHUNKS,
        CHANNELS as usize,
    )
    .map_err(|e| anyhow::anyhow!("rubato resampler init: {e}"))
}

/// Silent chunks (20 ms each: `RESAMPLE_CHUNK` frames in at 48 kHz) still sent
/// after a sound ends, before the waves pause (180 ms; it was 8 chunks of
/// 21.3 ms, ~171 ms, before the chunk became 960 frames). Without them the client's
/// queue runs empty right after the last sound: FreeRDP 3.30 (ALSA) then cut
/// the end of the sound at a non-zero sample, a click, in 6 of 20 tries (0 of
/// 12 with 8 chunks; 2026-10-21, 3 s tone recorded at the client). Costs
/// ~30 KB per sound end.
#[cfg(any(target_os = "macos", test))]
const SILENCE_TAIL_CHUNKS: u32 = 9;

/// What `SilenceGate::decide` does with one resampled chunk.
#[cfg(any(target_os = "macos", test))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum GateDecision {
    /// Send it.
    Send,
    /// Send it: the first sound after a pause.
    Resume,
    /// Do not send it: the first chunk of a pause.
    Pause,
    /// Do not send it: the pause goes on.
    Skip,
}

/// Decides which resampled chunks go to the client: digital silence is not
/// sent, except the first `SILENCE_TAIL_CHUNKS` silent chunks after a sound.
/// No tail at the stream start (the run starts as "long silent").
#[cfg(any(target_os = "macos", test))]
#[derive(Debug)]
struct SilenceGate {
    /// Silent chunks in a row.
    run: u32,
    /// The last chunk was not sent.
    paused: bool,
}

#[cfg(any(target_os = "macos", test))]
impl Default for SilenceGate {
    fn default() -> Self {
        Self {
            run: SILENCE_TAIL_CHUNKS,
            paused: false,
        }
    }
}

#[cfg(any(target_os = "macos", test))]
impl SilenceGate {
    fn decide(&mut self, silent: bool) -> GateDecision {
        if !silent {
            self.run = 0;
            return if std::mem::replace(&mut self.paused, false) {
                GateDecision::Resume
            } else {
                GateDecision::Send
            };
        }
        self.run = self.run.saturating_add(1);
        if self.run <= SILENCE_TAIL_CHUNKS {
            return GateDecision::Send;
        }
        if std::mem::replace(&mut self.paused, true) {
            GateDecision::Skip
        } else {
            GateDecision::Pause
        }
    }
}

/// True when every S16LE sample in the chunk is zero.
/// Ported from macrdp-v1 2e842a7, relicensed by the author.
#[cfg(any(target_os = "macos", test))]
fn is_silent(wave_data: &[u8]) -> bool {
    wave_data.iter().all(|&b| b == 0)
}

#[cfg(target_os = "macos")]
fn float_to_i16(v: f32) -> i16 {
    let clamped = v.clamp(-1.0, 1.0);
    (clamped * 32767.0).round() as i16
}

#[cfg(test)]
mod tests {
    use rubato::Resampler;

    /// The resampler takes one SCK buffer per chunk and delays its output by
    /// less than 4 ms (1024 frames and 1 sub-chunk: 11.7 ms).
    #[test]
    fn the_resampler_adds_little_delay() {
        let r = new_resampler(SCK_SAMPLE_RATE as usize).unwrap();
        assert_eq!(r.input_frames_next(), 960);
        let delay_ms = r.output_delay() as f64 * 1000.0 / f64::from(SAMPLE_RATE);
        assert!(delay_ms < 4.0, "{delay_ms} ms");
    }

    use super::*;

    #[test]
    fn silent_chunk_detected() {
        assert!(is_silent(&[0u8; 8]));
        assert!(!is_silent(&[0, 0, 1, 0]));
        // One non-zero sample at the very end.
        let mut last = vec![0u8; 4096];
        *last.last_mut().unwrap() = 0x80;
        assert!(!is_silent(&last));
        // +1 / -1 LSB (dither level) is sound, not silence.
        assert!(!is_silent(&[1, 0, 0xFF, 0xFF]));
    }

    fn sends(d: GateDecision) -> bool {
        matches!(d, GateDecision::Send | GateDecision::Resume)
    }

    /// Silence before any sound sends nothing (no tail at the stream start).
    #[test]
    fn silence_gate_sends_nothing_before_the_first_sound() {
        let mut g = SilenceGate::default();
        assert_eq!(g.decide(true), GateDecision::Pause);
        for _ in 0..100 {
            assert_eq!(g.decide(true), GateDecision::Skip);
        }
        assert_eq!(g.decide(false), GateDecision::Resume);
    }

    /// Sound, then silence: exactly `SILENCE_TAIL_CHUNKS` silent chunks go
    /// out, then none, also after a long silence; sound again resumes.
    #[test]
    fn silence_gate_sends_the_tail_then_stops() {
        let mut g = SilenceGate::default();
        assert_eq!(g.decide(false), GateDecision::Send);
        assert_eq!(g.decide(false), GateDecision::Send);
        let tail: Vec<_> = (0..SILENCE_TAIL_CHUNKS).map(|_| g.decide(true)).collect();
        assert_eq!(tail, vec![GateDecision::Send; SILENCE_TAIL_CHUNKS as usize]);
        assert_eq!(g.decide(true), GateDecision::Pause);
        let sent = (0..10_000).filter(|_| sends(g.decide(true))).count();
        assert_eq!(sent, 0, "a long silence after the tail stays at zero");
        assert_eq!(g.decide(false), GateDecision::Resume);
        assert_eq!(g.decide(false), GateDecision::Send);
    }

    /// Sound during the tail starts a new full tail after it.
    #[test]
    fn silence_gate_sound_during_the_tail_resets_it() {
        let mut g = SilenceGate::default();
        assert_eq!(g.decide(false), GateDecision::Send);
        for _ in 0..SILENCE_TAIL_CHUNKS - 1 {
            assert_eq!(g.decide(true), GateDecision::Send);
        }
        assert_eq!(g.decide(false), GateDecision::Send, "no pause happened");
        let sent = (0..SILENCE_TAIL_CHUNKS * 3)
            .map(|_| g.decide(true))
            .take_while(|d| sends(*d))
            .count();
        assert_eq!(sent, SILENCE_TAIL_CHUNKS as usize);
    }

    #[test]
    fn server_formats_prefer_aac_ahead_of_pcm() {
        // The macrdp-side invariant `choose_format` (= `common.first()`) relies on:
        // when AAC is enabled we advertise it AHEAD of PCM, so the crate's
        // server-preference-ordered `common` list puts AAC first. (The client-list
        // `wFormatNo` arithmetic once tested here now lives in ironrdp-rdpsnd, #1359.)
        let with_aac = server_audio_formats(true, 128_000);
        assert_eq!(with_aac.len(), 2);
        assert_eq!(
            with_aac[0].format,
            WaveFormat::AAC_MS,
            "AAC is our top preference"
        );
        assert_eq!(with_aac[1].format, WaveFormat::PCM);

        let pcm_only = server_audio_formats(false, 128_000);
        assert_eq!(pcm_only.len(), 1);
        assert_eq!(pcm_only[0].format, WaveFormat::PCM);
    }
    #[test]
    fn stale_backend_stop_does_not_retire_new_session() {
        let factory = MacRdpsnd::new(None, true, None, false, 128_000, None);
        let mut backend = MacRdpsndBackend {
            sender: factory.sender.clone(),
            audio_sender: factory.audio_sender.clone(),
            generation: factory.generation.clone(),
            my_gen: 1,
            formats: server_audio_formats(false, 128_000),
            display_suppressed: None,
            mute_on_minimize: true,
            route: None,
            aac_bitrate: 128_000,
            virtual_display: None,
        };
        factory.generation.store(2, Ordering::SeqCst);
        backend.stop();
        assert_eq!(factory.generation.load(Ordering::SeqCst), 2);
        backend.my_gen = 2;
        drop(backend);
        assert_eq!(factory.generation.load(Ordering::SeqCst), 3);
        drop(factory.build_backend()); // An unstarted backend must be harmless.
        assert_eq!(factory.generation.load(Ordering::SeqCst), 3);
    }

    #[test]
    fn initial_tap_permission_failure_is_never_retried() {
        let mut recovery = TapRecovery::default();
        assert_eq!(recovery.retry_after_failure(true), TapRecoveryAction::Stop);
        assert_eq!(recovery.retry_after_failure(true), TapRecoveryAction::Stop);
    }

    #[test]
    fn temporary_route_failure_retries_but_successful_open_alone_cannot_extend_budget() {
        let mut recovery = TapRecovery::default();
        recovery.opened();
        recovery.received_samples(&[0.25], &[-0.25]);
        for expected_delay in [250, 500, 1000, 2000, 4000] {
            assert_eq!(
                recovery.retry_after_failure(true),
                TapRecoveryAction::RetryAfter(expected_delay)
            );
            // A new tap may open but fail before producing any samples.
            recovery.opened();
        }
        assert_eq!(recovery.retry_after_failure(true), TapRecoveryAction::Stop);
        assert_eq!(recovery.retry_after_failure(true), TapRecoveryAction::Stop);
        // Genuine silence is valid audio. Once recovery is actually working, a
        // later device switch gets its own budget instead of inheriting the outage.
        recovery.received_samples(&[0.0], &[0.0]);
        assert_eq!(
            recovery.retry_after_failure(true),
            TapRecoveryAction::RetryAfter(250)
        );
    }

    #[test]
    fn successful_open_followed_by_read_failure_cannot_retry_forever() {
        let mut recovery = TapRecovery::default();
        for delay in [250, 500, 1000, 2000, 4000] {
            recovery.opened(); // HAL start succeeds, but each read rejects its layout.
            assert_eq!(
                recovery.retry_after_failure(true),
                TapRecoveryAction::RetryAfter(delay)
            );
        }
        recovery.opened();
        assert_eq!(recovery.retry_after_failure(true), TapRecoveryAction::Stop);
    }

    #[test]
    fn tap_open_and_read_errors_share_budget_until_valid_samples_arrive() {
        let mut recovery = TapRecovery::default();
        recovery.opened();
        assert_eq!(
            recovery.retry_after_failure(true),
            TapRecoveryAction::RetryAfter(250)
        ); // read
        assert_eq!(
            recovery.retry_after_failure(true),
            TapRecoveryAction::RetryAfter(500)
        ); // open
        recovery.opened();
        for (left, right) in [
            (&[][..], &[][..]),
            (&[0.0][..], &[][..]),
            (&[f32::NAN][..], &[0.0][..]),
        ] {
            recovery.received_samples(left, right);
        }
        assert_eq!(
            recovery.retry_after_failure(true),
            TapRecoveryAction::RetryAfter(1000)
        );
        recovery.opened();
        recovery.received_samples(&[0.0, 0.25], &[0.0, -0.25]);
        assert_eq!(
            recovery.retry_after_failure(true),
            TapRecoveryAction::RetryAfter(250)
        );
    }

    #[test]
    fn retired_tap_does_not_consume_recovery_budget() {
        let mut recovery = TapRecovery::default();
        assert_eq!(
            recovery.retry_after_failure(false),
            TapRecoveryAction::Cancelled
        );
        recovery.opened();
        assert_eq!(
            recovery.retry_after_failure(false),
            TapRecoveryAction::Cancelled
        );
        assert_eq!(
            recovery.retry_after_failure(true),
            TapRecoveryAction::RetryAfter(250)
        );
        assert_eq!(
            recovery.retry_after_failure(false),
            TapRecoveryAction::Cancelled
        );
        assert_eq!(
            recovery.retry_after_failure(true),
            TapRecoveryAction::RetryAfter(500)
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn tap_rates_resample_to_the_negotiated_pcm_rate() {
        use rubato::Resampler;
        for rate in [44100, 48000, 96000, 192000] {
            let mut resampler = new_resampler(rate).unwrap();
            let mut total = 0;
            for _ in 0..100 {
                let output = resampler
                    .process(
                        &[vec![0.25; RESAMPLE_CHUNK], vec![-0.25; RESAMPLE_CHUNK]],
                        None,
                    )
                    .unwrap();
                assert_eq!(output[0].len(), output[1].len());
                total += output[0].len();
            }
            let expected = 100.0 * RESAMPLE_CHUNK as f64 * 44100.0 / rate as f64;
            assert!((total as f64 - expected).abs() < 2048.0);
        }
    }
}
