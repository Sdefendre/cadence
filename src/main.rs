mod ai;
mod audio;
mod media;
mod session;
use ai::{Plan, Provider, ProviderSettings};
use audio::{frames_per_bar, AudioDevice};
use eframe::egui::{self, Align2, Color32, Pos2, Rect, RichText, Sense, Stroke, StrokeKind, Vec2};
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
fn draw_waveform(
    ui: &mut egui::Ui,
    a: &media::ClipAudio,
    cursor: usize,
    color: Color32,
    height: f32,
) {
    let (r, _) = ui.allocate_exact_size(
        Vec2::new(ui.available_width().max(20.), height),
        Sense::hover(),
    );
    ui.painter().rect_filled(r, 6., BG);
    let mid = r.center().y;
    let n = a.peaks.len();
    let w = r.width() / n as f32;
    for (i, v) in a.peaks.iter().enumerate() {
        let h = v.min(1.) * r.height() * 0.45;
        let x = r.left() + (i as f32 + 0.5) * w;
        ui.painter().line_segment(
            [Pos2::new(x, mid - h), Pos2::new(x, mid + h)],
            Stroke::new(w.max(1.), color),
        );
    }
    let x = r.left() + r.width() * (cursor.min(a.frames()) as f32 / a.frames() as f32);
    ui.painter().line_segment(
        [Pos2::new(x, r.top()), Pos2::new(x, r.bottom())],
        Stroke::new(1.5_f32, ACCENT),
    );
}
struct Attachment {
    name: String,
    source: media::ClipAudio,
    stems: Vec<media::Lane>,
    source_mix: bool,
}
impl Attachment {
    fn lanes(&self) -> Vec<media::Lane> {
        if self.source_mix || self.stems.is_empty() {
            vec![media::Lane::new("Original mix", self.source.clone())]
        } else {
            self.stems.clone()
        }
    }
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
    requested_bar: Option<usize>,
    status: String,
    settings: bool,
    mixer: bool,
    piano: bool,
    files: bool,
    project_path: String,
    export_path: String,
    import_path: String,
    attachment: Option<Attachment>,
    media_job: Option<Receiver<media::MediaEvent>>,
    media_cancel: Option<std::sync::Arc<std::sync::atomic::AtomicBool>>,
    media_view: bool,
    media_status: String,
    media_progress: Option<f32>,
    media_path_open: bool,
    media_path: String,
}
impl Studio {
    fn new(cc: &eframe::CreationContext<'_>) -> Self {
        style(cc);
        Self{s:Session::default(),history:History::default(),selected:1,bar:0,note:0,new_instrument:Instrument::Bass,provider:ProviderSettings::new(Provider::Qwen),provider_cache:Default::default(),discovered:vec![],models_job:None,chat:vec![("Cadence".into(),"Your session is ready. Ask me to write an original beat, add a bass phrase, or change the arrangement. I’ll propose editable changes.".into())],draft:String::new(),pending:None,ai_job:None,device:AudioDevice::open(),render_job:None,rendered:None,looping:true,requested_bar:None,status:"Ready · 16-step clips · 4/4".into(),settings:false,mixer:false,piano:false,files:false,project_path:"night-sketch.cadence.json".into(),export_path:"night-sketch.wav".into(),import_path:String::new(),attachment:None,media_job:None,media_cancel:None,media_view:false,media_status:"Attach MP3 or WAV".into(),media_progress:None,media_path_open:false,media_path:String::new()}
    }
    fn media_intent(&mut self, prompt: &str) -> bool {
        let text = prompt.to_lowercase();
        let Some(a) = &mut self.attachment else {
            return false;
        };
        let action = if (text.contains("instrumental mix")
            || text.contains("just instrumental")
            || text.contains("without vocal")
            || text.contains("pause the vocal")
            || (text.contains("mute vocal") && !text.contains("unmute vocal"))
            || text.contains("remove vocal"))
        {
            Some(("vocals", 0))
        } else if text.contains("all stems")
            || text.contains("vocals back")
            || text.contains("unmute vocal")
        {
            Some(("all", 1))
        } else if text.contains("original mix") || text.contains("play original") {
            Some(("original", 2))
        } else {
            ["vocals", "drums", "bass", "guitar", "piano", "other"]
                .into_iter()
                .find_map(|n| {
                    if text.contains(&format!("solo {n}")) || text.contains(&format!("isolate {n}"))
                    {
                        Some((n, 3))
                    } else if text.contains(&format!("mute {n}")) {
                        Some((n, 0))
                    } else {
                        None
                    }
                })
        };
        let Some((name, op)) = action else {
            return false;
        };
        if a.stems.is_empty() && op != 2 {
            self.chat.push((
                "Cadence".into(),
                "I’m still waiting for the local stem model. The original can play now.".into(),
            ));
            return true;
        }
        a.source_mix = op == 2;
        for l in &mut a.stems {
            match op {
                0 => {
                    if l.name == name {
                        l.mute = true;
                    }
                    l.solo = false;
                }
                1 => {
                    l.mute = false;
                    l.solo = false;
                }
                3 => {
                    l.solo = l.name == name;
                    l.mute = false;
                }
                _ => {}
            }
        }
        let answer = match op {
            0 => format!("Muted {name}; remaining stems are audible."),
            1 => "All stems enabled.".into(),
            2 => "Switched to original mix.".into(),
            _ => format!("Soloed {name}."),
        };
        self.media_status = answer.clone();
        self.chat.push(("Cadence".into(), answer));
        self.media_view = true;
        self.sync_media();
        true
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
        self.rendered = None;
        self.attachment = None;
        self.media_view = true;
        self.media_progress = None;
        if let Ok(mut p) = self.device.state.lock() {
            p.samples.clear();
            p.lanes.clear();
        }
        let (tx, rx) = mpsc::channel();
        let cancel = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        self.media_cancel = Some(cancel.clone());
        self.media_job = Some(rx);
        self.media_status = "Decoding local audio…".into();
        media::load_and_separate(path, self.device.rate, tx, cancel);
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
        for e in events {
            match e {
                media::MediaEvent::Decoded { path, source } => {
                    let name = path
                        .file_name()
                        .and_then(|n| n.to_str())
                        .unwrap_or("Audio attachment")
                        .to_owned();
                    self.chat.push(("Cadence".into(),format!("Attached {}. You can play the original mix while I separate it locally.",name)));
                    self.attachment = Some(Attachment {
                        name,
                        source,
                        stems: vec![],
                        source_mix: true,
                    });
                    self.media_status = "Original mix ready · separating…".into();
                }
                media::MediaEvent::Progress { label, fraction } => {
                    self.media_status = label;
                    self.media_progress = fraction
                }
                media::MediaEvent::Separated(stems) => {
                    if let Some(a) = &mut self.attachment {
                        a.stems = stems;
                        a.source_mix = false;
                    }
                    self.sync_media();
                    self.media_job = None;
                    self.media_cancel = None;
                    self.media_progress = Some(1.);
                    self.media_status =
                        "6 stems ready · mute vocals for an instrumental mix".into();
                    self.chat.push(("Cadence".into(),"Separation finished: vocals, drums, bass, guitar, piano and other. Use M or S on each stem; the original remains available for comparison.".into()));
                }
                media::MediaEvent::Failed(e) => {
                    self.media_job = None;
                    self.media_cancel = None;
                    self.media_progress = None;
                    self.media_status = e.clone();
                    self.chat.push(("Stem Lab".into(), e));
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
    }
    fn sync_media(&mut self) {
        if let Some(a) = &self.attachment {
            if let Ok(mut p) = self.device.state.lock() {
                if !p.lanes.is_empty() {
                    p.lanes = a.lanes();
                    p.cursor = p.cursor.min(p.frames());
                }
            }
        }
    }
    fn play_media(&mut self) {
        if !self.device.available {
            self.media_status = self.device.error.clone();
            return;
        }
        let Some(a) = &self.attachment else {
            self.media_status = "Attach audio first".into();
            return;
        };
        self.render_job = None;
        self.rendered = None;
        if let Ok(mut p) = self.device.state.lock() {
            if p.lanes.is_empty() {
                p.cursor = 0;
            }
            p.samples.clear();
            p.lanes = a.lanes();
            if p.cursor >= p.frames() {
                p.cursor = 0;
            }
            p.playing = true;
            p.looping = self.looping;
        }
    }
    fn media_panel(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.label(RichText::new("Stem Lab").size(24.).strong());
            ui.label(RichText::new("LOCAL AUDIO").size(11.).color(ACCENT));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if button(ui, "+ Attach audio", false).clicked() {
                    self.choose_media();
                }
            });
        });
        label(ui,"Listen, isolate and mix your own audio. Neural inference runs locally; nothing is uploaded.");
        if self.media_job.is_some() {
            egui::Frame::new()
                .fill(PANEL)
                .corner_radius(8.)
                .inner_margin(12)
                .show(ui, |ui| {
                    ui.horizontal(|ui| {
                        ui.spinner();
                        ui.label(self.media_status.clone());
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            if ui.button("Cancel").clicked() {
                                if let Some(c) = &self.media_cancel {
                                    c.store(true, std::sync::atomic::Ordering::Relaxed);
                                }
                                self.media_status =
                                    "Cancelling after current inference chunk…".into();
                            }
                        });
                    });
                    if let Some(p) = self.media_progress {
                        ui.add(egui::ProgressBar::new(p).show_percentage());
                    }
                });
        } else {
            label(ui, &self.media_status)
        }
        let Some(a) = &mut self.attachment else {
            egui::Frame::new()
                .fill(PANEL)
                .stroke(Stroke::new(1.0_f32, BORDER))
                .corner_radius(14.)
                .inner_margin(32)
                .show(ui, |ui| {
                    ui.vertical_centered(|ui| {
                        ui.add_space(50.);
                        ui.label(RichText::new("♫").size(46.).color(ACCENT));
                        ui.label(RichText::new("Drop an MP3 or WAV here").size(21.).strong());
                        label(ui, "or choose a file with the attachment button");
                        ui.add_space(50.);
                    });
                });
            return;
        };
        let mut play = false;
        let mut pause = false;
        let mut sync = false;
        let mut export = None;
        let (playing, mut cursor) = self
            .device
            .state
            .lock()
            .map(|p| {
                (
                    p.playing && !p.lanes.is_empty(),
                    if p.lanes.is_empty() { 0 } else { p.cursor },
                )
            })
            .unwrap_or((false, 0));
        egui::Frame::new()
            .fill(PANEL)
            .stroke(Stroke::new(1.0_f32, BORDER))
            .corner_radius(10.)
            .inner_margin(14)
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.vertical(|ui| {
                        ui.label(RichText::new(&a.name).size(18.).strong());
                        label(
                            ui,
                            format!(
                                "{:.1} seconds · stereo · {:.1} kHz",
                                a.source.seconds(),
                                a.source.rate as f32 / 1000.
                            ),
                        );
                    });
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        if button(ui, if playing { "Pause" } else { "Play" }, playing).clicked() {
                            if playing {
                                pause = true
                            } else {
                                play = true
                            }
                        }
                        if !a.stems.is_empty() {
                            if button(
                                ui,
                                if a.source_mix {
                                    "Original mix"
                                } else {
                                    "Separated mix"
                                },
                                !a.source_mix,
                            )
                            .clicked()
                            {
                                a.source_mix = !a.source_mix;
                                sync = true
                            }
                        }
                    });
                });
                draw_waveform(ui, &a.source, cursor, Color32::from_rgb(116, 207, 178), 74.);
                let r =
                    ui.add(egui::Slider::new(&mut cursor, 0..=a.source.frames()).show_value(false));
                if r.changed() {
                    if let Ok(mut p) = self.device.state.lock() {
                        if p.lanes.is_empty() {
                            p.samples.clear();
                            p.lanes = a.lanes();
                        }
                        p.cursor = cursor.min(a.source.frames());
                    }
                }
                label(
                    ui,
                    format!(
                        "{:02}:{:02} / {:02}:{:02}",
                        cursor / a.source.rate as usize / 60,
                        cursor / a.source.rate as usize % 60,
                        a.source.seconds() as usize / 60,
                        a.source.seconds() as usize % 60
                    ),
                );
            });
        ui.add_space(8.);
        if a.stems.is_empty() {
            label(
                ui,
                "Original mix is playable. Separate stems appear here when the model finishes.",
            );
        } else {
            ui.horizontal(|ui| {
                title(ui, "Stems");
                label(ui, "6 neural estimates · synchronized in time");
                if button(ui, "Instrumental", false).clicked() {
                    a.source_mix = false;
                    for lane in &mut a.stems {
                        lane.mute = lane.name == "vocals";
                        lane.solo = false;
                    }
                    sync = true;
                }
                if button(ui, "All stems", false).clicked() {
                    a.source_mix = false;
                    for lane in &mut a.stems {
                        lane.mute = false;
                        lane.solo = false;
                    }
                    sync = true;
                }
            });
            egui::ScrollArea::vertical()
                .id_salt("stem-lanes")
                .max_height(460.)
                .show(ui, |ui| {
                    for (i, lane) in a.stems.iter_mut().enumerate() {
                        let color = stem_color(&lane.name);
                        let mut click_export = false;
                        egui::Frame::new()
                            .fill(PANEL)
                            .stroke(Stroke::new(1.0_f32, BORDER))
                            .inner_margin(8)
                            .corner_radius(7.)
                            .show(ui, |ui| {
                                ui.horizontal(|ui| {
                                    ui.allocate_ui(Vec2::new(132., 54.), |ui| {
                                        ui.label(
                                            RichText::new(lane.name.to_uppercase())
                                                .color(color)
                                                .strong(),
                                        );
                                        ui.horizontal(|ui| {
                                            if button(ui, "M", lane.mute)
                                                .on_hover_text("Mute this stem")
                                                .clicked()
                                            {
                                                lane.mute = !lane.mute;
                                                sync = true;
                                            }
                                            if button(ui, "S", lane.solo)
                                                .on_hover_text("Solo this stem")
                                                .clicked()
                                            {
                                                lane.solo = !lane.solo;
                                                sync = true;
                                            }
                                        });
                                    });
                                    let controls_width = 132.;
                                    let spacing = ui.spacing().item_spacing.x;
                                    let w =
                                        (ui.available_width() - controls_width - spacing).max(20.);
                                    ui.allocate_ui_with_layout(
                                        Vec2::new(w, 48.),
                                        egui::Layout::top_down(egui::Align::Min),
                                        |ui| {
                                            ui.set_width(w);
                                            draw_waveform(
                                                ui,
                                                &lane.audio,
                                                cursor,
                                                color.gamma_multiply(if lane.mute {
                                                    0.35
                                                } else {
                                                    1.0
                                                }),
                                                48.,
                                            );
                                        },
                                    );
                                    ui.vertical(|ui| {
                                        ui.spacing_mut().slider_width = 72.;
                                        ui.add(egui::Slider::new(&mut lane.gain, 0.0..=1.5))
                                            .on_hover_text("Stem gain");
                                        if ui.small_button("Export WAV").clicked() {
                                            click_export = true;
                                        }
                                    });
                                    if ui.input(|i| i.pointer.any_released()) {
                                        sync = true;
                                    }
                                });
                            });
                        if click_export {
                            export = Some(i)
                        }
                    }
                });
            label(ui,"Separation is approximate; instruments not covered by dedicated stems remain in Other.");
        }
        if sync {
            self.sync_media()
        }
        if pause {
            self.stop(false)
        }
        if play {
            self.play_media()
        }
        if let Some(i) = export {
            #[cfg(target_os = "macos")]
            if let Some(path) = rfd::FileDialog::new()
                .set_file_name(format!(
                    "{}.wav",
                    self.attachment.as_ref().unwrap().stems[i].name
                ))
                .save_file()
            {
                let lane = &self.attachment.as_ref().unwrap().stems[i];
                self.media_status = media::write_wav(&lane.audio, &path)
                    .map(|_| "Stem exported".into())
                    .unwrap_or_else(|e| e);
            }
            #[cfg(not(target_os = "macos"))]
            {
                let _ = i;
                self.media_status = "Export dialog is available on macOS.".into();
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
    fn start_play(&mut self) {
        if self.media_view {
            self.play_media();
            return;
        }
        if !self.device.available {
            self.status = self.device.error.clone();
            return;
        }
        if self.render_job.is_some() {
            return;
        }
        if self.rendered.as_ref() == Some(&self.s) {
            if let Ok(mut p) = self.device.state.lock() {
                if p.cursor >= p.samples.len() / 2 {
                    p.cursor = 0
                }
                p.playing = true;
                p.looping = self.looping;
            }
            return;
        }
        let (tx, rx) = mpsc::channel();
        let s = self.s.clone();
        let rate = self.device.rate;
        self.render_job = Some(rx);
        self.status = "Preparing audio…".into();
        std::thread::spawn(move || {
            let result = audio::render(&s, rate).map(|v| (s, v));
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
        if self.media_intent(&prompt) {
            return;
        }
        self.pending = None;
        let s = self.s.clone();
        let cfg = self.provider.clone();
        let (tx, rx) = mpsc::channel();
        self.ai_job = Some(rx);
        self.status = format!("Asking {}…", cfg.provider.label());
        std::thread::spawn(move || {
            let result = ai::ask(&cfg, &s, &prompt).map(|plan| (s, plan));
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
                            self.chat.push(("Cadence".into(), plan.reply.clone()));
                            self.status =
                                format!("{} proposed edits · review and apply", plan.actions.len());
                            self.pending = Some((base, plan));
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
                                p.lanes.clear();
                                p.samples = samples;
                                p.cursor = self
                                    .requested_bar
                                    .take()
                                    .map(|b| b * frames_per_bar(s.bpm, self.device.rate))
                                    .unwrap_or(p.cursor)
                                    .min(p.samples.len() / 2 - 1);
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
        if self.media_job.is_some()
            || self.models_job.is_some()
            || self.ai_job.is_some()
            || self.render_job.is_some()
            || self.device.state.lock().map(|p| p.playing).unwrap_or(false)
        {
            ctx.request_repaint_after(Duration::from_millis(32));
        }
    }
    fn timeline(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            title(ui, "ARRANGEMENT");
            label(
                ui,
                format!(
                    "{} tracks · {} bars · {} events",
                    self.s.tracks.len(),
                    self.s.bars,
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
        let head = 176.0;
        let cell = ((ui.available_width() - head - 18.) / self.s.bars as f32).clamp(42., 100.);
        let w = head + cell * self.s.bars as f32;
        let (cursor, playing) = self
            .device
            .state
            .lock()
            .map(|p| (p.cursor, p.playing))
            .unwrap_or((0, false));
        let position = cursor as f32 / frames_per_bar(self.s.bpm, self.device.rate).max(1) as f32;
        egui::Frame::new()
            .fill(PANEL)
            .stroke(Stroke::new(1.0_f32, BORDER))
            .corner_radius(7.0)
            .inner_margin(6)
            .show(ui, |ui| {
                egui::ScrollArea::both()
                    .id_salt("arrange")
                    .max_height(310.)
                    .show(ui, |ui| {
                        ui.set_min_width(w);
                        ui.horizontal(|ui| {
                            ui.allocate_ui(Vec2::new(head - 6., 25.), |ui| {
                                label(ui, "TRACK / INSTRUMENT")
                            });
                            for b in 0..self.s.bars {
                                let (rect, res) = ui
                                    .allocate_exact_size(Vec2::new(cell - 6., 25.), Sense::click());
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
                                if res.clicked() {
                                    self.bar = b;
                                    if self.rendered.as_ref() == Some(&self.s) {
                                        if let Ok(mut p) = self.device.state.lock() {
                                            p.cursor =
                                                (b * frames_per_bar(self.s.bpm, self.device.rate))
                                                    .min(p.samples.len() / 2);
                                        }
                                    }
                                }
                            }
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
                                let (r, res) = ui
                                    .allocate_exact_size(Vec2::new(head - 6., 52.), Sense::click());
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
                                    r.min + Vec2::new(12., 11.),
                                    Align2::LEFT_TOP,
                                    &t.name,
                                    egui::FontId::proportional(14.),
                                    TEXT,
                                );
                                ui.painter().text(
                                    r.min + Vec2::new(12., 32.),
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
                                let m = Rect::from_min_size(
                                    Pos2::new(r.right() - 50., r.top() + 25.),
                                    Vec2::new(20., 20.),
                                );
                                let so = m.translate(Vec2::new(23., 0.));
                                for (rect, letter, on) in
                                    [(m, "M", &mut t.mute), (so, "S", &mut t.solo)]
                                {
                                    let rr = ui.interact(
                                        rect,
                                        ui.id().with((id, letter)),
                                        Sense::click(),
                                    );
                                    ui.painter().rect_filled(
                                        rect,
                                        3.,
                                        if *on { color } else { BG },
                                    );
                                    ui.painter().text(
                                        rect.center(),
                                        Align2::CENTER_CENTER,
                                        letter,
                                        egui::FontId::monospace(11.),
                                        if *on { BG } else { MUTED },
                                    );
                                    if rr.clicked() {
                                        *on = !*on
                                    }
                                }
                                for b in 0..bars {
                                    let (r, res) = ui.allocate_exact_size(
                                        Vec2::new(cell - 6., 52.),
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
                                    if playing && position.floor() as usize == b {
                                        let x = r.left() + (position.fract() * r.width());
                                        ui.painter().line_segment(
                                            [Pos2::new(x, r.top()), Pos2::new(x, r.bottom())],
                                            Stroke::new(1.5_f32, Color32::WHITE),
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
                        if let Some(id) = remove {
                            let before = self.s.clone();
                            self.s.tracks.retain(|t| t.id != id);
                            self.changed(before);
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
                                    format!("{} separate stems", count)
                                } else {
                                    "Audio attached locally".into()
                                },
                            );
                        });
                    });
                    if ui.button("Open stem lab").clicked() {
                        show = true;
                    }
                });
            if show {
                self.media_view = true;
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
                        RichText::new(format!("{} EDITS READY", plan.actions.len()))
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
                        egui::Button::new(RichText::new("Apply edits").color(BG)).fill(ACCENT),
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
                                    self.bar = (*b - 1).min(self.s.bars - 1);
                                    self.requested_bar = Some(self.bar);
                                    if self.rendered.as_ref() == Some(&self.s) {
                                        if let Ok(mut p) = self.device.state.lock() {
                                            p.cursor = (self.bar
                                                * frames_per_bar(self.s.bpm, self.device.rate))
                                            .min(p.samples.len() / 2);
                                        }
                                    }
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
                ui.label("Session path");
                ui.text_edit_singleline(&mut self.project_path);
                ui.horizontal(|ui| {
                    if ui.button("Save session").clicked() {
                        self.status = self
                            .s
                            .save(Path::new(&self.project_path))
                            .map(|_| format!("Saved {}", self.project_path))
                            .unwrap_or_else(|e| e)
                    }
                    if ui.button("Open session").clicked() {
                        match Session::load(Path::new(&self.project_path)) {
                            Ok(s) => {
                                let before = self.s.clone();
                                self.s = s;
                                self.changed(before);
                                self.stop(true);
                                self.status = "Session opened".into()
                            }
                            Err(e) => self.status = e,
                        }
                    }
                });
                ui.separator();
                ui.label("WAV export path");
                ui.text_edit_singleline(&mut self.export_path);
                if ui.button("Export stereo WAV").clicked() {
                    let path = Path::new(&self.export_path);
                    self.status = audio::export(&self.s, path)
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
                    "Project JSON references imported audio by local file path; keep those files.",
                );
            });
        self.files = open;
    }
}
impl eframe::App for Studio {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.poll(ctx);
        if let Some(path) = ctx.input(|i| i.raw.dropped_files.iter().find_map(|f| f.path.clone())) {
            self.attach_media(path);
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
                    if button(ui, "Arrangement", !self.media_view).clicked() {
                        self.media_view = false;
                        self.stop(true);
                    }
                    if button(ui, "Stem Lab", self.media_view).clicked() {
                        self.media_view = true;
                        self.stop(true);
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
                let before = self.s.clone();
                let (playing, cursor) = self
                    .device
                    .state
                    .lock()
                    .map(|p| (p.playing, p.cursor))
                    .unwrap_or((false, 0));
                ui.horizontal(|ui| {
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
                    let bar = frames_per_bar(self.s.bpm, self.device.rate).max(1);
                    ui.label(
                        RichText::new(format!(
                            "{:02}.{:02}",
                            if self.media_view {
                                cursor / self.device.rate as usize / 60
                            } else {
                                cursor / bar + 1
                            },
                            if self.media_view {
                                cursor / self.device.rate as usize % 60
                            } else {
                                (cursor % bar) * 4 / bar + 1
                            }
                        ))
                        .font(egui::FontId::monospace(20.))
                        .color(ACCENT),
                    );
                    label(
                        ui,
                        if self.media_view {
                            "MIN.SEC"
                        } else {
                            "BAR.BEAT"
                        },
                    );
                    ui.separator();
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
                                .suffix(" bars"),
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
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        label(ui, "44.1 kHz WAV / stereo");
                    });
                });
                self.changed(before);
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
                if self.media_view {
                    self.media_panel(ui);
                    return;
                }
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
