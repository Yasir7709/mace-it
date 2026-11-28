//! Small drawing helpers: frosted circle buttons, pills, sections, the live card.

use crate::icons::{paint_aspect_shape, paint_icon, Icon};
use eframe::egui::{
    self, Align, Align2, Color32, ColorImage, CornerRadius, FontId, Frame, Layout, Margin, Pos2,
    Rect, RichText, Sense, Shadow, Stroke, TextureHandle, Vec2,
};
use std::time::Instant;

pub const BG: Color32 = Color32::BLACK;
pub const GLASS: Color32 = Color32::from_rgb(38, 38, 42);
pub const GLASS_STROKE: Color32 = Color32::from_rgb(62, 62, 68);
pub const BUBBLE: Color32 = Color32::from_rgb(34, 34, 34);
pub const DIM: Color32 = Color32::from_rgb(150, 150, 155);
pub const WHITE: Color32 = Color32::WHITE;

/// Soft drop shadow under floating controls.
pub fn soft_shadow(p: &egui::Painter, rect: Rect, radius: f32) {
    let shadow = Shadow {
        offset: [0, 6],
        blur: 22,
        spread: 0,
        color: Color32::from_black_alpha(110),
    };
    p.add(shadow.as_shape(rect, CornerRadius::same(radius.min(255.0) as u8)));
}

/// Round frosted (or white) button with a drawn icon.
pub fn circle_button(ui: &mut egui::Ui, icon: Icon, size: f32, filled: bool) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(Vec2::splat(size), Sense::click());
    paint_circle_button(ui, rect, icon, filled, resp.hovered());
    resp
}

pub fn paint_circle_button(ui: &egui::Ui, rect: Rect, icon: Icon, filled: bool, hovered: bool) {
    let r = rect.width() / 2.0;
    let (fill, fg) = if filled {
        (WHITE, Color32::BLACK)
    } else if hovered {
        (Color32::from_rgb(52, 52, 57), WHITE)
    } else {
        (GLASS, WHITE)
    };
    soft_shadow(ui.painter(), rect, r);
    let stroke = Stroke::new(1.0, if filled { fill } else { GLASS_STROKE });
    ui.painter().circle(rect.center(), r, fill, stroke);
    let icon_rect = Rect::from_center_size(rect.center(), Vec2::splat(rect.width() * 0.5));
    paint_icon(ui.painter(), icon_rect, icon, fg);
}

/// White when selected, transparent otherwise (tab switcher, presets, segments).
pub fn pill_toggle(ui: &mut egui::Ui, text: &str, selected: bool, width: f32) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(Vec2::new(width, 34.0), Sense::click());
    let fg = if selected {
        Color32::BLACK
    } else {
        Color32::from_gray(200)
    };
    if selected {
        ui.painter().rect_filled(rect, 17.0, WHITE);
    } else if resp.hovered() {
        ui.painter().rect_filled(rect, 17.0, Color32::from_gray(45));
    } else {
        ui.painter()
            .rect_filled(rect, 17.0, Color32::from_white_alpha(14));
    }
    ui.painter().text(
        rect.center(),
        Align2::CENTER_CENTER,
        text,
        FontId::proportional(13.5),
        fg,
    );
    resp
}

/// What sits at the start of a chip.
pub enum Lead {
    Icon(Icon),
    Aspect(f32, f32),
}

/// Frosted glass pill; selected = solid white with black text.
pub fn chip(
    ui: &mut egui::Ui,
    lead: Lead,
    text: &str,
    selected: bool,
    chevron: bool,
) -> egui::Response {
    let font = FontId::proportional(14.0);
    let galley = ui
        .painter()
        .layout_no_wrap(text.to_string(), font.clone(), WHITE);
    let icon_w = 15.0;
    let chevron_w = if chevron { 16.0 } else { 0.0 };
    let size = Vec2::new(
        14.0 + icon_w + 6.0 + galley.size().x + chevron_w + 14.0,
        38.0,
    );
    let (rect, resp) = ui.allocate_exact_size(size, Sense::click());
    let (fill, fg) = if selected {
        (WHITE, Color32::BLACK)
    } else if resp.hovered() {
        (Color32::from_rgb(52, 52, 57), WHITE)
    } else {
        (GLASS, WHITE)
    };
    let p = ui.painter();
    soft_shadow(p, rect, 19.0);
    p.rect(
        rect,
        19.0,
        fill,
        Stroke::new(1.0, if selected { fill } else { GLASS_STROKE }),
        egui::StrokeKind::Inside,
    );
    let icon_rect = Rect::from_center_size(
        Pos2::new(rect.min.x + 14.0 + icon_w / 2.0, rect.center().y),
        Vec2::splat(icon_w),
    );
    match lead {
        Lead::Icon(icon) => paint_icon(p, icon_rect, icon, fg),
        Lead::Aspect(w, h) => paint_aspect_shape(p, icon_rect.shrink(0.5), w, h, fg),
    }
    p.text(
        Pos2::new(icon_rect.max.x + 6.0, rect.center().y),
        Align2::LEFT_CENTER,
        text,
        font,
        fg,
    );
    if chevron {
        let c = Rect::from_center_size(
            Pos2::new(rect.max.x - 14.0 - 6.0, rect.center().y),
            Vec2::splat(12.0),
        );
        paint_icon(p, c, Icon::ChevronDown, fg);
    }
    resp
}
/// Grouped settings block with a small caps title.
pub fn section(ui: &mut egui::Ui, title: &str, add: impl FnOnce(&mut egui::Ui)) {
    ui.horizontal(|ui| {
        ui.add_space(12.0);
        ui.label(RichText::new(title).size(11.0).color(DIM));
    });
    Frame::new()
        .fill(Color32::from_rgb(34, 34, 38))
        .corner_radius(CornerRadius::same(14))
        .inner_margin(Margin::same(12))
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            add(ui);
        });
    ui.add_space(8.0);
}

pub fn row_label(ui: &mut egui::Ui, left: &str, right: &str) {
    ui.horizontal(|ui| {
        ui.label(RichText::new(left).color(WHITE));
        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
            ui.label(RichText::new(right).color(DIM));
        });
    });
}

pub struct CardJob<'a> {
    pub preview: Option<&'a TextureHandle>,
    pub step: u32,
    pub total: u32,
    pub started: Option<Instant>,
}

/// Placeholder card with live preview, "Sampling… 4/20", time and settings.
pub fn draw_generating_card(ui: &egui::Ui, rect: Rect, job: &CardJob, info: &str) {
    match job.preview {
        Some(tex) => {
            egui::Image::new(tex).corner_radius(22).paint_at(ui, rect);
        }
        None => {
            let t = ui.input(|i| i.time) as f32;
            let g = (22.0 + 10.0 * (t * 3.0).sin()) as u8;
            ui.painter().rect_filled(rect, 22.0, Color32::from_gray(g));
        }
    }
    let p = ui.painter();
    p.rect_stroke(
        rect,
        22.0,
        Stroke::new(1.0, Color32::from_white_alpha(20)),
        egui::StrokeKind::Inside,
    );
    let cap = Rect::from_min_max(Pos2::new(rect.min.x, rect.max.y - 88.0), rect.max);
    p.rect_filled(
        cap,
        CornerRadius {
            nw: 0,
            ne: 0,
            sw: 22,
            se: 22,
        },
        Color32::from_black_alpha(160),
    );
    let x = rect.min.x + 10.0;
    let status = match job.started {
        None => "Waiting…".to_string(),
        Some(_) if job.step == 0 => "Starting…".to_string(),
        Some(_) => format!("Sampling… {}/{}", job.step, job.total),
    };
    p.text(
        Pos2::new(x, cap.min.y + 14.0),
        Align2::LEFT_CENTER,
        status,
        FontId::proportional(13.0),
        WHITE,
    );
    let secs = job
        .started
        .map(|s| s.elapsed().as_secs_f32())
        .unwrap_or(0.0);
    p.text(
        Pos2::new(x, cap.min.y + 31.0),
        Align2::LEFT_CENTER,
        format!("{secs:.1}s"),
        FontId::monospace(11.0),
        Color32::from_gray(210),
    );
    let galley = p.layout(
        info.to_string(),
        FontId::proportional(10.0),
        Color32::from_gray(190),
        rect.width() - 20.0,
    );
    p.galley(
        Pos2::new(x, cap.min.y + 41.0),
        galley,
        Color32::from_gray(190),
    );
    let bar = Rect::from_min_size(
        Pos2::new(x, rect.max.y - 10.0),
        Vec2::new(rect.width() - 20.0, 3.0),
    );
    p.rect_filled(bar, 2.0, Color32::from_white_alpha(50));
    let frac = job.step as f32 / job.total.max(1) as f32;
    p.rect_filled(
        Rect::from_min_size(bar.min, Vec2::new(bar.width() * frac, 3.0)),
        2.0,
        WHITE,
    );
}

pub fn fmt_cfg(v: f32) -> String {
    if (v - v.round()).abs() < 0.001 {
        format!("{}", v.round() as i32)
    } else {
        format!("{v:.1}")
    }
}

pub fn save_png(img: &ColorImage, path: &std::path::Path) -> Result<(), String> {
    let mut bytes = Vec::with_capacity(img.pixels.len() * 4);
    for p in &img.pixels {
        bytes.extend_from_slice(&[p.r(), p.g(), p.b(), 255]);
    }
    let buf = image::RgbaImage::from_raw(img.size[0] as u32, img.size[1] as u32, bytes)
        .ok_or_else(|| "bad image size".to_string())?;
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    buf.save(path).map_err(|e| e.to_string())
}
