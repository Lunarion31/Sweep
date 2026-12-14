//! Shared press-and-hold control. Only the gesture can submit a request.
use crate::ui::heading;
use eframe::egui::{self, vec2, Align2, Color32, Pos2, Rect, Sense, Stroke, Ui};

const DURATION: f64 = 1.5;
#[derive(Clone, Copy, Default)]
pub enum Status {
    #[default]
    Idle,
    Moving(&'static str),
    Completed(&'static str, f64),
}
impl Status {
    pub fn for_source(self, source: &str) -> Self {
        match self {
            Self::Moving(s) | Self::Completed(s, _) if s == source => self,
            _ => Self::Idle,
        }
    }
    pub fn completed(self) -> bool {
        matches!(self, Self::Completed(..))
    }
}

#[derive(Clone, Copy, Default)]
struct Gesture(Option<(f64, Pos2)>);
impl Gesture {
    fn update(&mut self, now: f64, pressed: bool, position: Option<Pos2>) -> bool {
        let Some(pos) = position else {
            self.0 = None;
            return false;
        };
        if pressed {
            self.0 = Some((now, pos));
        }
        let Some((start, origin)) = self.0 else {
            return false;
        };
        if pos.distance(origin) > 40. {
            self.0 = None;
            return false;
        }
        if now - start >= DURATION {
            self.0 = None;
            return true;
        }
        false
    }
}

pub fn hold(ui: &mut Ui, id: &str, label: &str, enabled: bool, width: f32, status: Status) -> bool {
    let (rect, resp) = ui.allocate_exact_size(vec2(width, 38.), Sense::click_and_drag());
    let key = ui.id().with(("hold", id));
    let mut gesture: Gesture = ui.data(|m| m.get_temp(key)).unwrap_or_default();
    let active = enabled && matches!(status, Status::Idle);
    let (now, pressed, pos) = ui.input(|i| {
        let valid =
            active && i.focused && i.pointer.primary_down() && resp.is_pointer_button_down_on();
        (
            i.time,
            i.pointer.primary_pressed(),
            i.pointer.interact_pos().filter(|_| valid),
        )
    });
    let submit = gesture.update(now, pressed, pos);
    ui.data_mut(|m| m.insert_temp(key, gesture));
    let elapsed = gesture.0.map(|(t, _)| now - t);
    if elapsed.is_some() || status.completed() || submit {
        ui.ctx().request_repaint();
    }
    let (progress, message, completion) = match status {
        Status::Completed(_, t) => (1., "Moved to Trash".to_owned(), Some((now - t) as f32)),
        Status::Moving(_) => (1., "Moving…".to_owned(), None),
        Status::Idle if submit => (
            1.,
            if id == "uninstall" {
                "Uninstalling…"
            } else {
                "Moving…"
            }
            .into(),
            None,
        ),
        Status::Idle => match elapsed {
            Some(t) => {
                let seconds = ((DURATION - t) * 10.).ceil().max(1.) / 10.;
                let verb = if id == "uninstall" {
                    "Uninstalling"
                } else {
                    "Moving"
                };
                (
                    (t / DURATION) as f32,
                    format!("{verb} in {seconds:.1} s"),
                    None,
                )
            }
            None => (0., label.to_owned(), None),
        },
    };
    let scale = ui.ctx().animate_bool_with_time(
        key.with("press"),
        progress > 0. && completion.is_none(),
        0.18,
    );
    let face = Rect::from_center_size(rect.center(), rect.size() * (1. - 0.02 * scale));
    let mut p = ui.painter_at(rect);
    if !enabled && matches!(status, Status::Idle) {
        p.set_opacity(0.42);
    }
    paint(&p, face, progress, &message, completion);
    if active {
        resp.on_hover_cursor(egui::CursorIcon::PointingHand);
    }
    submit
}

// Match HoldFace in Components.swift. Every segment has five columns, and the
// same deterministic noise sets both the idle texture and the advancing edge.
fn paint(p: &egui::Painter, r: Rect, progress: f32, message: &str, completion: Option<f32>) {
    let radius = r.height() / 2.;
    p.rect_filled(r, 19, Color32::from_rgb(28, 28, 34));
    let count = (r.width() / 18.55).round().max(10.) as usize;
    let stride = (r.width() + 2.) / count as f32;
    let step = (stride - 2.) / 5.;
    let rows = (r.height() / step).round() as usize;
    let dy = r.height() / rows as f32;
    let mut mesh = egui::Mesh::default();
    for i in 0..count {
        let distance = progress * count as f32 - i as f32;
        let wave = (1. - (distance - 1.5).abs() / 1.35).max(0.);
        let settled = ((completion.unwrap_or_default() - i as f32 * 0.017) * 6.).clamp(0., 1.);
        let gap = 0.34 - 0.22 * settled;
        for row in 0..rows {
            let top = row as f32 * dy + gap;
            let bottom = (row + 1) as f32 * dy - gap;
            let y = ((top + bottom) / 2. - radius).abs();
            let inset = radius - (radius * radius - y * y).max(0.).sqrt();
            for col in 0..5 {
                let noise =
                    ((i * 1777 + row * 197 + col * 89 + row * col * 23) % 101) as f32 / 101.;
                let x = i as f32 * stride + col as f32 * step;
                let left = (x + gap - if col == 0 { settled * 0.5 } else { 0. }).max(inset);
                let right = (x + step - gap + if col == 4 { settled * 0.5 } else { 0. })
                    .min(r.width() - inset);
                if right <= left {
                    continue;
                }
                let color = if distance > noise {
                    let variation = (noise - 0.5) * (1. - settled) * 1.35;
                    let flash = wave * (1. - settled);
                    let channel = |x: f32| (255. * x) as u8;
                    Color32::from_rgb(
                        channel(0.92 + variation * 0.32 + flash * 0.12),
                        channel(0.38 + variation * 0.32 + flash * 0.31 + settled * 0.07),
                        channel(0.40 + variation * 0.31 + flash * 0.26 + settled * 0.06),
                    )
                } else {
                    // Match Swift's low-contrast white overlay in display space.
                    let alpha = (255. * (0.040 + 0.028 * noise)) as u8;
                    Color32::from_rgba_premultiplied(alpha, alpha, alpha, alpha)
                };
                mesh.add_colored_rect(
                    Rect::from_min_max(r.min + vec2(left, top), r.min + vec2(right, bottom)),
                    color,
                );
            }
        }
    }
    p.add(mesh);
    p.rect_stroke(
        r,
        19,
        Stroke::new(1_f32, Color32::from_rgba_premultiplied(24, 24, 24, 24)),
        egui::StrokeKind::Inside,
    );
    let font = heading(14.);
    let c = r.center() + vec2(if completion.is_some() { 10. } else { 0. }, 0.);
    p.text(
        c + vec2(0., 1.),
        Align2::CENTER_CENTER,
        message,
        font.clone(),
        Color32::from_black_alpha(160),
    );
    let title = p.text(c, Align2::CENTER_CENTER, message, font, Color32::WHITE);
    if completion.is_some() {
        let mark = title.left_center() - vec2(14., 0.);
        p.add(egui::Shape::line(
            vec![
                mark + vec2(-5., 0.),
                mark + vec2(-1., 4.),
                mark + vec2(6., -5.),
            ],
            Stroke::new(2_f32, Color32::WHITE),
        ));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn button_submits_once_after_primary_hold() {
        let ctx = egui::Context::default();
        crate::ui::setup(&ctx);
        let pos = egui::pos2(100., 25.);
        let frame = |time, events| {
            let mut submitted = false;
            let input = egui::RawInput {
                time: Some(time),
                events,
                ..Default::default()
            };
            let _ = ctx.run(input, |ctx| {
                egui::CentralPanel::default().show(ctx, |ui| {
                    submitted |= hold(ui, "test", "Hold", true, 334., Status::Idle);
                });
            });
            submitted
        };
        let pointer = |pressed| egui::Event::PointerButton {
            pos,
            button: egui::PointerButton::Primary,
            pressed,
            modifiers: Default::default(),
        };
        assert!(!frame(0., vec![egui::Event::PointerMoved(pos)]));
        assert!(!frame(1., vec![pointer(true)]));
        assert!(!frame(2.49, vec![]));
        assert!(frame(2.5, vec![]));
        assert!(!frame(4.1, vec![]));
        assert!(!frame(4.2, vec![pointer(false)]));
    }

    #[test]
    fn requires_one_continuous_hold() {
        let mut g = Gesture::default();
        let pos = Some(Pos2::ZERO);
        assert!(!g.update(0., true, pos));
        assert!(!g.update(1.49, false, pos));
        assert!(!g.update(1.5, false, None));
        assert!(!g.update(2., false, pos));
        assert!(!g.update(3., true, pos));
        assert!(g.update(4.5, false, pos));
        assert!(!g.update(6., false, pos));
    }
    #[test]
    fn moving_too_far_cancels_until_next_press() {
        let mut g = Gesture::default();
        assert!(!g.update(0., true, Some(Pos2::ZERO)));
        assert!(!g.update(1., false, Some(egui::pos2(41., 0.))));
        assert!(!g.update(2., false, Some(Pos2::ZERO)));
    }
}
