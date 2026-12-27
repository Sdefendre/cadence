use crate::{
    media::{self, ClipAudio, Lane},
    session::{Instrument, Session, Track},
};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    fs::{self, File, OpenOptions},
    io::{self, BufRead, BufReader, BufWriter, Read, Write},
    path::{Component, Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::{SystemTime, UNIX_EPOCH},
};
use zip::{write::SimpleFileOptions, ZipArchive, ZipWriter};

const VERSION: u32 = 1;
const MANIFEST: &str = "project.json";
const ORIGINAL: &str = "audio/original.f32";

#[derive(Clone)]
pub struct Attachment {
    pub name: String,
    pub source: ClipAudio,
    pub stems: Vec<Lane>,
    pub source_mix: bool,
}

impl Attachment {
    pub fn new(name: String, source: ClipAudio) -> Self {
        Self {
            name,
            source,
            stems: vec![],
            source_mix: false,
        }
    }

    pub fn replace_stems(&mut self, stems: Vec<Lane>) {
        self.stems = stems;
    }

    pub fn using_original(&self) -> bool {
        self.source_mix || self.stems.is_empty()
    }

    pub fn lanes(&self) -> Vec<Lane> {
        if self.using_original() {
            vec![Lane::new("Original mix", self.source.clone())]
        } else {
            self.stems.clone()
        }
    }

    pub fn same_edit_state(&self, other: &Self) -> bool {
        self.name == other.name
            && self.source_mix == other.source_mix
            && Arc::ptr_eq(&self.source.samples, &other.source.samples)
            && self.stems.len() == other.stems.len()
            && self.stems.iter().zip(&other.stems).all(|(a, b)| {
                a.name == b.name
                    && a.gain == b.gain
                    && a.mute == b.mute
                    && a.solo == b.solo
                    && Arc::ptr_eq(&a.audio.samples, &b.audio.samples)
            })
    }
}

type ProjectArchive = ZipArchive<BufReader<File>>;
type SharedArchive = Arc<Mutex<ProjectArchive>>;
type ImportKey = (PathBuf, Option<u64>);

#[derive(Clone)]
struct BundledWav {
    archive: SharedArchive,
    asset: u64,
}

pub struct SavedProject {
    pub path: PathBuf,
    imported_wavs: HashMap<ImportKey, BundledWav>,
}

#[derive(Clone, Default)]
pub struct ProjectSamples {
    archive: Option<SharedArchive>,
    saved_wavs: HashMap<ImportKey, BundledWav>,
}

fn read_archived_wav<T>(
    archive: &SharedArchive,
    asset: u64,
    read: impl FnOnce(&mut dyn Read) -> Result<T, String>,
) -> Result<T, String> {
    let mut archive = archive
        .lock()
        .map_err(|_| "Project audio is unavailable.")?;
    let name = sample_name(asset);
    let mut entry = archive.by_name(&name).map_err(|e| format!("{name}: {e}"))?;
    read(&mut entry)
}

impl ProjectSamples {
    pub fn remember_save(&mut self, saved: SavedProject) -> PathBuf {
        self.saved_wavs.extend(saved.imported_wavs);
        saved.path
    }

    pub fn read_wav<T>(
        &self,
        track: &Track,
        read: impl FnOnce(&mut dyn Read) -> Result<T, String>,
    ) -> Result<T, String> {
        if let Some(asset) = track.sample_asset {
            let archive = self
                .archive
                .as_ref()
                .ok_or("Project audio is unavailable.")?;
            return read_archived_wav(archive, asset, read);
        }
        let path = track
            .sample_path
            .as_ref()
            .ok_or("Missing audio track source.")?;
        match File::open(path) {
            Ok(file) => {
                read(&mut BufReader::new(file)).map_err(|e| format!("{}: {e}", path.display()))
            }
            Err(err) => {
                if let Some(wav) = self.saved_wavs.get(&(path.clone(), track.sample_import)) {
                    return read_archived_wav(&wav.archive, wav.asset, read);
                }
                Err(format!("{}: {err}", path.display()))
            }
        }
    }
}

pub struct Project {
    pub session: Session,
    pub attachment: Option<Attachment>,
    pub samples: ProjectSamples,
}

#[derive(Serialize, Deserialize)]
struct Manifest {
    version: u32,
    session: Session,
    attachment: Option<EmbeddedAudio>,
}

#[derive(Serialize, Deserialize)]
struct EmbeddedAudio {
    #[serde(flatten)]
    mix: SavedMix,
    rate: u32,
    frames: usize,
}

#[derive(Deserialize)]
struct LegacyProject {
    #[serde(flatten)]
    session: Session,
    attached_audio: Option<SidecarAudio>,
}

#[derive(Deserialize)]
struct SidecarAudio {
    #[serde(flatten)]
    mix: SavedMix,
    directory: PathBuf,
}

#[derive(Serialize, Deserialize)]
struct SavedMix {
    name: String,
    source_mix: bool,
    stems: Vec<StemSettings>,
}

#[derive(Serialize, Deserialize)]
struct StemSettings {
    name: String,
    gain: f32,
    mute: bool,
    solo: bool,
}

impl SavedMix {
    fn from_attachment(audio: &Attachment) -> Self {
        Self {
            name: audio.name.clone(),
            source_mix: audio.source_mix,
            stems: audio
                .stems
                .iter()
                .map(|stem| StemSettings {
                    name: stem.name.clone(),
                    gain: stem.gain,
                    mute: stem.mute,
                    solo: stem.solo,
                })
                .collect(),
        }
    }

    fn validate(&self) -> Result<(), String> {
        if self.stems.len() > 6
            || self
                .stems
                .iter()
                .any(|stem| !(0.0..=1.5).contains(&stem.gain))
        {
            return Err("Invalid saved stem settings.".into());
        }
        Ok(())
    }

    fn restore(
        self,
        source: ClipAudio,
        mut read_stem: impl FnMut(usize) -> Result<ClipAudio, String>,
    ) -> Result<Attachment, String> {
        let mut attachment = Attachment::new(self.name, source);
        attachment.source_mix = self.source_mix;
        for (index, settings) in self.stems.into_iter().enumerate() {
            let audio = read_stem(index)?;
            if audio.frames() != attachment.source.frames() {
                return Err(format!(
                    "Saved stem {} has the wrong length.",
                    settings.name
                ));
            }
            attachment.stems.push(Lane {
                name: settings.name,
                audio,
                gain: settings.gain,
                mute: settings.mute,
                solo: settings.solo,
            });
        }
        Ok(attachment)
    }
}

fn unique_suffix() -> String {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let clock = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let sequence = NEXT.fetch_add(1, Ordering::Relaxed);
    format!("{}-{}-{sequence}", clock.as_nanos(), std::process::id())
}

fn portable_path(path: &Path) -> PathBuf {
    if path.to_string_lossy().ends_with(".cadence.json") {
        path.with_extension("")
    } else {
        path.with_extension("cadence")
    }
}

fn stem_name(index: usize) -> String {
    format!("audio/stem-{}.f32", index + 1)
}

fn sample_name(asset: u64) -> String {
    format!("tracks/{asset}.wav")
}

fn entry_options() -> SimpleFileOptions {
    SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Stored)
        .large_file(true)
}

fn write_clip<W: Write + io::Seek>(
    zip: &mut ZipWriter<W>,
    name: &str,
    clip: &ClipAudio,
) -> Result<(), String> {
    zip.start_file(name, entry_options())
        .map_err(|e| e.to_string())?;
    let mut bytes = [0u8; 32 * 1024];
    for samples in clip.samples.chunks(bytes.len() / 4) {
        let target = &mut bytes[..samples.len() * 4];
        for (word, sample) in target.chunks_exact_mut(4).zip(samples) {
            word.copy_from_slice(&sample.to_le_bytes());
        }
        zip.write_all(target).map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn write_archive(
    file: File,
    mut session: Session,
    attachment: Option<&Attachment>,
    samples: &ProjectSamples,
) -> Result<HashMap<ImportKey, u64>, String> {
    let mut zip = ZipWriter::new(BufWriter::new(file));
    let mut assets = HashMap::new();
    for track in session
        .tracks
        .iter_mut()
        .filter(|t| t.instrument == Instrument::Audio)
    {
        let imported = track
            .sample_path
            .clone()
            .map(|path| (path, track.sample_import));
        let source = (imported, track.sample_asset);
        let asset = if let Some(&id) = assets.get(&source) {
            id
        } else {
            let name = sample_name(track.id);
            zip.start_file(&name, entry_options())
                .map_err(|e| e.to_string())?;
            samples.read_wav(track, |source| {
                io::copy(source, &mut zip).map_err(|e| e.to_string())?;
                Ok(())
            })?;
            assets.insert(source, track.id);
            track.id
        };
        track.sample_path = None;
        track.sample_asset = Some(asset);
        track.sample_import = None;
    }

    let attachment = if let Some(audio) = attachment {
        let mix = SavedMix::from_attachment(audio);
        mix.validate()?;
        write_clip(&mut zip, ORIGINAL, &audio.source)?;
        for (index, stem) in audio.stems.iter().enumerate() {
            if stem.audio.rate != audio.source.rate || stem.audio.frames() != audio.source.frames()
            {
                return Err(format!("Stem {} has a different time base.", stem.name));
            }
            write_clip(&mut zip, &stem_name(index), &stem.audio)?;
        }
        Some(EmbeddedAudio {
            mix,
            rate: audio.source.rate,
            frames: audio.source.frames(),
        })
    } else {
        None
    };
    zip.start_file(MANIFEST, entry_options())
        .map_err(|e| e.to_string())?;
    let manifest = Manifest {
        version: VERSION,
        session,
        attachment,
    };
    serde_json::to_writer(&mut zip, &manifest).map_err(|e| e.to_string())?;
    let mut file = zip.finish().map_err(|e| e.to_string())?;
    file.flush()
        .and_then(|()| file.get_ref().sync_all())
        .map_err(|e| e.to_string())?;
    Ok(assets
        .into_iter()
        .filter_map(|((path, _), asset)| path.map(|path| (path, asset)))
        .collect())
}

pub fn save(
    path: &Path,
    session: Session,
    attachment: Option<&Attachment>,
    samples: &ProjectSamples,
) -> Result<SavedProject, String> {
    session.validate()?;
    if path.file_name().is_none() {
        return Err("Choose a project file path.".into());
    }
    let destination = portable_path(path);
    if destination != path && destination.symlink_metadata().is_ok() {
        return Err(format!(
            "{} already exists. Choose a different .cadence name.",
            destination.display()
        ));
    }
    let draft = destination.with_file_name(format!(".cadence-save-{}.tmp", unique_suffix()));
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&draft)
        .map_err(|e| format!("{}: {e}", destination.display()))?;
    let result = (|| {
        let sources = write_archive(file, session, attachment, samples)?;
        let mut imported_wavs = HashMap::new();
        if !sources.is_empty() {
            let file = File::open(&draft).map_err(|e| e.to_string())?;
            let archive = ZipArchive::new(BufReader::new(file)).map_err(|e| e.to_string())?;
            let archive = Arc::new(Mutex::new(archive));
            imported_wavs.extend(sources.into_iter().map(|(path, asset)| {
                (
                    path,
                    BundledWav {
                        archive: archive.clone(),
                        asset,
                    },
                )
            }));
        }
        if destination == path {
            fs::rename(&draft, &destination)
        } else {
            // Converting an older path must never replace another portable project silently.
            fs::hard_link(&draft, &destination)
        }
        .map_err(|e| format!("{}: {e}", destination.display()))?;
        Ok(SavedProject {
            path: destination,
            imported_wavs,
        })
    })();
    let _ = fs::remove_file(&draft);
    result
}

fn read_clip(
    zip: &mut ProjectArchive,
    name: &str,
    rate: u32,
    frames: usize,
    output_rate: u32,
) -> Result<ClipAudio, String> {
    let mut entry = zip.by_name(name).map_err(|e| format!("{name}: {e}"))?;
    let count = frames * 2;
    if entry.size() != count as u64 * 4 {
        return Err(format!("{name}: incorrect saved audio size."));
    }
    let mut samples = Vec::new();
    samples
        .try_reserve_exact(count)
        .map_err(|e| e.to_string())?;
    let mut bytes = [0u8; 32 * 1024];
    while samples.len() < count {
        let length = bytes.len().min((count - samples.len()) * 4);
        let target = &mut bytes[..length];
        entry
            .read_exact(target)
            .map_err(|e| format!("{name}: {e}"))?;
        samples.extend(
            target
                .chunks_exact(4)
                .map(|word| f32::from_le_bytes(word.try_into().unwrap())),
        );
    }
    // Read to the end of the entry so ZIP integrity checking runs before playback.
    if entry
        .read(&mut bytes[..1])
        .map_err(|e| format!("{name}: {e}"))?
        != 0
    {
        return Err(format!("{name}: trailing audio data."));
    }
    ClipAudio::new(samples, rate)?.resample(output_rate)
}

fn load_archive(reader: BufReader<File>, output_rate: u32) -> Result<Project, String> {
    let mut zip = ZipArchive::new(reader).map_err(|e| format!("Invalid Cadence project: {e}"))?;
    let manifest: Manifest = {
        let entry = zip
            .by_name(MANIFEST)
            .map_err(|e| format!("Missing Cadence project manifest: {e}"))?;
        serde_json::from_reader(entry).map_err(|e| e.to_string())?
    };
    if manifest.version != VERSION {
        return Err(format!(
            "Unsupported Cadence project version {}.",
            manifest.version
        ));
    }
    manifest.session.validate()?;
    for track in manifest
        .session
        .tracks
        .iter()
        .filter(|t| t.instrument == Instrument::Audio)
    {
        let asset = track
            .sample_asset
            .ok_or("An imported WAV is missing from the project.")?;
        let name = sample_name(asset);
        let entry = zip.by_name(&name).map_err(|e| format!("{name}: {e}"))?;
        hound::WavReader::new(entry).map_err(|e| format!("{name}: {e}"))?;
    }
    let attachment = manifest
        .attachment
        .map(|audio| {
            audio.mix.validate()?;
            if !(8000..=192000).contains(&audio.rate)
                || !(1..=audio.rate as usize * 360).contains(&audio.frames)
            {
                return Err("Invalid saved audio duration or sample rate.".into());
            }
            let source = read_clip(&mut zip, ORIGINAL, audio.rate, audio.frames, output_rate)?;
            audio.mix.restore(source, |index| {
                read_clip(
                    &mut zip,
                    &stem_name(index),
                    audio.rate,
                    audio.frames,
                    output_rate,
                )
            })
        })
        .transpose()?;
    let has_imported_audio = manifest
        .session
        .tracks
        .iter()
        .any(|track| track.sample_asset.is_some());
    Ok(Project {
        session: manifest.session,
        attachment,
        samples: ProjectSamples {
            archive: has_imported_audio.then(|| Arc::new(Mutex::new(zip))),
            ..ProjectSamples::default()
        },
    })
}

fn load_legacy(path: &Path, reader: BufReader<File>, rate: u32) -> Result<Project, String> {
    let document: LegacyProject = serde_json::from_reader(reader).map_err(|e| e.to_string())?;
    document.session.validate()?;
    let attachment = document
        .attached_audio
        .map(|audio| {
            audio.mix.validate()?;
            if audio.directory.components().count() != 2
                || !audio
                    .directory
                    .components()
                    .all(|c| matches!(c, Component::Normal(_)))
            {
                return Err("Invalid saved audio folder.".into());
            }
            let location = path.with_file_name(&audio.directory);
            let read = |name: &str| {
                let path = location.join(name);
                media::decode(&path)
                    .and_then(|clip| clip.resample(rate))
                    .map_err(|e| format!("{}: {e}", path.display()))
            };
            let source = read("original.wav")?;
            audio
                .mix
                .restore(source, |index| read(&format!("stem-{}.wav", index + 1)))
        })
        .transpose()?;
    Ok(Project {
        session: document.session,
        attachment,
        samples: ProjectSamples::default(),
    })
}

pub fn load(path: &Path, rate: u32) -> Result<Project, String> {
    let file = File::open(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let mut reader = BufReader::new(file);
    if reader
        .fill_buf()
        .map_err(|e| e.to_string())?
        .starts_with(b"PK\x03\x04")
    {
        load_archive(reader, rate)
    } else {
        load_legacy(path, reader, rate)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        audio::{self, AudioDevice},
        media::MediaEvent,
        ProjectJob, Studio,
    };
    use std::time::{Duration, Instant};

    struct TestFolder(PathBuf);

    impl TestFolder {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!("cadence-project-{}", unique_suffix()));
            fs::create_dir(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for TestFolder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn test_audio() -> Attachment {
        let mut attachment = Attachment::new(
            "Demo.mp3".into(),
            ClipAudio::new(vec![0.5; 512], 8000).unwrap(),
        );
        let stems = ["vocals", "drums", "bass", "guitar", "piano", "other"]
            .into_iter()
            .enumerate()
            .map(|(i, name)| {
                let clip = ClipAudio::new(vec![i as f32 / 16.; 512], 8000).unwrap();
                Lane::new(name, clip)
            })
            .collect();
        attachment.replace_stems(stems);
        attachment.stems[0].mute = true;
        attachment.stems[1].gain = 0.375;
        attachment.stems[2].solo = true;
        attachment
    }

    fn wait_for_file_operation(studio: &mut Studio) {
        let deadline = Instant::now() + Duration::from_secs(5);
        let ctx = eframe::egui::Context::default();
        while studio.project_job.is_some() && Instant::now() < deadline {
            studio.poll_project(&ctx);
            std::thread::sleep(Duration::from_millis(1));
        }
        assert!(studio.project_job.is_none(), "{}", studio.status);
    }

    fn assert_audio(expected: &Attachment, actual: &Attachment) {
        assert_eq!(expected.name, actual.name);
        assert_eq!(expected.source_mix, actual.source_mix);
        assert_eq!(expected.source.samples, actual.source.samples);
        assert_eq!(expected.stems.len(), actual.stems.len());
        for (a, b) in expected.stems.iter().zip(&actual.stems) {
            assert_eq!(a.name, b.name);
            assert_eq!(a.audio.samples, b.audio.samples);
            assert_eq!(a.gain, b.gain);
            assert_eq!(a.mute, b.mute);
            assert_eq!(a.solo, b.solo);
        }
    }

    #[test]
    fn one_moved_file_restores_stems_and_plays_imported_wavs() {
        let scratch = TestFolder::new();
        let original = scratch.0.join("imported.wav");
        let attachment = test_audio();
        media::write_wav(&attachment.source, &original).unwrap();
        let mut session = Session::default();
        let track = session.import_wav(original.clone(), 2).unwrap();
        let external = ProjectSamples::default();
        let expected = audio::render_tracks(&session, 8000, &external).unwrap();
        let saved = scratch.0.join("song.cadence");
        save(&saved, session, Some(&attachment), &external).unwrap();
        let relocated = TestFolder::new();
        let path = relocated.0.join("renamed.cadence");
        fs::rename(saved, &path).unwrap();
        fs::remove_file(original).unwrap();
        assert_eq!(fs::read_dir(&relocated.0).unwrap().count(), 1);

        let reopened = load(&path, 8000).unwrap();
        assert_audio(&attachment, reopened.attachment.as_ref().unwrap());
        assert!(reopened.session.track(track).unwrap().sample_path.is_none());
        assert_eq!(
            audio::render_tracks(&reopened.session, 8000, &reopened.samples).unwrap(),
            expected
        );

        // Saving edits over an open archive also preserves its bundled WAVs.
        let mut changed = reopened.attachment.unwrap();
        changed.stems[1].gain = 1.125;
        changed.source_mix = true;
        save(&path, reopened.session, Some(&changed), &reopened.samples).unwrap();
        let resaved = load(&path, 8000).unwrap();
        assert_audio(&changed, resaved.attachment.as_ref().unwrap());
        assert_eq!(
            audio::render_tracks(&resaved.session, 8000, &resaved.samples).unwrap(),
            expected
        );
        assert_eq!(fs::read_dir(&relocated.0).unwrap().count(), 1);
    }

    #[test]
    fn a_legacy_project_converts_without_replacing_an_existing_portable_copy() {
        let scratch = TestFolder::new();
        let path = scratch.0.join("song.cadence.json");
        let relative = Path::new("song.cadence.json.audio/recording");
        let directory = scratch.0.join(relative);
        fs::create_dir_all(&directory).unwrap();
        let audio = test_audio();
        media::write_wav(&audio.source, &directory.join("original.wav")).unwrap();
        for (i, stem) in audio.stems.iter().enumerate() {
            media::write_wav(&stem.audio, &directory.join(format!("stem-{}.wav", i + 1))).unwrap();
        }
        let mut legacy = serde_json::to_value(Session::default()).unwrap();
        let mut mix = serde_json::to_value(SavedMix::from_attachment(&audio)).unwrap();
        mix["directory"] = serde_json::json!(relative);
        legacy["attached_audio"] = mix;
        let original = serde_json::to_vec(&legacy).unwrap();
        fs::write(&path, &original).unwrap();
        let opened = load(&path, 8000).unwrap();
        assert_audio(&audio, opened.attachment.as_ref().unwrap());
        let portable = save(
            &path,
            opened.session.clone(),
            opened.attachment.as_ref(),
            &opened.samples,
        )
        .unwrap();
        let portable = portable.path;
        assert_eq!(portable, scratch.0.join("song.cadence"));
        assert_eq!(fs::read(&path).unwrap(), original);
        let contents = fs::read(&portable).unwrap();
        assert!(save(
            &path,
            opened.session,
            opened.attachment.as_ref(),
            &opened.samples
        )
        .is_err());
        assert_eq!(fs::read(&portable).unwrap(), contents);
        fs::remove_dir_all(directory).unwrap();
        assert_audio(
            &audio,
            load(&portable, 8000).unwrap().attachment.as_ref().unwrap(),
        );
    }

    #[test]
    fn project_actions_wait_for_stems_and_restore_the_arrangement_mix() {
        let scratch = TestFolder::new();
        let path = scratch.0.join("song.cadence");
        let mut writer = Studio::with_device(AudioDevice::simulated());
        let session = writer.s.clone();
        let other_path = scratch.0.join("other.cadence");
        let mut other = Session::default();
        other.title = "Queued during separation".into();
        save(&other_path, other, None, &ProjectSamples::default()).unwrap();
        let audio = test_audio();
        let (tx, rx) = std::sync::mpsc::channel();
        writer.media_job = Some(rx);
        tx.send(MediaEvent::Decoded {
            path: "Demo.mp3".into(),
            source: audio.source.clone(),
        })
        .unwrap();
        writer.poll_media();
        writer.save_project(path.clone());
        assert!(matches!(
            writer.project_job,
            Some(ProjectJob::WaitingToSave(_))
        ));
        assert!(!path.exists());
        writer.open_project(other_path);
        tx.send(MediaEvent::Separated(audio.stems)).unwrap();
        writer.poll_media();
        wait_for_file_operation(&mut writer);
        assert_eq!(writer.s.title, "Queued during separation");

        let mut reader = Studio::with_device(AudioDevice::simulated());
        reader.open_project(path.clone());
        wait_for_file_operation(&mut reader);
        assert_eq!(reader.s, session);
        assert_eq!(reader.media_status, "6 saved stems restored");
        let playback = reader.device.state.lock().unwrap();
        assert_eq!(playback.lanes.len(), 6);
        assert!(playback.lanes[0].mute);
        assert_eq!(playback.lanes[1].gain, 0.375);
        assert!(playback.lanes[2].solo);
        drop(playback);

        let invalid = scratch.0.join("damaged.cadence");
        fs::write(&invalid, b"PK\x03\x04 damaged").unwrap();
        reader.open_project(invalid);
        wait_for_file_operation(&mut reader);
        assert!(reader.status.contains("Invalid Cadence project"));
        assert_eq!(reader.device.state.lock().unwrap().lanes.len(), 6);
    }

    #[test]
    fn save_and_open_protect_edits_made_while_they_run() {
        let scratch = TestFolder::new();
        let path = scratch.0.join("song.cadence");
        let mut studio = Studio::with_device(AudioDevice::simulated());
        studio.attachment = Some(test_audio());
        studio.save_project(path.clone());
        studio.close_after_save = true;
        studio.attachment.as_mut().unwrap().stems[1].gain = 0.625;
        wait_for_file_operation(&mut studio);
        assert!(!studio.close_after_save);
        assert!(studio.status.contains("newer edits are still unsaved"));
        assert_eq!(studio.attachment.as_ref().unwrap().stems[1].gain, 0.625);
        let saved = load(&path, 8000).unwrap();
        assert_eq!(saved.attachment.unwrap().stems[1].gain, 0.375);

        studio.open_project(path);
        studio.s.master = 0.5;
        wait_for_file_operation(&mut studio);
        assert!(studio
            .status
            .contains("Current project changed while opening"));
        assert_eq!(studio.s.master, 0.5);
        assert_eq!(studio.attachment.as_ref().unwrap().stems[1].gain, 0.625);
    }

    #[test]
    fn the_open_session_keeps_bundled_wavs_and_opens_queued_projects() {
        let scratch = TestFolder::new();
        let source = scratch.0.join("track.wav");
        let clip = ClipAudio::new(vec![0.25; 512], 8000).unwrap();
        media::write_wav(&clip, &source).unwrap();
        let mut studio = Studio::with_device(AudioDevice::simulated());
        let track = studio.s.import_wav(source.clone(), 0).unwrap();
        let path = scratch.0.join("song.cadence");
        studio.save_project(path.clone());
        studio.s.track_mut(track).unwrap().gain = 0.5;
        wait_for_file_operation(&mut studio);
        let expected = audio::render_tracks(&studio.s, 8000, &studio.project_samples).unwrap();
        fs::remove_file(&source).unwrap();
        assert_eq!(
            audio::render_tracks(&studio.s, 8000, &studio.project_samples).unwrap(),
            expected
        );

        let replacement = ClipAudio::new(vec![0.75; 512], 8000).unwrap();
        media::write_wav(&replacement, &source).unwrap();
        let reimported = studio.s.import_wav(source.clone(), 0).unwrap();
        fs::remove_file(source).unwrap();
        assert!(studio
            .project_samples
            .read_wav(studio.s.track(reimported).unwrap(), |_| Ok(()))
            .is_err());
        studio.s.tracks.retain(|t| t.id != reimported);

        let other_path = scratch.0.join("other.cadence");
        let mut other = Session::default();
        other.title = "Queued project".into();
        save(&other_path, other, None, &ProjectSamples::default()).unwrap();
        studio.save_project(path.clone());
        studio.open_project(other_path.clone());
        assert!(studio.queued_project_open.is_some());
        wait_for_file_operation(&mut studio);
        assert_eq!(studio.s.title, "Queued project");
        let resaved = load(&path, 8000).unwrap();
        assert_eq!(
            audio::render_tracks(&resaved.session, 8000, &resaved.samples).unwrap(),
            expected
        );

        studio.save_project(other_path);
        studio.open_project(path);
        studio.s.title = "Edits made after the open was queued".into();
        wait_for_file_operation(&mut studio);
        assert_eq!(studio.s.title, "Edits made after the open was queued");
        assert!(studio.status.contains("queued open cancelled"));
    }
}
