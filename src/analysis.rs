//! On-device burst detection and ranking from small, consistently scaled previews.

const SIDE: usize = 96;
const GRID: usize = 8;
const TILE: usize = SIDE / GRID;
const CELLS: usize = GRID * GRID;
const PIXELS: usize = SIDE * SIDE;

#[derive(Clone, Copy, Debug)]
pub struct Features {
    // Removing a global luminance offset tolerates small changes of exposure.
    rgb: [[f32; 3]; CELLS],
    texture: [f32; CELLS],
    mean: f32,
    variance: f32,
    pub focus: f32,
    pub light: f32,
}

impl Features {
    pub fn quality(&self) -> f32 {
        0.65 * self.focus + 0.35 * self.light
    }
}

fn square(x: f32) -> f32 {
    x * x
}

/// Expects a 96 × 96 RGBA thumbnail. The caller composites any transparency.
pub fn analyze(rgba: &[u8]) -> Features {
    assert_eq!(rgba.len(), PIXELS * 4);
    let mut rgb = [[0.0; 3]; CELLS];
    let mut luma_sum = [0.0; CELLS];
    let mut texture = [0.0; CELLS];
    let mut luminance = [0.0; PIXELS];
    let mut clipped = 0;

    let (pixels, _) = rgba.as_chunks::<4>();
    for (i, pixel) in pixels.iter().enumerate() {
        let (x, y) = (i % SIDE, i / SIDE);
        let cell = (y / TILE) * GRID + x / TILE;
        for (sum, byte) in rgb[cell].iter_mut().zip(pixel) {
            *sum += *byte as f32;
        }
        let luma =
            (77 * pixel[0] as u32 + 150 * pixel[1] as u32 + 29 * pixel[2] as u32) as f32 / 256.0;
        luma_sum[cell] += luma;
        texture[cell] += square(luma);
        if !(8.0..=247.0).contains(&luma) {
            clipped += 1;
        }
        luminance[i] = luma;
    }

    let mean = luma_sum.iter().sum::<f32>() / PIXELS as f32;
    let area = (TILE * TILE) as f32;
    let mut variance = 0.0;
    for i in 0..CELLS {
        let local = luma_sum[i] / area;
        variance += square(local - mean);
        texture[i] = (texture[i] / area - square(local)).max(0.0).sqrt();
        for channel in &mut rgb[i] {
            *channel = *channel / area - mean;
        }
    }

    // Sobel gradients average neighbouring pixels. Ignore weak gradients
    // so sensor grain doesn't automatically outrank real edges in a burst.
    let mut energy = 0.0;
    let mut weights = 0.0;
    for y in 1..SIDE - 1 {
        for x in 1..SIDE - 1 {
            let i = y * SIDE + x;
            let p = &luminance;
            let diagonal = p[i + SIDE + 1] - p[i - SIDE - 1];
            let other = p[i - SIDE + 1] - p[i + SIDE - 1];
            let gx = diagonal + other + 2.0 * (p[i + 1] - p[i - 1]);
            let gy = diagonal - other + 2.0 * (p[i + SIDE] - p[i - SIDE]);
            let detail = ((square(gx) + square(gy)) / 64.0 - 16.0).max(0.0);
            let central = (24..72).contains(&x) && (24..72).contains(&y);
            let weight = if central { 2.0 } else { 1.0 };
            energy += weight * detail;
            weights += weight;
        }
    }
    let gradient = (energy / weights).sqrt();
    let exposure = 1.0 - square((mean - 127.5) / 127.5);
    let range = 1.0 - clipped as f32 / PIXELS as f32;
    Features {
        rgb,
        texture,
        mean,
        variance: variance / CELLS as f32,
        focus: 100.0 * gradient / (gradient + 9.0),
        light: 100.0 * (3.0 * exposure + 4.0 * range) / 7.0,
    }
}

fn similar(a: &Features, b: &Features) -> bool {
    // Require tighter agreement in featureless scenes. Without this guard,
    // correcting the exposure would make every solid gray look identical.
    let contrast = a.variance + b.variance;
    if (a.mean - b.mean).abs() > (contrast + 16.0).sqrt().min(36.0) {
        return false;
    }
    // Both an absolute cap and a contrast-relative cap on mean squared error.
    let color_limit = (0.25 * contrast + 16.0).min(24.0 * 24.0) * (3 * CELLS) as f32;
    let texture_limit = (0.06 * contrast + 64.0).min(24.0 * 24.0) * CELLS as f32;
    let mut color_error = 0.0;
    let mut texture_error = 0.0;
    for i in 0..CELLS {
        for c in 0..3 {
            color_error += square(a.rgb[i][c] - b.rgb[i][c]);
        }
        texture_error += square(a.texture[i] - b.texture[i]);
        if color_error > color_limit || texture_error > texture_limit {
            return false;
        }
    }
    true
}

/// Per input, return (series ID, quality 0..100, recommended).
/// Series start at 1. Singletons and unsupported media have ID 0.
pub fn group(images: &[Option<Features>]) -> Vec<(u32, u32, bool)> {
    let mut results = vec![(0, 0, false); images.len()];
    let mut series: Vec<Vec<(usize, &Features)>> = Vec::new();
    for (i, image) in images.iter().enumerate() {
        let Some(image) = image else { continue };
        results[i].1 = image.quality().round() as u32;
        // Check all members so a chain of small changes cannot join two
        // unrelated endpoints. Input order resolves ambiguous matches.
        if let Some(matches) = series
            .iter_mut()
            .find(|members| members.iter().all(|(_, other)| similar(image, other)))
        {
            matches.push((i, image));
        } else {
            series.push(vec![(i, image)]);
        }
    }
    for (id, members) in series.iter().filter(|s| s.len() > 1).enumerate() {
        let mut best = members[0];
        for &(i, image) in members {
            results[i].0 = id as u32 + 1;
            if image.quality() > best.1.quality() {
                best = (i, image);
            }
        }
        results[best.0].2 = true;
    }
    results
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(pixel: impl Fn(usize, usize) -> [u8; 3]) -> Option<Features> {
        let mut bytes = Vec::with_capacity(PIXELS * 4);
        for i in 0..PIXELS {
            bytes.extend(pixel(i % SIDE, i / SIDE));
            bytes.push(255);
        }
        Some(analyze(&bytes))
    }

    #[test]
    fn finds_interleaved_series_and_breaks_ties_by_input_order() {
        let vertical = frame(|x, _| [if x < 48 { 40 } else { 190 }; 3]);
        let horizontal = frame(|_, y| [if y < 48 { 40 } else { 190 }; 3]);
        let shifted = frame(|x, _| [if x < 50 { 50 } else { 200 }; 3]);
        let r = group(&[None, vertical, horizontal, shifted, None, horizontal]);
        assert_eq!(r[0], (0, 0, false));
        assert_eq!(r[4], (0, 0, false));
        assert_eq!(
            r.iter().map(|x| x.0).collect::<Vec<_>>(),
            [0, 1, 2, 1, 0, 2]
        );
        assert!(r[2].2 && !r[5].2);
        assert_ne!(r[1].2, r[3].2);
        assert!(r.iter().all(|x| x.1 <= 100));
    }

    #[test]
    fn prefers_a_focused_edge_to_a_soft_one() {
        let soft = frame(|x, _| [40 + 20 * x.saturating_sub(44).min(8) as u8; 3]);
        let sharp = frame(|x, _| [if x < 48 { 40 } else { 200 }; 3]);
        let r = group(&[soft, sharp]);
        assert_eq!((r[0].0, r[1].0), (1, 1));
        assert!(r[1].1 > r[0].1 && r[1].2 && !r[0].2);
        assert_eq!(group(&[sharp]), [(0, r[1].1, false)]);
    }

    #[test]
    fn low_amplitude_grain_does_not_count_as_detail() {
        let noise = frame(|x, y| [125 + ((x * 7 + y * 13) % 6) as u8; 3]).unwrap();
        let detail = frame(|x, _| [if x < 48 { 114 } else { 142 }; 3]).unwrap();
        assert_eq!(noise.focus, 0.0);
        assert!(detail.focus > noise.focus && detail.quality() > noise.quality());
    }

    #[test]
    fn penalizes_clipped_highlights() {
        let bright = frame(|x, _| [if x < 48 { 95 } else { 255 }; 3]);
        let balanced = frame(|x, _| [if x < 48 { 65 } else { 225 }; 3]);
        let r = group(&[bright, balanced]);
        assert!(r[1].1 > r[0].1 && r[1].2);
    }

    #[test]
    fn keeps_unrelated_flat_colors_and_textures_separate() {
        let white = frame(|_, _| [255; 3]);
        let gray = frame(|_, _| [127; 3]);
        let green = frame(|_, _| [0, 217, 0]);
        let checks = frame(|x, y| [if (x + y) % 2 == 0 { 0 } else { 255 }; 3]);
        let r = group(&[white, gray, green, checks]);
        assert!(r.iter().all(|x| x.0 == 0 && !x.2));
        assert_eq!(r[0].1, 0);
        assert!(group(&[]).is_empty());
    }

    #[test]
    fn prevents_bridging_through_an_intermediate_frame() {
        let scene = |offset: u8| frame(|x, _| [offset + if x < 48 { 20 } else { 180 }; 3]);
        let r = group(&[scene(24), scene(0), scene(48)]);
        assert_eq!((r[0].0, r[1].0, r[2].0), (1, 1, 0));
    }
}
