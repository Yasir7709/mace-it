//! Placeholder "preview engine" (same idea as FakeEngine.swift): a colourful
//! gradient that starts as noise and gets clearer step by step.

use eframe::egui::{Color32, ColorImage};

pub struct SplitMix64(u64);

impl SplitMix64 {
    pub fn new(seed: u64) -> Self {
        SplitMix64(seed.wrapping_add(0x9E37_79B9_7F4A_7C15))
    }
    pub fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    pub fn unit(&mut self) -> f64 {
        (self.next() >> 11) as f64 / (1u64 << 53) as f64
    }
}

pub fn stable_hash(text: &str) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in text.bytes() {
        h ^= b as u64;
        h = h.wrapping_mul(0x0000_0100_0000_01B3);
    }
    h
}

fn hsv(h: f64, s: f64, v: f64) -> [f64; 3] {
    let i = ((h * 6.0) as i64).rem_euclid(6);
    let f = h * 6.0 - (h * 6.0).floor();
    let p = v * (1.0 - s);
    let q = v * (1.0 - f * s);
    let t = v * (1.0 - (1.0 - f) * s);
    match i {
        0 => [v, t, p],
        1 => [q, v, p],
        2 => [p, v, t],
        3 => [p, q, v],
        4 => [t, p, v],
        _ => [v, p, q],
    }
}

fn random_color(rng: &mut SplitMix64) -> [f64; 3] {
    let h = rng.unit();
    let s = 0.55 + 0.4 * rng.unit();
    let v = 0.55 + 0.45 * rng.unit();
    hsv(h, s, v)
}

#[derive(Clone)]
pub struct FakePainter {
    top: [f64; 3],
    bottom: [f64; 3],
    blobs: Vec<([f64; 2], f64, [f64; 3])>,
    seed: u64,
}

impl FakePainter {
    pub fn new(prompt: &str, seed: u32) -> Self {
        let s = stable_hash(prompt) ^ seed as u64;
        let mut rng = SplitMix64::new(s);
        let top = random_color(&mut rng);
        let b = random_color(&mut rng);
        let bottom = [b[0] * 0.35, b[1] * 0.35, b[2] * 0.35];
        let count = 4 + (rng.next() % 4) as usize;
        let mut blobs = Vec::new();
        for _ in 0..count {
            let c = random_color(&mut rng);
            blobs.push(([rng.unit(), rng.unit()], 0.12 + 0.3 * rng.unit(), c));
        }
        FakePainter {
            top,
            bottom,
            blobs,
            seed: s,
        }
    }

    /// progress 0 = pure noise, 1 = clean. `input` = (photo, how much of it to keep).
    pub fn render(
        &self,
        w: usize,
        h: usize,
        progress: f64,
        input: Option<(&ColorImage, f64)>,
    ) -> ColorImage {
        let noise = (1.0 - progress).max(0.0).powf(1.3);
        let mut rng = SplitMix64::new(self.seed.wrapping_add((progress * 1000.0) as u64));
        let mut px = Vec::with_capacity(w * h);
        for y in 0..h {
            let fy = y as f64 / h as f64;
            for x in 0..w {
                let fx = x as f64 / w as f64;
                let mut c = [
                    self.top[0] * (1.0 - fy) + self.bottom[0] * fy,
                    self.top[1] * (1.0 - fy) + self.bottom[1] * fy,
                    self.top[2] * (1.0 - fy) + self.bottom[2] * fy,
                ];
                for (pos, r, bc) in &self.blobs {
                    let dx = fx - pos[0];
                    let dy = fy - pos[1];
                    let wgt = (-(dx * dx + dy * dy) / (r * r)).exp() * 0.8;
                    for k in 0..3 {
                        c[k] += (bc[k] - c[k]) * wgt;
                    }
                }
                if let Some((img, keep)) = input {
                    let ix = ((fx * img.size[0] as f64) as usize).min(img.size[0] - 1);
                    let iy = ((fy * img.size[1] as f64) as usize).min(img.size[1] - 1);
                    let p = img.pixels[iy * img.size[0] + ix];
                    let pc = [
                        p.r() as f64 / 255.0,
                        p.g() as f64 / 255.0,
                        p.b() as f64 / 255.0,
                    ];
                    for k in 0..3 {
                        c[k] = c[k] * (1.0 - keep) + pc[k] * keep;
                    }
                }
                if noise > 0.001 {
                    for k in 0..3 {
                        c[k] = c[k] * (1.0 - noise) + rng.unit() * noise;
                    }
                }
                px.push(Color32::from_rgb(
                    (c[0].clamp(0.0, 1.0) * 255.0) as u8,
                    (c[1].clamp(0.0, 1.0) * 255.0) as u8,
                    (c[2].clamp(0.0, 1.0) * 255.0) as u8,
                ));
            }
        }
        ColorImage {
            size: [w, h],
            pixels: px,
        }
    }
}
