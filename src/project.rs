use crate::{
    media::{self, ClipAudio, Lane},
    session::Session,
};
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File, OpenOptions},
    path::{Component, Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc,
    },
    time::{SystemTime, UNIX_EPOCH},
};

#[derive(Clone)]
pub struct Attachment {
    pub name: String,
    pub source: ClipAudio,
    pub stems: Vec<Lane>,
    pub source_mix: bool,
    saved: Option<SavedAudio>,
}

impl Attachment {
    pub fn new(name: String, source: ClipAudio) -> Self {
        Self {
            name,
            source,
            stems: vec![],
            source_mix: false,
            saved: None,
        }
    }

    pub fn replace_stems(&mut self, stems: Vec<Lane>) {
        self.stems = stems;
        self.saved = None;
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

    pub fn remember_saved_audio(&mut self, saved: Self) {
        if Arc::ptr_eq(&self.source.samples, &saved.source.samples)
            && self.stems.len() == saved.stems.len()
            && self
                .stems
                .iter()
                .zip(&saved.stems)
                .all(|(a, b)| Arc::ptr_eq(&a.audio.samples, &b.audio.samples))
        {
            self.saved = saved.saved;
        }
    }
}

#[derive(Clone)]
struct SavedAudio {
    project: PathBuf,
    directory: PathBuf,
}

#[derive(Serialize, Deserialize)]
struct ProjectDocument {
    #[serde(flatten)]
    session: Session,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    attached_audio: Option<AudioDocument>,
}

#[derive(Serialize, Deserialize)]
struct AudioDocument {
    name: String,
    directory: PathBuf,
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

fn unique_suffix() -> String {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let clock = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let sequence = NEXT.fetch_add(1, Ordering::Relaxed);
    format!("{}-{}-{sequence}", clock.as_nanos(), std::process::id())
}

fn project_path(path: &Path) -> Result<PathBuf, String> {
    let name = path.file_name().ok_or("Choose a project file path.")?;
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    Ok(parent
        .canonicalize()
        .map_err(|e| format!("{}: {e}", parent.display()))?
        .join(name))
}

fn stem_file(index: usize) -> String {
    format!("stem-{}.wav", index + 1)
}

fn write_audio(project: &Path, attachment: &Attachment) -> Result<PathBuf, String> {
    let parent = project.parent().unwrap();
    let mut folder = project.file_name().unwrap().to_os_string();
    folder.push(".audio");
    let directory = PathBuf::from(folder).join(unique_suffix());
    let location = parent.join(&directory);
    fs::create_dir_all(location.parent().unwrap()).map_err(|e| e.to_string())?;
    fs::create_dir(&location).map_err(|e| e.to_string())?;
    let write = |audio: &ClipAudio, name: &str| -> Result<(), String> {
        let path = location.join(name);
        media::write_wav(audio, &path)?;
        File::open(&path)
            .and_then(|file| file.sync_all())
            .map_err(|e| format!("{}: {e}", path.display()))
    };
    let result = (|| {
        write(&attachment.source, "original.wav")?;
        for (i, stem) in attachment.stems.iter().enumerate() {
            write(&stem.audio, &stem_file(i))?;
        }
        Ok(directory)
    })();
    if result.is_err() {
        let _ = fs::remove_dir_all(&location);
    }
    result
}

fn write_document(project: &Path, document: &ProjectDocument) -> Result<(), String> {
    let draft = project.with_file_name(format!(".cadence-save-{}.tmp", unique_suffix()));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&draft)
        .map_err(|e| e.to_string())?;
    let result = (|| {
        serde_json::to_writer_pretty(&mut file, document).map_err(|e| e.to_string())?;
        file.sync_all().map_err(|e| e.to_string())?;
        drop(file);
        fs::rename(&draft, project).map_err(|e| e.to_string())
    })();
    if result.is_err() {
        let _ = fs::remove_file(&draft);
    }
    result
}

pub fn save(
    path: &Path,
    session: Session,
    attachment: Option<&mut Attachment>,
) -> Result<(), String> {
    session.validate()?;
    let project = project_path(path)?;
    let parent = project.parent().unwrap();
    let mut new_audio = None;
    let attached_audio = if let Some(a) = attachment.as_ref() {
        let reused = a.saved.as_ref().filter(|saved| {
            let location = parent.join(&saved.directory);
            saved.project == project
                && location.join("original.wav").is_file()
                && (0..a.stems.len()).all(|i| location.join(stem_file(i)).is_file())
        });
        let directory = if let Some(saved) = reused {
            saved.directory.clone()
        } else {
            let directory = write_audio(&project, a)?;
            new_audio = Some(directory.clone());
            directory
        };
        Some(AudioDocument {
            name: a.name.clone(),
            directory,
            source_mix: a.source_mix,
            stems: a
                .stems
                .iter()
                .map(|stem| StemSettings {
                    name: stem.name.clone(),
                    gain: stem.gain,
                    mute: stem.mute,
                    solo: stem.solo,
                })
                .collect(),
        })
    } else {
        None
    };
    let document = ProjectDocument {
        session,
        attached_audio,
    };
    if let Err(error) = write_document(&project, &document) {
        if let Some(directory) = new_audio {
            let _ = fs::remove_dir_all(parent.join(directory));
        }
        return Err(error);
    }
    if let (Some(a), Some(audio)) = (attachment, document.attached_audio) {
        a.saved = Some(SavedAudio {
            project,
            directory: audio.directory,
        });
    }
    Ok(())
}

pub fn load(path: &Path, rate: u32) -> Result<(Session, Option<Attachment>), String> {
    let project = project_path(path)?;
    let manifest = File::open(&project).map_err(|e| format!("{}: {e}", project.display()))?;
    let document: ProjectDocument =
        serde_json::from_reader(std::io::BufReader::new(manifest)).map_err(|e| e.to_string())?;
    document.session.validate()?;
    let attachment = document
        .attached_audio
        .map(|audio| {
            if audio.directory.components().count() != 2
                || !audio
                    .directory
                    .components()
                    .all(|component| matches!(component, Component::Normal(_)))
                || audio.stems.len() > 6
                || audio
                    .stems
                    .iter()
                    .any(|stem| !(0.0..=1.5).contains(&stem.gain))
            {
                return Err("Invalid saved stem settings or audio folder.".into());
            }
            let location = project.parent().unwrap().join(&audio.directory);
            let read = |name: &str| {
                let path = location.join(name);
                media::decode(&path)
                    .and_then(|clip| clip.resample(rate))
                    .map_err(|e| format!("{}: {e}", path.display()))
            };
            let mut attachment = Attachment::new(audio.name, read("original.wav")?);
            attachment.source_mix = audio.source_mix;
            for (i, settings) in audio.stems.into_iter().enumerate() {
                let clip = read(&stem_file(i))?;
                if clip.frames() != attachment.source.frames() {
                    return Err(format!(
                        "Saved stem {} has the wrong length.",
                        settings.name
                    ));
                }
                attachment.stems.push(Lane {
                    name: settings.name,
                    audio: clip,
                    gain: settings.gain,
                    mute: settings.mute,
                    solo: settings.solo,
                });
            }
            attachment.saved = Some(SavedAudio {
                project,
                directory: audio.directory,
            });
            Ok(attachment)
        })
        .transpose()?;
    Ok((document.session, attachment))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{audio::AudioDevice, media::MediaEvent, ProjectJob, Studio};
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

    #[test]
    fn saving_mix_changes_reuses_audio_and_restores_from_a_moved_project() {
        let scratch = TestFolder::new();
        let old = scratch.0.join("before");
        fs::create_dir(&old).unwrap();
        let path = old.join("song.cadence.json");
        let session = Session::default();
        let mut attachment = test_audio();
        save(&path, session.clone(), Some(&mut attachment)).unwrap();
        let saved_directory = attachment.saved.as_ref().unwrap().directory.clone();
        attachment.source_mix = true;
        attachment.stems[1].gain = 1.125;
        save(&path, session.clone(), Some(&mut attachment)).unwrap();
        assert_eq!(
            attachment.saved.as_ref().unwrap().directory,
            saved_directory
        );
        assert_eq!(
            fs::read_dir(old.join("song.cadence.json.audio"))
                .unwrap()
                .count(),
            1
        );

        let moved = scratch.0.join("after");
        fs::rename(&old, &moved).unwrap();
        let (restored_session, audio) = load(&moved.join("song.cadence.json"), 8000).unwrap();
        let restored = audio.unwrap();
        assert_eq!(restored_session, session);
        assert_eq!(restored.name, attachment.name);
        assert!(restored.source_mix);
        assert_eq!(restored.source.samples, attachment.source.samples);
        assert_eq!(restored.stems.len(), 6);
        for (current, saved) in attachment.stems.iter().zip(restored.stems) {
            assert_eq!(current.name, saved.name);
            assert_eq!(current.audio.samples, saved.audio.samples);
            assert_eq!(current.gain, saved.gain);
            assert_eq!(current.mute, saved.mute);
            assert_eq!(current.solo, saved.solo);
        }
    }

    #[test]
    fn project_actions_wait_for_stems_and_restore_the_arrangement_mix() {
        let scratch = TestFolder::new();
        let path = scratch.0.join("song.cadence.json");
        let mut writer = Studio::with_device(AudioDevice::simulated());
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
        tx.send(MediaEvent::Separated(audio.stems)).unwrap();
        writer.poll_media();
        wait_for_file_operation(&mut writer);
        assert!(writer.status.contains("6 stems saved"));

        let mut reader = Studio::with_device(AudioDevice::simulated());
        reader.open_project(path.clone());
        wait_for_file_operation(&mut reader);
        assert_eq!(reader.s, writer.s);
        assert_eq!(reader.media_status, "6 saved stems restored");
        let playback = reader.device.state.lock().unwrap();
        assert_eq!(playback.lanes.len(), 6);
        assert!(playback.lanes[0].mute);
        assert_eq!(playback.lanes[1].gain, 0.375);
        assert!(playback.lanes[2].solo);
        drop(playback);

        let directory = &reader
            .attachment
            .as_ref()
            .unwrap()
            .saved
            .as_ref()
            .unwrap()
            .directory;
        fs::remove_file(scratch.0.join(directory).join(stem_file(2))).unwrap();
        reader.open_project(path);
        wait_for_file_operation(&mut reader);
        assert!(reader.status.contains("stem-3.wav"));
        assert_eq!(reader.device.state.lock().unwrap().lanes.len(), 6);
    }
}
