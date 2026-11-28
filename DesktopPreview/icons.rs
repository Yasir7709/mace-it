//! Thin line icons drawn with shapes (no font glyphs, so they never show as
//! empty boxes). Designed on a 24×24 grid like SF Symbols.

use eframe::egui::{self, Color32, Painter, Pos2, Rect, Shape, Stroke, Vec2};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Icon {
    Menu,
    Gear,
    Close,
    Plus,
    ArrowUp,
    Stop,
    Sliders,
    Photos,
    Cube,
    Sparkles,
    Wand,
    ChevronDown,
    Save,
    Share,
    Remix,
    Edit,
    Info,
    Dice,
}

struct Grid {
    origin: Pos2,
    s: f32,
}

impl Grid {
    fn p(&self, x: f32, y: f32) -> Pos2 {
        self.origin + Vec2::new(x, y) * self.s
    }
    fn pts(&self, list: &[(f32, f32)]) -> Vec<Pos2> {
        list.iter().map(|&(x, y)| self.p(x, y)).collect()
    }
}

/// Four-point star made of two crossing diamonds (both convex, so they fill cleanly).
fn star(p: &Painter, g: &Grid, cx: f32, cy: f32, r: f32, color: Color32) {
    let w = r * 0.22;
    p.add(Shape::convex_polygon(
        g.pts(&[(cx, cy - r), (cx + w, cy), (cx, cy + r), (cx - w, cy)]),
        color,
        Stroke::NONE,
    ));
    p.add(Shape::convex_polygon(
        g.pts(&[(cx - r, cy), (cx, cy - w), (cx + r, cy), (cx, cy + w)]),
        color,
        Stroke::NONE,
    ));
}

pub fn paint_icon(p: &Painter, rect: Rect, icon: Icon, color: Color32) {
    let side = rect.width().min(rect.height());
    let s = side / 24.0;
    let g = Grid {
        origin: rect.center() - Vec2::splat(side / 2.0),
        s,
    };
    let st = Stroke::new((1.5 * s).max(1.1), color);
    let line = |pts: &[(f32, f32)]| {
        p.add(Shape::line(g.pts(pts), st));
    };
    let closed = |pts: &[(f32, f32)]| {
        p.add(Shape::closed_line(g.pts(pts), st));
    };

    match icon {
        Icon::Menu => {
            for y in [7.0, 12.0, 17.0] {
                line(&[(4.0, y), (20.0, y)]);
            }
        }
        Icon::Gear => {
            let c = g.p(12.0, 12.0);
            p.circle_stroke(c, 3.0 * s, st);
            p.circle_stroke(c, 6.6 * s, st);
            for k in 0..8 {
                let a = k as f32 * std::f32::consts::PI / 4.0;
                let d = Vec2::new(a.cos(), a.sin());
                p.line_segment(
                    [c + d * 6.6 * s, c + d * 9.4 * s],
                    Stroke::new(st.width * 1.6, color),
                );
            }
        }
        Icon::Close => {
            line(&[(6.0, 6.0), (18.0, 18.0)]);
            line(&[(18.0, 6.0), (6.0, 18.0)]);
        }
        Icon::Plus => {
            line(&[(12.0, 4.5), (12.0, 19.5)]);
            line(&[(4.5, 12.0), (19.5, 12.0)]);
        }
        Icon::ArrowUp => {
            let bold = Stroke::new(st.width * 1.35, color);
            p.add(Shape::line(g.pts(&[(12.0, 19.0), (12.0, 5.0)]), bold));
            p.add(Shape::line(
                g.pts(&[(6.0, 11.0), (12.0, 5.0), (18.0, 11.0)]),
                bold,
            ));
        }
        Icon::Stop => {
            let r = Rect::from_center_size(g.p(12.0, 12.0), Vec2::splat(10.0 * s));
            p.rect_filled(r, 2.5 * s, color);
        }
        Icon::Sliders => {
            for (y, knob) in [(7.0, 15.0), (12.0, 8.0), (17.0, 13.0)] {
                line(&[(4.0, y), (20.0, y)]);
                p.circle_filled(g.p(knob, y), 2.4 * s, color);
            }
        }
        Icon::Photos => {
            // back card (only the visible edges) + front card with a small landscape
            line(&[
                (8.0, 8.0),
                (8.0, 4.5),
                (20.0, 4.5),
                (20.0, 15.5),
                (16.5, 15.5),
            ]);
            let front = Rect::from_min_max(g.p(4.0, 8.0), g.p(16.5, 19.5));
            p.rect_stroke(front, 2.0 * s, st, egui::StrokeKind::Middle);
            line(&[
                (5.0, 18.0),
                (9.0, 14.0),
                (11.5, 16.5),
                (13.0, 15.0),
                (15.5, 17.5),
            ]);
            p.circle_filled(g.p(8.0, 11.3), 1.1 * s, color);
        }
        Icon::Cube => {
            closed(&[
                (12.0, 3.5),
                (19.5, 7.7),
                (19.5, 16.3),
                (12.0, 20.5),
                (4.5, 16.3),
                (4.5, 7.7),
            ]);
            line(&[(4.5, 7.7), (12.0, 12.0), (19.5, 7.7)]);
            line(&[(12.0, 12.0), (12.0, 20.5)]);
        }
        Icon::Sparkles => {
            star(p, &g, 10.5, 13.0, 8.0, color);
            star(p, &g, 18.5, 5.5, 3.5, color);
        }
        Icon::Wand => {
            p.add(Shape::line(
                g.pts(&[(4.0, 20.0), (14.5, 9.5)]),
                Stroke::new(st.width * 1.4, color),
            ));
            star(p, &g, 17.5, 6.5, 4.5, color);
        }
        Icon::ChevronDown => {
            line(&[(7.0, 9.5), (12.0, 14.5), (17.0, 9.5)]);
        }
        Icon::Save => {
            line(&[(12.0, 4.0), (12.0, 15.0)]);
            line(&[(7.0, 10.0), (12.0, 15.0), (17.0, 10.0)]);
            line(&[(5.0, 20.0), (19.0, 20.0)]);
        }
        Icon::Share => {
            line(&[
                (8.5, 10.0),
                (5.5, 10.0),
                (5.5, 21.0),
                (18.5, 21.0),
                (18.5, 10.0),
                (15.5, 10.0),
            ]);
            line(&[(12.0, 15.0), (12.0, 3.0)]);
            line(&[(8.0, 7.0), (12.0, 3.0), (16.0, 7.0)]);
        }
        Icon::Remix => {
            let c = g.p(12.0, 12.0);
            let r = 7.5 * s;
            let mut pts = Vec::new();
            for i in 0..=24 {
                let a = (-60.0 + 270.0 * i as f32 / 24.0).to_radians();
                pts.push(c + Vec2::new(a.cos(), a.sin()) * r);
            }
            let end = *pts.last().unwrap();
            p.add(Shape::line(pts, st));
            // arrow head at the end of the arc (pointing right)
            p.add(Shape::line(
                vec![
                    end + Vec2::new(-3.5, -3.0) * s,
                    end,
                    end + Vec2::new(-3.5, 3.0) * s,
                ],
                st,
            ));
        }
        Icon::Edit => {
            closed(&[
                (4.0, 20.0),
                (5.2, 15.2),
                (15.5, 4.9),
                (19.1, 8.5),
                (8.8, 18.8),
            ]);
            line(&[(13.4, 7.0), (17.0, 10.6)]);
        }
        Icon::Info => {
            p.circle_stroke(g.p(12.0, 12.0), 9.0 * s, st);
            line(&[(12.0, 11.0), (12.0, 17.0)]);
            p.circle_filled(g.p(12.0, 7.6), 1.1 * s, color);
        }
        Icon::Dice => {
            let r = Rect::from_min_max(g.p(4.0, 4.0), g.p(20.0, 20.0));
            p.rect_stroke(r, 3.5 * s, st, egui::StrokeKind::Middle);
            for (x, y) in [(8.5, 8.5), (12.0, 12.0), (15.5, 15.5)] {
                p.circle_filled(g.p(x, y), 1.4 * s, color);
            }
        }
    }
}

/// Small outlined rectangle with an aspect ratio's real proportions.
pub fn paint_aspect_shape(p: &Painter, rect: Rect, w: f32, h: f32, color: Color32) {
    let max = rect.width().min(rect.height());
    let scale = max / w.max(h);
    let size = Vec2::new((w * scale).max(6.0), (h * scale).max(6.0));
    let r = Rect::from_center_size(rect.center(), size);
    p.rect_stroke(r, 2.5, Stroke::new(1.4, color), egui::StrokeKind::Middle);
}
