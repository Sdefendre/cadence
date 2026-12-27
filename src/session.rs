use serde::{Deserialize, Serialize};
use std::{
    path::PathBuf,
    sync::atomic::{AtomicU64, Ordering},
};

pub const STEPS: usize = 16;
pub const MAX_BARS: usize = 32;
pub const MAX_TRACKS: usize = 24;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Instrument {
    Kick,
    Hat,
    OpenHat,
    Clap,
    Rim,
    Bass,
    Pluck,
    Chip,
    Audio,
}
impl Instrument {
    pub const ALL: [Self; 8] = [
        Self::Kick,
        Self::Hat,
        Self::OpenHat,
        Self::Clap,
        Self::Rim,
        Self::Bass,
        Self::Pluck,
        Self::Chip,
    ];
    pub fn name(self) -> &'static str {
        match self {
            Self::Kick => "Kick",
            Self::Hat => "Hi-hat",
            Self::OpenHat => "Open hat",
            Self::Clap => "Clap",
            Self::Rim => "Rim",
            Self::Bass => "Bass",
            Self::Pluck => "Pluck",
            Self::Chip => "Chip",
            Self::Audio => "Audio",
        }
    }
    pub fn drum(self) -> bool {
        matches!(
            self,
            Self::Kick | Self::Hat | Self::OpenHat | Self::Clap | Self::Rim
        )
    }
    pub fn rgb(self) -> [u8; 3] {
        match self {
            Self::Kick => [220, 102, 92],
            Self::Hat => [222, 183, 100],
            Self::OpenHat => [221, 147, 91],
            Self::Clap => [228, 126, 160],
            Self::Rim => [194, 151, 107],
            Self::Bass => [81, 178, 178],
            Self::Pluck => [130, 167, 231],
            Self::Chip => [180, 141, 229],
            Self::Audio => [109, 191, 139],
        }
    }
}
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Step {
    pub note: Option<u8>,
    pub velocity: f32,
}
impl Default for Step {
    fn default() -> Self {
        Self {
            note: None,
            velocity: 0.78,
        }
    }
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Pattern {
    pub steps: [Step; STEPS],
}
impl Default for Pattern {
    fn default() -> Self {
        Self {
            steps: [Step::default(); STEPS],
        }
    }
}
impl Pattern {
    pub fn from_text(s: &str, velocity: f32) -> Result<Self, String> {
        if s.chars().count() != STEPS {
            return Err("Pattern must contain exactly 16 characters".into());
        }
        let mut p = Self::default();
        for (i, c) in s.chars().enumerate() {
            p.steps[i] = Step {
                note: match c {
                    '.' | '-' => None,
                    'x' | 'X' => Some(1),
                    '1'..='9' => Some(c.to_digit(10).unwrap() as u8),
                    _ => return Err(format!("Unsupported step {c}")),
                },
                velocity: velocity.clamp(0.0, 1.0),
            };
        }
        Ok(p)
    }
    pub fn text(&self, drum: bool) -> String {
        self.steps
            .iter()
            .map(|s| match s.note {
                None => '.',
                Some(_) if drum => 'x',
                Some(n) => char::from_digit(n as u32, 10).unwrap_or('1'),
            })
            .collect()
    }
    pub fn count(&self) -> usize {
        self.steps.iter().filter(|s| s.note.is_some()).count()
    }
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Track {
    pub id: u64,
    pub name: String,
    pub instrument: Instrument,
    pub gain: f32,
    pub pan: f32,
    pub mute: bool,
    pub solo: bool,
    pub octave: i8,
    pub clips: Vec<Option<Pattern>>,
    #[serde(default)]
    pub sample_path: Option<PathBuf>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sample_asset: Option<u64>,
    #[serde(skip)]
    pub sample_import: Option<u64>,
}
impl Track {
    pub fn new(id: u64, instrument: Instrument, bars: usize) -> Self {
        Self {
            id,
            name: instrument.name().into(),
            instrument,
            gain: 0.75,
            pan: 0.0,
            mute: false,
            solo: false,
            octave: if instrument == Instrument::Bass { 2 } else { 4 },
            clips: vec![None; bars],
            sample_path: None,
            sample_asset: None,
            sample_import: None,
        }
    }
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Session {
    pub title: String,
    pub bpm: f32,
    pub bars: usize,
    pub swing: f32,
    pub root: u8,
    pub minor: bool,
    pub master: f32,
    pub tracks: Vec<Track>,
    pub next_id: u64,
}
impl Default for Session {
    fn default() -> Self {
        let mut s = Self {
            title: "Night Sketch".into(),
            bpm: 118.0,
            bars: 8,
            swing: 0.54,
            root: 2,
            minor: true,
            master: 0.72,
            tracks: vec![],
            next_id: 1,
        };
        for (kind, pattern) in [
            (Instrument::Kick, "x...x...x...x..."),
            (Instrument::Hat, "x.x.x.x.x.x.x.x."),
            (Instrument::Clap, "....x.......x..."),
            (Instrument::Bass, "1..1..5..1..3..1"),
            (Instrument::Pluck, "..5...8...5...3."),
        ] {
            let id = s.add(kind).unwrap();
            let p = Pattern::from_text(pattern, 0.78).unwrap();
            let t = s.track_mut(id).unwrap();
            for clip in &mut t.clips {
                *clip = Some(p.clone());
            }
        }
        s
    }
}
impl Session {
    pub fn add(&mut self, kind: Instrument) -> Result<u64, String> {
        if self.tracks.len() >= MAX_TRACKS {
            return Err("Track limit reached".into());
        }
        let id = self.next_id;
        self.next_id += 1;
        self.tracks.push(Track::new(id, kind, self.bars));
        Ok(id)
    }
    pub fn track_mut(&mut self, id: u64) -> Result<&mut Track, String> {
        self.tracks
            .iter_mut()
            .find(|t| t.id == id)
            .ok_or_else(|| format!("Track {id} not found"))
    }
    pub fn track(&self, id: u64) -> Option<&Track> {
        self.tracks.iter().find(|t| t.id == id)
    }
    pub fn resize(&mut self, bars: usize) {
        self.bars = bars.clamp(2, MAX_BARS);
        for t in &mut self.tracks {
            t.clips.resize(self.bars, None);
        }
    }
    pub fn key_name(&self) -> String {
        format!(
            "{} {}",
            ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
                [self.root.min(11) as usize],
            if self.minor { "minor" } else { "major" }
        )
    }
    pub fn validate(&self) -> Result<(), String> {
        if !(60.0..=200.0).contains(&self.bpm)
            || !(2..=MAX_BARS).contains(&self.bars)
            || self.root > 11
            || !(0.5..=0.72).contains(&self.swing)
            || !(0.0..=1.0).contains(&self.master)
            || self.title.len() > 160
            || self.tracks.len() > MAX_TRACKS
        {
            return Err("Invalid session parameters".into());
        }
        let mut ids = std::collections::HashSet::new();
        for t in &self.tracks {
            if !ids.insert(t.id)
                || t.id == 0
                || t.id >= self.next_id
                || t.name.len() > 80
                || t.clips.len() != self.bars
                || !(0.0..=1.5).contains(&t.gain)
                || !(-1.0..=1.0).contains(&t.pan)
                || !(1..=7).contains(&t.octave)
            {
                return Err(format!("Invalid track {}", t.name));
            }
            if t.instrument == Instrument::Audio
                && t.sample_path.is_some() == t.sample_asset.is_some()
            {
                return Err("Audio track must have one sample source".into());
            }
            for clip in t.clips.iter().flatten() {
                for st in clip.steps {
                    if st.note.is_some_and(|n| !(1..=9).contains(&n))
                        || !(0.0..=1.0).contains(&st.velocity)
                    {
                        return Err("Invalid note or velocity".into());
                    }
                }
            }
        }
        Ok(())
    }
    pub fn import_wav(&mut self, path: PathBuf, bar: usize) -> Result<u64, String> {
        static NEXT_IMPORT: AtomicU64 = AtomicU64::new(0);
        if bar >= self.bars {
            return Err("Invalid bar".into());
        }
        let r = hound::WavReader::open(&path).map_err(|e| e.to_string())?;
        if !(1..=2).contains(&r.spec().channels) || r.duration() == 0 || r.spec().sample_rate == 0 {
            return Err("Only nonempty mono/stereo WAV is supported".into());
        }
        let name = path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("Imported audio")
            .chars()
            .take(70)
            .collect();
        let id = self.add(Instrument::Audio)?;
        let t = self.track_mut(id)?;
        t.name = name;
        t.sample_path = Some(path);
        t.sample_import = Some(NEXT_IMPORT.fetch_add(1, Ordering::Relaxed));
        t.clips[bar] = Some(Pattern::default());
        Ok(id)
    }
    pub fn snapshot(&self) -> serde_json::Value {
        serde_json::json!({"title":self.title,"bpm":self.bpm,"bars":self.bars,"swing":self.swing,"key":self.key_name(),"master":self.master,"next_id":self.next_id,"tracks":self.tracks.iter().map(|t|serde_json::json!({"id":t.id,"name":if t.instrument==Instrument::Audio {format!("Imported audio {}",t.id)} else {t.name.clone()},"instrument":t.instrument,"gain":t.gain,"pan":t.pan,"mute":t.mute,"solo":t.solo,"octave":t.octave,"clips":t.clips.iter().map(|c|c.as_ref().map(|p|p.text(t.instrument.drum()))).collect::<Vec<_>>()})).collect::<Vec<_>>()})
    }
}

#[derive(Default)]
pub struct History {
    past: Vec<Session>,
    future: Vec<Session>,
}
impl History {
    pub fn record(&mut self, s: &Session) {
        if self.past.last() != Some(s) {
            self.past.push(s.clone());
            if self.past.len() > 64 {
                self.past.remove(0);
            }
            self.future.clear();
        }
    }
    pub fn undo(&mut self, s: &mut Session) -> bool {
        if let Some(prev) = self.past.pop() {
            self.future.push(s.clone());
            *s = prev;
            true
        } else {
            false
        }
    }
    pub fn redo(&mut self, s: &mut Session) -> bool {
        if let Some(next) = self.future.pop() {
            self.past.push(s.clone());
            *s = next;
            true
        } else {
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn independent_clips_and_fit() {
        let mut s = Session::default();
        let t = s.track_mut(1).unwrap();
        t.clips[0].as_mut().unwrap().steps[0].note = None;
        assert!(t.clips[1].as_ref().unwrap().steps[0].note.is_some());
        assert!(Pattern::from_text("x", 0.5).is_err());
    }
    #[test]
    fn legacy_session_opens_as_project() {
        let s = Session::default();
        let path = std::env::temp_dir().join(format!("cadence-test-{}.json", std::process::id()));
        std::fs::write(&path, serde_json::to_vec(&s).unwrap()).unwrap();
        let project = crate::project::load(&path, 48_000).unwrap();
        assert_eq!(s, project.session);
        assert!(project.attachment.is_none());
        std::fs::remove_file(path).unwrap();
    }
    #[test]
    fn resize_undo_restores_lost_clips() {
        let mut s = Session::default();
        let old = s.clone();
        let mut h = History::default();
        h.record(&s);
        s.resize(3);
        assert_eq!(s.tracks[0].clips.len(), 3);
        assert!(h.undo(&mut s));
        assert_eq!(s, old);
        assert!(h.redo(&mut s));
        assert_eq!(s.bars, 3);
    }
    #[test]
    fn invalid_data_rejected() {
        let mut s = Session::default();
        s.tracks[1].id = s.tracks[0].id;
        assert!(s.validate().is_err());
    }
    #[test]
    fn snapshot_does_not_expose_sample_path() {
        let mut s = Session::default();
        let id = s.add(Instrument::Audio).unwrap();
        let track = s.track_mut(id).unwrap();
        track.name = "private-basename-sentinel".into();
        track.sample_path = Some(PathBuf::from("/private-path-sentinel/private-basename-sentinel.wav"));
        let snapshot = s.snapshot().to_string();
        assert!(!snapshot.contains("private-path-sentinel"));
        assert!(!snapshot.contains("private-basename-sentinel"));
        assert!(snapshot.contains(&format!("Imported audio {id}")));
    }
}
