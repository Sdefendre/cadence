use crate::{
    project::ProjectSamples,
    session::{Instrument, Session},
};
use std::{
    io::Read,
    path::Path,
    sync::{Arc, Mutex},
};
pub const SAMPLE_RATE: u32 = 44_100;
pub fn frames_per_bar(bpm: f32, sr: u32) -> usize {
    (sr as f64 * 240.0 / bpm as f64).round() as usize
}
fn env(t: f32, decay: f32) -> f32 {
    (-t * decay).exp()
}
fn sin(x: f32) -> f32 {
    (std::f32::consts::TAU * x).sin()
}
fn noise(i: usize, seed: u64) -> f32 {
    let mut x = (i as u64)
        .wrapping_mul(0x9e3779b97f4a7c15)
        .wrapping_add(seed);
    x ^= x >> 30;
    x = x.wrapping_mul(0xbf58476d1ce4e5b9);
    x ^= x >> 27;
    ((x >> 40) as f32 / 16_777_215.0) * 2.0 - 1.0
}
fn frequency(root: u8, minor: bool, oct: i8, degree: u8) -> f32 {
    let d = degree.saturating_sub(1) as usize;
    let scale = if minor {
        [0, 2, 3, 5, 7, 8, 10]
    } else {
        [0, 2, 4, 5, 7, 9, 11]
    };
    let midi = 12 * (oct as i32 + 1) + root as i32 + scale[d % 7] + 12 * (d / 7) as i32;
    440.0 * 2.0f32.powf((midi as f32 - 69.0) / 12.0)
}
fn voice(kind: Instrument, t: f32, f: f32, n: f32, step: f32) -> f32 {
    let attack = (t * 220.0).min(1.0);
    match kind {
        Instrument::Kick => {
            sin(49.0 * t + 4.2 * (1.0 - (-t * 38.0).exp())) * env(t, 12.0)
                + n * env(t, 190.0) * 0.13
        }
        Instrument::Hat => n * env(t, 58.0) * 0.22,
        Instrument::OpenHat => n * env(t, 14.0) * 0.19,
        Instrument::Clap => n * (env(t, 23.0) + 0.45 * env((t - 0.018).max(0.0), 45.0)) * 0.37,
        Instrument::Rim => sin(870.0 * t) * env(t, 65.0) * 0.35 + n * env(t, 70.0) * 0.18,
        Instrument::Bass => {
            (sin(f * t) * 0.8 + sin(f * 2.0 * t) * 0.2)
                * attack
                * env(t, 3.2)
                * ((step - t) * 38.0).clamp(0.0, 1.0)
                * 0.6
        }
        Instrument::Pluck => {
            (sin(f * t + sin(f * 2.01 * t) * env(t, 10.0) * 0.5) + 0.15 * sin(f * 3.0 * t))
                * attack
                * env(t, 7.5)
                * 0.45
        }
        Instrument::Chip => {
            ((f * t).fract() < 0.25) as u8 as f32 * 2.0 * attack * env(t, 6.0) * 0.2
                - attack * env(t, 6.0) * 0.2
        }
        Instrument::Audio => 0.0,
    }
}
fn add_sample(
    out: &mut [f32],
    start: usize,
    source: &mut dyn Read,
    sr: u32,
    l: f32,
    r: f32,
) -> Result<(), String> {
    let mut rd = hound::WavReader::new(source).map_err(|e| e.to_string())?;
    let sp = rd.spec();
    if !(1..=2).contains(&sp.channels) || !(8000..=192000).contains(&sp.sample_rate) {
        return Err("Unsupported WAV format".into());
    }
    let ch = sp.channels as usize;
    let max_input =
        (out.len() / 2 - start).saturating_mul(sp.sample_rate as usize) / sr as usize + 2;
    let raw: Vec<f32> = match sp.sample_format {
        hound::SampleFormat::Float => rd
            .samples::<f32>()
            .take(max_input * ch)
            .collect::<Result<_, _>>()
            .map_err(|e| e.to_string())?,
        hound::SampleFormat::Int => {
            let scale = 2.0f32.powi(sp.bits_per_sample as i32 - 1);
            rd.samples::<i32>()
                .take(max_input * ch)
                .map(|v| v.map(|x| x as f32 / scale))
                .collect::<Result<_, _>>()
                .map_err(|e| e.to_string())?
        }
    };
    let count = raw.len() / ch;
    if count == 0 {
        return Ok(());
    }
    for i in 0..out.len() / 2 - start {
        let x = i as f64 * sp.sample_rate as f64 / sr as f64;
        let a = x.floor() as usize;
        if a >= count {
            break;
        };
        let b = (a + 1).min(count - 1);
        let d = x.fract() as f32;
        let left = raw[a * ch] * (1.0 - d) + raw[b * ch] * d;
        let right = if ch == 2 {
            raw[a * ch + 1] * (1.0 - d) + raw[b * ch + 1] * d
        } else {
            left
        };
        out[(start + i) * 2] += left * l;
        out[(start + i) * 2 + 1] += right * r;
    }
    Ok(())
}
pub fn render_tracks(s: &Session, sr: u32, samples: &ProjectSamples) -> Result<Vec<f32>, String> {
    s.validate()?;
    let bar = frames_per_bar(s.bpm, sr);
    let mut out = vec![0.0; bar * s.bars * 2];
    let solo = s.tracks.iter().any(|t| t.solo && !t.mute);
    for t in &s.tracks {
        if t.mute || (solo && !t.solo) || t.gain == 0.0 {
            continue;
        }
        let angle = (t.pan + 1.0) * std::f32::consts::FRAC_PI_4;
        let l = angle.cos() * t.gain;
        let r = angle.sin() * t.gain;
        for (b, clip) in t.clips.iter().enumerate() {
            let Some(p) = clip else { continue };
            if t.instrument == Instrument::Audio {
                samples.read_wav(t, |source| add_sample(&mut out, b * bar, source, sr, l, r))?;
                continue;
            }
            for (i, st) in p.steps.iter().enumerate() {
                let Some(n) = st.note else { continue };
                let pos = (i as f32
                    + (if i % 2 == 1 {
                        (s.swing - 0.5) * 2.0
                    } else {
                        0.0
                    }))
                    / 16.0;
                let start = b * bar + (pos * bar as f32) as usize;
                let duration = match t.instrument {
                    Instrument::Kick => 0.40,
                    Instrument::Hat => 0.10,
                    Instrument::OpenHat => 0.36,
                    Instrument::Clap => 0.22,
                    Instrument::Rim => 0.13,
                    Instrument::Bass => bar as f32 / 16.0 / sr as f32 * 0.94,
                    _ => 0.4,
                };
                let f = frequency(s.root, s.minor, t.octave, n);
                for j in 0..((duration * sr as f32) as usize).min(out.len() / 2 - start) {
                    let v = voice(
                        t.instrument,
                        j as f32 / sr as f32,
                        f,
                        noise(j, t.id + b as u64 * 7919 + i as u64),
                        duration,
                    ) * st.velocity;
                    out[(start + j) * 2] += v * l;
                    out[(start + j) * 2 + 1] += v * r;
                }
            }
        }
    }
    Ok(out)
}
#[cfg(test)]
fn render(s: &Session, sr: u32) -> Result<Vec<f32>, String> {
    let mut out = render_tracks(s, sr, &ProjectSamples::default())?;
    for x in &mut out {
        *x = (*x * s.master).clamp(-1.0, 1.0);
    }
    Ok(out)
}
pub fn export(s: &Session, path: &Path) -> Result<(), String> {
    export_mix(s, &[], &ProjectSamples::default(), path)
}
pub fn export_mix(
    s: &Session,
    lanes: &[crate::media::Lane],
    samples: &ProjectSamples,
    path: &Path,
) -> Result<(), String> {
    let mut playback = Playback::default();
    playback.replace_session(render_tracks(s, SAMPLE_RATE, samples)?, s);
    for lane in lanes {
        let mut lane = lane.clone();
        lane.audio = lane.audio.resample(SAMPLE_RATE)?;
        playback.lanes.push(lane);
    }
    let mut w = hound::WavWriter::create(
        path,
        hound::WavSpec {
            channels: 2,
            sample_rate: SAMPLE_RATE,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        },
    )
    .map_err(|e| e.to_string())?;
    for frame in 0..playback.frames() {
        for v in playback.frame_at(frame) {
            w.write_sample((v * 32767.0) as i16)
                .map_err(|e| e.to_string())?;
        }
    }
    w.finalize().map_err(|e| e.to_string())
}
pub struct Playback {
    pub samples: Vec<f32>,
    pub lanes: Vec<crate::media::Lane>,
    pub cursor: usize,
    pub playing: bool,
    pub looping: bool,
    master: f32,
    session_solo: bool,
}
impl Default for Playback {
    fn default() -> Self {
        Self {
            samples: vec![],
            lanes: vec![],
            cursor: 0,
            playing: false,
            looping: false,
            master: 1.0,
            session_solo: false,
        }
    }
}
impl Playback {
    pub fn replace_session(&mut self, samples: Vec<f32>, s: &Session) {
        self.samples = samples;
        self.master = s.master;
        self.session_solo = s.tracks.iter().any(|t| t.solo && !t.mute);
    }

    pub fn frames(&self) -> usize {
        self.lanes
            .iter()
            .map(|l| l.audio.frames())
            .fold(self.samples.len() / 2, usize::max)
    }

    fn frame_at(&self, frame: usize) -> [f32; 2] {
        let stem_solo = crate::media::has_solo(&self.lanes);
        let stem_mix = if stem_solo || !self.session_solo {
            crate::media::mixed_frame(&self.lanes, frame, stem_solo)
        } else {
            [0.; 2]
        };
        let mut out = stem_mix;
        if (self.session_solo || !stem_solo) && frame < self.samples.len() / 2 {
            out[0] += self.samples[frame * 2];
            out[1] += self.samples[frame * 2 + 1];
        }
        out.map(|sample| (sample * self.master).clamp(-1., 1.))
    }
    pub fn next(&mut self) -> [f32; 2] {
        let frames = self.frames();
        if !self.playing || frames == 0 {
            return [0.0, 0.0];
        }
        if self.cursor >= frames {
            if self.looping {
                self.cursor = 0
            } else {
                self.playing = false;
                return [0., 0.];
            }
        }
        let x = self.frame_at(self.cursor);
        self.cursor += 1;
        x
    }
}
pub struct AudioDevice {
    pub state: Arc<Mutex<Playback>>,
    pub rate: u32,
    pub available: bool,
    pub error: String,
    #[cfg(target_os = "macos")]
    _stream: Option<cpal::Stream>,
}
impl AudioDevice {
    #[cfg(test)]
    pub fn simulated() -> Self {
        Self {
            state: Arc::new(Mutex::new(Playback::default())),
            rate: 8000,
            available: true,
            error: String::new(),
            #[cfg(target_os = "macos")]
            _stream: None,
        }
    }
    #[cfg(not(target_os = "macos"))]
    pub fn open() -> Self {
        Self {
            state: Arc::new(Mutex::new(Playback::default())),
            rate: SAMPLE_RATE,
            available: false,
            error: "Native playback is available on macOS. WAV export works here.".into(),
        }
    }
    #[cfg(target_os = "macos")]
    pub fn open() -> Self {
        use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
        let state = Arc::new(Mutex::new(Playback::default()));
        let mut out = Self {
            state: state.clone(),
            rate: SAMPLE_RATE,
            available: false,
            error: String::new(),
            _stream: None,
        };
        let Some(device) = cpal::default_host().default_output_device() else {
            out.error = "No output device".into();
            return out;
        };
        let cfg = match device.default_output_config() {
            Ok(c) => c,
            Err(e) => {
                out.error = e.to_string();
                return out;
            }
        };
        out.rate = cfg.sample_rate().0;
        let config: cpal::StreamConfig = cfg.clone().into();
        let ch = config.channels as usize;
        fn make<T: cpal::SizedSample + cpal::FromSample<f32>>(
            device: &cpal::Device,
            config: &cpal::StreamConfig,
            ch: usize,
            state: Arc<Mutex<Playback>>,
        ) -> Result<cpal::Stream, cpal::BuildStreamError> {
            device.build_output_stream(
                config,
                move |buf: &mut [T], _| {
                    if let Ok(mut p) = state.try_lock() {
                        for frame in buf.chunks_mut(ch) {
                            let lr = p.next();
                            for (i, x) in frame.iter_mut().enumerate() {
                                *x = T::from_sample(if ch == 1 {
                                    (lr[0] + lr[1]) * 0.5
                                } else {
                                    lr[i % 2]
                                });
                            }
                        }
                    } else {
                        for x in buf {
                            *x = T::from_sample(0.0)
                        }
                    }
                },
                |_| {},
                None,
            )
        }
        let stream = match cfg.sample_format() {
            cpal::SampleFormat::F32 => make::<f32>(&device, &config, ch, state),
            cpal::SampleFormat::I16 => make::<i16>(&device, &config, ch, state),
            cpal::SampleFormat::U16 => make::<u16>(&device, &config, ch, state),
            _ => {
                out.error = "Unsupported output sample format".into();
                return out;
            }
        };
        match stream {
            Ok(s) => match s.play() {
                Ok(()) => {
                    out.available = true;
                    out._stream = Some(s)
                }
                Err(e) => out.error = e.to_string(),
            },
            Err(e) => out.error = e.to_string(),
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session::Instrument;
    #[test]
    fn render_timing_and_finite() {
        let s = Session::default();
        let a = render(&s, 8000).unwrap();
        assert_eq!(a.len(), frames_per_bar(s.bpm, 8000) * s.bars * 2);
        assert!(a.iter().any(|x| x.abs() > 0.05));
        assert!(a.iter().all(|x| x.is_finite() && x.abs() <= 1.));
    }
    #[test]
    fn mute_and_solo_are_audible() {
        let mut s = Session::default();
        let a = render(&s, 8000).unwrap();
        s.tracks.iter_mut().for_each(|t| t.mute = true);
        let b = render(&s, 8000).unwrap();
        assert!(b.iter().all(|x| *x == 0.));
        assert_ne!(a, b);
        s.tracks.iter_mut().for_each(|t| t.mute = false);
        s.tracks[0].solo = true;
        let solo = render(&s, 8000).unwrap();
        for t in s.tracks.iter_mut().skip(1) {
            t.mute = true;
        }
        assert_eq!(solo, render(&s, 8000).unwrap());
    }
    #[test]
    fn pan_and_gain_change_output() {
        let mut s = Session::default();
        s.tracks[0].solo = true;
        s.tracks[0].pan = -1.;
        let a = render(&s, 8000).unwrap();
        assert!(a.chunks_exact(2).all(|f| f[1].abs() < 0.0001));
        s.tracks[0].gain = 0.;
        assert!(render(&s, 8000).unwrap().iter().all(|v| *v == 0.));
    }
    #[test]
    fn clip_placement() {
        let mut s = Session::default();
        s.tracks.truncate(1);
        s.tracks[0].clips.fill(None);
        s.tracks[0].clips[2] =
            Some(crate::session::Pattern::from_text("x...............", 0.8).unwrap());
        let out = render(&s, 8000).unwrap();
        let pos = frames_per_bar(s.bpm, 8000) * 2 * 2;
        assert!(out[..pos].iter().all(|v| *v == 0.));
        assert!(out[pos..].iter().any(|v| v.abs() > 0.05));
    }
    #[test]
    fn transport_stops_or_loops() {
        let mut p = Playback {
            samples: vec![0.2, 0.3, 0.4, 0.5],
            playing: true,
            ..Default::default()
        };
        assert_eq!(p.next(), [0.2, 0.3]);
        assert_eq!(p.next(), [0.4, 0.5]);
        assert_eq!(p.next(), [0., 0.]);
        assert!(!p.playing);
        p.playing = true;
        p.looping = true;
        assert_eq!(p.next(), [0.2, 0.3]);
    }
    #[test]
    fn arrangement_mixes_overlapping_tracks_and_stems_and_keeps_the_audio_tail() {
        use crate::media::{ClipAudio, Lane};
        let mut session = Session::default();
        session.master = 0.5;
        let stem = ClipAudio::new(vec![0.25; 6], 8000).unwrap();
        let mut player = Playback {
            lanes: vec![Lane::new("vocals", stem)],
            playing: true,
            looping: true,
            ..Default::default()
        };
        player.replace_session(vec![0.5; 4], &session);
        assert_eq!(player.frames(), 3);
        assert_eq!(player.next(), [0.375; 2]);
        assert_eq!(player.next(), [0.375; 2]);
        assert_eq!(player.next(), [0.125; 2]);
        assert_eq!(player.next(), [0.375; 2]);

        player.lanes[0].solo = true;
        assert_eq!(player.next(), [0.125; 2]);
        player.lanes[0].solo = false;
        session.tracks[0].solo = true;
        player.replace_session(vec![0.5; 6], &session);
        assert_eq!(player.next(), [0.25; 2]);
    }
    #[test]
    fn original_wav_import_and_export() {
        let dir = std::env::temp_dir();
        let src = dir.join(format!("cadence-source-{}.wav", std::process::id()));
        let mut w = hound::WavWriter::create(
            &src,
            hound::WavSpec {
                channels: 1,
                sample_rate: 8000,
                bits_per_sample: 16,
                sample_format: hound::SampleFormat::Int,
            },
        )
        .unwrap();
        for _ in 0..800 {
            w.write_sample(12000i16).unwrap()
        }
        w.finalize().unwrap();
        let mut s = Session::default();
        s.tracks.clear();
        s.resize(2);
        let id = s.import_wav(src.clone(), 1).unwrap();
        assert_eq!(s.track(id).unwrap().instrument, Instrument::Audio);
        let out = render(&s, 8000).unwrap();
        let pos = frames_per_bar(s.bpm, 8000) * 2;
        assert!(out[..pos].iter().all(|v| *v == 0.));
        assert!(out[pos..].iter().any(|v| *v > 0.1));
        let dst = dir.join(format!("cadence-export-{}.wav", std::process::id()));
        export(&s, &dst).unwrap();
        let r = hound::WavReader::open(&dst).unwrap();
        assert_eq!(r.spec().channels, 2);
        assert_eq!(r.spec().sample_rate, 44100);
        std::fs::remove_file(src).unwrap();
        std::fs::remove_file(dst).unwrap();
    }
}
