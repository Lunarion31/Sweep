//! Resolution-independent counterparts of the Swift sidebar symbols and particle bars.
use crate::{ui::*, Tool};
use eframe::egui::{self, vec2, Align2, Color32, FontId, Painter, Pos2, Rect, Sense, Stroke, StrokeKind, Ui};

pub const COLORS: [Color32; 9] = [
    Color32::from_rgb(151, 132, 255),
    Color32::from_rgb(47, 201, 210),
    APPS,
    Color32::from_rgb(255, 163, 80),
    Color32::from_rgb(251, 124, 181),
    SAFE,
    Color32::from_rgb(239, 197, 91),
    BLUE,
    Color32::from_rgb(135, 136, 154),
];
pub fn icon(p: &Painter, c: Pos2, t: Tool, color: Color32) {
    let s = Stroke::new(1.5_f32, color);
    let at = |x: f32, y: f32| c + vec2(x, y);
    let line = |a, b| {
        p.line_segment([a, b], s);
    };
    let ring = |c, r| {
        p.circle_stroke(c, r, s);
    };
    let box_at = |c, w, h| {
        p.rect_stroke(Rect::from_center_size(c, vec2(w, h)), 2, s, StrokeKind::Inside);
    };
    match t {
        Tool::CleanUp => {
            for (center, r) in [(at(-2., 1.), 6.5), (at(5., -5.), 3.)] {
                let points = (0..=8)
                    .map(|i| {
                        center
                            + egui::Vec2::angled(i as f32 * std::f32::consts::FRAC_PI_4)
                                * if i % 2 == 0 { r } else { r * 0.32 }
                    })
                    .collect();
                p.add(egui::Shape::line(points, s));
            }
        }
        Tool::Smart => {
            ring(at(-1.5, -1.5), 5.6);
            line(at(2.5, 2.5), at(7., 7.));
            line(at(-4., -1.), at(-2., 1.));
            line(at(-2., 1.), at(1., -3.));
        }
        Tool::Apps => {
            box_at(at(0., 1.5), 11., 12.);
            line(at(-7., -5.), at(7., -5.));
            line(at(-3., -7.), at(3., -7.));
            for x in [-2., 2.] {
                line(at(x, -2.), at(x, 4.));
            }
        }
        Tool::Large => {
            box_at(c, 13., 16.);
            for i in 0..5 {
                let x = if i % 2 == 0 { -2. } else { 0. };
                let y = i as f32 * 2. - 7.;
                line(at(x, y), at(x + 2., y));
            }
            box_at(at(0., 4.), 4., 4.);
        }
        Tool::Duplicates => {
            box_at(at(-2., -2.), 11., 11.);
            box_at(at(2., 2.), 11., 11.);
        }
        Tool::Map => {
            for x in [-4., 4.] {
                for y in [-4., 4.] {
                    box_at(at(x, y), 6.5, 6.5);
                }
            }
        }
        Tool::History => {
            ring(c, 6.5);
            line(at(-7., -7.), at(-7., -2.));
            line(at(-7., -2.), at(-3., -2.));
            line(c, at(0., -4.));
            line(c, at(3., 2.));
        }
        Tool::Settings => {
            for (y, x) in [(-5., -3.), (0., 4.), (5., -1.)] {
                line(at(-7., y), at(x - 2., y));
                line(at(x + 2., y), at(7., y));
                ring(at(x, y), 1.8);
            }
        }
    }
}

pub fn folder(p: &Painter, c: Pos2, color: Color32) {
    p.rect_filled(
        Rect::from_center_size(c + vec2(-5., -6.), vec2(10., 5.)),
        2,
        color,
    );
    p.rect_filled(
        Rect::from_center_size(c, vec2(21., 14.)),
        3,
        color.gamma_multiply(0.65),
    );
    p.rect_filled(
        Rect::from_center_size(c + vec2(0., -2.), vec2(17., 8.)),
        2,
        Color32::from_gray(205),
    );
    p.rect_filled(Rect::from_center_size(c + vec2(0., 3.), vec2(22., 12.)), 3, color);
}

// Fractions are cumulative. The unfilled part represents free space.
pub fn particles(p: &Painter, r: Rect, rows: usize, segments: &[(f32, Color32)]) {
    if !p.clip_rect().intersects(r) {
        return;
    }
    let cols = (r.width() / 6.).floor().max(1.) as usize;
    let step = vec2(r.width() / cols as f32, r.height() / rows as f32);
    let size = step.min_elem() * 0.74;
    for x in 0..cols {
        let f = (x as f32 + 0.5) / cols as f32;
        let color = segments.iter().find(|(end, _)| f <= *end).map(|s| s.1);
        for y in 0..rows {
            let seed = (x * 157 + y * 71 + x * y * 17) % 97;
            let tint = match color {
                Some(c) => c.gamma_multiply(if seed < 8 {
                    1.
                } else if y == 0 || y + 1 == rows {
                    0.75
                } else {
                    0.25 + seed as f32 / 255.
                }),
                None => Color32::from_white_alpha(12),
            };
            let center = r.min + vec2(x as f32 + 0.5, y as f32 + 0.5) * step;
            p.rect_filled(Rect::from_center_size(center, vec2(size, size)), 1, tint);
        }
    }
}
pub fn chip(ui: &mut Ui, t: Tool, color: Color32) {
    let (r, _) = ui.allocate_exact_size(vec2(35., 35.), Sense::hover());
    ui.painter().rect_filled(r, 10, color.gamma_multiply(0.15));
    icon(ui.painter(), r.center(), t, color);
}

pub fn document(ui: &mut Ui, ext: &str, color: Color32) -> bool {
    let (r, response) = ui.allocate_exact_size(vec2(ui.available_width(), 94.), Sense::click());
    if ui.is_rect_visible(r) {
        let p = ui.painter_at(r);
        p.rect_filled(
            r,
            9,
            color.gamma_multiply(if response.hovered() { 0.18 } else { 0.07 }),
        );
        particles(&p, r.shrink(4.), 14, &[(1., color.gamma_multiply(0.23))]);
        let c = r.center();
        let points = vec![
            c + vec2(-23., -32.),
            c + vec2(8., -32.),
            c + vec2(23., -17.),
            c + vec2(23., 32.),
            c + vec2(-23., 32.),
        ];
        p.add(egui::Shape::convex_polygon(
            points,
            Color32::from_gray(237),
            Stroke::NONE,
        ));
        p.add(egui::Shape::convex_polygon(
            vec![c + vec2(8., -32.), c + vec2(8., -17.), c + vec2(23., -17.)],
            Color32::from_gray(178),
            Stroke::NONE,
        ));
        let label = Rect::from_center_size(c + vec2(21., 23.), vec2(44., 18.));
        p.rect_filled(label, 5, color);
        p.text(
            label.center(),
            Align2::CENTER_CENTER,
            ext,
            FontId::monospace(10.),
            BG,
        );
        let eye = r.right_top() + vec2(-18., 17.);
        p.circle_filled(eye, 12., Color32::from_black_alpha(130));
        p.add(egui::Shape::ellipse_stroke(
            eye,
            vec2(7., 4.),
            Stroke::new(1.2_f32, TEXT),
        ));
        p.circle_filled(eye, 2.5, TEXT);
    }
    response
        .on_hover_cursor(egui::CursorIcon::PointingHand)
        .on_hover_text("Show in folder")
        .clicked()
}
