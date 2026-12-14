use crate::{art::*, ui::*, App, Msg, Tool};
use eframe::egui::{self, vec2, Align2, Color32, FontId, Rect, RichText, Sense, Stroke, StrokeKind, Ui};
use std::path::PathBuf;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use sweep_core::{
    fs,
    storage::{self, Disk, Entry, Listing},
};

mod motion;
#[derive(Default)]
pub struct Storage {
    motion: motion::Motion,
    pub disk: Option<Disk>,
    category: Option<storage::Category>,
    stack: Vec<Listing>,
    generation: u64,
    measured: storage::Totals,
    pending: Option<Arc<AtomicBool>>,
}
impl Storage {
    pub fn progress(&mut self, id: u64, totals: storage::Totals) {
        if self.generation == id && self.pending.is_some() {
            self.measured = totals;
        }
    }
    pub fn finish(&mut self, id: u64, list: Listing, disk: Option<Disk>) {
        if id == self.generation {
            self.motion.transfer = None;
            self.stack.push(list);
            self.disk = disk;
            self.pending = None;
        }
    }
    pub fn cancel(&mut self) {
        if let Some(stop) = self.pending.take() {
            stop.store(true, Ordering::Relaxed);
        }
        self.generation += 1;
    }
    pub fn ready(&self) -> bool {
        self.pending.is_none()
    }
}
pub fn load(app: &mut App, path: PathBuf) {
    app.storage.cancel();
    app.storage.measured = Default::default();
    let ctx = app.ctx.clone();
    let id = app.storage.generation;
    let stop = Arc::new(AtomicBool::new(false));
    app.storage.pending = Some(stop.clone());
    app.spawn(move |tx| {
        let list = storage::list(path, &stop, |totals| {
            App::send_repaint(&ctx, tx, Msg::Measuring(id, totals))
        });
        if !stop.load(Ordering::Relaxed) {
            let _ = tx.send(Msg::Folder(id, list, storage::disk(&fs::home())));
        }
    });
}
pub fn refresh(app: &mut App) {
    app.storage.stack.clear();
    load(app, fs::home());
}
pub fn drive(ui: &mut Ui, disk: Disk) -> bool {
    let (r, resp) = ui.allocate_exact_size(vec2(ui.available_width(), 92.), Sense::click());
    let p = ui.painter();
    p.rect_filled(r, 14, if resp.hovered() { CARD_HI } else { CARD });
    p.rect_stroke(
        r,
        14,
        Stroke::new(1_f32, Color32::from_white_alpha(35)),
        StrokeKind::Inside,
    );
    let at = r.min + vec2(14., 19.);
    let base = Rect::from_center_size(at + vec2(6., 0.), vec2(16., 11.));
    p.rect_stroke(base, 3, Stroke::new(1.3_f32, TEXT), StrokeKind::Inside);
    p.hline(base.x_range(), base.center().y + 1., Stroke::new(1_f32, TEXT));
    p.text(
        at + vec2(23., 0.),
        Align2::LEFT_CENTER,
        "Home drive",
        heading(13.),
        TEXT,
    );
    p.text(
        r.right_top() + vec2(-14., 18.),
        Align2::RIGHT_CENTER,
        "›",
        FontId::proportional(19.),
        TEXT2,
    );
    particles(
        p,
        Rect::from_min_size(r.min + vec2(12., 37.), vec2(r.width() - 24., 18.)),
        3,
        &[(disk.used() as f32 / disk.total as f32, EMBER)],
    );
    p.text(
        r.left_bottom() + vec2(12., -17.),
        Align2::LEFT_CENTER,
        format!("{} free of {}", fs::format(disk.free), fs::format(disk.total)),
        FontId::proportional(11.5),
        TEXT,
    );
    resp.on_hover_cursor(egui::CursorIcon::PointingHand)
        .on_hover_text("Open Storage Map")
        .clicked()
}
fn tint(i: usize) -> Color32 {
    COLORS[i.min(8)]
}
fn open(app: &mut App, path: PathBuf, folder: bool) {
    if folder {
        app.tool = Tool::Map;
        load(app, path);
    } else {
        reveal(&path);
    }
}
mod overview;
pub use overview::dashboard;

// Split along the longer edge at the closest half of the total weight.
fn layout(weights: &[u64], r: Rect, out: &mut Vec<Rect>) {
    if weights.len() < 2 {
        if !weights.is_empty() {
            out.push(r)
        }
        return;
    }
    let total = weights.iter().sum::<u64>();
    let mut n = 1;
    let mut sum = weights[0];
    while n + 1 < weights.len() && sum.abs_diff(total / 2) > (sum + weights[n]).abs_diff(total / 2) {
        sum += weights[n];
        n += 1;
    }
    let ratio = sum as f32 / total.max(1) as f32;
    let (mut a, mut b) = (r, r);
    if r.width() > r.height() {
        a.max.x += r.width() * (ratio - 1.);
        b.min.x = a.right();
    } else {
        a.max.y += r.height() * (ratio - 1.);
        b.min.y = a.bottom();
    }
    layout(&weights[..n], a, out);
    layout(&weights[n..], b, out);
}

enum Action {
    Ask(PathBuf),
    Exclude(PathBuf),
}
fn menu(response: &egui::Response, e: &Entry, action: &mut Option<Action>) {
    response.context_menu(|ui| {
        if ui.button("Show in folder").clicked() {
            reveal(&e.path);
            ui.close_menu();
        }
        if ui.button("Ask Sweep…").clicked() {
            *action = Some(Action::Ask(e.path.clone()));
            ui.close_menu();
        }
        ui.separator();
        if ui.button("Never Touch This").clicked() {
            *action = Some(Action::Exclude(e.path.clone()));
            ui.close_menu();
        }
    });
}
fn row(ui: &mut Ui, e: &Entry, i: usize, total: u64, action: &mut Option<Action>) -> bool {
    let (r, response) = ui.allocate_exact_size(vec2(ui.available_width(), 41.), Sense::click());
    let p = ui.painter_at(r);
    if response.hovered() {
        p.rect_filled(r, 8, LINE);
    }
    let c = r.left_center() + vec2(16., 0.);
    if e.folder {
        folder(&p, c, tint(i));
    } else {
        icon(&p, c, Tool::Large, tint(i));
    }
    let size = p.text(
        r.right_center() - vec2(8., 6.),
        Align2::RIGHT_CENTER,
        fs::format(e.bytes),
        FontId::monospace(11.),
        TEXT2,
    );
    let mut area = r;
    area.max.x = size.left() - 6.;
    p.with_clip_rect(area).text(
        c + vec2(20., -6.),
        Align2::LEFT_CENTER,
        fs::name(&e.path),
        heading(13.),
        TEXT,
    );
    let mut bar = Rect::from_min_size(c + vec2(20., 9.), vec2(r.width() - 44., 3.));
    p.rect_filled(bar, 2, LINE);
    bar.set_width((bar.width() * e.bytes as f32 / total as f32).max(2.));
    p.rect_filled(bar, 2, tint(i));
    menu(&response, e, action);
    response
        .on_hover_text(short(&e.path))
        .on_hover_cursor(egui::CursorIcon::PointingHand)
        .clicked()
}

pub fn map(app: &mut App, ui: &mut Ui) {
    let st = &app.storage;
    let mut action = None;
    let mut back = false;
    let mut rescan = false;
    let mut target = None;
    if !st.ready() {
        start(
            ui,
            "Measuring folder",
            "Reading file sizes on this drive…",
            true,
            "",
        );
        if !st.stack.is_empty() && button(ui, Role::Secondary, "Cancel").clicked() {
            app.storage.cancel();
        }
        return;
    }
    let Some(list) = st.stack.last() else { return };
    let total = list.total;
    ui.horizontal(|ui| {
        if st.stack.len() > 1 {
            back = button(ui, Role::Secondary, "← Back").clicked();
        }
        let width = (ui.available_width() - 225.).max(80.);
        ui.allocate_ui(vec2(width, 22.), |ui| {
            ui.add(
                egui::Label::new(if st.stack.len() == 1 {
                    "Home".into()
                } else {
                    short(&list.path)
                })
                .truncate(),
            )
            .on_hover_text(list.path.display().to_string());
        });
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            rescan = button(ui, Role::Secondary, "⟳ Rescan").clicked();
            ui.label(RichText::new(fs::format(total)).size(19.).strong());
        });
    });
    if let (1, Some(disk)) = (st.stack.len(), st.disk) {
        if disk.used() > total {
            ui.label(
                RichText::new(format!(
                    "About {} outside the map · Includes system files, shared data and inaccessible folders.",
                    fs::format(disk.used() - total)
                ))
                .size(12.)
                .color(TEXT2),
            );
        }
    }
    if list.partial {
        ui.colored_label(REVIEW, "Some items couldn’t be read.");
    }
    ui.add_space(6.);
    if list.entries.is_empty() {
        ui.label("No items with a known size.");
    } else {
        let entries = &list.entries;
        let count = entries
            .iter()
            .take(8)
            .take_while(|e| e.bytes as f64 / total as f64 >= 0.018)
            .count()
            .max(1);
        let mut weights: Vec<_> = entries[..count].iter().map(|e| e.bytes).collect();
        let rest = total - weights.iter().sum::<u64>();
        if rest > 0 {
            weights.push(rest);
        }
        let mut scroll = false;
        ui.horizontal_top(|ui| {
            let h = ui.available_height();
            let (bounds, _) = ui.allocate_exact_size(vec2(ui.available_width() * 0.59, h), Sense::hover());
            let mut tiles = Vec::new();
            layout(&weights, bounds, &mut tiles);
            for (i, r) in tiles.into_iter().enumerate() {
                let r = r.shrink(3.);
                if r.width() < 2. || r.height() < 2. {
                    continue;
                }
                let resp = ui.interact(r, ui.id().with(i), Sense::click());
                let p = ui.painter_at(r);
                let color = if i < count { tint(i) } else { TEXT3 };
                let e = entries.get(i).filter(|_| i < count);
                if let Some(item) = e {
                    menu(&resp, item, &mut action);
                }
                let name = e.map_or_else(|| "Other items".into(), |x| fs::name(&x.path));
                let size = fs::format(weights[i]);
                p.rect_filled(r, 15, CARD);
                p.rect_filled(
                    r,
                    15,
                    color.gamma_multiply(if resp.hovered() { 0.38 } else { 0.21 }),
                );
                p.rect_stroke(
                    r,
                    15,
                    Stroke::new(1_f32, color.gamma_multiply(0.55)),
                    StrokeKind::Inside,
                );
                let large = r.width() > 160. && r.height() > 155.;
                let mut pos = r.min + vec2(12., 10.);
                if r.height() > 110. && r.width() > 95. {
                    let c = pos + vec2(12., 13.);
                    match e {
                        Some(e) if e.folder => folder(&p, c, color),
                        Some(_) => icon(&p, c, Tool::Large, color),
                        None => icon(&p, c, Tool::Map, color),
                    }
                    pos.y += 32.;
                }
                if r.width() > 55. && r.height() > 30. {
                    let mut job = egui::text::LayoutJob::simple_singleline(
                        name.clone(),
                        heading(if large { 21. } else { 13. }),
                        TEXT,
                    );
                    job.wrap = egui::text::TextWrapping::truncate_at_width(r.width() - 20.);
                    let galley = p.layout_job(job);
                    let title = Rect::from_min_size(pos, galley.size());
                    p.galley(pos, galley, TEXT);
                    if r.bottom() - title.bottom() > 24. {
                        p.text(
                            title.left_bottom() + vec2(0., 4.),
                            Align2::LEFT_TOP,
                            &size,
                            FontId::monospace(if large { 14. } else { 11. }),
                            TEXT2,
                        );
                    }
                    if large {
                        p.text(
                            r.left_bottom() + vec2(12., -12.),
                            Align2::LEFT_BOTTOM,
                            format!("{:.1}%", weights[i] as f64 * 100. / total as f64),
                            heading(28.),
                            TEXT,
                        );
                    }
                }
                if resp
                    .on_hover_text(format!("{name} · {size}"))
                    .on_hover_cursor(egui::CursorIcon::PointingHand)
                    .clicked()
                {
                    if let Some(e) = e {
                        target = Some((e.path.clone(), e.folder));
                    } else {
                        scroll = true;
                    }
                }
            }
            ui.allocate_ui_with_layout(
                vec2(ui.available_width(), h),
                egui::Layout::top_down(egui::Align::Min),
                |ui| {
                    card().show(ui, |ui| {
                        ui.set_width(ui.available_width());
                        let mut area = egui::ScrollArea::vertical()
                            .id_salt(&list.path)
                            .max_height(h - 15.)
                            .auto_shrink([false; 2]);
                        if scroll {
                            area =
                                area.vertical_scroll_offset(count as f32 * (41. + ui.spacing().item_spacing.y));
                        }
                        area.show_rows(ui, 41., entries.len(), |ui, range| {
                            for i in range {
                                let e = &entries[i];
                                if row(ui, e, i, total, &mut action) {
                                    target = Some((e.path.clone(), e.folder));
                                }
                            }
                        });
                    });
                },
            );
        });
    }
    match action {
        Some(Action::Ask(path)) => app.ask = Some(crate::ask::Ask::new(app, path)),
        Some(Action::Exclude(path)) => {
            sweep_core::never::add(&path);
            refresh(app);
            return;
        }
        None => (),
    }
    if back {
        app.storage.stack.pop();
    } else if rescan {
        let path = app.storage.stack.pop().unwrap().path;
        load(app, path);
    } else if let Some((path, dir)) = target {
        open(app, path, dir);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn cancelled_scan_cannot_overwrite_current_folder() {
        let mut storage = Storage::default();
        storage.cancel();
        storage.finish(0, Listing::default(), None);
        assert!(storage.stack.is_empty());
    }
    #[test]
    fn proportional_tiles_do_not_overlap() {
        let mut out = vec![];
        let r = Rect::from_min_size(egui::Pos2::ZERO, vec2(410., 650.));
        let weights = [64, 9, 6, 5, 16];
        layout(&weights, r, &mut out);
        assert_eq!(out.len(), weights.len());
        for (i, t) in out.iter().enumerate() {
            assert!((t.area() / r.area() - weights[i] as f32 / 100.).abs() < 0.0001);
            assert!(out[..i]
                .iter()
                .all(|u| u.intersect(*t).width() <= 0.01 || u.intersect(*t).height() <= 0.01));
        }
    }
}
