//! Local Producer controls. Never serialize Attachment or the chat transcript.
use super::{ai::Action, Attachment, Studio};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Control {
    Choose {},
    Status {},
    Play {},
    Pause {},
    Seek { seconds: f64 },
    Original {},
    Separated {},
    All {},
    Instrumental {},
    Mute { stem: String },
    Unmute { stem: String },
    Solo { stem: String },
    Unsolo { stem: String },
}

impl Attachment {
    pub fn mix(&self) -> &'static str {
        if self.source_mix {
            "Original"
        } else {
            "Separated"
        }
    }
}

const GUIDE:&str="Use + Attach audio to choose an MP3 or WAV locally. Cadence can play the original and separate stems on this device. I can't browse folders or hear audio.";

fn shortcut(prompt: &str, attached: bool) -> Option<Control> {
    use Control::*;
    let lower = prompt
        .trim()
        .trim_end_matches(['.', '!', '?'])
        .to_lowercase();
    let text = lower
        .strip_prefix("please ")
        .or_else(|| lower.strip_prefix("can you "))
        .unwrap_or(&lower);
    Some(match text {
        "attach audio" | "open audio" | "choose audio" | "attach mp3" | "open file" => Choose {},
        "stem status"
        | "separation status"
        | "are the stems ready"
        | "audio status"
        | "what's playing" => Status {},
        "play audio"
        | "play it"
        | "play the mp3"
        | "play my mp3"
        | "play the audio"
        | "play this"
        | "play the attached file"
        | "play the attached mp3"
        | "play the attachment"
        | "play attached audio"
        | "resume audio" => Play {},
        "play" | "resume" if attached => Play {},
        "pause" | "stop" if attached => Pause {},
        "pause audio" | "pause it" | "stop audio" => Pause {},
        "original mix" | "switch to original" | "switch to the original mix" => Original {},
        "separated mix" | "switch to stems" | "switch to the separated mix" => Separated {},
        "all stems" | "reset stems" => All {},
        "instrumental" | "instrumental mix" | "just instrumental" | "without vocals"
        | "remove vocals" | "pause the vocals" => Instrumental {},
        "vocals back" => Unmute {
            stem: "vocals".into(),
        },
        _ => {
            if let Some(t) = text
                .strip_prefix("seek to ")
                .or_else(|| text.strip_prefix("seek "))
            {
                let t = t.trim_end_matches(" seconds").trim_end_matches('s');
                let seconds = if let Some((m, s)) = t.split_once(':') {
                    let s = s.parse::<f64>().ok()?;
                    if !(0.0..60.0).contains(&s) {
                        return None;
                    }
                    m.parse::<u32>().ok()? as f64 * 60. + s
                } else {
                    t.parse().ok()?
                };
                return Some(Seek { seconds });
            }
            let (verb, target) = text.split_once(' ')?;
            let stem = match target.trim_start_matches("the ").trim_end_matches(" stem") {
                "vocal" | "vocals" => "vocals",
                "drum" | "drums" if attached || target.ends_with(" stem") => "drums",
                n @ ("bass" | "piano" | "guitar" | "other")
                    if attached || target.ends_with(" stem") =>
                {
                    n
                }
                _ => return None,
            }
            .to_string();
            match verb {
                "mute" => Mute { stem },
                "solo" | "isolate" => Solo { stem },
                "unmute" => Unmute { stem },
                "unsolo" => Unsolo { stem },
                _ => return None,
            }
        }
    })
}

impl Studio {
    fn separation(&self) -> &'static str {
        match &self.attachment {
            Some(a) if !a.stems.is_empty() => "ready",
            Some(_) if self.media_job.is_some() => "separating",
            Some(_) => "unavailable",
            None if self.media_job.is_some() => "decoding",
            None => "no attachment",
        }
    }
    pub fn audio_snapshot(&self) -> Value {
        let mut data = json!({"separation":self.separation(),"id":self.audio_id,"playback_available":self.device.available});
        if let Some(a) = &self.attachment {
            data["mix"] = json!(a.mix());
            data["duration_seconds"] = json!(a.source.seconds());
            data["stems"] = json!(a
                .stems
                .iter()
                .map(|l| json!({"name":l.name,"mute":l.mute,"solo":l.solo,"gain":l.gain}))
                .collect::<Vec<_>>());
            if let Ok(p) = self.device.state.lock() {
                data["playing"] = json!(!p.lanes.is_empty() && p.playing);
                data["position_seconds"] = json!(if p.lanes.is_empty() {
                    0.
                } else {
                    p.cursor as f64 / a.source.rate as f64
                });
            }
        }
        data
    }

    pub fn media_intent(&mut self, prompt: &str) -> bool {
        let text = prompt.to_lowercase();
        let attached = self.attachment.is_some();
        if text.contains("can you hear") || text.contains("can you listen to") {
            self.chat.push(("Cadence".into(),if attached {"I can control local playback and read Stem Lab status, but I can't hear audio. Try “play it” or “separation status”.".into()}else{GUIDE.into()}));
            return true;
        }
        let action = match text
            .trim()
            .trim_end_matches(['.', '!', '?'])
            .trim_start_matches("please ")
            .trim_start_matches("can you ")
        {
            "play original"
            | "play the original"
            | "play original mix"
            | "play the original mix" => Some(Control::Original {}),
            "play stems" | "play separated mix" | "play the separated mix" => {
                Some(Control::Separated {})
            }
            _ => None,
        };
        let start = action.is_some();
        if let Some(cmd) = action.or_else(|| shortcut(prompt, attached)) {
            self.run_control(self.audio_id, cmd);
            if start && attached && (text.contains("original") || self.separation() == "ready") {
                self.run_control(self.audio_id, Control::Play {});
            }
            return true;
        }
        if text.contains('\\')
            || text.split_whitespace().any(|word| {
                word.contains('/') && !word.split('/').all(|part| part.parse::<u32>().is_ok())
            })
            || text.contains(".mp3")
            || text.contains(".wav")
            || (!attached
                && [
                    "downloads",
                    "mp3",
                    "wav file",
                    "attach audio",
                    "audio file",
                    "separate stems",
                    "stem lab",
                ]
                .iter()
                .any(|s| text.contains(s)))
        {
            self.chat.push(("Cadence".into(), GUIDE.into()));
            return true;
        }
        false
    }

    pub fn run_control(&mut self, id: u64, cmd: Control) {
        let reply = self.control(id, cmd).unwrap_or_else(|e| e);
        self.status = reply.clone();
        self.chat.push(("Stem Lab".into(), reply));
    }

    fn control(&mut self, id: u64, cmd: Control) -> Result<String, String> {
        use Control::*;
        if id != self.audio_id {
            return Err("Attachment changed. Ask again.".into());
        }
        if matches!(cmd, Choose {}) {
            if self.media_job.is_some() {
                return Err(
                    "Wait for separation or cancel it before attaching another file.".into(),
                );
            }
            self.choose_media();
            return Ok("Only files you select with + Attach audio are loaded.".into());
        }
        let phase = self.separation();
        let Some(a) = &mut self.attachment else {
            return Err(if phase == "decoding" {
                "Decoding local audio…".into()
            } else {
                GUIDE.into()
            });
        };
        match cmd {
            Status {} => {
                return Ok(format!(
                    "{} mix selected · separation {phase} · {} stems",
                    a.mix(),
                    a.stems.len()
                ))
            }
            Play {} => {
                if !self.device.available {
                    return Err(self.device.error.clone());
                }
                let mix = a.mix();
                self.media_view = true;
                self.play_media();
                return Ok(format!("Playing {mix} mix."));
            }
            Pause {} => {
                let mut p = self.device.state.lock().map_err(|_| "Player unavailable")?;
                if p.lanes.is_empty() {
                    return Ok("Attachment is already paused.".into());
                }
                p.playing = false;
                return Ok("Audio paused.".into());
            }
            Seek { seconds } => {
                if !seconds.is_finite()
                    || seconds < 0.
                    || seconds >= a.source.frames() as f64 / a.source.rate as f64
                {
                    return Err("Seek within the attachment duration.".into());
                }
                let mut p = self.device.state.lock().map_err(|_| "Player unavailable")?;
                self.render_job = None;
                self.rendered = None;
                if p.lanes.is_empty() {
                    p.playing = false;
                    p.samples.clear();
                    p.lanes = a.lanes();
                }
                p.cursor = (seconds * a.source.rate as f64) as usize;
                self.media_view = true;
                return Ok(format!("{} mix at {seconds:.2} s.", a.mix()));
            }
            Original {} => a.source_mix = true,
            _ if a.stems.is_empty() => {
                return Err(format!("Separation {phase}. The original is available."))
            }
            _ => {
                let target = match &cmd {
                    Mute { stem } | Unmute { stem } | Solo { stem } | Unsolo { stem } => {
                        Some(stem.as_str())
                    }
                    Instrumental {} => Some("vocals"),
                    _ => None,
                };
                if target.is_some_and(|n| !a.stems.iter().any(|l| l.name == n)) {
                    return Err("Stem unavailable.".into());
                }
                a.source_mix = false;
                for lane in &mut a.stems {
                    let selected = target == Some(&lane.name);
                    match cmd {
                        All {} | Instrumental {} => {
                            lane.mute = selected;
                            lane.solo = false;
                        }
                        Solo { .. } => {
                            lane.solo = selected;
                            if selected {
                                lane.mute = false;
                            }
                        }
                        Unsolo { .. } if selected => lane.solo = false,
                        Mute { .. } | Unmute { .. } => {
                            lane.solo = false;
                            if selected {
                                lane.mute = matches!(cmd, Mute { .. });
                            }
                        }
                        _ => {}
                    }
                }
            }
        }
        let result = format!(
            "{} mix selected · {}",
            a.mix(),
            a.stems
                .iter()
                .filter(|l| !a.source_mix && (l.mute || l.solo))
                .map(|l| format!("{} {}", l.name, if l.mute { "muted" } else { "solo" }))
                .collect::<Vec<_>>()
                .join(", ")
        );
        self.media_view = true;
        self.sync_media();
        Ok(result.trim_end_matches(" · ").into())
    }

    pub fn receive_plan(&mut self, base: super::Session, plan: super::Plan) {
        self.pending = None;
        if matches!(plan.actions.as_slice(),[Action::Audio{id,..}] if *id!=self.audio_id) {
            self.status = "Attachment changed. Ask again.".into();
            self.chat.push(("Stem Lab".into(), self.status.clone()));
            return;
        }
        self.chat.push(("Cadence".into(), plan.reply.clone()));
        if plan.actions.is_empty() {
            self.status = "Reply received".into();
            return;
        }
        self.status = if matches!(plan.actions.as_slice(), [Action::Audio { .. }]) {
            "Review local audio control".into()
        } else {
            format!("{} proposed edits · review and apply", plan.actions.len())
        };
        self.pending = Some((base, plan));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        ai,
        audio::AudioDevice,
        media::{ClipAudio, Lane, MediaEvent},
    };
    fn ask(s: &mut Studio, msg: &str) {
        s.draft = msg.into();
        s.ask();
        assert!(s.ai_job.is_none());
    }
    fn clip(v: f32) -> ClipAudio {
        ClipAudio::new(vec![v; 16000], 8000).unwrap()
    }
    fn attached() -> Studio {
        let mut s = Studio::with_device(AudioDevice::simulated());
        s.audio_id = 7;
        let (tx, rx) = std::sync::mpsc::channel();
        s.media_job = Some(rx);
        tx.send(MediaEvent::Decoded {
            path: "/private-path-sentinel/private-basename-sentinel.mp3".into(),
            source: clip(0.8),
        })
        .unwrap();
        s.poll_media();
        ask(&mut s, "Can you play the attached MP3?");
        ask(&mut s, "seek to 0.5 seconds");
        ask(&mut s, "solo vocals");
        assert!(s.status.contains("separating"));
        tx.send(MediaEvent::Separated(vec![
            Lane::new("vocals", clip(0.25)),
            Lane::new("drums", clip(0.125)),
        ]))
        .unwrap();
        s.poll_media();
        s
    }

    #[test]
    fn chat_preserves_playhead_and_controls_actual_output() {
        let mut s = attached();
        {
            let mut p = s.device.state.lock().unwrap();
            assert_eq!(p.cursor, 4000);
            assert_eq!(p.next(), [0.8; 2]);
        }
        ask(&mut s, "mute the vocals");
        {
            let mut p = s.device.state.lock().unwrap();
            assert_eq!(p.cursor, 4001);
            assert_eq!(p.next(), [0.125; 2]);
        }
        ask(&mut s, "solo vocals");
        assert_eq!(s.device.state.lock().unwrap().next(), [0.25; 2]);
        ask(&mut s, "play original");
        assert_eq!(s.device.state.lock().unwrap().next(), [0.8; 2]);
        ask(&mut s, "pause");
        ask(&mut s, "seek to 10");
        let p = s.device.state.lock().unwrap();
        assert!(!p.playing);
        assert_eq!(p.cursor, 4004);
    }

    #[test]
    fn downloads_guidance_and_empty_reply_never_offer_apply() {
        let mut s = Studio::with_device(AudioDevice::simulated());
        ask(&mut s, "Can you play an MP3 from my Downloads folder?");
        assert!(s.chat.last().unwrap().1.contains("+ Attach audio"));
        s.receive_plan(
            s.s.clone(),
            ai::Plan {
                reply: "OK".into(),
                actions: vec![],
            },
        );
        assert!(s.pending.is_none());
        assert!(serde_json::from_value::<Action>(
            json!({"op":"audio","id":0,"command":{"kind":"choose","path":"/tmp/file"}})
        )
        .is_err());
    }

    #[test]
    fn chat_mock_receives_only_metadata_and_requires_current_attachment() {
        let mut s = attached();
        let (mut cfg, job) = ai::mock_chat(true);
        cfg.key = "test-secret".into();
        s.provider = cfg;
        s.draft = "Could we listen to just the percussion?".into();
        s.ask();
        let result = s
            .ai_job
            .take()
            .unwrap()
            .recv_timeout(std::time::Duration::from_secs(5))
            .unwrap()
            .unwrap();
        job.join().unwrap();
        s.receive_plan(result.0, result.1);
        assert!(s.attachment.as_ref().unwrap().source_mix);
        let (_, plan) = s.pending.take().unwrap();
        let [Action::Audio { id, command }] = plan.actions.as_slice() else {
            panic!()
        };
        s.run_control(*id, command.clone());
        assert_eq!(s.device.state.lock().unwrap().next(), [0.125; 2]);
        s.audio_id += 1;
        assert!(s.control(*id, command.clone()).is_err());
        assert!(s
            .control(
                s.audio_id,
                Control::Mute {
                    stem: "guitar".into()
                }
            )
            .is_err());
    }
}
