//! The screens of the preview, mirroring the SwiftUI views.

use crate::icons::{paint_icon, Icon};
use crate::widgets::*;
use crate::{LuminaPreview, Mode, Sampler, Settings, Tab, ASPECTS, SIZE_PRESETS};
use eframe::egui::{
    self, Align, Align2, Color32, CornerRadius, FontId, Frame, Layout, Margin, Pos2, Rect,
    RichText, Sense, Shadow, Stroke, TextureHandle, Vec2,
};
use std::time::{Duration, Instant};

impl LuminaPreview {
    pub fn draw(&mut self, ctx: &egui::Context) {
        if self.tab == Tab::Imagine {
            egui::TopBottomPanel::bottom("composer")
                .frame(Frame::new().fill(BG).inner_margin(Margin {
                    left: 12,
                    right: 12,
                    top: 8,
                    bottom: 16,
                }))
                .show_separator_line(false)
                .show(ctx, |ui| self.composer(ui));
        }

        egui::CentralPanel::default()
            .frame(Frame::new().fill(BG).inner_margin(Margin {
                left: 0,
                right: 0,
                top: 12,
                bottom: 0,
            }))
            .show(ctx, |ui| {
                self.top_bar(ui);
                ui.add_space(8.0);
                match self.tab {
                    Tab::Imagine => {
                        self.photo_strip(ui);
                        ui.add_space(6.0);
                        egui::ScrollArea::vertical().id_salt("feed").show(ui, |ui| {
                            Frame::new()
                                .inner_margin(Margin::symmetric(10, 0))
                                .show(ui, |ui| {
                                    self.feed(ui);
                                });
                        });
                    }
                    Tab::Chat => self.chat_tab(ui),
                    Tab::Models => self.models_tab(ui),
                    Tab::Gallery => self.gallery_tab(ui),
                }
            });

        if self.show_settings {
            self.settings_sheet(ctx);
        }
        if let Some(i) = self.viewer {
            if i < self.items.len() {
                self.viewer_screen(ctx, i);
            } else {
                self.viewer = None;
            }
        }
        self.draw_toast(ctx);
    }

    fn draw_toast(&mut self, ctx: &egui::Context) {
        let Some((text, at)) = self.toast.clone() else {
            return;
        };
        if at.elapsed() > Duration::from_millis(2200) {
            self.toast = None;
            return;
        }
        egui::Area::new(egui::Id::new("toast"))
            .order(egui::Order::Tooltip)
            .anchor(Align2::CENTER_TOP, Vec2::new(0.0, 64.0))
            .show(ctx, |ui| {
                Frame::new()
                    .fill(GLASS)
                    .stroke(Stroke::new(1.0, GLASS_STROKE))
                    .corner_radius(CornerRadius::same(20))
                    .inner_margin(Margin::symmetric(16, 9))
                    .show(ui, |ui| {
                        ui.label(RichText::new(text).strong().color(WHITE));
                    });
            });
        ctx.request_repaint_after(Duration::from_millis(200));
    }

    // ---------------------------------------------------------------- top bar

    fn top_bar(&mut self, ui: &mut egui::Ui) {
        let full = ui.available_rect_before_wrap();
        let (bar, _) = ui.allocate_exact_size(Vec2::new(full.width(), 48.0), Sense::hover());
        let menu = Rect::from_center_size(
            Pos2::new(bar.min.x + 36.0, bar.center().y),
            Vec2::splat(44.0),
        );
        let gear = Rect::from_center_size(
            Pos2::new(bar.max.x - 36.0, bar.center().y),
            Vec2::splat(44.0),
        );
        let r = ui.interact(menu, ui.id().with("menu"), Sense::click());
        paint_circle_button(ui, menu, Icon::Menu, false, r.hovered());
        if r.clicked() {
            self.tab = Tab::Models;
        }
        let r = ui.interact(gear, ui.id().with("gear"), Sense::click());
        paint_circle_button(ui, gear, Icon::Gear, false, r.hovered());
        if r.clicked() {
            self.show_settings = true;
        }

        // Pill switcher in the centre.
        let seg_w = 76.0;
        let sw = Rect::from_center_size(bar.center(), Vec2::new(seg_w * 3.0 + 8.0, 44.0));
        soft_shadow(ui.painter(), sw, 22.0);
        ui.painter().rect(
            sw,
            22.0,
            GLASS,
            Stroke::new(1.0, GLASS_STROKE),
            egui::StrokeKind::Inside,
        );
        for (k, (tab, name)) in [
            (Tab::Imagine, "Imagine"),
            (Tab::Chat, "Chat"),
            (Tab::Gallery, "Gallery"),
        ]
        .into_iter()
        .enumerate()
        {
            let cell = Rect::from_min_size(
                Pos2::new(sw.min.x + 4.0 + seg_w * k as f32, sw.min.y + 4.0),
                Vec2::new(seg_w, 36.0),
            );
            let resp = ui.interact(cell, ui.id().with(name), Sense::click());
            let selected = self.tab == tab;
            if selected {
                ui.painter().rect_filled(cell, 18.0, WHITE);
            }
            let fg = if selected {
                Color32::BLACK
            } else {
                Color32::from_gray(190)
            };
            ui.painter().text(
                cell.center(),
                Align2::CENTER_CENTER,
                name,
                FontId::proportional(14.5),
                fg,
            );
            if resp.clicked() {
                self.tab = tab;
            }
        }
    }

    // ---------------------------------------------------------------- imagine

    fn photo_strip(&mut self, ui: &mut egui::Ui) {
        const SIDE: f32 = 84.0;
        let mut tapped: Option<usize> = None;
        egui::ScrollArea::horizontal()
            .id_salt("strip")
            .scroll_bar_visibility(egui::scroll_area::ScrollBarVisibility::AlwaysHidden)
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 6.0;
                    ui.add_space(10.0);
                    // Library button: dark rounded square with a frosted circle inside.
                    let (rect, resp) = ui.allocate_exact_size(Vec2::splat(SIDE), Sense::click());
                    let tile = if resp.hovered() {
                        Color32::from_gray(36)
                    } else {
                        Color32::from_gray(28)
                    };
                    ui.painter().rect_filled(rect, 20.0, tile);
                    let inner = Rect::from_center_size(rect.center(), Vec2::splat(48.0));
                    soft_shadow(ui.painter(), inner, 24.0);
                    ui.painter().circle(
                        rect.center(),
                        24.0,
                        Color32::from_gray(50),
                        Stroke::new(1.0, Color32::from_gray(70)),
                    );
                    paint_icon(
                        ui.painter(),
                        Rect::from_center_size(rect.center(), Vec2::splat(22.0)),
                        Icon::Photos,
                        WHITE,
                    );
                    if resp.clicked() {
                        tapped = Some(0);
                    }
                    for (i, (tex, _)) in self.recent.iter().enumerate() {
                        let resp = ui.add(
                            egui::Image::new(tex)
                                .fit_to_exact_size(Vec2::splat(SIDE))
                                .corner_radius(20)
                                .sense(Sense::click()),
                        );
                        if resp.clicked() {
                            tapped = Some(i);
                        }
                    }
                    ui.add_space(10.0);
                });
            });
        if let Some(i) = tapped {
            self.attach_recent(i);
        }
    }

    pub fn attach_recent(&mut self, i: usize) {
        if let Some((tex, img)) = self.recent.get(i) {
            self.attached = Some((tex.clone(), img.clone()));
            self.mode = Mode::Edit;
            self.tab = Tab::Imagine;
            self.show_toast("Edit Picture: describe the change");
        }
    }

    fn feed(&mut self, ui: &mut egui::Ui) {
        let full_w = ui.available_width();
        let col_w = (full_w - 8.0) / 2.0;
        if let Some(g) = &self.generation {
            ui.with_layout(Layout::right_to_left(Align::Min), |ui| {
                Frame::new()
                    .fill(BUBBLE)
                    .corner_radius(CornerRadius::same(22))
                    .inner_margin(Margin::symmetric(16, 11))
                    .show(ui, |ui| {
                        ui.set_max_width(full_w * 0.78);
                        ui.label(RichText::new(&g.prompt).color(WHITE).size(14.5));
                    });
            });
            // Placeholder cards use the selected width × height.
            ui.horizontal_top(|ui| {
                for job in g.jobs.iter().filter(|j| !j.done) {
                    let h = col_w * g.height as f32 / g.width as f32;
                    let (rect, _) = ui.allocate_exact_size(Vec2::new(col_w, h), Sense::hover());
                    let card = CardJob {
                        preview: job.preview.as_ref(),
                        step: job.step,
                        total: job.total,
                        started: job.started,
                    };
                    draw_generating_card(ui, rect, &card, &g.info);
                }
            });
            ui.add_space(2.0);
        }
        if self.items.is_empty() && self.generation.is_none() {
            ui.add_space(80.0);
            ui.vertical_centered(|ui| {
                let (r, _) = ui.allocate_exact_size(Vec2::splat(34.0), Sense::hover());
                paint_icon(ui.painter(), r, Icon::Sparkles, Color32::from_gray(170));
                ui.label(
                    RichText::new("Type to imagine")
                        .size(19.0)
                        .strong()
                        .color(WHITE),
                );
                ui.label(RichText::new("Everything runs on your iPhone.").color(DIM));
            });
            return;
        }
        // Masonry: each image goes to the shorter column, shown at its real shape.
        let mut cols: [Vec<usize>; 2] = [Vec::new(), Vec::new()];
        let mut heights = [0.0f32; 2];
        for (i, it) in self.items.iter().enumerate() {
            let c = if heights[0] <= heights[1] { 0 } else { 1 };
            cols[c].push(i);
            heights[c] += it.height as f32 / it.width as f32;
        }
        let mut open = None;
        ui.horizontal_top(|ui| {
            for col in &cols {
                ui.vertical(|ui| {
                    ui.set_width(col_w);
                    for &i in col {
                        let it = &self.items[i];
                        let h = col_w * it.height as f32 / it.width as f32;
                        let r = ui.add(
                            egui::Image::new(&it.tex)
                                .fit_to_exact_size(Vec2::new(col_w, h))
                                .maintain_aspect_ratio(false)
                                .corner_radius(22)
                                .sense(Sense::click()),
                        );
                        if r.clicked() {
                            open = Some(i);
                        }
                    }
                });
            }
        });
        ui.add_space(20.0);
        if let Some(i) = open {
            self.viewer = Some(i);
        }
    }

    /// Quick chips above, then one big frosted rounded box:
    /// text on top, bottom row with +, the mode pill and Send/Settings/Stop.
    fn composer(&mut self, ui: &mut egui::Ui) {
        let has_text = !self.prompt.trim().is_empty();
        let needs_photo = self.mode == Mode::Edit && self.attached.is_none();

        self.quick_chips(ui);
        ui.add_space(4.0);

        ui.horizontal_top(|ui| {
            // Latest image -> Gallery (bottom-aligned with the box)
            let box_w = ui.available_width() - 60.0;
            ui.vertical(|ui| {
                ui.set_width(50.0);
                let est_h = if self.attached.is_some() {
                    186.0
                } else {
                    108.0
                };
                ui.add_space(est_h - 54.0);
                let (rect, resp) = ui.allocate_exact_size(Vec2::splat(50.0), Sense::click());
                soft_shadow(ui.painter(), rect, 25.0);
                if let Some(first) = self.items.first() {
                    egui::Image::new(&first.tex)
                        .corner_radius(25)
                        .paint_at(ui, rect);
                } else {
                    ui.painter().circle_filled(rect.center(), 25.0, GLASS);
                }
                ui.painter().circle_stroke(
                    rect.center(),
                    25.0,
                    Stroke::new(1.0, Color32::from_gray(80)),
                );
                if resp.clicked() {
                    self.tab = Tab::Gallery;
                }
            });

            let (bg_idx, shadow_idx) = (
                ui.painter().add(egui::Shape::Noop),
                ui.painter().add(egui::Shape::Noop),
            );
            let inner = Frame::new().inner_margin(Margin::same(12)).show(ui, |ui| {
                ui.set_width(box_w - 24.0);
                ui.vertical(|ui| {
                    ui.set_width(box_w - 24.0);
                    ui.spacing_mut().item_spacing.y = 12.0;
                    if let Some((tex, _)) = self.attached.clone() {
                        self.attachment_row(ui, &tex);
                    }
                    let hint = if needs_photo {
                        "Attach a photo to edit…"
                    } else {
                        "Type to imagine…"
                    };
                    let te = egui::TextEdit::multiline(&mut self.prompt)
                        .hint_text(RichText::new(hint).color(DIM))
                        .frame(false)
                        .text_color(WHITE)
                        .font(FontId::proportional(17.0))
                        .desired_rows(1)
                        .desired_width(f32::INFINITY)
                        .return_key(None);
                    let r = ui.add(te);
                    if r.has_focus() {
                        self.focused = true;
                        if ui.input(|i| i.key_pressed(egui::Key::Enter)) {
                            self.prompt = self.prompt.replace('\n', " ").trim().to_string();
                            if !self.prompt.is_empty() {
                                self.start_generation(ui.ctx());
                            }
                        }
                    }

                    ui.horizontal(|ui| {
                        // + (attach)
                        let (r, resp) = ui.allocate_exact_size(Vec2::splat(42.0), Sense::click());
                        let fill = if needs_photo {
                            WHITE
                        } else if resp.hovered() {
                            Color32::from_gray(70)
                        } else {
                            Color32::from_gray(58)
                        };
                        let fg = if needs_photo { Color32::BLACK } else { WHITE };
                        ui.painter().circle_filled(r.center(), 21.0, fill);
                        paint_icon(
                            ui.painter(),
                            Rect::from_center_size(r.center(), Vec2::splat(20.0)),
                            Icon::Plus,
                            fg,
                        );
                        if resp.clicked() {
                            self.attach_recent(3);
                        }
                        // mode pill (tap to switch Generate / Edit Picture)
                        let icon = if self.mode == Mode::Edit {
                            Icon::Wand
                        } else {
                            Icon::Sparkles
                        };
                        if chip(
                            ui,
                            Lead::Icon(icon),
                            self.mode.name(),
                            self.mode == Mode::Edit,
                            true,
                        )
                        .clicked()
                        {
                            self.mode = if self.mode == Mode::Edit {
                                Mode::Generate
                            } else {
                                Mode::Edit
                            };
                            if self.mode == Mode::Edit && self.attached.is_none() {
                                self.show_toast("Tap + to attach the photo to edit");
                            }
                        }
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            let generating = self.generation.is_some();
                            let (rect, resp) =
                                ui.allocate_exact_size(Vec2::splat(42.0), Sense::click());
                            if generating {
                                paint_circle_button(ui, rect, Icon::Stop, true, false);
                            } else if has_text {
                                paint_circle_button(ui, rect, Icon::ArrowUp, true, false);
                            } else {
                                paint_circle_button(ui, rect, Icon::Sliders, false, resp.hovered());
                            }
                            if resp.clicked() {
                                if generating {
                                    self.stop_generation();
                                } else if has_text {
                                    self.start_generation(ui.ctx());
                                } else {
                                    self.show_settings = true;
                                }
                            }
                        });
                    });
                });
            });
            let rect = inner.response.rect;
            let shadow = Shadow {
                offset: [0, 10],
                blur: 30,
                spread: 0,
                color: Color32::from_black_alpha(130),
            };
            ui.painter()
                .set(shadow_idx, shadow.as_shape(rect, CornerRadius::same(30)));
            ui.painter().set(
                bg_idx,
                egui::epaint::RectShape::new(
                    rect,
                    CornerRadius::same(30),
                    GLASS,
                    Stroke::new(1.0, GLASS_STROKE),
                    egui::StrokeKind::Inside,
                ),
            );
        });
    }

    fn attachment_row(&mut self, ui: &mut egui::Ui, tex: &TextureHandle) {
        let mut remove = false;
        ui.horizontal(|ui| {
            let r = ui.add(
                egui::Image::new(tex)
                    .fit_to_exact_size(Vec2::splat(58.0))
                    .corner_radius(16),
            );
            let x = Rect::from_center_size(
                r.rect.right_top() + Vec2::new(-4.0, 4.0),
                Vec2::splat(22.0),
            );
            let xr = ui.interact(x.expand(6.0), ui.id().with("remove_photo"), Sense::click());
            ui.painter().circle_filled(x.center(), 11.0, WHITE);
            paint_icon(ui.painter(), x.shrink(5.0), Icon::Close, Color32::BLACK);
            if xr.clicked() {
                remove = true;
            }
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing.y = 4.0;
                ui.horizontal(|ui| {
                    ui.label(RichText::new("Strength").color(WHITE).size(13.0));
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        let pct = (self.settings.strength * 100.0).round();
                        ui.label(RichText::new(format!("{pct}%")).color(WHITE).size(13.0));
                    });
                });
                ui.spacing_mut().slider_width = ui.available_width();
                ui.add(egui::Slider::new(&mut self.settings.strength, 0.0..=1.0).show_value(false));
                ui.label(
                    RichText::new("100% ignores the photo · lower keeps more of it")
                        .size(10.0)
                        .color(DIM),
                );
            });
        });
        if remove {
            self.attached = None;
            self.mode = Mode::Generate;
        }
    }

    /// Model pill + one pill per aspect ratio (selected = solid white).
    fn quick_chips(&mut self, ui: &mut egui::Ui) {
        egui::ScrollArea::horizontal()
            .id_salt("chips")
            .scroll_bar_visibility(egui::scroll_area::ScrollBarVisibility::AlwaysHidden)
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.add_space(2.0);
                    if chip(
                        ui,
                        Lead::Icon(Icon::Cube),
                        "Preview (no model)",
                        false,
                        true,
                    )
                    .clicked()
                    {
                        self.tab = Tab::Models;
                    }
                    for (name, w, h) in ASPECTS {
                        let selected = self.settings.width == w && self.settings.height == h;
                        let resp =
                            chip(ui, Lead::Aspect(w as f32, h as f32), name, selected, false);
                        if selected && self.scroll_chip {
                            resp.scroll_to_me(Some(Align::Center));
                            self.scroll_chip = false;
                        }
                        if resp.clicked() {
                            self.select_aspect(w, h);
                        }
                    }
                    ui.add_space(2.0);
                });
            });
    }

    /// Sets the image size used by the next generation (both at once).
    pub fn select_aspect(&mut self, w: u32, h: u32) {
        self.scroll_chip = true;
        self.settings.width = w;
        self.settings.height = h;
    }

    // ---------------------------------------------------------------- models & gallery

    fn models_tab(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.add_space(18.0);
            ui.label(
                RichText::new("Models & LoRAs")
                    .size(22.0)
                    .strong()
                    .color(WHITE),
            );
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                ui.add_space(16.0);
                let b = chip(ui, Lead::Icon(Icon::Save), "Import File", true, false);
                if b.clicked() {
                    self.show_toast("On iPhone this opens the Files picker");
                }
            });
        });
        ui.add_space(12.0);
        Frame::new().inner_margin(Margin::symmetric(14, 0)).show(ui, |ui| {
            ui.label(RichText::new("   BASE MODELS").color(DIM).size(12.0));
            ui.add_space(6.0);
            card_frame(false).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.horizontal(|ui| {
                    ui.label(RichText::new("SDXL import size").size(14.0).color(WHITE));
                    ui.label(RichText::new("(i)").color(DIM).size(14.0));
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        pill(ui, "Balanced (8-bit)", None);
                    });
                });
            });
            ui.add_space(8.0);
            card_frame(false).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.spacing_mut().item_spacing = Vec2::new(6.0, 4.0);
                ui.horizontal(|ui| {
                    ui.label(RichText::new("Preview").size(15.0).strong().color(WHITE));
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| radio(ui, false));
                });
                ui.label(RichText::new("Test images, no model needed").size(11.0).color(DIM));
            });
            ui.add_space(8.0);
            let mlx = Some(Color32::from_rgb(140, 115, 255));
            let coreml = Some(Color32::from_rgb(51, 191, 242));
            let samples: [(&str, Vec<(&str, Option<Color32>)>, &str, bool); 3] = [
                ("Realistic Vision XL", vec![("MLX Swift", mlx), ("SDXL", None), ("8-bit", None), ("4.18 GB", None)], "3/7 LoRAs · ~1024×1024 · 1–3 min", true),
                ("epiCRealism naturalSin VAE fix pruned fp16 final edition", vec![("MLX Swift", mlx), ("SD 1.5", None), ("2.13 GB", None)], "4/7 LoRAs · any size", false),
                ("SD 1.5 Palettized", vec![("Core ML", coreml), ("SD 1.5", None), ("1.02 GB", None)], "0/7 LoRAs · 512×512 only", false),
            ];
            for (title, badges, summary, sel) in samples.iter() {
                if model_card(ui, title, badges, summary, *sel) {
                    self.show_toast("Recommended settings open here on iPhone");
                }
                ui.add_space(8.0);
            }
            ui.add_space(8.0);
            ui.label(RichText::new("   LORAS").color(DIM).size(12.0));
            ui.add_space(6.0);
            lora_card(ui, "Hyper-SDXL 8 steps", true, true, "SDXL LoRA", "787 MB", 1.0);
            ui.add_space(8.0);
            lora_card(ui, "Film grain style", false, false, "SDXL LoRA", "228 MB", 1.0);
            ui.add_space(8.0);
            ui.horizontal(|ui| {
                ui.add_space(4.0);
                ui.label(RichText::new("›  Not compatible with this model (2)").size(13.0).color(DIM));
            });
            ui.add_space(4.0);
            ui.horizontal(|ui| {
                ui.add_space(12.0);
                ui.label(
                    RichText::new("LoRAs work with MLX models only. Swipe left on a card to delete it.").color(DIM).size(11.0),
                );
            });
            ui.add_space(14.0);
            ui.label(RichText::new("   UPSCALERS").color(DIM).size(12.0));
            ui.add_space(6.0);
            card_frame(true).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.spacing_mut().item_spacing = Vec2::new(6.0, 7.0);
                ui.horizontal(|ui| {
                    ui.label(RichText::new("RealESRGAN_x4plus").size(15.0).strong().color(WHITE));
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| radio(ui, true));
                });
                ui.horizontal_wrapped(|ui| {
                    ui.spacing_mut().item_spacing = Vec2::new(6.0, 5.0);
                    pill(ui, "Upscaler", Some(Color32::from_rgb(89, 217, 191)));
                    pill(ui, "4x", None);
                    pill(ui, "Standard", None);
                    pill(ui, "33.5 MB", None);
                });
            });
            ui.add_space(8.0);
            card_frame(false).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.spacing_mut().item_spacing = Vec2::new(6.0, 7.0);
                ui.horizontal(|ui| {
                    ui.label(RichText::new("Real-ESRGAN x4plus Anime 6B").size(15.0).strong().color(WHITE));
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        Frame::new()
                            .fill(WHITE)
                            .corner_radius(14)
                            .inner_margin(Margin::symmetric(10, 5))
                            .show(ui, |ui| {
                                ui.label(RichText::new("Download").size(12.0).strong().color(Color32::BLACK));
                            });
                    });
                });
                ui.horizontal_wrapped(|ui| {
                    ui.spacing_mut().item_spacing = Vec2::new(6.0, 5.0);
                    pill(ui, "Upscaler", Some(Color32::from_rgb(89, 217, 191)));
                    pill(ui, "4x", None);
                    pill(ui, "Anime", None);
                    pill(ui, "17 MB", None);
                });
                ui.horizontal(|ui| {
                    let w = ui.available_width() - 44.0;
                    let (r, _) = ui.allocate_exact_size(Vec2::new(w, 6.0), Sense::hover());
                    ui.painter().rect_filled(r, 3.0, Color32::from_gray(60));
                    let mut done = r;
                    done.set_width(r.width() * 0.42);
                    ui.painter().rect_filled(done, 3.0, Color32::from_rgb(89, 217, 191));
                    ui.label(RichText::new("42%").size(11.0).color(DIM));
                });
            });
            ui.add_space(6.0);
            ui.horizontal(|ui| {
                ui.add_space(12.0);
                ui.label(
                    RichText::new("Download once, then they work offline. Or use Import File.").color(DIM).size(11.0),
                );
            });
        });
    }

    fn gallery_tab(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.add_space(18.0);
            ui.label(RichText::new("Gallery").size(22.0).strong().color(WHITE));
            ui.label(RichText::new(self.items.len().to_string()).color(DIM));
        });
        ui.add_space(8.0);
        let side = (ui.available_width() - 12.0) / 3.0;
        let mut open = None;
        egui::ScrollArea::vertical()
            .id_salt("gallery")
            .show(ui, |ui| {
                ui.spacing_mut().item_spacing = Vec2::splat(3.0);
                for (row, chunk) in self.items.chunks(3).enumerate() {
                    ui.horizontal(|ui| {
                        ui.add_space(3.0);
                        for (k, it) in chunk.iter().enumerate() {
                            let (rect, resp) =
                                ui.allocate_exact_size(Vec2::splat(side), Sense::click());
                            let a = it.width as f32 / it.height as f32;
                            let uv = if a > 1.0 {
                                let m = (1.0 - 1.0 / a) / 2.0;
                                Rect::from_min_max(Pos2::new(m, 0.0), Pos2::new(1.0 - m, 1.0))
                            } else {
                                let m = (1.0 - a) / 2.0;
                                Rect::from_min_max(Pos2::new(0.0, m), Pos2::new(1.0, 1.0 - m))
                            };
                            egui::Image::new(&it.tex)
                                .uv(uv)
                                .corner_radius(6)
                                .paint_at(ui, rect);
                            if resp.clicked() {
                                open = Some(row * 3 + k);
                            }
                        }
                    });
                }
            });
        if let Some(i) = open {
            self.viewer = Some(i);
        }
    }

    // ---------------------------------------------------------------- settings sheet

    fn settings_sheet(&mut self, ctx: &egui::Context) {
        let screen = ctx.screen_rect();
        let sheet_h = screen.height() * 0.74;
        egui::Area::new(egui::Id::new("dim"))
            .order(egui::Order::Foreground)
            .fixed_pos(screen.min)
            .show(ctx, |ui| {
                let r = ui.allocate_rect(screen, Sense::click());
                ui.painter()
                    .rect_filled(screen, 0.0, Color32::from_black_alpha(150));
                if r.clicked() {
                    self.show_settings = false;
                }
            });
        egui::Area::new(egui::Id::new("settings"))
            .order(egui::Order::Foreground)
            .fixed_pos(Pos2::new(screen.min.x, screen.max.y - sheet_h))
            .show(ctx, |ui| {
                Frame::new()
                    .fill(Color32::from_rgb(22, 22, 25))
                    .corner_radius(CornerRadius {
                        nw: 26,
                        ne: 26,
                        sw: 0,
                        se: 0,
                    })
                    .inner_margin(Margin::symmetric(16, 10))
                    .show(ui, |ui| {
                        ui.set_width(screen.width() - 32.0);
                        ui.set_height(sheet_h - 20.0);
                        ui.vertical_centered(|ui| {
                            let (r, _) =
                                ui.allocate_exact_size(Vec2::new(36.0, 5.0), Sense::hover());
                            ui.painter().rect_filled(r, 3.0, Color32::from_gray(80));
                        });
                        ui.horizontal(|ui| {
                            if ui.button("Reset").clicked() {
                                self.settings = Settings::default();
                                self.seed_text = "-1".into();
                            }
                            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                                if ui.button(RichText::new("Done").strong()).clicked() {
                                    self.show_settings = false;
                                }
                            });
                        });
                        ui.vertical_centered(|ui| {
                            ui.label(RichText::new("Settings").strong().size(16.0).color(WHITE));
                        });
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing.x = 4.0;
                            let w = (ui.available_width() - 4.0) / 2.0;
                            if pill_toggle(ui, "Basic", !self.settings_advanced, w).clicked() {
                                self.settings_advanced = false;
                            }
                            if pill_toggle(ui, "Advanced", self.settings_advanced, w).clicked() {
                                self.settings_advanced = true;
                            }
                        });
                        ui.add_space(6.0);
                        egui::ScrollArea::vertical()
                            .id_salt("settings_scroll")
                            .show(ui, |ui| {
                                ui.spacing_mut().slider_width = ui.available_width() - 30.0;
                                if self.settings_advanced {
                                    self.advanced_settings(ui);
                                } else {
                                    self.basic_settings(ui);
                                }
                            });
                    });
            });
    }

    fn basic_settings(&mut self, ui: &mut egui::Ui) {
        let edit = self.mode == Mode::Edit;
        let s = &mut self.settings;
        section(ui, "GENERATION", |ui| {
            row_label(ui, "Steps", &s.steps.to_string());
            ui.add(egui::Slider::new(&mut s.steps, 1..=50).show_value(false));
            row_label(ui, "CFG scale", &fmt_cfg(s.cfg));
            ui.add(
                egui::Slider::new(&mut s.cfg, 1.0..=20.0)
                    .step_by(0.5)
                    .show_value(false),
            );
            if edit {
                row_label(
                    ui,
                    "Strength",
                    &format!("{}%", (s.strength * 100.0).round()),
                );
                ui.add(egui::Slider::new(&mut s.strength, 0.0..=1.0).show_value(false));
            }
        });
        section(ui, "SIZE", |ui| {
            ui.horizontal_wrapped(|ui| {
                for (w, h) in SIZE_PRESETS {
                    if pill_toggle(ui, &format!("{w}×{h}"), s.width == w && s.height == h, 94.0)
                        .clicked()
                    {
                        s.width = w;
                        s.height = h;
                    }
                }
            });
        });
        section(ui, "SAMPLER & BATCH", |ui| {
            ui.horizontal(|ui| {
                ui.label(RichText::new("Sampler").color(WHITE));
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    egui::ComboBox::from_id_salt("sampler")
                        .selected_text(s.sampler.name())
                        .show_ui(ui, |ui| {
                            for smp in Sampler::ALL {
                                ui.selectable_value(&mut s.sampler, smp, smp.name());
                            }
                        });
                });
            });
            ui.horizontal(|ui| {
                ui.label(RichText::new("Batch size").color(WHITE));
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    for b in [2u32, 1] {
                        if pill_toggle(ui, &b.to_string(), s.batch == b, 54.0).clicked() {
                            s.batch = b;
                        }
                    }
                });
            });
            ui.label(
                RichText::new(
                    "Showing samplers for Preview. Batch 2 makes two images one after another.",
                )
                .size(11.0)
                .color(DIM),
            );
        });
    }

    fn advanced_settings(&mut self, ui: &mut egui::Ui) {
        let s = &mut self.settings;
        section(ui, "NEGATIVE PROMPT", |ui| {
            ui.add(
                egui::TextEdit::multiline(&mut s.negative)
                    .hint_text("Things to avoid (e.g. blurry, low quality)")
                    .desired_rows(2)
                    .desired_width(f32::INFINITY),
            );
        });
        let seed_text = &mut self.seed_text;
        section(ui, "SEED", |ui| {
            ui.horizontal(|ui| {
                let r = ui.add(egui::TextEdit::singleline(seed_text).desired_width(140.0));
                if r.changed() {
                    if let Ok(v) = seed_text.trim().parse::<i64>() {
                        s.seed = v.clamp(-1, u32::MAX as i64);
                    }
                }
                let (dr, dresp) = ui.allocate_exact_size(Vec2::new(40.0, 32.0), Sense::click());
                ui.painter().rect_filled(
                    dr,
                    8.0,
                    if dresp.hovered() {
                        Color32::from_gray(70)
                    } else {
                        Color32::from_gray(55)
                    },
                );
                paint_icon(
                    ui.painter(),
                    Rect::from_center_size(dr.center(), Vec2::splat(18.0)),
                    Icon::Dice,
                    WHITE,
                );
                if dresp.clicked() {
                    let v = (crate::engine::stable_hash(&format!("{:?}", Instant::now()))
                        & 0xFFFF_FFFF) as i64;
                    s.seed = v;
                    *seed_text = v.to_string();
                }
                if ui.button("Random").clicked() {
                    s.seed = -1;
                    *seed_text = "-1".into();
                }
            });
            ui.label(
                RichText::new("-1 = a new random seed for every image.")
                    .size(11.0)
                    .color(DIM),
            );
        });
        section(ui, "QUALITY", |ui| {
            ui.horizontal(|ui| {
                ui.label(RichText::new("CLIP skip").color(WHITE));
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    for c in [2u32, 1] {
                        if pill_toggle(ui, &c.to_string(), s.clip_skip == c, 54.0).clicked() {
                            s.clip_skip = c;
                        }
                    }
                });
            });
            ui.checkbox(&mut s.tiled_vae, "Tiled VAE decoding");
            ui.add_enabled(
                false,
                egui::Checkbox::new(&mut s.hires, "Hi-res fix (Phase 4)"),
            );
            ui.label(
                RichText::new("CLIP skip works with MLX models only.")
                    .size(11.0)
                    .color(DIM),
            );
        });
        let mut cleared = false;
        section(ui, "MACHINE", |ui| {
            ui.checkbox(&mut s.keep_in_memory, "Keep model in memory");
            ui.checkbox(&mut s.prefer_coreml, "Prefer Core ML when available");
            row_label(ui, "Models & LoRAs", "Zero KB");
            if ui
                .button(RichText::new("Clear cache").color(Color32::from_rgb(255, 95, 95)))
                .clicked()
            {
                cleared = true;
            }
            ui.label(
                RichText::new("Removes temporary files only. Models and images stay.")
                    .size(11.0)
                    .color(DIM),
            );
        });
        if cleared {
            self.show_toast("Freed Zero KB");
        }
    }

    // ---------------------------------------------------------------- viewer

    fn viewer_screen(&mut self, ctx: &egui::Context, idx: usize) {
        let screen = ctx.screen_rect();
        let mut close = false;
        let mut action: Option<&'static str> = None;
        egui::Area::new(egui::Id::new("viewer"))
            .order(egui::Order::Foreground)
            .fixed_pos(screen.min)
            .show(ctx, |ui| {
                let _ = ui.allocate_rect(screen, Sense::click());
                ui.painter().rect_filled(screen, 0.0, Color32::BLACK);
                let it = &self.items[idx];
                let aspect = it.width as f32 / it.height as f32;
                let mut w = screen.width();
                let mut h = w / aspect;
                if h > screen.height() - 230.0 {
                    h = screen.height() - 230.0;
                    w = h * aspect;
                }
                let r =
                    Rect::from_center_size(screen.center() - Vec2::new(0.0, 30.0), Vec2::new(w, h));
                egui::Image::new(&it.tex).paint_at(ui, r);

                let close_r = Rect::from_center_size(
                    Pos2::new(screen.min.x + 34.0, screen.min.y + 34.0),
                    Vec2::splat(44.0),
                );
                let cr = ui.interact(close_r, ui.id().with("close"), Sense::click());
                paint_circle_button(ui, close_r, Icon::Close, false, cr.hovered());
                if cr.clicked() {
                    close = true;
                }
                ui.painter().text(
                    Pos2::new(screen.center().x, screen.min.y + 34.0),
                    Align2::CENTER_CENTER,
                    "Today",
                    FontId::proportional(13.0),
                    DIM,
                );

                let bar = Rect::from_min_max(
                    Pos2::new(screen.min.x + 12.0, screen.max.y - 134.0),
                    Pos2::new(screen.max.x - 12.0, screen.max.y - 16.0),
                );
                ui.painter().rect_filled(bar, 26.0, GLASS);
                let mut prompt = it.prompt.clone();
                if prompt.chars().count() > 48 {
                    prompt = prompt.chars().take(48).collect::<String>() + "…";
                }
                ui.painter().text(
                    Pos2::new(bar.min.x + 18.0, bar.min.y + 24.0),
                    Align2::LEFT_CENTER,
                    prompt,
                    FontId::proportional(14.0),
                    WHITE,
                );
                let actions = [
                    (Icon::Save, "Save"),
                    (Icon::Share, "Share"),
                    (Icon::Remix, "Remix"),
                    (Icon::Edit, "Edit"),
                    (Icon::Info, "Info"),
                ];
                let bw = bar.width() / actions.len() as f32;
                for (k, (icon, name)) in actions.iter().enumerate() {
                    let cell = Rect::from_min_size(
                        Pos2::new(bar.min.x + bw * k as f32, bar.min.y + 48.0),
                        Vec2::new(bw, 60.0),
                    );
                    let resp = ui.interact(cell, ui.id().with(*name), Sense::click());
                    paint_icon(
                        ui.painter(),
                        Rect::from_center_size(
                            cell.center() - Vec2::new(0.0, 10.0),
                            Vec2::splat(22.0),
                        ),
                        *icon,
                        WHITE,
                    );
                    ui.painter().text(
                        cell.center() + Vec2::new(0.0, 16.0),
                        Align2::CENTER_CENTER,
                        *name,
                        FontId::proportional(11.0),
                        WHITE,
                    );
                    if resp.clicked() {
                        action = Some(*name);
                    }
                }
            });

        if self.viewer_info {
            let it = &self.items[idx];
            let mut open = true;
            egui::Window::new("Metadata")
                .order(egui::Order::Tooltip)
                .open(&mut open)
                .collapsible(false)
                .resizable(false)
                .anchor(Align2::CENTER_CENTER, Vec2::ZERO)
                .fixed_size(Vec2::new(screen.width() - 70.0, 0.0))
                .show(ctx, |ui| {
                    egui::Grid::new("meta")
                        .num_columns(2)
                        .spacing([16.0, 6.0])
                        .show(ui, |ui| {
                            let rows = [
                                ("Prompt", it.prompt.clone()),
                                (
                                    "Negative",
                                    if it.negative.is_empty() {
                                        "—".into()
                                    } else {
                                        it.negative.clone()
                                    },
                                ),
                                ("Model", "Preview".into()),
                                ("Mode", it.mode.name().into()),
                                ("Size", format!("{}×{}", it.width, it.height)),
                                ("Steps", it.steps.to_string()),
                                ("CFG scale", fmt_cfg(it.cfg)),
                                ("Sampler", it.sampler.name().into()),
                                ("Seed", it.seed.to_string()),
                                ("Time", format!("{:.1}s", it.secs)),
                            ];
                            for (k, v) in rows {
                                ui.label(RichText::new(k).color(DIM));
                                ui.label(RichText::new(v).color(WHITE));
                                ui.end_row();
                            }
                        });
                });
            if !open {
                self.viewer_info = false;
            }
        }

        if close {
            self.viewer = None;
            self.viewer_info = false;
        }
        match action {
            Some("Save") => {
                let it = &self.items[idx];
                let path = std::env::temp_dir()
                    .join("lumina-preview")
                    .join(format!("lumina_{}.png", it.seed));
                match save_png(&it.image, &path) {
                    Ok(_) => self.show_toast("Saved (on iPhone: to Photos)"),
                    Err(_) => self.show_toast("Couldn't save the image"),
                }
            }
            Some("Share") => self.show_toast("On iPhone this opens the Share sheet"),
            Some("Remix") => {
                let it = &self.items[idx];
                self.prompt = it.prompt.clone();
                self.settings.steps = it.steps;
                self.settings.cfg = it.cfg;
                self.settings.sampler = it.sampler;
                self.settings.width = it.width;
                self.settings.height = it.height;
                self.settings.negative = it.negative.clone();
                self.settings.seed = -1;
                self.seed_text = "-1".into();
                if it.mode == Mode::Generate {
                    self.mode = Mode::Generate;
                    self.attached = None;
                }
                self.viewer = None;
                self.viewer_info = false;
                self.tab = Tab::Imagine;
                self.focused = true;
            }
            Some("Edit") => {
                let it = &self.items[idx];
                self.attached = Some((it.tex.clone(), it.image.clone()));
                self.mode = Mode::Edit;
                self.prompt.clear();
                self.viewer = None;
                self.viewer_info = false;
                self.tab = Tab::Imagine;
                self.focused = true;
            }
            Some("Info") => self.viewer_info = !self.viewer_info,
            _ => {}
        }
    }
}

/// Compact model card: title + radio, wrapping badge pills, summary + "Recommended" pill.
/// Returns true when the Recommended pill was clicked.
fn model_card(
    ui: &mut egui::Ui,
    title: &str,
    badges: &[(&str, Option<Color32>)],
    summary: &str,
    selected: bool,
) -> bool {
    let mut clicked = false;
    let border = if selected { Color32::from_gray(105) } else { Color32::from_gray(48) };
    let fill = if selected { Color32::from_gray(18) } else { Color32::from_gray(9) };
    Frame::new()
        .fill(fill)
        .stroke(Stroke::new(1.0, border))
        .corner_radius(14)
        .inner_margin(Margin::symmetric(12, 9))
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.spacing_mut().item_spacing = Vec2::new(6.0, 7.0);
            ui.horizontal_top(|ui| {
                let w = ui.available_width() - 30.0;
                ui.allocate_ui(Vec2::new(w, 0.0), |ui| {
                    ui.set_max_width(w);
                    ui.add(egui::Label::new(RichText::new(title).size(15.0).strong().color(WHITE)).wrap());
                });
                ui.with_layout(Layout::right_to_left(Align::Min), |ui| radio(ui, selected));
            });
            ui.horizontal_wrapped(|ui| {
                ui.spacing_mut().item_spacing = Vec2::new(6.0, 5.0);
                for (text, color) in badges {
                    let fg = color.unwrap_or(DIM);
                    let bg = match color {
                        Some(c) => Color32::from_rgba_unmultiplied(c.r(), c.g(), c.b(), 40),
                        None => Color32::from_gray(38),
                    };
                    Frame::new()
                        .fill(bg)
                        .corner_radius(10)
                        .inner_margin(Margin::symmetric(8, 3))
                        .show(ui, |ui| {
                            ui.label(RichText::new(*text).size(11.0).strong().color(fg));
                        });
                }
            });
            ui.horizontal(|ui| {
                ui.label(RichText::new(summary).size(11.0).color(DIM));
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    let r = Frame::new()
                        .fill(Color32::from_gray(38))
                        .corner_radius(12)
                        .inner_margin(Margin::symmetric(9, 4))
                        .show(ui, |ui| {
                            ui.label(RichText::new("☰ Recommended").size(11.0).strong().color(WHITE));
                        })
                        .response
                        .interact(Sense::click());
                    if r.clicked() {
                        clicked = true;
                    }
                });
            });
        });
    clicked
}

fn card_frame(selected: bool) -> Frame {
    let border = if selected { Color32::from_gray(105) } else { Color32::from_gray(48) };
    let fill = if selected { Color32::from_gray(18) } else { Color32::from_gray(9) };
    Frame::new()
        .fill(fill)
        .stroke(Stroke::new(1.0, border))
        .corner_radius(14)
        .inner_margin(Margin::symmetric(12, 9))
}

fn pill(ui: &mut egui::Ui, text: &str, color: Option<Color32>) {
    let fg = color.unwrap_or(DIM);
    let bg = match color {
        Some(c) => Color32::from_rgba_unmultiplied(c.r(), c.g(), c.b(), 40),
        None => Color32::from_gray(38),
    };
    Frame::new()
        .fill(bg)
        .corner_radius(10)
        .inner_margin(Margin::symmetric(8, 3))
        .show(ui, |ui| {
            ui.label(RichText::new(text).size(11.0).strong().color(fg));
        });
}

fn radio(ui: &mut egui::Ui, selected: bool) {
    let (r, _) = ui.allocate_exact_size(Vec2::splat(21.0), Sense::hover());
    if selected {
        ui.painter().circle_filled(r.center(), 10.0, WHITE);
        ui.painter().text(r.center(), Align2::CENTER_CENTER, "✔", FontId::proportional(11.0), Color32::BLACK);
    } else {
        ui.painter().circle_stroke(r.center(), 9.5, Stroke::new(1.5, Color32::from_gray(70)));
    }
}

fn switch(ui: &mut egui::Ui, on: bool) {
    let (r, _) = ui.allocate_exact_size(Vec2::new(44.0, 26.0), Sense::hover());
    let bg = if on { Color32::from_rgb(140, 115, 255) } else { Color32::from_gray(60) };
    ui.painter().rect_filled(r, 13.0, bg);
    let x = if on { r.max.x - 13.0 } else { r.min.x + 13.0 };
    ui.painter().circle_filled(Pos2::new(x, r.center().y), 11.0, WHITE);
}

/// Compact LoRA card: name + "..." + switch, pills; when on, weight and fast-settings pill.
fn lora_card(ui: &mut egui::Ui, name: &str, on: bool, speed: bool, family: &str, size: &str, weight: f32) {
    card_frame(on).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.spacing_mut().item_spacing = Vec2::new(6.0, 7.0);
        ui.horizontal(|ui| {
            ui.label(RichText::new(name).size(15.0).strong().color(WHITE));
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                switch(ui, on);
                ui.label(RichText::new("•••").size(12.0).color(DIM));
            });
        });
        ui.horizontal_wrapped(|ui| {
            ui.spacing_mut().item_spacing = Vec2::new(6.0, 5.0);
            pill(ui, "Works", Some(Color32::from_rgb(77, 217, 115)));
            if speed {
                pill(ui, "⚡ Speed", Some(Color32::from_rgb(255, 210, 77)));
            }
            pill(ui, family, None);
            pill(ui, size, None);
        });
        if on {
            ui.horizontal(|ui| {
                ui.label(RichText::new("Weight").size(12.0).strong().color(WHITE));
                let w = ui.available_width() - 50.0;
                let (r, _) = ui.allocate_exact_size(Vec2::new(w, 20.0), Sense::hover());
                let t = (weight + 1.0) / 3.0;
                let y = r.center().y;
                ui.painter().line_segment([Pos2::new(r.min.x, y), Pos2::new(r.max.x, y)], Stroke::new(4.0, Color32::from_gray(60)));
                let kx = r.min.x + r.width() * t;
                ui.painter().line_segment([Pos2::new(r.min.x, y), Pos2::new(kx, y)], Stroke::new(4.0, Color32::from_rgb(140, 115, 255)));
                ui.painter().circle_filled(Pos2::new(kx, y), 10.0, WHITE);
                ui.label(RichText::new(format!("{weight:.2}")).size(12.0).color(WHITE));
            });
            if speed {
                pill(ui, "⚡ Fast settings · 8 steps · CFG 1", Some(Color32::from_rgb(255, 210, 77)));
            }
        }
    });
}

impl LuminaPreview {
    /// Chat tab (mirrors ChatView): character header, bubbles, an Imagine card, composer.
    fn chat_tab(&mut self, ui: &mut egui::Ui) {
        Frame::new().inner_margin(Margin::symmetric(14, 0)).show(ui, |ui| {
            ui.horizontal(|ui| {
                let (r, _) = ui.allocate_exact_size(Vec2::splat(38.0), Sense::hover());
                ui.painter().circle_filled(r.center(), 19.0, Color32::from_rgb(120, 110, 240));
                ui.painter().text(r.center(), Align2::CENTER_CENTER, "M", FontId::proportional(17.0), WHITE);
                ui.vertical(|ui| {
                    ui.label(RichText::new("Mia").size(16.0).strong().color(WHITE));
                    ui.label(RichText::new("Online · Qwen2.5-3B-Instruct-4bit").size(11.0).color(DIM));
                });
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    let (r, _) = ui.allocate_exact_size(Vec2::splat(40.0), Sense::hover());
                    ui.painter().circle_filled(r.center(), 20.0, GLASS);
                    ui.painter().text(r.center(), Align2::CENTER_CENTER, "+", FontId::proportional(18.0), WHITE);
                });
            });
            ui.add_space(10.0);
            chat_bubble(ui, "hey! how was the beach today?", true);
            chat_bubble(ui, "Amazing, the light at sunset was unreal. I'm still in my sundress, sitting on the pier.", false);
            chat_bubble(ui, "send me a selfie", true);
            chat_bubble(ui, "Okay, give me a sec… here you go", false);
            ui.horizontal(|ui| {
                ui.add_space(36.0);
                let (r, _) = ui.allocate_exact_size(Vec2::new(230.0, 300.0), Sense::hover());
                let p = ui.painter();
                p.rect_filled(r, 20.0, Color32::from_rgb(40, 36, 52));
                let mut top = r;
                top.set_height(r.height() * 0.55);
                p.rect_filled(top, 20.0, Color32::from_rgb(70, 60, 110));
                p.text(r.min + Vec2::new(14.0, 18.0), Align2::LEFT_CENTER, "Imagine", FontId::proportional(11.0), WHITE);
                p.text(Pos2::new(r.min.x + 12.0, r.max.y - 34.0), Align2::LEFT_CENTER, "Sampling… 9/20",
                       FontId::proportional(12.0), WHITE);
                let bar = Rect::from_min_size(Pos2::new(r.min.x + 12.0, r.max.y - 18.0), Vec2::new(206.0, 4.0));
                p.rect_filled(bar, 2.0, Color32::from_gray(70));
                let mut done = bar;
                done.set_width(bar.width() * 0.45);
                p.rect_filled(done, 2.0, Color32::from_rgb(107, 158, 255));
                let stop = Pos2::new(r.max.x - 21.0, r.min.y + 21.0);
                p.circle_filled(stop, 13.0, Color32::from_black_alpha(140));
                p.line_segment([stop + Vec2::new(-4.0, -4.0), stop + Vec2::new(4.0, 4.0)], Stroke::new(1.8, WHITE));
                p.line_segment([stop + Vec2::new(-4.0, 4.0), stop + Vec2::new(4.0, -4.0)], Stroke::new(1.8, WHITE));
            });
            ui.horizontal(|ui| {
                ui.add_space(40.0);
                for icon in ["Copy", "Share", "Redo", "Delete", "..."] {
                    ui.label(RichText::new(icon).size(11.0).color(DIM));
                    ui.add_space(6.0);
                }
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    ui.add_space(40.0);
                    ui.label(RichText::new("1.04s").size(11.0).color(DIM));
                });
            });
            ui.add_space(10.0);
            Frame::new()
                .fill(GLASS)
                .stroke(Stroke::new(1.0, GLASS_STROKE))
                .corner_radius(26)
                .inner_margin(Margin::symmetric(12, 8))
                .show(ui, |ui| {
                    ui.set_width(ui.available_width());
                    ui.horizontal(|ui| {
                        ui.label(RichText::new(" + ").size(16.0).color(WHITE));
                        ui.label(RichText::new("Message Mia…").size(15.0).color(DIM));
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            let (r, _) = ui.allocate_exact_size(Vec2::splat(34.0), Sense::hover());
                            ui.painter().circle_filled(r.center(), 17.0, Color32::from_gray(110));
                            ui.painter().line_segment([r.center() + Vec2::new(0.0, 7.0), r.center() - Vec2::new(0.0, 7.0)], Stroke::new(2.0, Color32::BLACK));
                            ui.painter().line_segment([r.center() - Vec2::new(0.0, 7.0), r.center() + Vec2::new(-5.0, -2.0)], Stroke::new(2.0, Color32::BLACK));
                            ui.painter().line_segment([r.center() - Vec2::new(0.0, 7.0), r.center() + Vec2::new(5.0, -2.0)], Stroke::new(2.0, Color32::BLACK));
                            pill(ui, "Fast", None);
                            pill(ui, "Photo", None);
                        });
                    });
                });
        });
    }
}

fn chat_bubble(ui: &mut egui::Ui, text: &str, user: bool) {
    let max = ui.available_width() * 0.72;
    let layout = if user { Layout::right_to_left(Align::Min) } else { Layout::left_to_right(Align::Min) };
    ui.with_layout(layout, |ui| {
        if !user {
            let (r, _) = ui.allocate_exact_size(Vec2::splat(28.0), Sense::hover());
            ui.painter().circle_filled(r.center(), 14.0, Color32::from_rgb(120, 110, 240));
            ui.painter().text(r.center(), Align2::CENTER_CENTER, "M", FontId::proportional(13.0), WHITE);
        }
        Frame::new()
            .fill(if user { Color32::from_gray(51) } else { Color32::from_gray(28) })
            .corner_radius(20)
            .inner_margin(Margin::symmetric(14, 10))
            .show(ui, |ui| {
                ui.set_max_width(max);
                ui.add(egui::Label::new(RichText::new(text).size(15.0).color(WHITE)).wrap());
            });
    });
    ui.add_space(8.0);
}
