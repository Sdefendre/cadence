mod ai;
mod audio;
mod media;
mod producer;
mod project;
mod session;
use ai::{Plan, Provider, ProviderSettings};
use audio::{frames_per_bar, AudioDevice};
use eframe::egui::{self, Align2, Color32, Pos2, Rect, RichText, Sense, Stroke, StrokeKind, Vec2};
use project::{Attachment, Project, ProjectSamples, SavedProject};
use session::{History, Instrument, Pattern, Session, STEPS};
use std::{
    path::{Path, PathBuf},
    sync::mpsc::{self, Receiver},
    time::Duration,
};

const BG: Color32 = Color32::from_rgb(17, 19, 25);
const PANEL: Color32 = Color32::from_rgb(25, 28, 36);
const CARD: Color32 = Color32::from_rgb(33, 37, 46);
const BORDER: Color32 = Color32::from_rgb(55, 60, 72);
const TEXT: Color32 = Color32::from_rgb(233, 237, 244);
const MUTED: Color32 = Color32::from_rgb(145, 154, 171);
const ACCENT: Color32 = Color32::from_rgb(115, 224, 187);
const VIOLET: Color32 = Color32::from_rgb(168, 145, 242);
fn title(ui: &mut egui::Ui, s: &str) {
    ui.label(RichText::new(s).strong().size(16.0).color(TEXT));
}
fn label(ui: &mut egui::Ui, s: impl Into<String>) {
    ui.label(RichText::new(s.into()).size(12.0).color(MUTED));
}
fn tint(k: Instrument) -> Color32 {
    let [r, g, b] = k.rgb();
    Color32::from_rgb(r, g, b)
}
fn button(ui: &mut egui::Ui, s: &str, active: bool) -> egui::Response {
    ui.add(
        egui::Button::new(
            RichText::new(s)
                .color(if active { BG } else { TEXT })
                .strong(),
        )
        .fill(if active { ACCENT } else { CARD })
        .stroke(Stroke::new(1.0_f32, if active { ACCENT } else { BORDER }))
        .corner_radius(5.0),
    )
}
fn style(cc: &eframe::CreationContext<'_>) {
    let mut st = (*cc.egui_ctx.style()).clone();
    st.spacing.item_spacing = Vec2::new(8., 7.);
    st.spacing.button_padding = Vec2::new(9., 5.);
    st.spacing.interact_size = Vec2::new(45., 29.);
    st.visuals = egui::Visuals::dark();
    st.visuals.panel_fill = BG;
    st.visuals.window_fill = PANEL;
    st.visuals.faint_bg_color = CARD;
    st.visuals.extreme_bg_color = BG;
    st.visuals.override_text_color = Some(TEXT);
    st.visuals.widgets.inactive.bg_fill = CARD;
    st.visuals.widgets.inactive.bg_stroke = Stroke::new(1.0_f32, BORDER);
    st.visuals.widgets.hovered.bg_fill = Color32::from_rgb(51, 59, 70);
    st.visuals.widgets.active.bg_fill = Color32::from_rgb(70, 86, 89);
    st.visuals.selection.bg_fill = Color32::from_rgb(50, 100, 93);
    cc.egui_ctx.set_style(st);
}
fn stem_color(name: &str) -> Color32 {
    match name {
        "vocals" => Color32::from_rgb(190, 151, 239),
        "drums" => Color32::from_rgb(232, 112, 106),
        "bass" => Color32::from_rgb(98, 190, 171),
        "guitar" => Color32::from_rgb(229, 185, 99),
        "piano" => Color32::from_rgb(124, 172, 237),
        _ => Color32::from_rgb(169, 177, 190),
    }
}
fn track_switch(
    ui: &egui::Ui,
    row: Rect,
    letter: &str,
    on: bool,
    color: Color32,
) -> egui::Response {
    let mut rect = Rect::from_min_size(row.right_bottom() - Vec2::new(50., 25.), Vec2::splat(20.));
    if letter == "S" {
        rect = rect.translate(Vec2::new(23., 0.));
    }
    let response = ui.interact(rect, ui.next_auto_id().with(letter), Sense::click());
    ui.painter()
        .rect_filled(rect, 3., if on { color } else { BG });
    ui.painter().text(
        rect.center(),
        Align2::CENTER_CENTER,
        letter,
        egui::FontId::monospace(11.),
        if on { BG } else { MUTED },
    );
    response
}
fn draw_waveform(ui: &egui::Ui, audio: &media::ClipAudio, rect: Rect, color: Color32) {
    let painter = ui.painter();
    painter.rect_filled(rect, 4., color.gamma_multiply(0.24));
    let middle = rect.center().y;
    let width = rect.width() / audio.peaks.len() as f32;
    let first = ((ui.clip_rect().left() - rect.left()) / width).max(0.) as usize;
    let last = ((ui.clip_rect().right() - rect.left()) / width)
        .ceil()
        .max(0.) as usize;
    for (i, peak) in audio.peaks.iter().enumerate().take(last).skip(first) {
        let height = (peak.min(1.) * rect.height() * 0.45).max(0.5);
        let x = rect.left() + (i as f32 + 0.5) * width;
        painter.line_segment(
            [Pos2::new(x, middle - height), Pos2::new(x, middle + height)],
            Stroke::new(width.max(1.), color),
        );
    }
}
fn draw_playhead(ui: &egui::Ui, x: f32, top: f32, bottom: f32) {
    ui.painter().line_segment(
        [Pos2::new(x, top), Pos2::new(x, bottom)],
        Stroke::new(1.5_f32, Color32::WHITE),
    );
}
enum ProjectJob {
    WaitingToSave(PathBuf),
    Saving(Receiver<Result<ProjectEvent, String>>),
    Opening(Receiver<Result<ProjectEvent, String>>),
}

struct ProjectSnapshot {
    session: Session,
    attachment: Option<Attachment>,
    audio_id: u64,
}

enum ProjectEvent {
    Saved {
        requested: PathBuf,
        saved: SavedProject,
        snapshot: ProjectSnapshot,
    },
    Opened {
        path: PathBuf,
        project: Project,
        before: ProjectSnapshot,
    },
}

struct Studio {
    s: Session,
    history: History,
    selected: u64,
    bar: usize,
    note: usize,
    new_instrument: Instrument,
    provider: ProviderSettings,
    provider_cache: std::collections::HashMap<Provider, ProviderSettings>,
    discovered: Vec<String>,
    models_job: Option<Receiver<(Provider, Result<Vec<String>, String>)>>,
    chat: Vec<(String, String)>,
    draft: String,
    pending: Option<(Session, Plan)>,
    ai_job: Option<Receiver<Result<(Session, Plan), String>>>,
    device: AudioDevice,
    render_job: Option<Receiver<Result<(Session, Vec<f32>), String>>>,
    rendered: Option<Session>,
    looping: bool,
    status: String,
    settings: bool,
    mixer: bool,
    piano: bool,
    files: bool,
    project_path: String,
    project_samples: ProjectSamples,
    project_job: Option<ProjectJob>,
    queued_project_open: Option<(PathBuf, ProjectSnapshot)>,
    close_after_save: bool,
    export_path: String,
    import_path: String,
    audio_id: u64,
    attachment: Option<Attachment>,
    media_job: Option<Receiver<media::MediaEvent>>,
    media_cancel: Option<std::sync::Arc<std::sync::atomic::AtomicBool>>,
    reveal_audio: bool,
    media_status: String,
    media_progress: Option<f32>,
    media_path_open: bool,
    media_path: String,
}
impl Studio {
    fn new(cc: &eframe::CreationContext<'_>) -> Self {
        style(cc);
        Self::with_device(AudioDevice::open())
    }
    fn with_device(device: AudioDevice) -> Self {
        let project_path = std::env::var_os("HOME")
            .map(PathBuf::from)
            .map(|home| home.join("Documents"))
            .filter(|documents| documents.is_dir())
            .unwrap_or_default()
            .join("night-sketch.cadence")
            .to_string_lossy()
            .into_owned();
        Self{s:Session::default(),history:History::default(),selected:1,bar:0,note:0,new_instrument:Instrument::Bass,provider:ProviderSettings::new(Provider::Qwen),provider_cache:Default::default(),discovered:vec![],models_job:None,chat:vec![("Cadence".into(),"Use + to attach an MP3 or WAV for local playback and stem separation. Ask me to write an original beat, add a bass phrase, or change the arrangement. I’ll propose editable changes.".into())],draft:String::new(),pending:None,ai_job:None,device,audio_id:0,render_job:None,rendered:None,looping:true,status:"Ready · 16-step clips · 4/4".into(),settings:false,mixer:false,piano:false,files:false,project_path,project_samples:ProjectSamples::default(),project_job:None,queued_project_open:None,close_after_save:false,export_path:"night-sketch.wav".into(),import_path:String::new(),attachment:None,media_job:None,media_cancel:None,reveal_audio:false,media_status:String::new(),media_progress:None,media_path_open:false,media_path:String::new()}
    }
    fn choose_media(&mut self) {
        #[cfg(target_os = "macos")]
        if let Some(path) = rfd::FileDialog::new()
            .add_filter("Audio", &["mp3", "wav"])
            .pick_file()
        {
            self.attach_media(path);
        }
        #[cfg(not(target_os = "macos"))]
        {
            self.media_path_open = true;
        }
    }
    fn attach_media(&mut self, path: PathBuf) {
        if self.media_job.is_some() {
            self.media_status =
                "A separation is already running. Wait or cancel before attaching another file."
                    .into();
            return;
        }
        if !path.is_file() {
            self.media_status = "Choose an existing MP3 or WAV file.".into();
            return;
        }
        if !path
            .extension()
            .and_then(|s| s.to_str())
            .is_some_and(|s| s.eq_ignore_ascii_case("mp3") || s.eq_ignore_ascii_case("wav"))
        {
            self.media_status = "Please choose MP3 or WAV audio.".into();
            return;
        }
        self.stop(true);
        self.detach_media();
        self.reveal_audio = true;
        let (tx, rx) = mpsc::channel();
        let cancel = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        self.media_cancel = Some(cancel.clone());
        self.media_job = Some(rx);
        self.media_status = "Decoding local audio…".into();
        media::load_and_separate(path, self.device.rate, tx, cancel);
    }
    fn detach_media(&mut self) {
        if let Some(cancel) = self.media_cancel.take() {
            cancel.store(true, std::sync::atomic::Ordering::Relaxed);
        }
        self.media_job = None;
        self.audio_id += 1;
        if self
            .pending
            .as_ref()
            .is_some_and(|(_, plan)| matches!(plan.actions.as_slice(), [ai::Action::Audio { .. }]))
        {
            self.pending = None;
        }
        self.attachment = None;
        self.media_progress = None;
        self.media_status.clear();
        self.sync_media();
    }
    fn poll_media(&mut self) {
        let mut events = vec![];
        let mut disconnected = false;
        if let Some(rx) = &self.media_job {
            loop {
                match rx.try_recv() {
                    Ok(e) => events.push(e),
                    Err(mpsc::TryRecvError::Empty) => break,
                    Err(mpsc::TryRecvError::Disconnected) => {
                        disconnected = true;
                        break;
                    }
                }
            }
        }
        let update_queued_open = events.iter().any(|event| {
            matches!(
                event,
                media::MediaEvent::Decoded { .. } | media::MediaEvent::Separated(_)
            )
        }) && self
            .queued_project_open
            .as_ref()
            .is_some_and(|(_, before)| self.matches_project_snapshot(before));
        for e in events {
            match e {
                media::MediaEvent::Decoded { path, source } => {
                    let name = path
                        .file_name()
                        .and_then(|n| n.to_str())
                        .unwrap_or("Audio attachment")
                        .to_owned();
                    self.chat.push(("Cadence".into(),format!("Added {} to Arrangement. The original plays while separation runs locally.",name)));
                    self.attachment = Some(Attachment::new(name, source));
                    self.sync_media();
                    self.media_status = "Original mix ready · separating…".into();
                }
                media::MediaEvent::Progress { label, fraction } => {
                    self.media_status = label;
                    self.media_progress = fraction
                }
                media::MediaEvent::Separated(stems) => {
                    if let Some(a) = &mut self.attachment {
                        a.replace_stems(stems);
                    }
                    self.media_job = None;
                    self.media_cancel = None;
                    self.media_progress = Some(1.);
                    self.media_status =
                        "6 stems ready · mute vocals for an instrumental mix".into();
                    self.sync_media();
                    self.chat.push(("Cadence".into(),"Six stems are ready in the Arrangement. Use each row’s mute and solo controls to change the mix.".into()));
                }
                media::MediaEvent::Failed(e) => {
                    self.media_job = None;
                    self.media_cancel = None;
                    self.media_progress = None;
                    self.media_status = e.clone();
                    self.chat.push(("Attached audio".into(), e));
                }
            }
        }
        if disconnected && self.media_job.is_some() {
            self.media_job = None;
            self.media_cancel = None;
            self.media_progress = None;
            self.media_status =
                "Separation worker stopped before completion; original preview remains available."
                    .into();
        }
        if update_queued_open {
            let snapshot = self.project_snapshot();
            if let Some((_, before)) = &mut self.queued_project_open {
                *before = snapshot;
            }
        }
    }
    fn sync_media(&mut self) {
        let lanes = self
            .attachment
            .as_ref()
            .map(Attachment::lanes)
            .unwrap_or_default();
        if let Ok(mut playback) = self.device.state.lock() {
            playback.lanes = lanes;
        }
    }

    fn seek_frame(&mut self, cursor: usize) {
        if let Ok(mut playback) = self.device.state.lock() {
            playback.cursor = cursor;
        }
    }

    fn attachment_controls(&mut self, ui: &mut egui::Ui) {
        let mut detach = false;
        let mut sync = false;
        ui.horizontal_wrapped(|ui| {
            if self.media_job.is_some() {
                ui.spinner();
            }
            if let Some(a) = &mut self.attachment {
                ui.label(RichText::new(&a.name).strong());
                label(ui, format!("{:.1} s", a.source.seconds()));
                if !a.stems.is_empty() {
                    if button(ui, "Original", a.source_mix).clicked() {
                        a.source_mix = true;
                        sync = true;
                    }
                    if button(ui, "Stems", !a.source_mix).clicked() {
                        a.source_mix = false;
                        sync = true;
                    }
                    if ui.small_button("Instrumental").clicked() {
                        a.source_mix = false;
                        for lane in &mut a.stems {
                            lane.mute = lane.name == "vocals";
                            lane.solo = false;
                        }
                        sync = true;
                    }
                    if ui.small_button("All stems").clicked() {
                        a.source_mix = false;
                        for lane in &mut a.stems {
                            lane.mute = false;
                            lane.solo = false;
                        }
                        sync = true;
                    }
                }
            }
            if let Some(cancel) = &self.media_cancel {
                if ui.small_button("Cancel separation").clicked() {
                    cancel.store(true, std::sync::atomic::Ordering::Relaxed);
                    self.media_status = "Cancelling separation…".into();
                }
            }
            if self.attachment.is_some() && ui.small_button("Remove audio").clicked() {
                detach = true;
            }
            label(ui, &self.media_status);
        });
        if self.media_job.is_some() {
            if let Some(progress) = self.media_progress {
                ui.add(egui::ProgressBar::new(progress).show_percentage());
            }
        }
        if detach {
            self.detach_media();
        } else if sync {
            self.sync_media();
        }
    }

    fn audio_rows(
        &mut self,
        ui: &mut egui::Ui,
        header: f32,
        height: f32,
        width: f32,
        points_per_frame: f32,
    ) {
        let Some(a) = &mut self.attachment else {
            return;
        };
        let mut sync = false;
        let mut seek = None;
        let mut export = None;
        let mut original = media::Lane::new("Original mix", a.source.clone());
        let lanes = if a.using_original() {
            std::slice::from_mut(&mut original)
        } else {
            &mut a.stems
        };
        for (i, lane) in lanes.iter_mut().enumerate() {
            ui.push_id(("audio-row", i), |ui| {
                ui.horizontal(|ui| {
                    let original = lane.name == "Original mix";
                    let color = if original {
                        ACCENT
                    } else {
                        stem_color(&lane.name)
                    };
                    let (r, response) =
                        ui.allocate_exact_size(Vec2::new(header, height), Sense::click());
                    ui.painter().rect_filled(r, 4., CARD);
                    ui.painter().rect_filled(
                        Rect::from_min_size(r.min, Vec2::new(4., height)),
                        2.,
                        color,
                    );
                    ui.painter().text(
                        r.min + Vec2::new(12., 8.),
                        Align2::LEFT_TOP,
                        &lane.name,
                        egui::FontId::proportional(14.),
                        TEXT,
                    );
                    ui.painter().text(
                        r.min + Vec2::new(12., 27.),
                        Align2::LEFT_TOP,
                        if original { "AUDIO" } else { "STEM" },
                        egui::FontId::monospace(10.),
                        MUTED,
                    );
                    if !original {
                        if track_switch(ui, r, "M", lane.mute, color)
                            .on_hover_text("Mute stem")
                            .clicked()
                        {
                            lane.mute = !lane.mute;
                            if lane.mute {
                                lane.solo = false;
                            }
                            sync = true;
                        }
                        if track_switch(ui, r, "S", lane.solo, color)
                            .on_hover_text("Solo stem")
                            .clicked()
                        {
                            lane.solo = !lane.solo;
                            if lane.solo {
                                lane.mute = false;
                            }
                            sync = true;
                        }
                    }
                    response.context_menu(|ui| {
                        if !original
                            && ui
                                .add(egui::Slider::new(&mut lane.gain, 0.0..=1.5).text("Gain"))
                                .changed()
                        {
                            sync = true;
                        }
                        if ui.button("Export WAV").clicked() {
                            export = Some((lane.name.clone(), lane.audio.clone()));
                            ui.close_menu();
                        }
                    });
                    let (row, response) =
                        ui.allocate_exact_size(Vec2::new(width, height), Sense::click());
                    ui.painter().rect_filled(row, 4., BG);
                    let clip = Rect::from_min_size(
                        row.min,
                        Vec2::new(
                            (lane.audio.frames() as f32 * points_per_frame).min(width),
                            height,
                        ),
                    );
                    draw_waveform(
                        ui,
                        &lane.audio,
                        clip,
                        color.gamma_multiply(if lane.mute { 0.32 } else { 1. }),
                    );
                    if response.clicked() {
                        if let Some(pos) = response.interact_pointer_pos() {
                            seek = Some(((pos.x - row.left()) / points_per_frame) as usize);
                        }
                    }
                });
            });
        }
        if sync {
            self.sync_media();
        }
        if let Some(frame) = seek {
            self.seek_frame(frame);
        }
        if let Some((name, audio)) = export {
            #[cfg(target_os = "macos")]
            if let Some(path) = rfd::FileDialog::new()
                .set_file_name(format!("{name}.wav"))
                .save_file()
            {
                self.status = media::write_wav(&audio, &path)
                    .map(|_| "Audio exported".into())
                    .unwrap_or_else(|e| e);
            }
            #[cfg(not(target_os = "macos"))]
            {
                let _ = (name, audio);
                self.status = "Export dialog is available on macOS.".into();
            }
        }
    }

    fn selected_valid(&mut self) {
        if self.s.track(self.selected).is_none() {
            self.selected = self.s.tracks.first().map(|t| t.id).unwrap_or(0)
        }
        self.bar = self.bar.min(self.s.bars - 1)
    }
    fn changed(&mut self, before: Session) {
        if self.s != before {
            self.history.record(&before);
            self.selected_valid();
            if self.rendered.as_ref().is_some_and(|r| r != &self.s) {
                self.status = "Session edited · next Play renders current changes".into();
            }
        }
    }
    fn seek_arrangement(&mut self, bar: usize, bar_frames: usize) {
        self.bar = bar.min(self.s.bars - 1);
        self.seek_frame(bar * bar_frames);
    }

    fn bar_frames(&self, playing: bool) -> usize {
        let bpm = if playing {
            self.rendered.as_ref().map_or(self.s.bpm, |s| s.bpm)
        } else {
            self.s.bpm
        };
        frames_per_bar(bpm, self.device.rate)
    }

    fn timeline_bars(&self, bar_frames: usize) -> usize {
        let attached = self.attachment.as_ref().map_or(0, |a| a.source.frames());
        self.s.bars.max(attached.div_ceil(bar_frames))
    }

    fn start_play(&mut self) {
        if !self.device.available {
            self.status = self.device.error.clone();
            return;
        }
        if self.render_job.is_some() {
            return;
        }
        if self.rendered.as_ref() == Some(&self.s) {
            if let Ok(mut p) = self.device.state.lock() {
                if p.cursor >= p.frames() {
                    p.cursor = 0;
                }
                p.playing = true;
                p.looping = self.looping;
            }
            return;
        }
        let (tx, rx) = mpsc::channel();
        let s = self.s.clone();
        let samples = self.project_samples.clone();
        let rate = self.device.rate;
        self.render_job = Some(rx);
        self.status = "Preparing audio…".into();
        std::thread::spawn(move || {
            let result = audio::render_tracks(&s, rate, &samples).map(|v| (s, v));
            let _ = tx.send(result);
        });
    }
    fn stop(&mut self, reset: bool) {
        self.render_job = None;
        if let Ok(mut p) = self.device.state.lock() {
            p.playing = false;
            if reset {
                p.cursor = 0;
            }
        }
    }
    fn ask(&mut self) {
        if self.ai_job.is_some() || self.draft.trim().is_empty() {
            return;
        }
        let prompt = std::mem::take(&mut self.draft);
        self.chat.push(("You".into(), prompt.clone()));
        self.pending = None;
        if self.media_intent(&prompt) {
            return;
        }
        let snapshot = self.audio_snapshot();
        let s = self.s.clone();
        let cfg = self.provider.clone();
        let (tx, rx) = mpsc::channel();
        self.ai_job = Some(rx);
        self.status = format!("Asking {}…", cfg.provider.label());
        std::thread::spawn(move || {
            let result = ai::ask(&cfg, &s, &prompt, snapshot).map(|plan| (s, plan));
            let _ = tx.send(result);
        });
    }
    fn poll(&mut self, ctx: &egui::Context) {
        self.poll_media();

        if let Some(rx) = &self.ai_job {
            match rx.try_recv() {
                Ok(result) => {
                    self.ai_job = None;
                    match result {
                        Ok((base, plan)) => {
                            self.receive_plan(base, plan);
                        }
                        Err(e) => {
                            self.chat.push(("Error".into(), e.clone()));
                            self.status = e;
                        }
                    }
                }
                Err(mpsc::TryRecvError::Disconnected) => {
                    self.ai_job = None;
                    self.status = "AI request disconnected".into()
                }
                _ => {}
            }
        }
        if let Some(rx) = &self.render_job {
            match rx.try_recv() {
                Ok(result) => {
                    self.render_job = None;
                    match result {
                        Ok((s, samples)) if s == self.s => {
                            if let Ok(mut p) = self.device.state.lock() {
                                p.replace_session(samples, &s);
                                if p.cursor >= p.frames() {
                                    p.cursor = 0;
                                }
                                p.looping = self.looping;
                                p.playing = true;
                            }
                            self.rendered = Some(s);
                            self.status = "Playing session".into()
                        }
                        Ok(_) => {
                            self.status =
                                "Session changed during render. Press Play to refresh.".into()
                        }
                        Err(e) => self.status = e,
                    }
                }
                Err(mpsc::TryRecvError::Disconnected) => {
                    self.render_job = None;
                    self.status = "Audio render disconnected".into()
                }
                _ => {}
            }
        }
        if let Some(rx) = &self.models_job {
            match rx.try_recv() {
                Ok((p, result)) => {
                    self.models_job = None;
                    if p == self.provider.provider {
                        match result {
                            Ok(models) => {
                                self.status = format!("{} models available", models.len());
                                self.discovered = models
                            }
                            Err(e) => self.status = e,
                        }
                    }
                }
                Err(mpsc::TryRecvError::Disconnected) => self.models_job = None,
                _ => {}
            }
        }
        let playing = self.device.state.lock().map(|p| p.playing).unwrap_or(false);
        if playing {
            ctx.request_repaint_after(Duration::from_millis(16));
        } else if self.media_job.is_some()
            || self.models_job.is_some()
            || self.ai_job.is_some()
            || self.render_job.is_some()
            || self.project_job.is_some()
        {
            ctx.request_repaint_after(Duration::from_millis(32));
        }
    }
    fn timeline(&mut self, ui: &mut egui::Ui) {
        let playing = self.device.state.lock().map(|p| p.playing).unwrap_or(false);
        ui.horizontal(|ui| {
            title(ui, "ARRANGEMENT");
            label(
                ui,
                format!(
                    "{} tracks · {} bars · {} events",
                    self.s.tracks.len()
                        + self
                            .attachment
                            .as_ref()
                            .map_or(0, |a| if a.using_original() { 1 } else { a.stems.len() }),
                    self.timeline_bars(self.bar_frames(playing)),
                    self.s
                        .tracks
                        .iter()
                        .flat_map(|t| t.clips.iter().flatten())
                        .map(|p| p.count())
                        .sum::<usize>()
                ),
            );
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if button(ui, "+ Add track", false).clicked() {
                    let before = self.s.clone();
                    match self.s.add(self.new_instrument) {
                        Ok(id) => {
                            self.selected = id;
                            self.changed(before)
                        }
                        Err(e) => self.status = e,
                    }
                }
                egui::ComboBox::from_id_salt("add_inst")
                    .selected_text(self.new_instrument.name())
                    .show_ui(ui, |ui| {
                        for k in Instrument::ALL {
                            ui.selectable_value(&mut self.new_instrument, k, k.name());
                        }
                    });
            });
        });
        let before = self.s.clone();
        ui.horizontal_wrapped(|ui| {
            ui.add(
                egui::DragValue::new(&mut self.s.bpm)
                    .range(60.0..=200.)
                    .speed(0.5)
                    .suffix(" BPM"),
            );
            let mut bars = self.s.bars;
            if ui
                .add(
                    egui::DragValue::new(&mut bars)
                        .range(2..=session::MAX_BARS)
                        .suffix(" pattern bars"),
                )
                .changed()
            {
                self.s.resize(bars)
            }
            egui::ComboBox::from_id_salt("key")
                .selected_text(self.s.key_name())
                .show_ui(ui, |ui| {
                    for (i, n) in [
                        "C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B",
                    ]
                    .into_iter()
                    .enumerate()
                    {
                        ui.selectable_value(&mut self.s.root, i as u8, n);
                    }
                    ui.separator();
                    ui.selectable_value(&mut self.s.minor, true, "Minor");
                    ui.selectable_value(&mut self.s.minor, false, "Major");
                });
            ui.add(egui::Slider::new(&mut self.s.master, 0.0..=1.).text("Master"));
            ui.add(egui::Slider::new(&mut self.s.swing, 0.5..=0.72).text("Swing"));
        });
        self.changed(before);
        if self.attachment.is_some() || self.media_job.is_some() || !self.media_status.is_empty() {
            self.attachment_controls(ui);
        }
        let bar_frames = self.bar_frames(playing);
        let bars = self.timeline_bars(bar_frames);
        let head = 176.;
        let height = 44.;
        let cell = ((ui.available_width() - head - 18.) / self.s.bars as f32).clamp(42., 100.);
        let spacing = ui.spacing().item_spacing.x;
        let timeline_width = cell * bars as f32;
        let w = head + timeline_width;
        egui::Frame::new()
            .fill(PANEL)
            .stroke(Stroke::new(1.0_f32, BORDER))
            .corner_radius(7.0)
            .inner_margin(6)
            .show(ui, |ui| {
                egui::ScrollArea::horizontal()
                    .id_salt("arrange")
                    .show(ui, |ui| {
                        ui.set_min_width(w);
                        let ruler = ui.horizontal(|ui| {
                            let (header, _) = ui.allocate_exact_size(
                                Vec2::new(head - spacing, 25.),
                                Sense::hover(),
                            );
                            ui.painter().text(
                                header.left_center(),
                                Align2::LEFT_CENTER,
                                "TRACK / INSTRUMENT",
                                egui::FontId::proportional(12.),
                                MUTED,
                            );
                            let start = ui.next_widget_position().x;
                            for b in 0..bars {
                                let (rect, res) = ui.allocate_exact_size(
                                    Vec2::new(cell - spacing, 25.),
                                    Sense::click(),
                                );
                                if res.clicked() {
                                    self.seek_arrangement(b, bar_frames);
                                }
                                let fill = if b == self.bar {
                                    Color32::from_rgb(42, 75, 69)
                                } else {
                                    CARD
                                };
                                ui.painter().rect_filled(rect, 3., fill);
                                ui.painter().text(
                                    rect.center(),
                                    Align2::CENTER_CENTER,
                                    format!("{}", b + 1),
                                    egui::FontId::monospace(11.),
                                    if b == self.bar { ACCENT } else { MUTED },
                                );
                            }
                            start
                        });
                        let ids: Vec<u64> = self.s.tracks.iter().map(|t| t.id).collect();
                        let mut remove = None;
                        let mut duplicate = None;
                        for id in ids {
                            let before = self.s.clone();
                            let bars = self.s.bars;
                            let t = self.s.track_mut(id).unwrap();
                            let color = tint(t.instrument);
                            let selected = self.selected == id;
                            ui.horizontal(|ui| {
                                let (r, res) = ui.allocate_exact_size(
                                    Vec2::new(head - spacing, height),
                                    Sense::click(),
                                );
                                ui.painter().rect_filled(
                                    r,
                                    5.,
                                    if selected {
                                        Color32::from_rgb(40, 47, 58)
                                    } else {
                                        CARD
                                    },
                                );
                                ui.painter().rect_filled(
                                    Rect::from_min_size(r.min, Vec2::new(4., r.height())),
                                    2.,
                                    color,
                                );
                                ui.painter().text(
                                    r.min + Vec2::new(12., 8.),
                                    Align2::LEFT_TOP,
                                    &t.name,
                                    egui::FontId::proportional(14.),
                                    TEXT,
                                );
                                ui.painter().text(
                                    r.min + Vec2::new(12., 27.),
                                    Align2::LEFT_TOP,
                                    format!("{:02} / {}", id, t.instrument.name()),
                                    egui::FontId::monospace(10.),
                                    MUTED,
                                );
                                if res.clicked() {
                                    self.selected = id
                                }
                                res.context_menu(|ui| {
                                    if ui.button("Duplicate track").clicked() {
                                        duplicate = Some(id);
                                        ui.close_menu();
                                    }
                                    if ui.button("Remove track (undoable)").clicked() {
                                        remove = Some(id);
                                        ui.close_menu();
                                    }
                                });
                                if track_switch(ui, r, "M", t.mute, color)
                                    .on_hover_text("Mute track")
                                    .clicked()
                                {
                                    t.mute = !t.mute;
                                }
                                if track_switch(ui, r, "S", t.solo, color)
                                    .on_hover_text("Solo track")
                                    .clicked()
                                {
                                    t.solo = !t.solo;
                                }
                                for b in 0..bars {
                                    let (r, res) = ui.allocate_exact_size(
                                        Vec2::new(cell - spacing, height),
                                        Sense::click(),
                                    );
                                    let clip = &t.clips[b];
                                    let chosen = selected && self.bar == b;
                                    let fill = if clip.is_some() {
                                        color.gamma_multiply(if t.mute { 0.20 } else { 0.37 })
                                    } else {
                                        BG
                                    };
                                    ui.painter().rect_filled(r, 4., fill);
                                    if clip.is_some() {
                                        ui.painter().rect_filled(
                                            Rect::from_min_size(r.min, Vec2::new(r.width(), 3.)),
                                            1.,
                                            color,
                                        );
                                        ui.painter().text(
                                            r.min + Vec2::new(6., 7.),
                                            Align2::LEFT_TOP,
                                            if t.instrument == Instrument::Audio {
                                                "WAV"
                                            } else {
                                                "CLIP"
                                            },
                                            egui::FontId::monospace(9.),
                                            color,
                                        );
                                        if let Some(p) = clip {
                                            if t.instrument == Instrument::Audio {
                                                ui.painter().line_segment(
                                                    [
                                                        r.left_bottom() + Vec2::new(6., -13.),
                                                        r.right_bottom() + Vec2::new(-6., -13.),
                                                    ],
                                                    Stroke::new(2.0_f32, color),
                                                );
                                            } else {
                                                for (i, st) in p.steps.iter().enumerate() {
                                                    if st.note.is_some() {
                                                        let xx = r.left()
                                                            + 5.
                                                            + (r.width() - 10.) * i as f32 / 16.;
                                                        let hh = (st.velocity * 17.).max(3.);
                                                        ui.painter().rect_filled(
                                                            Rect::from_min_size(
                                                                Pos2::new(xx, r.bottom() - 6. - hh),
                                                                Vec2::new(
                                                                    ((r.width() - 10.) / 16. - 1.)
                                                                        .max(1.),
                                                                    hh,
                                                                ),
                                                            ),
                                                            1.,
                                                            color,
                                                        );
                                                    }
                                                }
                                            }
                                        }
                                    } else {
                                        ui.painter().text(
                                            r.center(),
                                            Align2::CENTER_CENTER,
                                            "+",
                                            egui::FontId::proportional(15.),
                                            BORDER,
                                        );
                                    }
                                    if chosen {
                                        ui.painter().rect_stroke(
                                            r,
                                            4.,
                                            Stroke::new(2.0_f32, ACCENT),
                                            StrokeKind::Inside,
                                        );
                                    }
                                    if res.clicked() {
                                        self.selected = id;
                                        self.bar = b;
                                        if t.clips[b].is_none() {
                                            t.clips[b] = Some(Pattern::default())
                                        }
                                    }
                                    res.context_menu(|ui| {
                                        if ui.button("Clear clip").clicked() {
                                            t.clips[b] = None;
                                            ui.close_menu()
                                        }
                                        if b + 1 < t.clips.len()
                                            && ui.button("Copy to next bar").clicked()
                                        {
                                            t.clips[b + 1] = t.clips[b].clone();
                                            ui.close_menu();
                                        }
                                    });
                                }
                            });
                            self.changed(before);
                        }
                        self.audio_rows(
                            ui,
                            head - spacing,
                            height,
                            timeline_width,
                            cell / bar_frames as f32,
                        );
                        let (cursor, playing) = self
                            .device
                            .state
                            .lock()
                            .map(|p| (p.cursor, p.playing))
                            .unwrap_or((0, false));
                        let x = ruler.inner
                            + (cursor as f32 * cell / bar_frames as f32).min(timeline_width - 1.);
                        draw_playhead(ui, x, ruler.response.rect.top(), ui.min_rect().bottom());
                        if playing {
                            let viewport = ui.clip_rect();
                            let delta = if x < viewport.left() {
                                viewport.left() + 32. - x
                            } else if x > viewport.right() - 1. {
                                viewport.right() - 64. - x
                            } else {
                                0.
                            };
                            if delta != 0. {
                                ui.scroll_with_delta(Vec2::new(delta, 0.));
                            }
                        }
                        if let Some(id) = duplicate {
                            if let Some(mut track) = self.s.track(id).cloned() {
                                let before = self.s.clone();
                                match self.s.add(track.instrument) {
                                    Ok(new_id) => {
                                        track.id = new_id;
                                        track.name = format!(
                                            "{} copy",
                                            track.name.chars().take(74).collect::<String>()
                                        );
                                        *self.s.track_mut(new_id).unwrap() = track;
                                        self.selected = new_id;
                                        self.changed(before)
                                    }
                                    Err(e) => self.status = e,
                                }
                            }
                        }
                    });
            });
        label(ui,"Click a clip to edit • right-click clips / tracks for actions • bar ruler seeks • Space plays");
    }
    fn editor(&mut self, ui: &mut egui::Ui) {
        let before = self.s.clone();
        let bars = self.s.bars;
        let Some(t) = self.s.tracks.iter_mut().find(|t| t.id == self.selected) else {
            ui.label("Add a track to start editing.");
            return;
        };
        let color = tint(t.instrument);
        egui::Frame::new().fill(PANEL).stroke(Stroke::new(1.0_f32,BORDER)).inner_margin(12).corner_radius(7.).show(ui,|ui|{
            ui.horizontal(|ui|{ui.label(RichText::new(&t.name).strong().size(18.).color(color));label(ui,format!("BAR {} / {}",self.bar+1,bars));ui.with_layout(egui::Layout::right_to_left(egui::Align::Center),|ui|{if button(ui,"Clear clip",false).clicked(){t.clips[self.bar]=None}if self.bar+1<bars&&button(ui,"Copy → next",false).clicked(){t.clips[self.bar+1]=t.clips[self.bar].clone()}if button(ui,"Fill arrangement",false).clicked(){let value=t.clips[self.bar].clone();t.clips.fill(value)}});});
            ui.horizontal(|ui|{label(ui,"NAME");ui.add(egui::TextEdit::singleline(&mut t.name).char_limit(80).desired_width(150.));ui.add(egui::Slider::new(&mut t.gain,0.0..=1.5).text("Level"));ui.add(egui::Slider::new(&mut t.pan,-1.0..=1.).text("Pan"));});if t.instrument==Instrument::Audio{label(ui,"Imported WAV · source file is read locally · clip triggers at the selected bar");return}
            let mut draft=t.clips[self.bar].clone().unwrap_or_default();let initial=draft.clone();let p=&mut draft;ui.horizontal(|ui|{if !t.instrument.drum(){if button(ui,"Step sequencer",!self.piano).clicked(){self.piano=false}if button(ui,"Piano roll",self.piano).clicked(){self.piano=true}}});
            if self.piano&&!t.instrument.drum(){let cell=((ui.available_width()-34.-15.*2.)/16.).max(14.);for degree in (1..=9u8).rev(){ui.horizontal(|ui|{ui.allocate_ui(Vec2::new(25.,16.),|ui|{label(ui,format!("{degree}"));});ui.spacing_mut().item_spacing.x=2.;for step in 0..16{let (r,res)=ui.allocate_exact_size(Vec2::new(cell,15.),Sense::click());let active=p.steps[step].note==Some(degree);ui.painter().rect_filled(r,2.,if active{color}else if step%4==0{Color32::from_rgb(48,54,65)}else{CARD});if res.clicked(){self.note=step;p.steps[step].note=if active{None}else{Some(degree)}}}});}
            }else{let width=((ui.available_width()-6.*15.)/16.).max(18.);
            ui.horizontal(|ui|{for i in 0..STEPS{let (r,res)=ui.allocate_exact_size(Vec2::new(width,64.),Sense::click());let st=&mut p.steps[i];let active=st.note.is_some();let selected=i==self.note;ui.painter().rect_filled(r,4.,if active{color.gamma_multiply(0.65)}else if i%4==0{Color32::from_rgb(47,52,64)}else{CARD});if selected{ui.painter().rect_stroke(r,4.,Stroke::new(2.0_f32,ACCENT),StrokeKind::Inside);}ui.painter().text(r.center_top()+Vec2::new(0.,7.),Align2::CENTER_TOP,format!("{}",i+1),egui::FontId::monospace(10.),if i%4==0{TEXT}else{MUTED});if let Some(n)=st.note{let v=if t.instrument.drum(){"•".into()}else{n.to_string()};ui.painter().text(r.center()+Vec2::new(0.,3.),Align2::CENTER_CENTER,v,egui::FontId::proportional(19.),TEXT);ui.painter().rect_filled(Rect::from_min_size(r.left_bottom()+Vec2::new(3.,-5.),Vec2::new((r.width()-6.)*st.velocity,3.)),1.,ACCENT); }if res.clicked(){self.note=i;st.note=if active{None}else{Some(1)}}if res.secondary_clicked(){self.note=i;}
            }});}
            let st=&mut p.steps[self.note];ui.horizontal(|ui|{label(ui,format!("STEP {:02}",self.note+1));if !t.instrument.drum(){let mut n=st.note.unwrap_or(1);if ui.add(egui::Slider::new(&mut n,1..=9).text("Degree")).changed(){st.note=Some(n)}ui.add(egui::Slider::new(&mut t.octave,1..=7).text("Octave"));}ui.add(egui::Slider::new(&mut st.velocity,0.0..=1.0).text("Velocity"));label(ui,"right-click selects without toggling")}); if draft!=initial {t.clips[self.bar]=Some(draft);}
        });
        self.changed(before)
    }
    fn mixing(&mut self, ui: &mut egui::Ui) {
        let before = self.s.clone();
        egui::ScrollArea::horizontal()
            .id_salt("mix")
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    for t in &mut self.s.tracks {
                        let color = tint(t.instrument);
                        egui::Frame::new()
                            .fill(PANEL)
                            .stroke(Stroke::new(1.0_f32, BORDER))
                            .corner_radius(6.)
                            .inner_margin(9)
                            .show(ui, |ui| {
                                ui.set_min_width(115.);
                                ui.set_max_width(125.);
                                ui.label(RichText::new(&t.name).strong().color(color));
                                ui.horizontal(|ui| {
                                    if button(ui, "M", t.mute).clicked() {
                                        t.mute = !t.mute
                                    }
                                    if button(ui, "S", t.solo).clicked() {
                                        t.solo = !t.solo
                                    }
                                });
                                label(ui, "PAN");
                                ui.add(egui::Slider::new(&mut t.pan, -1.0..=1.).show_value(true));
                                label(ui, "LEVEL");
                                ui.horizontal(|ui| {
                                    ui.add(egui::Slider::new(&mut t.gain, 0.0..=1.5).vertical());
                                    let (r, _) =
                                        ui.allocate_exact_size(Vec2::new(10., 85.), Sense::hover());
                                    ui.painter().rect_filled(r, 2., BG);
                                    let h = r.height() * (t.gain / 1.5);
                                    ui.painter().rect_filled(
                                        Rect::from_min_max(
                                            Pos2::new(r.left(), r.bottom() - h),
                                            r.right_bottom(),
                                        ),
                                        2.,
                                        color,
                                    );
                                });
                                if ui.button("Edit").clicked() {
                                    self.selected = t.id;
                                    self.mixer = false;
                                }
                            });
                    }
                })
            });
        self.changed(before)
    }
    fn ai_panel(&mut self, ui: &mut egui::Ui, ctx: &egui::Context) {
        egui::TopBottomPanel::bottom("producer_composer")
            .frame(egui::Frame::new().fill(PANEL).inner_margin(egui::Margin {
                top: 8,
                ..egui::Margin::ZERO
            }))
            .show_inside(ui, |ui| self.chat_composer(ui, ctx));
        ui.horizontal(|ui| {
            ui.label(RichText::new("Producer").size(20.).strong());
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if ui.button("Settings").clicked() {
                    self.settings = !self.settings
                }
            })
        });
        let mut provider = self.provider.provider;
        egui::ComboBox::from_id_salt("provider")
            .width(ui.available_width() - 8.)
            .selected_text(provider.label())
            .show_ui(ui, |ui| {
                for p in Provider::ALL {
                    ui.selectable_value(&mut provider, p, p.label());
                }
            });
        if provider != self.provider.provider {
            self.provider_cache
                .insert(self.provider.provider, self.provider.clone());
            self.provider = self
                .provider_cache
                .get(&provider)
                .cloned()
                .unwrap_or_else(|| ProviderSettings::new(provider));
            self.discovered.clear();
            self.pending = None;
        }
        let presets: Vec<&str> = match provider {
            Provider::Studio => vec!["Cadence Studio"],
            Provider::Qwen => vec!["Qwen3.5-9B-Abliterated-Q6_K"],
            Provider::OpenRouter => vec![
                "deepseek/deepseek-v4.1-flash-1214",
                "openrouter/free",
                "deepseek/deepseek-chat",
                "openai/gpt-5-mini",
                "openai/gpt-6.3-astra",
                "x-ai/grok-4.7",
                "x-ai/grok-4.6",
            ],
            Provider::OpenAI => vec!["gpt-5-mini", "gpt-5"],
            Provider::Grok => vec!["grok-4.7", "grok-4.6"],
        };
        let models: Vec<String> = if self.discovered.is_empty() {
            presets.into_iter().map(str::to_owned).collect()
        } else {
            self.discovered.clone()
        };
        let model_name = self.provider.model.clone();
        egui::ComboBox::from_id_salt("models")
            .width(ui.available_width() - 8.)
            .selected_text(model_name)
            .show_ui(ui, |ui| {
                egui::ScrollArea::vertical()
                    .max_height(330.)
                    .show(ui, |ui| {
                        for model in models {
                            ui.selectable_value(&mut self.provider.model, model.clone(), model);
                        }
                    });
            });
        ui.horizontal(|ui| {
            if ui
                .add_enabled(
                    self.models_job.is_none(),
                    egui::Button::new("Refresh models").small(),
                )
                .clicked()
            {
                let cfg = self.provider.clone();
                let p = cfg.provider;
                let (tx, rx) = mpsc::channel();
                self.models_job = Some(rx);
                std::thread::spawn(move || {
                    let result = ai::list_models(&cfg);
                    let _ = tx.send((p, result));
                });
            }
            if self.models_job.is_some() {
                ui.spinner();
            }
        });
        if self.settings {
            egui::Frame::new()
                .fill(CARD)
                .inner_margin(8)
                .corner_radius(5.)
                .show(ui, |ui| {
                    label(ui, "Model identifier");
                    ui.text_edit_singleline(&mut self.provider.model);
                    if provider == Provider::Qwen {
                        label(ui, "Local endpoint");
                        ui.text_edit_singleline(&mut self.provider.endpoint);
                    } else if provider != Provider::Studio {
                        label(
                            ui,
                            format!(
                                "{} · {}",
                                provider.key_env(),
                                if self.provider.key.is_empty() {
                                    "not connected"
                                } else {
                                    "key present"
                                }
                            ),
                        );
                        ui.add(
                            egui::TextEdit::singleline(&mut self.provider.key)
                                .password(true)
                                .hint_text("API key"),
                        );
                        #[cfg(target_os = "macos")]
                        if ui.button("Save to macOS Keychain").clicked() {
                            self.status = self
                                .provider
                                .save_keychain()
                                .map(|_| "Credential stored in macOS Keychain".to_owned())
                                .unwrap_or_else(|e| e);
                        }
                        label(ui, "API key or eligible linked credits required.");
                    }
                });
        }
        if provider == Provider::OpenRouter {
            label(ui,"OpenAI and Grok models also available via OpenRouter when listed; billed to OpenRouter.");
        }
        ui.separator();
        label(
            ui,
            if provider == Provider::Studio || provider == Provider::Qwen {
                "Runs on this Mac"
            } else {
                "Sends session metadata when you ask"
            },
        );
        if let Some(a) = &self.attachment {
            let display = a.name.clone();
            let count = a.stems.len();
            let mut show = false;
            egui::Frame::new()
                .fill(CARD)
                .corner_radius(8.)
                .inner_margin(9)
                .show(ui, |ui| {
                    ui.horizontal(|ui| {
                        ui.label(RichText::new("♫").size(18.).color(ACCENT));
                        ui.vertical(|ui| {
                            ui.label(RichText::new(display).strong());
                            label(
                                ui,
                                if count > 0 {
                                    format!("{} mix · {} stems", a.mix(), count)
                                } else {
                                    "Original mix · local".into()
                                },
                            );
                        });
                    });
                    if ui.button("Show audio").clicked() {
                        show = true;
                    }
                });
            if show {
                self.reveal_audio = true;
            }
        }
        let space =
            (ui.available_height() - if self.pending.is_some() { 155. } else { 0. }).max(32.);
        egui::ScrollArea::vertical()
            .id_salt("ai_chat")
            .max_height(space)
            .stick_to_bottom(true)
            .show(ui, |ui| {
                ui.set_width(ui.available_width());
                for (role, msg) in &self.chat {
                    let from_user = role == "You";
                    let bubble_width = ui.available_width() * 0.88;
                    let layout = if from_user {
                        egui::Layout::right_to_left(egui::Align::Min)
                    } else {
                        egui::Layout::left_to_right(egui::Align::Min)
                    };
                    ui.with_layout(layout, |ui| {
                        egui::Frame::new()
                            .fill(if from_user {
                                Color32::from_rgb(42, 45, 67)
                            } else {
                                CARD
                            })
                            .stroke(Stroke::new(1.0_f32, BORDER))
                            .corner_radius(egui::CornerRadius {
                                nw: if from_user { 11 } else { 3 },
                                ne: if from_user { 3 } else { 11 },
                                sw: 11,
                                se: 11,
                            })
                            .inner_margin(10)
                            .show(ui, |ui| {
                                ui.with_layout(egui::Layout::top_down(egui::Align::Min), |ui| {
                                    ui.set_max_width((bubble_width - 22.).max(80.));
                                    ui.label(
                                        RichText::new(role)
                                            .size(11.)
                                            .strong()
                                            .color(if from_user { VIOLET } else { ACCENT }),
                                    );
                                    ui.add(egui::Label::new(RichText::new(msg).size(14.)).wrap());
                                });
                            });
                    });
                }
            });
        if let Some((base, plan)) = &self.pending {
            egui::Frame::new()
                .fill(Color32::from_rgb(31, 57, 48))
                .stroke(Stroke::new(1.0_f32, ACCENT.gamma_multiply(0.5)))
                .corner_radius(6.)
                .inner_margin(8)
                .show(ui, |ui| {
                    ui.label(
                        RichText::new(
                            if matches!(plan.actions.as_slice(), [ai::Action::Audio { .. }]) {
                                "LOCAL AUDIO CONTROL".to_owned()
                            } else {
                                format!("{} EDITS READY", plan.actions.len())
                            },
                        )
                        .strong()
                        .color(ACCENT),
                    );
                    if base != &self.s {
                        label(
                            ui,
                            "Session changed since request. Ask again to avoid overwriting edits.",
                        );
                    } else {
                        egui::ScrollArea::vertical().max_height(90.).show(ui, |ui| {
                            for action in plan.actions.iter().take(8) {
                                label(ui, serde_json::to_string(action).unwrap_or_default());
                            }
                            if plan.actions.len() > 8 {
                                label(ui, format!("+ {} more", plan.actions.len() - 8));
                            }
                        });
                    }
                });
        }
        let mut apply = false;
        let mut reject = false;
        if let Some((base, _)) = &self.pending {
            ui.horizontal(|ui| {
                if ui
                    .add_enabled(
                        base == &self.s,
                        egui::Button::new(RichText::new("Apply").color(BG)).fill(ACCENT),
                    )
                    .clicked()
                {
                    apply = true
                }
                if ui.button("Discard").clicked() {
                    reject = true
                }
            });
        }
        if apply {
            if let Some((_, plan)) = self.pending.take() {
                if let [ai::Action::Audio { id, command }] = plan.actions.as_slice() {
                    self.run_control(*id, command.clone());
                    return;
                }
                match ai::commit_plan(&mut self.s, &mut self.history, &plan) {
                    Ok(()) => {
                        self.selected_valid();
                        self.status = "AI edits applied · undo is available".into();
                        for action in &plan.actions {
                            if let ai::Action::Transport { play, looping, bar } = action {
                                if let Some(v) = looping {
                                    self.looping = *v;
                                    if let Ok(mut p) = self.device.state.lock() {
                                        p.looping = *v
                                    }
                                }
                                if let Some(b) = bar {
                                    let playing = self
                                        .device
                                        .state
                                        .lock()
                                        .map(|p| p.playing)
                                        .unwrap_or(false);
                                    self.seek_arrangement(*b - 1, self.bar_frames(playing));
                                }
                                if let Some(start) = play {
                                    if *start {
                                        self.start_play()
                                    } else {
                                        self.stop(false)
                                    }
                                }
                            }
                        }
                    }
                    Err(e) => self.status = e,
                }
            }
        }
        if reject {
            self.pending = None;
            self.status = "AI proposal discarded".into()
        }
    }
    fn chat_composer(&mut self, ui: &mut egui::Ui, ctx: &egui::Context) {
        if self.chat.len() == 1 && self.draft.is_empty() {
            ui.horizontal_wrapped(|ui| {
                for prompt in ["Make dark techno", "Add a bass phrase", "Make it slower"] {
                    if button(ui, prompt, false).clicked() {
                        self.draft = prompt.into();
                    }
                }
            });
        }
        egui::Frame::new()
            .fill(BG)
            .stroke(Stroke::new(1.0_f32, BORDER))
            .corner_radius(12.)
            .inner_margin(9)
            .show(ui, |ui| {
                let editor = ui.add(
                    egui::TextEdit::multiline(&mut self.draft)
                        .desired_rows(3)
                        .desired_width(f32::INFINITY)
                        .hint_text("Describe the sound or edit you want…")
                        .frame(false),
                );
                ui.separator();
                ui.horizontal(|ui| {
                    if button(ui, "+ Audio", false)
                        .on_hover_text("Attach MP3 or WAV for local stem separation")
                        .clicked()
                    {
                        self.choose_media();
                    }
                    if self.ai_job.is_some() {
                        ui.spinner();
                        if ui.button("Cancel").clicked() {
                            self.ai_job = None;
                            self.status = "Stopped waiting; no edits applied".into();
                        }
                    } else {
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            let ready = !self.draft.trim().is_empty();
                            if ui
                                .add_enabled(
                                    ready,
                                    egui::Button::new(RichText::new("Send").color(BG).strong())
                                        .fill(ACCENT)
                                        .corner_radius(7.),
                                )
                                .on_hover_text("Send to Producer (⌘ Return)")
                                .clicked()
                                || (ready
                                    && editor.has_focus()
                                    && ctx.input(|i| {
                                        i.modifiers.command && i.key_pressed(egui::Key::Enter)
                                    }))
                            {
                                self.ask();
                            }
                        });
                    }
                });
            });
    }
    fn project_snapshot(&self) -> ProjectSnapshot {
        ProjectSnapshot {
            session: self.s.clone(),
            attachment: self.attachment.clone(),
            audio_id: self.audio_id,
        }
    }

    fn matches_project_snapshot(&self, snapshot: &ProjectSnapshot) -> bool {
        self.s == snapshot.session
            && self.audio_id == snapshot.audio_id
            && match (&self.attachment, &snapshot.attachment) {
                (Some(current), Some(saved)) => current.same_edit_state(saved),
                (None, None) => true,
                _ => false,
            }
    }

    fn save_project(&mut self, path: PathBuf) {
        if self.media_job.is_some() {
            self.project_job = Some(ProjectJob::WaitingToSave(path));
            self.status = "Save queued · waiting for separation".into();
        } else {
            self.start_project_save(path);
        }
    }

    fn start_project_save(&mut self, path: PathBuf) {
        let snapshot = self.project_snapshot();
        let samples = self.project_samples.clone();
        let (tx, rx) = mpsc::channel();
        self.project_job = Some(ProjectJob::Saving(rx));
        self.status = "Saving project…".into();
        std::thread::spawn(move || {
            let result = project::save(
                &path,
                snapshot.session.clone(),
                snapshot.attachment.as_ref(),
                &samples,
            )
            .map(|saved| ProjectEvent::Saved {
                requested: path,
                saved,
                snapshot,
            });
            let _ = tx.send(result);
        });
    }

    fn open_project(&mut self, path: PathBuf) {
        if self.project_job.is_some() {
            self.status = format!("Open queued · {}", path.display());
            self.queued_project_open = Some((path, self.project_snapshot()));
            self.close_after_save = false;
            return;
        }
        let before = self.project_snapshot();
        let rate = self.device.rate;
        let (tx, rx) = mpsc::channel();
        self.project_job = Some(ProjectJob::Opening(rx));
        self.status = "Opening project…".into();
        std::thread::spawn(move || {
            let result = project::load(&path, rate).map(|project| ProjectEvent::Opened {
                path,
                project,
                before,
            });
            let _ = tx.send(result);
        });
    }

    fn poll_project(&mut self, ctx: &egui::Context) {
        if self.media_job.is_none()
            && matches!(self.project_job, Some(ProjectJob::WaitingToSave(_)))
        {
            if let Some(ProjectJob::WaitingToSave(path)) = self.project_job.take() {
                self.start_project_save(path);
            }
        }
        let result = match &self.project_job {
            Some(ProjectJob::Saving(rx) | ProjectJob::Opening(rx)) => match rx.try_recv() {
                Ok(result) => Some(result),
                Err(mpsc::TryRecvError::Empty) => None,
                Err(mpsc::TryRecvError::Disconnected) => {
                    Some(Err("Project file operation stopped.".into()))
                }
            },
            _ => None,
        };
        let queued_open_changed = (result.is_some() || self.project_job.is_none())
            && self
                .queued_project_open
                .as_ref()
                .is_some_and(|(_, before)| !self.matches_project_snapshot(before));
        if queued_open_changed {
            self.queued_project_open = None;
        }
        if let Some(result) = result {
            self.project_job = None;
            match result {
                Ok(ProjectEvent::Saved {
                    requested,
                    saved,
                    snapshot,
                }) => {
                    let path = self.project_samples.remember_save(saved);
                    if Path::new(&self.project_path) == requested {
                        self.project_path = path.to_string_lossy().into_owned();
                    }
                    let description = match snapshot.attachment.as_ref().map(|a| a.stems.len()) {
                        Some(0) => " · original audio saved".into(),
                        Some(count) => format!(" · {count} stems saved"),
                        None => String::new(),
                    };
                    let unchanged = self.matches_project_snapshot(&snapshot);
                    let close = std::mem::take(&mut self.close_after_save);
                    self.status = format!("Saved {}{description}", path.display());
                    if unchanged {
                        if close {
                            self.queued_project_open = None;
                            ctx.send_viewport_cmd(egui::ViewportCommand::Close);
                        }
                    } else {
                        self.status.push_str(" · newer edits are still unsaved");
                    }
                }
                Ok(ProjectEvent::Opened { ref before, .. })
                    if !self.matches_project_snapshot(before) =>
                {
                    self.status =
                        "Current project changed while opening. Choose the file again to open it."
                            .into();
                }
                Ok(ProjectEvent::Opened { path, project, .. }) => {
                    self.stop(true);
                    self.detach_media();
                    self.rendered = None;
                    self.history = History::default();
                    self.pending = None;
                    self.ai_job = None;
                    self.s = project.session;
                    self.project_samples = project.samples;
                    self.selected_valid();
                    self.attachment = project.attachment;
                    if let Some(audio) = &self.attachment {
                        self.media_status = if audio.stems.is_empty() {
                            "Original audio restored".into()
                        } else {
                            format!("{} saved stems restored", audio.stems.len())
                        };
                        self.reveal_audio = true;
                    }
                    self.sync_media();
                    self.project_path = path.to_string_lossy().into_owned();
                    self.status = format!("Opened {}", path.display());
                }
                Err(error) => {
                    self.close_after_save = false;
                    self.status = error;
                }
            }
        }
        if queued_open_changed {
            self.status
                .push_str(" · queued open cancelled because the current project changed");
        }
        if self.project_job.is_none() {
            if let Some((path, _)) = self.queued_project_open.take() {
                self.open_project(path);
            }
        }
    }

    fn file_panel(&mut self, ctx: &egui::Context) {
        let mut open = self.files;
        egui::Window::new("Project files")
            .open(&mut open)
            .resizable(false)
            .show(ctx, |ui| {
                let before = self.s.clone();
                ui.label("Session title");
                ui.add(egui::TextEdit::singleline(&mut self.s.title).char_limit(160));
                self.changed(before);
                ui.label("Project path");
                ui.text_edit_singleline(&mut self.project_path);
                ui.horizontal(|ui| {
                    let available = self.project_job.is_none();
                    if ui.add_enabled(available, egui::Button::new("Save project")).clicked() {
                        self.save_project(PathBuf::from(&self.project_path));
                    }
                    if ui.button("Open project").clicked() {
                        self.open_project(PathBuf::from(&self.project_path));
                    }
                    #[cfg(target_os = "macos")]
                    if ui.button("Browse…").clicked() {
                        if let Some(path) = rfd::FileDialog::new()
                            .add_filter("Cadence projects", &["cadence", "json"])
                            .pick_file()
                        {
                            self.open_project(path);
                        }
                    }
                    if !available {
                        ui.spinner();
                    }
                    if matches!(self.project_job, Some(ProjectJob::WaitingToSave(_)))
                        && ui.button("Cancel queued save").clicked()
                    {
                        self.project_job = None;
                        self.close_after_save = false;
                        self.status = "Queued save cancelled".into();
                    }
                });
                ui.separator();
                ui.label("WAV export path");
                ui.text_edit_singleline(&mut self.export_path);
                if ui
                    .add_enabled(self.project_job.is_none(), egui::Button::new("Export stereo WAV"))
                    .clicked()
                {
                    let path = Path::new(&self.export_path);
                    let lanes = self
                        .attachment
                        .as_ref()
                        .map(Attachment::lanes)
                        .unwrap_or_default();
                    self.status = audio::export_mix(&self.s, &lanes, &self.project_samples, path)
                        .map(|_| format!("Exported {}", path.display()))
                        .unwrap_or_else(|e| e)
                }
                ui.separator();
                ui.label("Import your own WAV stem or instrumental");
                ui.text_edit_singleline(&mut self.import_path);
                if ui.button("Import at selected bar").clicked() {
                    let before = self.s.clone();
                    match self
                        .s
                        .import_wav(PathBuf::from(&self.import_path), self.bar)
                    {
                        Ok(id) => {
                            self.selected = id;
                            self.changed(before);
                            self.status = "Imported WAV as an audio track".into()
                        }
                        Err(e) => self.status = e,
                    }
                }
                label(
                    ui,
                    "A .cadence project file includes its stems, mixer settings, and imported WAV tracks.",
                );
            });
        self.files = open;
    }
}
impl eframe::App for Studio {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.poll(ctx);
        if let Some(path) = ctx.input(|i| i.raw.dropped_files.iter().find_map(|f| f.path.clone())) {
            match path.extension().and_then(|suffix| suffix.to_str()) {
                Some(suffix)
                    if suffix.eq_ignore_ascii_case("cadence")
                        || suffix.eq_ignore_ascii_case("json") =>
                {
                    self.open_project(path);
                }
                _ => self.attach_media(path),
            }
        }
        self.selected_valid();
        if !ctx.wants_keyboard_input() {
            if ctx.input(|i| i.key_pressed(egui::Key::Space)) {
                let playing = self.device.state.lock().map(|p| p.playing).unwrap_or(false);
                if playing {
                    self.stop(false)
                } else {
                    self.start_play()
                }
            }
            if ctx.input(|i| i.modifiers.command && i.key_pressed(egui::Key::Z)) {
                if ctx.input(|i| i.modifiers.shift) {
                    self.history.redo(&mut self.s);
                } else {
                    self.history.undo(&mut self.s);
                }
                self.selected_valid();
            }
        }
        egui::TopBottomPanel::top("header")
            .frame(
                egui::Frame::new()
                    .fill(PANEL)
                    .inner_margin(egui::Margin::symmetric(14, 9)),
            )
            .show(ctx, |ui| {
                ui.horizontal(|ui| {
                    ui.label(RichText::new("CADENCE").size(21.).strong().color(ACCENT));
                    label(ui, "STUDIO / 03");
                    ui.separator();
                    ui.label(RichText::new(&self.s.title).size(17.).strong());
                    if button(ui, "+ Attach audio", false).clicked() {
                        self.choose_media();
                    }
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        if button(ui, "Project files", false).clicked() {
                            self.files = true
                        }
                        if ui.button("Redo").clicked() {
                            self.history.redo(&mut self.s);
                            self.selected_valid()
                        }
                        if ui.button("Undo").clicked() {
                            self.history.undo(&mut self.s);
                            self.selected_valid()
                        }
                        label(ui, "RUST NATIVE");
                    });
                });
                ui.separator();
                ui.horizontal(|ui| {
                    let (playing, cursor) = self
                        .device
                        .state
                        .lock()
                        .map(|p| (p.playing, p.cursor))
                        .unwrap_or((false, 0));
                    if button(ui, if playing { "❚❚ Pause" } else { "▶ Play" }, playing).clicked()
                    {
                        if playing {
                            self.stop(false)
                        } else {
                            self.start_play()
                        }
                    }
                    if button(ui, "■ Stop", false).clicked() {
                        self.stop(true)
                    }
                    if button(ui, "↻ Loop", self.looping).clicked() {
                        self.looping = !self.looping;
                        if let Ok(mut p) = self.device.state.lock() {
                            p.looping = self.looping;
                        }
                    }
                    ui.separator();
                    let bar = self.bar_frames(playing);
                    ui.label(
                        RichText::new(format!(
                            "{:02}.{:02}",
                            cursor / bar + 1,
                            (cursor % bar) * 4 / bar + 1
                        ))
                        .font(egui::FontId::monospace(20.))
                        .color(ACCENT),
                    );
                    label(ui, "BAR.BEAT");
                });
            });
        egui::TopBottomPanel::bottom("status")
            .frame(
                egui::Frame::new()
                    .fill(PANEL)
                    .inner_margin(egui::Margin::symmetric(12, 6)),
            )
            .show(ctx, |ui| {
                ui.horizontal(|ui| {
                    ui.label(RichText::new("●").color(if self.device.available {
                        ACCENT
                    } else {
                        MUTED
                    }));
                    label(ui, &self.status);
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        label(
                            ui,
                            if self.device.available {
                                "Native audio connected"
                            } else {
                                "Export / UI mode"
                            },
                        )
                    });
                })
            });
        egui::SidePanel::right("ai")
            .resizable(true)
            .default_width(340.)
            .min_width(295.)
            .max_width(430.)
            .frame(egui::Frame::new().fill(PANEL).inner_margin(12))
            .show(ctx, |ui| self.ai_panel(ui, ctx));
        egui::CentralPanel::default()
            .frame(egui::Frame::new().fill(BG).inner_margin(14))
            .show(ctx, |ui| {
                let mut workspace = egui::ScrollArea::vertical()
                    .id_salt("workspace")
                    .auto_shrink([false, false]);
                if std::mem::take(&mut self.reveal_audio) {
                    workspace = workspace.vertical_scroll_offset(0.);
                }
                workspace.show(ui, |ui| {
                    self.timeline(ui);
                    ui.add_space(12.);
                    ui.horizontal(|ui| {
                        if button(ui, "Clip editor", !self.mixer).clicked() {
                            self.mixer = false
                        }
                        if button(ui, "Mixer", self.mixer).clicked() {
                            self.mixer = true
                        }
                        ui.separator();
                        label(ui, "Selected track · local changes are reversible");
                    });
                    if self.mixer {
                        self.mixing(ui)
                    } else {
                        self.editor(ui)
                    }
                });
            });
        if self.files {
            self.file_panel(ctx)
        }
        if self.media_path_open {
            let mut open = self.media_path_open;
            egui::Window::new("Attach audio")
                .open(&mut open)
                .show(ctx, |ui| {
                    label(ui, "MP3 or WAV path");
                    ui.text_edit_singleline(&mut self.media_path);
                    if ui.button("Attach and separate").clicked() {
                        let path = PathBuf::from(&self.media_path);
                        self.attach_media(path);
                        self.media_path_open = false;
                    }
                });
            self.media_path_open &= open;
        }
        if matches!(
            self.project_job,
            Some(ProjectJob::WaitingToSave(_) | ProjectJob::Saving(_))
        ) && ctx.input(|input| input.viewport().close_requested())
        {
            self.close_after_save = true;
            ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
        }
        self.poll_project(ctx);
    }
}
fn main() -> eframe::Result<()> {
    let args: Vec<String> = std::env::args().collect();
    if args.len() == 3 && args[1] == "--verify-provider" {
        let provider = match args[2].as_str() {
            "qwen" => Provider::Qwen,
            "openrouter" => Provider::OpenRouter,
            "openai" => Provider::OpenAI,
            "grok" => Provider::Grok,
            _ => Provider::Studio,
        };
        let cfg = ProviderSettings::new(provider);
        let session = Session::default();
        match ai::ask(
            &cfg,
            &session,
            "Set tempo to exactly 124 BPM. Do not change anything else.",
            serde_json::Value::Null,
        ) {
            Ok(plan) => {
                let after = ai::apply_plan(&session, &plan).expect("invalid verification plan");
                if after.bpm != 124.0 {
                    eprintln!("Provider returned a plan but did not apply requested tempo");
                    std::process::exit(2)
                }
                println!(
                    "{} / {}: verified structured tempo tool, {} actions",
                    provider.label(),
                    cfg.model,
                    plan.actions.len()
                );
            }
            Err(e) => {
                eprintln!("Provider check failed: {e}");
                std::process::exit(1)
            }
        }
        return Ok(());
    }
    if args.len() == 3 && args[1] == "--bounce" {
        audio::export(&Session::default(), Path::new(&args[2])).expect("bounce failed");
        return Ok(());
    }
    let opts = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("Cadence Studio")
            .with_inner_size([1440., 880.])
            .with_min_inner_size([1040., 700.]),
        ..Default::default()
    };
    eframe::run_native(
        "Cadence Studio",
        opts,
        Box::new(|cc| Ok(Box::new(Studio::new(cc)))),
    )
}
