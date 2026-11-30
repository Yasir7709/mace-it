//! Lumina desktop preview.
//!
//! A phone-sized window that mirrors the iPhone app's screens (Imagine feed,
//! composer, settings sheet, Models & LoRAs, Gallery, full-screen viewer) with
//! the same placeholder "preview engine", so the design can be checked on a
//! computer. The real product is the Swift/SwiftUI project next to this folder.
//!
//! `--screenshot <file.png>`: start normally, draw ~120 frames, save the window
//! picture to that file and exit.

mod engine;
mod icons;
mod screens;
mod widgets;

use eframe::egui::{self, ColorImage, TextureHandle, TextureOptions};
use engine::{stable_hash, FakePainter};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver};
use std::sync::Arc;
use std::time::{Duration, Instant};
use widgets::{fmt_cfg, save_png};

// ---------------------------------------------------------------------------
// Settings (same fields and ranges as the iPhone app)

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Sampler {
    EulerA,
    Euler,
    Ddim,
    DpmPP2M,
    DpmPP2MKarras,
    Pndm,
}

impl Sampler {
    pub const ALL: [Sampler; 6] = [
        Sampler::EulerA,
        Sampler::Euler,
        Sampler::Ddim,
        Sampler::DpmPP2M,
        Sampler::DpmPP2MKarras,
        Sampler::Pndm,
    ];
    pub fn name(self) -> &'static str {
        match self {
            Sampler::EulerA => "Euler A",
            Sampler::Euler => "Euler",
            Sampler::Ddim => "DDIM",
            Sampler::DpmPP2M => "DPM++ 2M",
            Sampler::DpmPP2MKarras => "DPM++ 2M Karras",
            Sampler::Pndm => "PNDM",
        }
    }
}

#[derive(Clone)]
pub struct Settings {
    pub steps: u32,
    pub cfg: f32,
    pub strength: f32,
    pub width: u32,
    pub height: u32,
    pub sampler: Sampler,
    pub batch: u32,
    pub negative: String,
    pub seed: i64,
    pub clip_skip: u32,
    pub tiled_vae: bool,
    pub hires: bool,
    pub keep_in_memory: bool,
    pub prefer_coreml: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            steps: 20,
            cfg: 7.0,
            strength: 0.65,
            width: 512,
            height: 768,
            sampler: Sampler::EulerA,
            batch: 1,
            negative: String::new(),
            seed: -1,
            clip_skip: 1,
            tiled_vae: false,
            hires: false,
            keep_in_memory: true,
            prefer_coreml: true,
        }
    }
}

pub const SIZE_PRESETS: [(u32, u32); 5] =
    [(512, 512), (512, 640), (640, 512), (512, 768), (768, 512)];
pub const ASPECTS: [(&str, u32, u32); 5] = [
    ("2:3", 512, 768),
    ("3:2", 768, 512),
    ("1:1", 512, 512),
    ("9:16", 448, 768),
    ("16:9", 768, 448),
];

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Tab {
    Imagine,
    Chat,
    Models,
    Gallery,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Generate,
    Edit,
}

impl Mode {
    pub fn name(self) -> &'static str {
        match self {
            Mode::Generate => "Generate",
            Mode::Edit => "Edit Picture",
        }
    }
}

// ---------------------------------------------------------------------------
// Generation state

pub enum EngineMsg {
    Started {
        job: usize,
    },
    Progress {
        job: usize,
        step: u32,
        total: u32,
        preview: ColorImage,
    },
    Finished {
        job: usize,
        image: ColorImage,
        seed: u32,
        secs: f32,
    },
    Done,
}

pub struct Job {
    pub seed: u32,
    pub step: u32,
    pub total: u32,
    pub preview: Option<TextureHandle>,
    pub started: Option<Instant>,
    pub done: bool,
}

pub struct Generation {
    pub prompt: String,
    pub info: String,
    pub width: u32,
    pub height: u32,
    pub jobs: Vec<Job>,
    pub rx: Receiver<EngineMsg>,
    pub cancel: Arc<AtomicBool>,
    pub settings: Settings,
    pub mode: Mode,
}

pub struct Item {
    pub tex: TextureHandle,
    pub image: Arc<ColorImage>,
    pub prompt: String,
    pub width: u32,
    pub height: u32,
    pub steps: u32,
    pub cfg: f32,
    pub sampler: Sampler,
    pub seed: u32,
    pub mode: Mode,
    pub secs: f32,
    pub negative: String,
}

pub struct LuminaPreview {
    pub tab: Tab,
    pub prompt: String,
    pub focused: bool,
    pub mode: Mode,
    pub attached: Option<(TextureHandle, Arc<ColorImage>)>,
    pub settings: Settings,
    pub show_settings: bool,
    pub settings_advanced: bool,
    pub items: Vec<Item>,
    pub generation: Option<Generation>,
    pub viewer: Option<usize>,
    pub viewer_info: bool,
    pub toast: Option<(String, Instant)>,
    pub recent: Vec<(TextureHandle, Arc<ColorImage>)>,
    pub seed_text: String,
    screenshot: Option<PathBuf>,
    frames: u64,
    shot_requested: bool,
    started_demo: bool,
    pub scroll_chip: bool,
}

fn finished_image(prompt: &str, seed: u32, w: usize, h: usize) -> ColorImage {
    FakePainter::new(prompt, seed).render(w, h, 1.0, None)
}

impl LuminaPreview {
    fn new(cc: &eframe::CreationContext<'_>, screenshot: Option<PathBuf>) -> Self {
        let ctx = &cc.egui_ctx;
        ctx.set_visuals(egui::Visuals::dark());
        ctx.style_mut(|s| {
            s.visuals.panel_fill = widgets::BG;
            s.visuals.window_fill = widgets::GLASS;
            s.visuals.extreme_bg_color = egui::Color32::from_rgb(20, 20, 22);
            s.visuals.selection.bg_fill = egui::Color32::from_rgb(90, 90, 96);
            s.spacing.item_spacing = egui::Vec2::new(8.0, 8.0);
            s.spacing.slider_width = 300.0;
        });

        // Sample images so the preview feed isn't empty (the iPhone app starts empty).
        let samples: [(&str, u32, u32, u32); 5] = [
            ("a lighthouse at dusk, oil painting", 512, 768, 11),
            ("neon city street in the rain", 512, 512, 23),
            ("misty mountains, morning light", 768, 512, 37),
            ("portrait of a fox astronaut", 512, 768, 41),
            ("tropical lagoon, watercolor", 512, 640, 58),
        ];
        let mut items = Vec::new();
        for (p, w, h, seed) in samples {
            let img = Arc::new(finished_image(p, seed, (w / 2) as usize, (h / 2) as usize));
            let tex = ctx.load_texture(
                format!("sample{seed}"),
                (*img).clone(),
                TextureOptions::LINEAR,
            );
            items.push(Item {
                tex,
                image: img,
                prompt: p.to_string(),
                width: w,
                height: h,
                steps: 20,
                cfg: 7.0,
                sampler: Sampler::EulerA,
                seed,
                mode: Mode::Generate,
                secs: 2.2,
                negative: String::new(),
            });
        }
        // Stand-ins for the iPhone's recent photos strip.
        let mut recent = Vec::new();
        for i in 0..7u32 {
            let img = Arc::new(finished_image("recent photo", 100 + i * 7, 96, 96));
            let tex =
                ctx.load_texture(format!("recent{i}"), (*img).clone(), TextureOptions::LINEAR);
            recent.push((tex, img));
        }

        LuminaPreview {
            tab: match std::env::var("PREVIEW_TAB").as_deref() { Ok("models") => Tab::Models, Ok("chat") => Tab::Chat, _ => Tab::Imagine },
            prompt: String::new(),
            focused: false,
            mode: Mode::Generate,
            attached: None,
            settings: Settings::default(),
            show_settings: false,
            settings_advanced: false,
            items,
            generation: None,
            viewer: None,
            viewer_info: false,
            toast: None,
            recent,
            seed_text: "-1".into(),
            screenshot,
            frames: 0,
            shot_requested: false,
            started_demo: false,
            scroll_chip: true,
        }
    }

    pub fn show_toast(&mut self, text: &str) {
        self.toast = Some((text.to_string(), Instant::now()));
    }

    pub fn stop_generation(&mut self) {
        if let Some(g) = &self.generation {
            g.cancel.store(true, Ordering::Relaxed);
        }
    }

    pub fn start_generation(&mut self, ctx: &egui::Context) {
        if self.generation.is_some() {
            return;
        }
        let text = self.prompt.trim().to_string();
        if text.is_empty() {
            return;
        }
        if self.mode == Mode::Edit && self.attached.is_none() {
            self.show_toast("Attach a photo first, or switch to Generate");
            return;
        }
        let s = self.settings.clone();
        let base_seed: u32 = if s.seed < 0 {
            (stable_hash(&format!("{:?}", Instant::now())) & 0xFFFF_FFFF) as u32
        } else {
            s.seed as u32
        };
        let jobs: Vec<Job> = (0..s.batch)
            .map(|i| Job {
                seed: base_seed.wrapping_add(i),
                step: 0,
                total: s.steps,
                preview: None,
                started: None,
                done: false,
            })
            .collect();
        let input = if self.mode == Mode::Edit {
            self.attached.as_ref().map(|(_, img)| img.clone())
        } else {
            None
        };
        let seeds: Vec<u32> = jobs.iter().map(|j| j.seed).collect();
        let (tx, rx) = channel();
        let cancel = Arc::new(AtomicBool::new(false));
        let cancel2 = cancel.clone();
        let ctx2 = ctx.clone();
        let prompt2 = text.clone();
        let s2 = s.clone();
        // Work happens off the UI thread, like the iPhone app.
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(250)); // "loading model"
            let keep = 1.0 - s2.strength as f64;
            for (job, seed) in seeds.iter().enumerate() {
                if cancel2.load(Ordering::Relaxed) {
                    break;
                }
                let t0 = Instant::now();
                let _ = tx.send(EngineMsg::Started { job });
                let painter = FakePainter::new(&prompt2, *seed);
                for step in 1..=s2.steps {
                    if cancel2.load(Ordering::Relaxed) {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(110));
                    let preview = painter.render(
                        (s2.width / 4) as usize,
                        (s2.height / 4) as usize,
                        step as f64 / s2.steps as f64,
                        input.as_deref().map(|i| (i, keep)),
                    );
                    let _ = tx.send(EngineMsg::Progress {
                        job,
                        step,
                        total: s2.steps,
                        preview,
                    });
                    ctx2.request_repaint();
                }
                if cancel2.load(Ordering::Relaxed) {
                    break;
                }
                let image = painter.render(
                    (s2.width / 2) as usize,
                    (s2.height / 2) as usize,
                    1.0,
                    input.as_deref().map(|i| (i, keep)),
                );
                let secs = t0.elapsed().as_secs_f32();
                let _ = tx.send(EngineMsg::Finished {
                    job,
                    image,
                    seed: *seed,
                    secs,
                });
                ctx2.request_repaint();
            }
            let _ = tx.send(EngineMsg::Done);
            ctx2.request_repaint();
        });
        self.generation = Some(Generation {
            prompt: text,
            info: format!(
                "Preview · {} steps · CFG {} · {}",
                s.steps,
                fmt_cfg(s.cfg),
                s.sampler.name()
            ),
            width: s.width,
            height: s.height,
            jobs,
            rx,
            cancel,
            settings: s,
            mode: self.mode,
        });
        self.focused = false;
    }

    fn poll_generation(&mut self, ctx: &egui::Context) {
        let mut finished = false;
        let mut new_items = Vec::new();
        let count = self.items.len();
        if let Some(g) = &mut self.generation {
            while let Ok(msg) = g.rx.try_recv() {
                match msg {
                    EngineMsg::Started { job } => {
                        if let Some(j) = g.jobs.get_mut(job) {
                            j.started = Some(Instant::now());
                        }
                    }
                    EngineMsg::Progress {
                        job,
                        step,
                        total,
                        preview,
                    } => {
                        if let Some(j) = g.jobs.get_mut(job) {
                            j.step = step;
                            j.total = total;
                            match &mut j.preview {
                                Some(t) => t.set(preview, TextureOptions::LINEAR),
                                None => {
                                    j.preview = Some(ctx.load_texture(
                                        format!("preview{job}"),
                                        preview,
                                        TextureOptions::LINEAR,
                                    ))
                                }
                            }
                        }
                    }
                    EngineMsg::Finished {
                        job,
                        image,
                        seed,
                        secs,
                    } => {
                        if let Some(j) = g.jobs.get_mut(job) {
                            j.done = true;
                        }
                        let img = Arc::new(image);
                        let name = format!("img{seed}-{}", count + new_items.len());
                        let tex = ctx.load_texture(name, (*img).clone(), TextureOptions::LINEAR);
                        new_items.push(Item {
                            tex,
                            image: img,
                            prompt: g.prompt.clone(),
                            width: g.settings.width,
                            height: g.settings.height,
                            steps: g.settings.steps,
                            cfg: g.settings.cfg,
                            sampler: g.settings.sampler,
                            seed,
                            mode: g.mode,
                            secs,
                            negative: g.settings.negative.clone(),
                        });
                    }
                    EngineMsg::Done => finished = true,
                }
            }
            if !finished {
                // keeps the elapsed timer ticking
                ctx.request_repaint_after(Duration::from_millis(100));
            }
        }
        for it in new_items {
            self.items.insert(0, it);
        }
        if finished {
            self.generation = None;
        }
    }

    fn handle_screenshot(&mut self, ctx: &egui::Context) {
        let Some(path) = self.screenshot.clone() else {
            return;
        };
        self.frames += 1;
        ctx.request_repaint();
        if !self.started_demo && self.frames == 20 {
            // Show a generation in progress in the picture.
            self.started_demo = true;
            self.prompt = "a glass greenhouse on a cliff at sunset".into();
            self.select_aspect(448, 768); // 9:16
            self.settings.batch = 2;
            self.start_generation(ctx);
            self.prompt.clear();
            self.settings.batch = 1;
        }
        if self.frames >= 120 && !self.shot_requested {
            self.shot_requested = true;
            ctx.send_viewport_cmd(egui::ViewportCommand::Screenshot(egui::UserData::default()));
        }
        let shot = ctx.input(|i| {
            i.raw.events.iter().find_map(|e| match e {
                egui::Event::Screenshot { image, .. } => Some(image.clone()),
                _ => None,
            })
        });
        if let Some(image) = shot {
            if let Err(e) = save_png(&image, &path) {
                eprintln!("could not save screenshot: {e}");
            }
            ctx.send_viewport_cmd(egui::ViewportCommand::Close);
        }
        if self.frames > 1500 {
            eprintln!("screenshot never arrived");
            std::process::exit(1);
        }
    }
}

impl eframe::App for LuminaPreview {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.handle_screenshot(ctx);
        self.poll_generation(ctx);
        self.draw(ctx);
    }
}

fn main() -> eframe::Result<()> {
    let args: Vec<String> = std::env::args().collect();
    let screenshot = args
        .iter()
        .position(|a| a == "--screenshot")
        .and_then(|i| args.get(i + 1))
        .map(PathBuf::from);

    // About the logical size of an iPhone 17 Pro screen.
    let mut viewport = egui::ViewportBuilder::default()
        .with_title("Mace it AI Offline — desktop preview")
        .with_inner_size([402.0, 874.0])
        .with_min_inner_size([360.0, 640.0]);

    #[allow(unused_mut)]
    let mut options = eframe::NativeOptions::default();
    if screenshot.is_some() {
        viewport = viewport.with_active(false);
        #[cfg(target_os = "windows")]
        {
            viewport = viewport.with_window_level(egui::WindowLevel::AlwaysOnBottom);
        }
        #[cfg(target_os = "macos")]
        {
            options.event_loop_builder = Some(Box::new(|builder| {
                use winit::platform::macos::EventLoopBuilderExtMacOS;
                builder.with_activate_ignoring_other_apps(false);
            }));
        }
    }
    options.viewport = viewport;

    eframe::run_native(
        "Mace it AI Offline preview",
        options,
        Box::new(move |cc| Ok(Box::new(LuminaPreview::new(cc, screenshot)))),
    )
}
