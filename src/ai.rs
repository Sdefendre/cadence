use crate::session::{History, Instrument, Pattern, Session, Step, STEPS};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::time::Duration;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Provider {
    Studio,
    Qwen,
    OpenRouter,
    OpenAI,
    Grok,
}
impl Provider {
    pub const ALL: [Self; 5] = [
        Self::Studio,
        Self::Qwen,
        Self::OpenRouter,
        Self::OpenAI,
        Self::Grok,
    ];
    pub fn label(self) -> &'static str {
        match self {
            Self::Studio => "Studio • offline",
            Self::Qwen => "Qwen • on device",
            Self::OpenRouter => "OpenRouter • API",
            Self::OpenAI => "OpenAI • API / plan credits",
            Self::Grok => "Grok • xAI API",
        }
    }
    pub fn model(self) -> &'static str {
        match self {
            Self::Studio => "Cadence Studio",
            Self::Qwen => "Qwen3.5-9B-Abliterated-Q6_K",
            Self::OpenRouter => "deepseek/deepseek-v4.1-flash-1214",
            Self::OpenAI => "gpt-5-mini",
            Self::Grok => "grok-4.7",
        }
    }
    pub fn endpoint(self) -> &'static str {
        match self {
            Self::Studio => "",
            Self::Qwen => "http://127.0.0.1:8080/v1",
            Self::OpenRouter => "https://openrouter.ai/api/v1",
            Self::OpenAI => "https://api.openai.com/v1",
            Self::Grok => "https://api.x.ai/v1",
        }
    }
    pub fn keychain_account(self) -> Option<&'static str> {
        match self {
            Self::OpenRouter => Some("openrouter"),
            Self::OpenAI => Some("openai"),
            Self::Grok => Some("xai"),
            _ => None,
        }
    }
    pub fn key_env(self) -> &'static str {
        match self {
            Self::OpenRouter => "OPENROUTER_API_KEY",
            Self::OpenAI => "OPENAI_API_KEY",
            Self::Grok => "XAI_API_KEY",
            _ => "",
        }
    }
}
#[derive(Clone)]
pub struct ProviderSettings {
    pub provider: Provider,
    pub model: String,
    pub key: String,
    pub endpoint: String,
}
impl ProviderSettings {
    pub fn new(p: Provider) -> Self {
        let mut key = if p.key_env().is_empty() {
            String::new()
        } else {
            std::env::var(p.key_env()).unwrap_or_default()
        };
        #[cfg(target_os = "macos")]
        if key.is_empty() {
            if let Some(account) = p.keychain_account() {
                if let Ok(bytes) = security_framework::passwords::get_generic_password(
                    "com.defendresolutions.cadence.studio",
                    account,
                ) {
                    key = String::from_utf8(bytes).unwrap_or_default()
                }
            }
        }
        Self {
            provider: p,
            model: p.model().into(),
            key,
            endpoint: p.endpoint().into(),
        }
    }
    #[cfg(target_os = "macos")]
    pub fn save_keychain(&self) -> Result<(), String> {
        let account = self
            .provider
            .keychain_account()
            .ok_or("Local models do not need credentials")?;
        if self.key.trim().is_empty() {
            return Err("Enter the API key first".into());
        }
        security_framework::passwords::set_generic_password(
            "com.defendresolutions.cadence.studio",
            account,
            self.key.trim().as_bytes(),
        )
        .map_err(|e| e.to_string())
    }
    fn validate(&self) -> Result<(), String> {
        if self.model.trim().is_empty() {
            return Err("Choose a model first".into());
        }
        if self.provider == Provider::Qwen {
            if !(self.endpoint.starts_with("http://127.0.0.1:")
                || self.endpoint.starts_with("http://localhost:"))
                || self.endpoint.contains('@')
            {
                return Err("Qwen endpoint must be loopback HTTP".into());
            }
        } else if self.provider != Provider::Studio
            && (self.endpoint != self.provider.endpoint() || self.key.trim().is_empty())
        {
            return Err(format!(
                "Set {} in provider settings; a chat subscription alone is not an API key.",
                self.provider.key_env()
            ));
        }
        Ok(())
    }
}
#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum Action {
    Audio {
        id: u64,
        command: crate::producer::Control,
    },
    SetTitle {
        title: String,
    },
    SetTempo {
        bpm: f32,
    },
    SetLength {
        bars: usize,
    },
    SetKey {
        root: u8,
        minor: bool,
    },
    SetSwing {
        swing: f32,
    },
    SetMaster {
        gain: f32,
    },
    Transport {
        #[serde(default)]
        play: Option<bool>,
        #[serde(default)]
        looping: Option<bool>,
        #[serde(default)]
        bar: Option<usize>,
    },
    AddTrack {
        instrument: Instrument,
        name: String,
        #[serde(default)]
        pattern: Option<String>,
        #[serde(default)]
        fill: bool,
    },
    RemoveTrack {
        track: u64,
    },
    RenameTrack {
        track: u64,
        name: String,
    },
    SetMixer {
        track: u64,
        #[serde(default)]
        gain: Option<f32>,
        #[serde(default)]
        pan: Option<f32>,
        #[serde(default)]
        mute: Option<bool>,
        #[serde(default)]
        solo: Option<bool>,
        #[serde(default)]
        octave: Option<i8>,
    },
    SetClip {
        track: u64,
        bar: usize,
        pattern: String,
    },
    ClearClip {
        track: u64,
        bar: usize,
    },
    CopyClip {
        track: u64,
        from: usize,
        to: usize,
    },
    SetStep {
        track: u64,
        bar: usize,
        step: usize,
        note: Option<u8>,
        velocity: f32,
    },
}
#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Plan {
    pub reply: String,
    pub actions: Vec<Action>,
}
pub fn apply_plan(original: &Session, plan: &Plan) -> Result<Session, String> {
    if plan.actions.len() > 256 || plan.reply.len() > 5000 {
        return Err("AI plan too large".into());
    }
    let mut s = original.clone();
    fn idx(bar: usize, bars: usize) -> Result<usize, String> {
        if (1..=bars).contains(&bar) {
            Ok(bar - 1)
        } else {
            Err(format!("Bar {bar} out of range"))
        }
    }
    for op in &plan.actions {
        match op {
            Action::Audio { .. } => {
                return Err("Audio controls must be reviewed separately.".into())
            }
            Action::SetTitle { title } => s.title = title.clone(),
            Action::SetTempo { bpm } => s.bpm = *bpm,
            Action::SetLength { bars } => {
                if !(2..=crate::session::MAX_BARS).contains(bars) {
                    return Err("Length out of range".into());
                }
                s.resize(*bars)
            }
            Action::SetKey { root, minor } => {
                s.root = *root;
                s.minor = *minor
            }
            Action::SetSwing { swing } => s.swing = *swing,
            Action::SetMaster { gain } => s.master = *gain,
            Action::Transport { bar, .. } => {
                if let Some(b) = bar {
                    idx(*b, s.bars)?;
                }
            }
            Action::AddTrack {
                instrument,
                name,
                pattern,
                fill,
            } => {
                if *instrument == Instrument::Audio {
                    return Err("Import audio locally, not through the AI".into());
                }
                let id = s.add(*instrument)?;
                let t = s.track_mut(id)?;
                t.name = name.clone();
                if let Some(p) = pattern {
                    let p = Pattern::from_text(p, 0.78)?;
                    if *fill {
                        t.clips.fill(Some(p))
                    } else {
                        t.clips[0] = Some(p)
                    }
                }
            }
            Action::RemoveTrack { track } => {
                s.track(*track).ok_or("Unknown track")?;
                s.tracks.retain(|t| t.id != *track)
            }
            Action::RenameTrack { track, name } => s.track_mut(*track)?.name = name.clone(),
            Action::SetMixer {
                track,
                gain,
                pan,
                mute,
                solo,
                octave,
            } => {
                let t = s.track_mut(*track)?;
                if let Some(v) = gain {
                    t.gain = *v
                }
                if let Some(v) = pan {
                    t.pan = *v
                }
                if let Some(v) = mute {
                    t.mute = *v
                }
                if let Some(v) = solo {
                    t.solo = *v
                }
                if let Some(v) = octave {
                    t.octave = *v
                }
            }
            Action::SetClip {
                track,
                bar,
                pattern,
            } => {
                let b = idx(*bar, s.bars)?;
                let t = s.track_mut(*track)?;
                if t.instrument == Instrument::Audio {
                    return Err(
                        "Audio clips can be copied or cleared but not synthesized from text".into(),
                    );
                }
                t.clips[b] = Some(Pattern::from_text(pattern, 0.78)?)
            }
            Action::ClearClip { track, bar } => {
                let b = idx(*bar, s.bars)?;
                s.track_mut(*track)?.clips[b] = None
            }
            Action::CopyClip { track, from, to } => {
                let a = idx(*from, s.bars)?;
                let b = idx(*to, s.bars)?;
                let t = s.track_mut(*track)?;
                t.clips[b] = t.clips[a].clone()
            }
            Action::SetStep {
                track,
                bar,
                step,
                note,
                velocity,
            } => {
                let b = idx(*bar, s.bars)?;
                if !(1..=STEPS).contains(step) {
                    return Err("Step out of range".into());
                }
                let t = s.track_mut(*track)?;
                if t.instrument == Instrument::Audio {
                    return Err("Audio clips do not have synth steps".into());
                }
                t.clips[b].get_or_insert_with(Pattern::default).steps[*step - 1] = Step {
                    note: *note,
                    velocity: *velocity,
                }
            }
        }
    }
    s.validate()?;
    Ok(s)
}
pub fn commit_plan(
    session: &mut Session,
    history: &mut History,
    plan: &Plan,
) -> Result<(), String> {
    let next = apply_plan(session, plan)?;
    history.record(session);
    *session = next;
    Ok(())
}
pub fn studio(s: &Session, prompt: &str) -> Plan {
    let p = prompt.to_lowercase();
    let mut actions = vec![];
    let (bpm, title, patterns) = if p.contains("lofi") || p.contains("lo-fi") || p.contains("chill")
    {
        (
            86.0,
            "Late Studio",
            [
                "x.....x...x.....",
                "x.x.x.x.x.x.x.x.",
                "....x.......x...",
                "1.....5.....4...",
                "1..3..5..3..1..5",
            ],
        )
    } else if p.contains("techno") || p.contains("house") {
        (
            132.0,
            "Midnight Circuit",
            [
                "x...x...x...x.x.",
                "..x...x...x...x.",
                "....x.......x...",
                "1.1.1.1.5.5.3.1.",
                "........5...8...",
            ],
        )
    } else if p.contains("ambient") {
        (
            76.0,
            "Soft Horizon",
            [
                "x.......x.......",
                "................",
                "................",
                "1.......5.......",
                "1...5...8...5...",
            ],
        )
    } else {
        (
            118.0,
            "Fresh Sketch",
            [
                "x...x...x...x...",
                "x.x.x.x.x.x.x.x.",
                "....x.......x...",
                "1..1..5..1..3..1",
                "..5...8...5...3.",
            ],
        )
    };
    if p.contains("faster") {
        actions.push(Action::SetTempo {
            bpm: (s.bpm + 8.).min(200.),
        })
    } else if p.contains("slower") {
        actions.push(Action::SetTempo {
            bpm: (s.bpm - 8.).max(60.),
        })
    } else {
        actions.push(Action::SetTempo { bpm });
        actions.push(Action::SetTitle {
            title: title.into(),
        });
        for (instrument, pat) in [
            Instrument::Kick,
            Instrument::Hat,
            Instrument::Clap,
            Instrument::Bass,
            Instrument::Pluck,
        ]
        .into_iter()
        .zip(patterns)
        {
            if let Some(t) = s.tracks.iter().find(|t| t.instrument == instrument) {
                for bar in 1..=s.bars {
                    actions.push(Action::SetClip {
                        track: t.id,
                        bar,
                        pattern: pat.into(),
                    });
                }
            } else {
                actions.push(Action::AddTrack {
                    instrument,
                    name: instrument.name().into(),
                    pattern: Some(pat.into()),
                    fill: true,
                })
            }
        }
    }

    Plan {
        reply:
            "Studio prepared an original synth pattern. Review the changes, then apply and play."
                .into(),
        actions,
    }
}
const SYSTEM: &str = r#"You are Cadence, a music production collaborator. Compose original music or edit the user's provided session. Do not recreate copyrighted tracks from a title or reference; use original patterns or edit only the supplied material. Use edit_session to return a short reply and reversible actions. Avoid claiming an audible improvement without listening. Patterns exactly 16 steps: x for percussion, 1–9 scale degrees for synth notes, . for rest. Bars and steps are 1-based, IDs are exact IDs from session snapshot. For new tracks use add_track with pattern and fill:true to fill all bars. Allowed actions:
set_title {title}; set_tempo {bpm:60..200}; set_length {bars:2..32}; set_key {root:0..11,minor:bool}; set_swing {swing:0.5..0.72}; set_master {gain:0..1}; transport {play?:bool,looping?:bool,bar?:1..bars};
add_track {instrument:kick|hat|open_hat|clap|rim|bass|pluck|chip,name,pattern?,fill?}; remove_track {track}; rename_track {track,name}; set_mixer {track,gain?,pan?,mute?,solo?,octave?}; set_clip {track,bar,pattern}; clear_clip {track,bar}; copy_clip {track,from,to}; set_step {track,bar,step,note:null or 1..9,velocity:0..1}.
Cadence has local Stem Lab playback and automatic separation. You cannot hear audio, access files or run shell commands. Never fetch audio or accept paths. For a local file, guide the user to + Attach audio or propose the native chooser. For questions report the supplied local status. For attachment control propose ONE standalone action {"op":"audio","id":0,"command":{"kind":"play"}} using the exact current local id even for choose. Kinds: choose, status, play, pause, seek (include seconds), original, separated, all, instrumental, mute, unmute, solo, unsolo (last four include stem from available stems). Stem controls switch to separated mix. Original remains selected after separation. Use transport only for arrangement. Explain proposals as pending Apply. Do not claim playback or selection has already occurred. Do not use copyrighted music, private data or external samples. Reply via edit_session; if tools unsupported return JSON object {"reply":"short reply","actions":[...]} only."#;
fn tool() -> Value {
    json!({"type":"function","function":{"name":"edit_session","description":"Propose a transactional batch of reversible DAW edits","parameters":{"type":"object","properties":{"reply":{"type":"string"},"actions":{"type":"array","items":{"type":"object","required":["op"],"properties":{"op":{"type":"string","enum":["set_title","set_tempo","set_length","set_key","set_swing","set_master","transport","add_track","remove_track","rename_track","set_mixer","set_clip","clear_clip","copy_clip","set_step","audio"]},"id":{"type":"integer"},"command":{"type":"object","required":["kind"],"properties":{"kind":{"type":"string","enum":["choose","status","play","pause","seek","original","separated","all","instrumental","mute","unmute","solo","unsolo"]},"seconds":{"type":"number"},"stem":{"type":"string"}}}}}}},"required":["reply","actions"]}}})
}
fn parse_responses(resp: Value) -> Result<Plan, String> {
    let output = resp["output"].as_array().ok_or("No response output")?;
    let calls: Vec<_> = output
        .iter()
        .filter(|x| x["type"] == "function_call")
        .collect();
    if calls.len() == 1 && calls[0]["name"] == "edit_session" {
        return serde_json::from_str(
            calls[0]["arguments"]
                .as_str()
                .ok_or("Missing function arguments")?,
        )
        .map_err(|e| e.to_string());
    }
    if !calls.is_empty() {
        return Err("Unexpected function calls; no edits applied".into());
    }
    let content = output
        .iter()
        .flat_map(|x| x["content"].as_array().into_iter().flatten())
        .find_map(|c| c["text"].as_str())
        .ok_or("No structured edits returned")?;
    parse_response(json!({"choices":[{"message":{"content":content}}]}))
}
fn parse_response(resp: Value) -> Result<Plan, String> {
    let m = &resp["choices"][0]["message"];
    if let Some(calls) = m["tool_calls"].as_array() {
        if calls.len() != 1 || calls[0]["function"]["name"] != "edit_session" {
            return Err("Expected one edit_session tool call".into());
        }
        let arg = calls[0]["function"]["arguments"]
            .as_str()
            .ok_or("Tool arguments missing")?;
        return serde_json::from_str(arg).map_err(|e| format!("Invalid tool arguments: {e}"));
    }
    let raw = m["content"]
        .as_str()
        .ok_or("Model returned no content")?
        .trim();
    let raw = raw
        .strip_prefix("```json")
        .or_else(|| raw.strip_prefix("```"))
        .unwrap_or(raw);
    let raw = raw.strip_suffix("```").unwrap_or(raw).trim();
    serde_json::from_str(raw).map_err(|e| format!("Expected structured session edits: {e}"))
}
pub fn ask(
    cfg: &ProviderSettings,
    s: &Session,
    prompt: &str,
    audio: Value,
) -> Result<Plan, String> {
    cfg.validate()?;
    if cfg.provider == Provider::Studio {
        return Ok(studio(s, prompt));
    }
    let use_responses = matches!(cfg.provider, Provider::OpenAI | Provider::Grok);
    let session = s.snapshot();
    if !cfg.key.is_empty()
        && (prompt.contains(cfg.key.trim()) || session.to_string().contains(cfg.key.trim()))
    {
        return Err("Remove credentials from the request or session before sending.".into());
    }
    let payload = json!({"model":cfg.model,"messages":[{"role":"system","content":SYSTEM},{"role":"user","content":format!("Session: {}\nLocal audio: {}\nRequest: {}",session,audio,prompt)}],"tools":[tool()],"tool_choice":"auto","stream":false});
    let agent = ureq::AgentBuilder::new()
        .redirects(0)
        .timeout_connect(Duration::from_secs(8))
        .timeout_read(Duration::from_secs(120))
        .timeout_write(Duration::from_secs(20))
        .build();
    let url = format!(
        "{}/{}",
        cfg.endpoint.trim_end_matches('/'),
        if use_responses {
            "responses"
        } else {
            "chat/completions"
        }
    );
    let payload = if use_responses {
        let mut f = tool()["function"].clone();
        f.as_object_mut()
            .unwrap()
            .insert("type".into(), json!("function"));
        json!({"model":cfg.model,"input":payload["messages"],"tools":[f],"tool_choice":"auto","stream":false,"store":false})
    } else {
        payload
    };
    let send = |body: Value| {
        let mut r = agent.post(&url).set("Content-Type", "application/json");
        if cfg.provider != Provider::Qwen {
            r = r.set("Authorization", &format!("Bearer {}", cfg.key.trim()))
        }
        r.send_json(body)
    };
    let resp = match send(payload.clone()) {
        Ok(r) => r,
        Err(ureq::Error::Status(code, _))
            if cfg.provider == Provider::Qwen && (code == 400 || code == 422) =>
        {
            let mut fallback = payload;
            fallback.as_object_mut().unwrap().remove("tools");
            fallback.as_object_mut().unwrap().remove("tool_choice");
            send(fallback).map_err(|e| format!("Local model request failed: {e}"))?
        }
        Err(ureq::Error::Status(code, _)) => {
            return Err(format!(
                "{} returned HTTP {code}; no edits applied.",
                cfg.provider.label()
            ))
        }
        Err(e) => return Err(format!("{} connection failed: {e}", cfg.provider.label())),
    };
    let response: Value = resp.into_json().map_err(|e| e.to_string())?;
    let plan = if use_responses {
        parse_responses(response)?
    } else {
        parse_response(response)?
    };
    if let [Action::Audio { id, command }] = plan.actions.as_slice() {
        use crate::producer::Control::*;
        if audio["id"].as_u64() != Some(*id) || plan.reply.len() > 5000 {
            return Err("Invalid local audio proposal".into());
        }
        match command {
            Choose {} | Status {} => {}
            _ if audio["mix"].is_null() => return Err("Use + Attach audio first.".into()),
            Seek { seconds }
                if !seconds.is_finite()
                    || *seconds < 0.
                    || *seconds >= audio["duration_seconds"].as_f64().unwrap_or_default() =>
            {
                return Err("Seek outside attachment".into())
            }
            Mute { stem } | Solo { stem } | Unmute { stem } | Unsolo { stem }
                if !audio["stems"]
                    .as_array()
                    .is_some_and(|v| v.iter().any(|l| l["name"] == *stem)) =>
            {
                return Err("Stem unavailable".into())
            }
            Instrumental {} | All {} | Separated {} if audio["separation"] != "ready" => {
                return Err("Separated mix unavailable".into())
            }
            _ => {}
        }
    } else {
        apply_plan(s, &plan)?;
    }
    Ok(plan)
}

#[cfg(test)]
pub fn mock_chat(audio: bool) -> (ProviderSettings, std::thread::JoinHandle<()>) {
    use std::io::{Read, Write};
    let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = server.local_addr().unwrap().port();
    let job = std::thread::spawn(move || {
        let (mut conn, _) = server.accept().unwrap();
        let mut data = Vec::new();
        let mut buf = [0u8; 4096];
        loop {
            let n = conn.read(&mut buf).unwrap();
            data.extend_from_slice(&buf[..n]);
            let text = String::from_utf8_lossy(&data);
            if let Some(pos) = text.find("\r\n\r\n") {
                let len = text[..pos]
                    .lines()
                    .find_map(|l| {
                        l.to_ascii_lowercase()
                            .strip_prefix("content-length: ")
                            .and_then(|x| x.parse::<usize>().ok())
                    })
                    .unwrap_or(0);
                if data.len() >= pos + 4 + len {
                    break;
                }
            }
            if n == 0 {
                break;
            }
        }
        let received = String::from_utf8_lossy(&data);
        assert!(received.contains("edit_session"));
        if audio {
            assert!(received.contains("Local audio"));
            assert!(received.contains("vocals"));
            assert!(received.contains("position_seconds"));
            let body: Value =
                serde_json::from_str(received.split_once("\r\n\r\n").unwrap().1).unwrap();
            let content = body["messages"][1]["content"].as_str().unwrap();
            assert!(!content.contains("samples"));
            assert!(!content.contains("peaks"));
            assert!(!content.contains("test-secret"));
        } else {
            assert!(received.contains("Imported audio"));
        }
        assert!(!received.contains("private-path-sentinel"));
        assert!(!received.contains("private-basename-sentinel"));
        assert!(!received.contains("Authorization: Bearer"));
        let result = if audio {
            let args = json!({"reply":"Solo drums?","actions":[{"op":"audio","id":7,"command":{"kind":"solo","stem":"drums"}}]});
            json!({"choices":[{"message":{"tool_calls":[{"function":{"name":"edit_session","arguments":args.to_string()}}]}}]}).to_string()
        } else {
            json!({"choices":[{"message":{"tool_calls":[{"function":{"name":"edit_session","arguments":"{\"reply\":\"ok\",\"actions\":[{\"op\":\"set_tempo\",\"bpm\":111}]}"}}]}}]}).to_string()
        };
        write!(conn,"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",result.len(),result).unwrap();
    });
    let mut cfg = ProviderSettings::new(Provider::Qwen);
    cfg.endpoint = format!("http://127.0.0.1:{port}/v1");
    (cfg, job)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn atomic_edits_and_undo() {
        let mut s = Session::default();
        let old = s.clone();
        let p = Plan {
            reply: "new arrangement".into(),
            actions: vec![
                Action::SetTempo { bpm: 96. },
                Action::AddTrack {
                    instrument: Instrument::Chip,
                    name: "Arp".into(),
                    pattern: Some("1...3...5...8...".into()),
                    fill: true,
                },
                Action::SetMixer {
                    track: 1,
                    gain: Some(0.2),
                    pan: None,
                    mute: None,
                    solo: None,
                    octave: None,
                },
            ],
        };
        let mut h = History::default();
        commit_plan(&mut s, &mut h, &p).unwrap();
        assert_eq!(s.bpm, 96.);
        assert_eq!(s.tracks.len(), old.tracks.len() + 1);
        assert_eq!(s.tracks[0].gain, 0.2);
        assert!(h.undo(&mut s));
        assert_eq!(s, old)
    }
    #[test]
    fn invalid_tool_batch_changes_nothing() {
        let mut s = Session::default();
        let old = s.clone();
        let p = Plan {
            reply: "invalid".into(),
            actions: vec![
                Action::SetTempo { bpm: 120. },
                Action::ClearClip { track: 999, bar: 2 },
            ],
        };
        let mut h = History::default();
        assert!(commit_plan(&mut s, &mut h, &p).is_err());
        assert_eq!(s, old);
        assert!(!h.undo(&mut s))
    }
    #[test]
    fn tool_response_and_json_fallback() {
        let plan = json!({"reply":"done","actions":[{"op":"set_tempo","bpm":124}]});
        let a=parse_response(json!({"choices":[{"message":{"tool_calls":[{"function":{"name":"edit_session","arguments":plan.to_string()}}]}}]})).unwrap();
        assert_eq!(apply_plan(&Session::default(), &a).unwrap().bpm, 124.);
        let b =
            parse_response(json!({"choices":[{"message":{"content":plan.to_string()}}]})).unwrap();
        assert_eq!(b.actions.len(), 1)
    }
    #[test]
    fn refuses_arbitrary_tool_and_unknown_action() {
        assert!(parse_response(json!({"choices":[{"message":{"tool_calls":[{"function":{"name":"shell","arguments":"{}"}}]}}]})).is_err());
        assert!(
            serde_json::from_value::<Action>(json!({"op":"read_file","path":"/private"})).is_err()
        )
    }
    #[test]
    fn local_studio_generates_original_and_respects_all_bars() {
        let mut s = Session::default();
        s.resize(32);
        let p = studio(&s, "make techno");
        let updated = apply_plan(&s, &p).unwrap();
        assert_eq!(updated.bpm, 132.);
        assert!(updated.tracks[0].clips[31].is_some());
    }
    #[test]
    fn providers_separate_and_loopback_guard() {
        let mut cfg = ProviderSettings::new(Provider::Qwen);
        cfg.endpoint = "http://127.0.0.1:8080@evil.invalid/v1".into();
        assert!(cfg.validate().is_err());
        let cfg = ProviderSettings {
            provider: Provider::OpenRouter,
            model: Provider::OpenRouter.model().into(),
            key: "test-local-placeholder".into(),
            endpoint: "https://evil.invalid".into(),
        };
        assert!(cfg.validate().is_err());
    }
    #[test]
    fn qwen_mock_http_tool_call() {
        let (cfg, job) = mock_chat(false);

        let mut s = Session::default();
        let id = s.add(Instrument::Audio).unwrap();
        let t = s.track_mut(id).unwrap();
        t.name = "private-basename-sentinel".into();
        t.sample_path = Some(std::path::PathBuf::from(
            "/private-path-sentinel/private-basename-sentinel.wav",
        ));
        let p = ask(&cfg, &s, "change tempo", Value::Null).unwrap();
        assert_eq!(apply_plan(&s, &p).unwrap().bpm, 111.);
        job.join().unwrap();
    }
}
#[cfg(test)]
#[test]
fn responses_tool_shape() {
    let args = json!({"reply":"done","actions":[{"op":"set_tempo","bpm":112}]});
    let plan=parse_responses(json!({"output":[{"type":"function_call","name":"edit_session","arguments":args.to_string()}]})).unwrap();
    assert_eq!(apply_plan(&Session::default(), &plan).unwrap().bpm, 112.0);
}

pub fn list_models(cfg: &ProviderSettings) -> Result<Vec<String>, String> {
    if cfg.provider == Provider::Studio {
        return Ok(vec![cfg.provider.model().into()]);
    }
    cfg.validate()?;
    let agent = ureq::AgentBuilder::new()
        .redirects(0)
        .timeout(Duration::from_secs(20))
        .build();
    let mut req = agent.get(&format!("{}/models", cfg.endpoint.trim_end_matches('/')));
    if cfg.provider != Provider::Qwen {
        req = req.set("Authorization", &format!("Bearer {}", cfg.key.trim()));
    }
    let response: Value = req
        .call()
        .map_err(|e| format!("Could not list models: {e}"))?
        .into_json()
        .map_err(|e| e.to_string())?;
    let mut out: Vec<String> = response["data"]
        .as_array()
        .ok_or("Provider did not return a model list")?
        .iter()
        .filter_map(|m| m["id"].as_str().map(str::to_owned))
        .collect();
    out.sort();
    out.dedup();
    out.truncate(2000);
    Ok(out)
}
