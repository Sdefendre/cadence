//! Local audio attachment and source separation. No input bytes are uploaded.
use std::{
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::Sender,
        Arc, Mutex,
    },
};
use symphonia::core::{
    audio::SampleBuffer, codecs::DecoderOptions, formats::FormatOptions, io::MediaSourceStream,
    meta::MetadataOptions, probe::Hint,
};
#[derive(Clone)]
pub struct ClipAudio {
    pub samples: Arc<Vec<f32>>,
    pub rate: u32,
    pub peaks: Arc<Vec<f32>>,
}
impl ClipAudio {
    pub fn new(samples: Vec<f32>, rate: u32) -> Result<Self, String> {
        if !(8000..=192000).contains(&rate)
            || samples.is_empty()
            || samples.len() % 2 != 0
            || samples.iter().any(|x| !x.is_finite())
        {
            return Err("Invalid stereo audio".into());
        }
        let frames = samples.len() / 2;
        let bins = (frames / (rate as usize / 80)).clamp(256, 4096).min(frames);
        let mut peaks = vec![0f32; bins];
        for (i, l_r) in samples.chunks_exact(2).enumerate() {
            let j = i * bins / frames;
            peaks[j] = peaks[j].max(l_r[0].abs()).max(l_r[1].abs())
        }
        Ok(Self {
            samples: Arc::new(samples),
            rate,
            peaks: Arc::new(peaks),
        })
    }
    pub fn frames(&self) -> usize {
        self.samples.len() / 2
    }
    pub fn seconds(&self) -> f32 {
        self.frames() as f32 / self.rate as f32
    }
    pub fn resample(&self, rate: u32) -> Result<Self, String> {
        if self.rate == rate {
            return Ok(self.clone());
        }
        if rate == 0 {
            return Err("Invalid output sample rate".into());
        }
        let len = ((self.frames() as u64 * rate as u64) / self.rate as u64).max(1) as usize;
        let mut out = Vec::with_capacity(len * 2);
        for i in 0..len {
            let p = i as f64 * self.rate as f64 / rate as f64;
            let x = (p.floor() as usize).min(self.frames() - 1);
            let y = (x + 1).min(self.frames() - 1);
            let frac = p.fract() as f32;
            for c in 0..2 {
                out.push(self.samples[x * 2 + c] * (1. - frac) + self.samples[y * 2 + c] * frac)
            }
        }
        Self::new(out, rate)
    }
}
pub fn decode(path: &Path) -> Result<ClipAudio, String> {
    let file = std::fs::File::open(path).map_err(|e| e.to_string())?;
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|s| s.to_str()) {
        hint.with_extension(ext);
    }
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut format = symphonia::default::get_probe()
        .format(
            &hint,
            mss,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )
        .map_err(|e| e.to_string())?
        .format;
    let track = format
        .default_track()
        .ok_or("File contains no default audio track")?;
    let id = track.id;
    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .map_err(|e| e.to_string())?;
    let mut output = Vec::new();
    let mut rate = 0;
    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(symphonia::core::errors::Error::IoError(e))
                if e.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break
            }
            Err(e) => return Err(e.to_string()),
        };
        if packet.track_id() != id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(b) => b,
            Err(symphonia::core::errors::Error::DecodeError(_)) => continue,
            Err(e) => return Err(e.to_string()),
        };
        let spec = *decoded.spec();
        if rate == 0 {
            rate = spec.rate
        }
        if rate != spec.rate {
            return Err("Changing sample rate in one file is unsupported".into());
        }
        let channels = spec.channels.count();
        if !(1..=2).contains(&channels) {
            return Err("Attach mono or stereo audio".into());
        }
        let mut buffer = SampleBuffer::<f32>::new(decoded.capacity() as u64, spec);
        buffer.copy_interleaved_ref(decoded);
        for frame in buffer.samples().chunks_exact(channels) {
            output.push(frame[0]);
            output.push(if channels == 2 { frame[1] } else { frame[0] });
        }
        if output.len() / 2 > rate as usize * 360 {
            return Err("This version supports audio attachments up to 6 minutes".into());
        }
    }
    ClipAudio::new(output, rate)
}
#[derive(Clone)]
pub struct Lane {
    pub name: String,
    pub audio: ClipAudio,
    pub gain: f32,
    pub mute: bool,
    pub solo: bool,
}
impl Lane {
    pub fn new(name: impl Into<String>, audio: ClipAudio) -> Self {
        Self {
            name: name.into(),
            audio,
            gain: 1.0,
            mute: false,
            solo: false,
        }
    }
}
pub fn has_solo(lanes: &[Lane]) -> bool {
    lanes.iter().any(|l| l.solo && !l.mute)
}
pub fn mixed_frame(lanes: &[Lane], idx: usize, solo: bool) -> [f32; 2] {
    let mut v = [0., 0.];
    for l in lanes {
        if l.mute || (solo && !l.solo) || idx >= l.audio.frames() {
            continue;
        }
        for (i, x) in v.iter_mut().enumerate() {
            *x += l.audio.samples[idx * 2 + i] * l.gain
        }
    }
    v
}
pub enum MediaEvent {
    Decoded {
        path: PathBuf,
        source: ClipAudio,
    },
    Progress {
        label: String,
        fraction: Option<f32>,
    },
    Separated(Vec<Lane>),
    Failed(String),
}
// Retain one recent separation in memory so reattaching the same audio can
// skip neural inference. A different attachment releases the cached samples.
static RECENT_STEMS: Mutex<Option<(ClipAudio, Vec<Lane>)>> = Mutex::new(None);
const MAX_RECENT_STEMS_BYTES: usize = 512 * 1024 * 1024;

pub fn load_and_separate(
    path: PathBuf,
    rate: u32,
    tx: Sender<MediaEvent>,
    cancel: Arc<AtomicBool>,
) {
    let job = move || {
        let result = (|| {
            let source = decode(&path)?.resample(rate)?;
            tx.send(MediaEvent::Decoded {
                path,
                source: source.clone(),
            })
            .map_err(|_| "Cancelled".to_owned())?;
            if cancel.load(Ordering::Relaxed) {
                return Err("Cancelled".into());
            }
            let cached = {
                let mut recent = RECENT_STEMS.lock().map_err(|e| e.to_string())?;
                match recent.as_ref() {
                    Some((input, stems))
                        if input.rate == source.rate
                            && input.samples.as_slice() == source.samples.as_slice() =>
                    {
                        Some(stems.clone())
                    }
                    _ => {
                        *recent = None;
                        None
                    }
                }
            };
            let stems = if let Some(stems) = cached {
                stems
            } else {
                separate(&source, &tx, &cancel)?
            };
            if cancel.load(Ordering::Relaxed) {
                return Err("Cancelled".into());
            }
            let sample_count = source.samples.len()
                + stems
                    .iter()
                    .map(|lane| lane.audio.samples.len())
                    .sum::<usize>();
            if sample_count <= MAX_RECENT_STEMS_BYTES / std::mem::size_of::<f32>() {
                if let Ok(mut recent) = RECENT_STEMS.lock() {
                    *recent = Some((source, stems.clone()));
                }
            }
            tx.send(MediaEvent::Separated(stems))
                .map_err(|_| "Cancelled".to_owned())?;
            Ok::<_, String>(())
        })();
        if let Err(e) = result {
            let _ = tx.send(MediaEvent::Failed(e));
        }
    };
    // Upstream model requires generous stack space for its deep graph.
    let _ = std::thread::Builder::new()
        .name("cadence-stems".into())
        .stack_size(12 * 1024 * 1024)
        .spawn(job);
}
#[cfg(not(feature = "stem-separation"))]
fn separate(
    _: &ClipAudio,
    _: &Sender<MediaEvent>,
    _: &Arc<AtomicBool>,
) -> Result<Vec<Lane>, String> {
    Err("This build lacks the stem-separation feature. Original playback remains available.".into())
}

#[cfg(feature = "stem-separation")]
fn separate(
    a: &ClipAudio,
    tx: &Sender<MediaEvent>,
    cancel: &Arc<AtomicBool>,
) -> Result<Vec<Lane>, String> {
    use demucs_core::{
        listener::{ForwardEvent, ForwardListener},
        Demucs, ModelOptions,
    };
    use sha2::{Digest, Sha256};
    use std::io::Read;
    const SHA: &str = "f56fe666f0bbf3a645764856ed90f8c5dd8cf4430b1d9649b94e29ec45aa9057";
    const SIZE: usize = 54_890_960;
    const URL:&str="https://huggingface.co/set-soft/audio_separation/resolve/939723568b2dca203e61cc7294317ba38549964f/Demucs/htdemucs_6s.safetensors";
    let root = std::env::var_os("HOME")
        .map(PathBuf::from)
        .ok_or("No home directory for model cache")?;
    #[cfg(target_os = "macos")]
    let dir = root.join("Library/Caches/Cadence/models");
    #[cfg(not(target_os = "macos"))]
    let dir = root.join(".cache/cadence/models");
    let dir = std::env::var_os("CADENCE_MODEL_CACHE")
        .map(PathBuf::from)
        .unwrap_or(dir);
    let path = dir.join(format!("htdemucs_6s-{SHA}.safetensors"));
    let check = |bytes: &[u8]| bytes.len() == SIZE && format!("{:x}", Sha256::digest(bytes)) == SHA;
    let bytes = if path.exists() {
        let b = std::fs::read(&path).map_err(|e| e.to_string())?;
        if !check(&b) {
            return Err("Cached model failed integrity check; leave the file untouched and check the model cache.".into());
        }
        b
    } else {
        let _ = tx.send(MediaEvent::Progress {
            label: "Downloading 55 MB local stem model (audio stays on device)".into(),
            fraction: Some(0.),
        });
        let agent = ureq::AgentBuilder::new()
            .try_proxy_from_env(true)
            .timeout(std::time::Duration::from_secs(180))
            .build();
        let response = agent
            .get(URL)
            .call()
            .map_err(|e| format!("Model download failed: {e}"))?;
        let mut rdr = response.into_reader().take((SIZE + 1) as u64);
        let mut data = Vec::with_capacity(SIZE);
        let mut buf = [0u8; 128 * 1024];
        loop {
            if cancel.load(Ordering::Relaxed) {
                return Err("Cancelled".into());
            }
            let n = rdr.read(&mut buf).map_err(|e| e.to_string())?;
            if n == 0 {
                break;
            }
            data.extend_from_slice(&buf[..n]);
            let _ = tx.send(MediaEvent::Progress {
                label: "Downloading local model".into(),
                fraction: Some((data.len() as f32 / SIZE as f32).min(1.)),
            });
        }
        if !check(&data) {
            return Err("Downloaded model failed integrity check".into());
        }
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let temp = dir.join(format!(".model-{}.tmp", std::process::id()));
        std::fs::write(&temp, &data).map_err(|e| e.to_string())?;
        std::fs::rename(&temp, &path).map_err(|e| e.to_string())?;
        data
    };
    if cancel.load(Ordering::Relaxed) {
        return Err("Cancelled".into());
    }
    let _ = tx.send(MediaEvent::Progress {
        label: "Loading six-stem neural model…".into(),
        fraction: None,
    });
    #[cfg(target_os = "macos")]
    type B = burn::backend::wgpu::Wgpu;
    #[cfg(not(target_os = "macos"))]
    type B = burn::backend::NdArray<f32>;
    let device = Default::default();
    #[cfg(target_os = "macos")]
    {
        use burn::backend::wgpu::{graphics::AutoGraphicsApi, init_setup, RuntimeOptions};
        static GPU_READY: std::sync::Once = std::sync::Once::new();
        GPU_READY.call_once(|| {
            init_setup::<AutoGraphicsApi>(&device, RuntimeOptions::default());
        });
    }
    let model = Demucs::<B>::from_bytes(ModelOptions::SixStem, &bytes, device)
        .map_err(|e| format!("Stem model load failed: {e}"))?;
    let mut left = Vec::with_capacity(a.frames());
    let mut right = Vec::with_capacity(a.frames());
    for s in a.samples.chunks_exact(2) {
        left.push(s[0]);
        right.push(s[1])
    }
    struct Listener<'a> {
        tx: &'a Sender<MediaEvent>,
        cancel: &'a AtomicBool,
    }
    impl ForwardListener for Listener<'_> {
        fn on_event(&mut self, e: ForwardEvent) {
            match e {
                ForwardEvent::ChunkStarted { index, total } => {
                    let _ = self.tx.send(MediaEvent::Progress {
                        label: format!("Separating chunk {} / {}", index + 1, total),
                        fraction: Some(index as f32 / total as f32),
                    });
                }
                ForwardEvent::ChunkDone { index, total } => {
                    let _ = self.tx.send(MediaEvent::Progress {
                        label: format!("Separated {} / {} chunks", index + 1, total),
                        fraction: Some((index + 1) as f32 / total as f32),
                    });
                }
                _ => {}
            }
        }
        fn is_cancelled(&self) -> bool {
            self.cancel.load(Ordering::Relaxed)
        }
    }
    let _ = tx.send(MediaEvent::Progress {
        label: "Separating vocals, drums, bass, guitar, piano and other…".into(),
        fraction: None,
    });
    let stems = pollster::block_on(separate_with_crossfades(
        &model,
        &left,
        &right,
        a.rate,
        &mut Listener { tx, cancel },
    ))
    .map_err(|e| format!("Separation failed: {e}"))?;
    if cancel.load(Ordering::Relaxed) {
        return Err("Cancelled".into());
    }
    if stems.len() != 6 {
        return Err(format!(
            "Model returned {} stems; expected six",
            stems.len()
        ));
    }
    let mut out = Vec::new();
    for stem in stems {
        if stem.left.len().abs_diff(a.frames()) > 4 || stem.right.len().abs_diff(a.frames()) > 4 {
            return Err("Model returned misaligned stems".into());
        }
        let mut interleaved = Vec::with_capacity(a.samples.len());
        for i in 0..a.frames() {
            interleaved.extend_from_slice(&[
                stem.left.get(i).copied().unwrap_or(0.),
                stem.right.get(i).copied().unwrap_or(0.),
            ]);
        }
        out.push(Lane::new(
            stem.id.as_str(),
            ClipAudio::new(interleaved, a.rate)?,
        ));
    }
    Ok(out)
}

#[cfg(feature = "stem-separation")]
async fn separate_with_crossfades<B: burn::prelude::Backend>(
    model: &demucs_core::Demucs<B>,
    left: &[f32],
    right: &[f32],
    rate: u32,
    listener: &mut impl demucs_core::listener::ForwardListener,
) -> demucs_core::Result<Vec<demucs_core::Stem>> {
    use demucs_core::{
        dsp::resample::resample_channel, listener::ForwardEvent, DemucsError, Stem, TRAINING_LENGTH,
    };
    const MODEL_RATE: u32 = 44_100;
    const OVERLAP: usize = TRAINING_LENGTH / 8;
    const STRIDE: usize = TRAINING_LENGTH - OVERLAP;

    if left.len() as u64 * MODEL_RATE as u64 <= TRAINING_LENGTH as u64 * rate as u64 {
        return model
            .separate_with_listener(left, right, rate, listener)
            .await;
    }

    let to_model_rate =
        |samples| resample_channel(samples, rate, MODEL_RATE).map_err(DemucsError::Dsp);
    let left = to_model_rate(left)?;
    let right = to_model_rate(right)?;
    let total = left.len().saturating_sub(TRAINING_LENGTH).div_ceil(STRIDE) + 1;
    let mut result: Vec<Stem> = Vec::new();

    for index in 0..total {
        if listener.is_cancelled() {
            return Err(DemucsError::Cancelled);
        }
        listener.on_event(ForwardEvent::ChunkStarted { index, total });
        let start = index * STRIDE;
        let end = (start + TRAINING_LENGTH).min(left.len());
        let stems = model
            .separate_with_listener(&left[start..end], &right[start..end], MODEL_RATE, listener)
            .await?;

        if index == 0 {
            result = stems;
            for stem in &mut result {
                stem.left.reserve(left.len() - stem.left.len());
                stem.right.reserve(right.len() - stem.right.len());
            }
        } else {
            for (dest, stem) in result.iter_mut().zip(stems) {
                append_crossfade(&mut dest.left, &stem.left, OVERLAP);
                append_crossfade(&mut dest.right, &stem.right, OVERLAP);
            }
        }
        listener.on_event(ForwardEvent::ChunkDone { index, total });
    }

    if listener.is_cancelled() {
        return Err(DemucsError::Cancelled);
    }
    if rate != MODEL_RATE {
        for stem in &mut result {
            stem.left = resample_channel(&stem.left, MODEL_RATE, rate).map_err(DemucsError::Dsp)?;
            stem.right =
                resample_channel(&stem.right, MODEL_RATE, rate).map_err(DemucsError::Dsp)?;
        }
    }
    Ok(result)
}

#[cfg(feature = "stem-separation")]
fn append_crossfade(dest: &mut Vec<f32>, segment: &[f32], overlap: usize) {
    let start = dest.len() - overlap;
    for (i, (&next, previous)) in segment.iter().zip(dest[start..].iter_mut()).enumerate() {
        let blend = i as f32 / (overlap - 1) as f32;
        *previous = *previous * (1. - blend) + next * blend;
    }
    dest.extend_from_slice(&segment[overlap..]);
}

pub fn write_wav(a: &ClipAudio, path: &Path) -> Result<(), String> {
    let mut out = hound::WavWriter::create(
        path,
        hound::WavSpec {
            channels: 2,
            sample_rate: a.rate,
            bits_per_sample: 32,
            sample_format: hound::SampleFormat::Float,
        },
    )
    .map_err(|e| e.to_string())?;
    for &v in a.samples.iter() {
        out.write_sample(v).map_err(|e| e.to_string())?
    }
    out.finalize().map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(feature = "stem-separation")]
    #[test]
    fn overlap_crossfade_preserves_timing_and_endpoints() {
        let mut first = vec![0., 1., 1., 1.];
        append_crossfade(&mut first, &[3., 3., 3., 4.], 3);
        assert_eq!(first, [0., 1., 2., 3., 4.]);
    }

    #[test]
    fn live_mute_solo() {
        let a = ClipAudio::new(vec![0.2, 0.3, 0.1, 0.2], 44100).unwrap();
        let mut lanes = vec![Lane::new("vocals", a.clone()), Lane::new("drums", a)];
        assert_eq!(mixed_frame(&lanes, 0, has_solo(&lanes)), [0.4, 0.6]);
        lanes[0].mute = true;
        assert_eq!(mixed_frame(&lanes, 0, has_solo(&lanes)), [0.2, 0.3]);
        lanes[0].mute = false;
        lanes[1].solo = true;
        assert_eq!(mixed_frame(&lanes, 0, has_solo(&lanes)), [0.2, 0.3]);
        assert_eq!(mixed_frame(&lanes, 2, has_solo(&lanes)), [0., 0.]);
    }
    #[test]
    fn actual_mp3_decodes_for_preview() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/original-tone.mp3");
        let a = decode(&path).unwrap();
        assert_eq!(a.rate, 44100);
        assert!(a.seconds() > 0.1 && a.seconds() < 0.5);
        assert!(a.peaks.iter().any(|v| *v > 0.01));
    }
    #[test]
    fn decode_and_waveform() {
        let a = ClipAudio::new(vec![0.15, -0.2, 0.6, -0.5, 0.1, 0.2], 44100).unwrap();
        assert_eq!(a.peaks.as_ref(), &vec![0.2, 0.6, 0.2]);
        let path = std::env::temp_dir().join(format!("cadence-attach-{}.wav", std::process::id()));
        write_wav(&a, &path).unwrap();
        let decoded = decode(&path).unwrap();
        assert_eq!(decoded.samples, a.samples);
        std::fs::remove_file(path).unwrap();
        assert_eq!(decoded.resample(88200).unwrap().frames(), 6)
    }
    #[cfg(feature = "stem-separation")]
    #[test]
    #[ignore = "Runs the actual downloaded model; requires substantial compute"]
    fn real_model_smoke() {
        let rate = 44100;
        let n = rate as usize / 4;
        let samples = (0..n)
            .flat_map(|i| {
                let t = i as f32 / rate as f32;
                let x = (t * 220. * std::f32::consts::TAU).sin() * 0.2;
                [x, x]
            })
            .collect();
        let input = ClipAudio::new(samples, rate).unwrap();
        let (tx, _) = std::sync::mpsc::channel();
        let stems = separate(&input, &tx, &Arc::new(AtomicBool::new(false))).unwrap();
        assert_eq!(stems.len(), 6);
        assert!(stems.iter().all(|s| s.audio.frames() == n));
        assert!(stems
            .iter()
            .any(|s| s.audio.samples.iter().any(|x| x.abs() > 0.0001)));
    }
}
