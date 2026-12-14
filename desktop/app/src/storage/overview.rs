//! The Clean Up disk card. Band boundaries drive both drawing and hit-testing.
use super::*;
use egui::{pos2, CornerRadius, Pos2};
use sweep_core::storage::{Category, Category::*, CATEGORIES};

fn style(kind: Category) -> (&'static str, Color32, &'static str) {
    match kind {
        Apps => ("Apps", APPS, "Apps and programs installed in your home folder."),
        Data => (
            "App data",
            BLUE,
            "App settings and local data saved in your account.",
        ),
        Developer => (
            "Developer",
            SAFE,
            "Projects, developer tools and package managers.",
        ),
        Documents => (
            "Documents",
            Color32::from_rgb(46, 196, 214),
            "Desktop, documents and other personal files.",
        ),
        Photos => (
            "Photos",
            Color32::from_rgb(255, 111, 181),
            "Files in Pictures and Photos.",
        ),
        Movies => (
            "Movies",
            Color32::from_rgb(167, 123, 255),
            "Files in Movies and Videos.",
        ),
        Music => ("Music", Color32::from_rgb(255, 201, 60), "Files in Music."),
        Caches => (
            "Caches",
            Color32::from_rgb(255, 159, 67),
            "App caches and temporary files.",
        ),
        Downloads => (
            "Downloads",
            Color32::from_rgb(218, 216, 95),
            "Files in Downloads.",
        ),
        Mail => (
            "Mail & Messages",
            Color32::from_rgb(118, 218, 185),
            "Recognized local mail and message folders.",
        ),
        Trash => (
            "Trash",
            DANGER,
            "Trash folders inside Home. System recycle bins count toward System & other.",
        ),
        Other => (
            "System & other",
            Color32::from_rgb(138, 143, 152),
            "Other folders, system files and space Sweep can’t measure.",
        ),
    }
}
fn size(n: u64) -> String {
    if n < 1000 {
        return format!("{n} bytes");
    }
    let mut v = n as f64;
    let mut unit = "KB";
    for u in ["KB", "MB", "GB", "TB", "PB", "EB"] {
        v /= 1000.;
        unit = u;
        if v < 1000. {
            break;
        }
    }
    let num = format!("{v:.2}");
    format!("{} {unit}", num.trim_end_matches('0').trim_end_matches('.'))
}

// Template strip from the Swift app's Lucide icons (ISC) plus drive, download and mail.
fn symbol(ui: &Ui, kind: Category, c: Pos2) {
    let i = kind as usize as f32;
    let n = CATEGORIES.len() as f32;
    egui::Image::new(egui::include_image!("../../../packaging/categories.png"))
        .uv(Rect::from_min_max(pos2(i / n, 0.), pos2((i + 1.) / n, 1.)))
        .tint(style(kind).1)
        .paint_at(ui, Rect::from_center_size(c, vec2(15., 15.)));
}
fn bands(amounts: &[u64], used: u64, capacity: u64, cols: usize) -> Vec<(Category, std::ops::Range<usize>)> {
    let mut sum = 0u64;
    let mut start = 0;
    CATEGORIES
        .into_iter()
        .zip(amounts)
        .filter_map(|(kind, &n)| {
            sum = sum.saturating_add(n).min(used).min(capacity);
            let end = (sum as f64 / capacity.max(1) as f64 * cols as f64).round() as usize;
            let range = start..end;
            start = end;
            (!range.is_empty()).then_some((kind, range))
        })
        .collect()
}
fn hash(x: usize, y: usize) -> f32 {
    let mut h = (x as u32).wrapping_mul(73856093) ^ (y as u32).wrapping_mul(19349663);
    h ^= h >> 13;
    h = h.wrapping_mul(0x5bd1e995);
    h ^= h >> 15;
    (h % 1000) as f32 / 1000.
}
fn paint(
    ui: &Ui,
    r: Rect,
    cols: usize,
    segments: &[(Category, std::ops::Range<usize>)],
    motion: &mut motion::Motion,
    hot: Option<Category>,
) {
    if !ui.is_rect_visible(r) {
        return;
    }
    let p = ui.painter_at(r);
    let dx = r.width() / cols as f32;
    let rows = 17;
    let dy = r.height() / rows as f32;
    let focus = motion.focus(hot);
    let peak = focus.into_iter().fold(0_f32, f32::max);
    let scanning = motion.sweeping;
    let moving = motion.moving() || hot.is_some();
    if moving {
        ui.ctx()
            .request_repaint_after(std::time::Duration::from_millis(16));
    }
    let t = motion.time as f32;
    p.rect_filled(r, 10, Color32::from_rgb(16, 16, 20));
    let end = segments.last().map_or(0, |(_, b)| b.end);
    let mut mesh = egui::Mesh::default();
    for x in end..cols {
        for y in 0..rows {
            if (x == 0 || x == cols - 1) && (y == 0 || y == rows - 1) {
                continue;
            }
            let min = r.min + vec2(x as f32 * dx, y as f32 * dy);
            mesh.add_colored_rect(
                Rect::from_min_size(min, vec2(dx, dy)).shrink(1.38),
                Color32::from_rgb(25, 25, 29),
            );
        }
    }
    p.add(mesh);
    for (kind, range) in segments {
        let color = style(*kind).1;
        let intensity = focus[*kind as usize];
        let strength = 1. - 0.77 * (peak - intensity);
        let tint = |a: f32| color.gamma_multiply(a * strength);
        let area = Rect::from_min_size(
            r.min + vec2(dx * range.start as f32, 0.),
            vec2(dx * range.len() as f32, r.height()),
        );
        let radius = if range.start == 0 {
            CornerRadius {
                nw: 10,
                sw: 10,
                ..Default::default()
            }
        } else {
            CornerRadius::ZERO
        };
        p.rect_filled(area, radius, tint(0.075 + 0.115 * intensity));
        for row in 0..rows {
            let rim = row.min(rows - 1 - row);
            if rim > 2 {
                continue;
            }
            let mut stripe = Rect::from_min_size(area.min + vec2(0., dy * row as f32), vec2(area.width(), dy));
            if range.start == 0 && rim == 0 {
                stripe.min.x += 4.;
            }
            if stripe.is_positive() {
                p.rect_filled(stripe, 0, tint([0.22, 0.11, 0.04][rim] * (1. + 0.6 * intensity)));
            }
        }
        for x in range.clone() {
            let wave = (t * 1.7 - x as f32 * 0.13).sin();
            for y in 0..rows {
                let rim = y.min(rows - 1 - y);
                if x == 0 && rim == 0 {
                    continue;
                }
                let h = hash(x, y);
                let flicker = 0.5 + 0.5 * (t * (1.1 + h) + hash(y + 9, x) * std::f32::consts::TAU).sin();
                let value = 0.06
                    + h.powi(5) * (0.38 + 0.75 * flicker)
                    + 0.06 * wave
                    + match rim {
                        0 => 0.6,
                        1 => 0.14,
                        _ => 0.,
                    };
                let level = (value * 11.).floor().clamp(0., 11.);
                let inset = 0.75 + 4.5 * (0.18 - 0.012 * level);
                let rect =
                    Rect::from_min_size(r.min + vec2(x as f32 * dx, y as f32 * dy), vec2(dx, dy)).shrink(inset);
                let alpha = ((0.10 + level * 0.08) * (1. + 0.65 * intensity)).min(1.);
                p.rect_filled(rect, 1, tint(alpha));
                if level >= 9. {
                    p.rect_filled(
                        rect,
                        1,
                        Color32::WHITE.gamma_multiply(strength * (0.32 + 0.28 * intensity)),
                    );
                }
            }
        }
        p.rect_stroke(
            area,
            radius,
            Stroke::new(2_f32 + 2. * intensity, tint(0.18 + 0.17 * intensity)),
            StrokeKind::Inside,
        );
        p.rect_stroke(
            area,
            radius,
            Stroke::new(1_f32, tint(0.74 + 0.26 * intensity)),
            StrokeKind::Inside,
        );
    }
    if scanning && end > 0 {
        let x = r.left() + dx * end as f32;
        let glow = ui.painter_at(Rect::from_min_max(r.min, pos2(x, r.bottom())));
        for i in 0..45 {
            let alpha = 0.88 * (-(i as f32) / 13.).exp() * (0.95 + 0.05 * (t * 5.).sin());
            glow.rect_filled(
                Rect::from_min_size(pos2(x - i as f32 - 1., r.top()), vec2(1., r.height())),
                0,
                Color32::WHITE.gamma_multiply(alpha),
            );
        }
    }
    let air = ui.painter_at(Rect::from_min_max(r.min - vec2(0., 39.), r.max));
    for burst in &motion.bursts {
        let elapsed = (motion.time - burst.start) as f32;
        let color = style(burst.kind).1;
        let count = ((burst.from - burst.to).abs() * cols as f32 * 28.).clamp(42., 440.) as usize;
        for n in 0..count {
            let delay = hash(n, 13) * 1.88;
            let age = elapsed - delay;
            let life = 0.36 + hash(n, 73) * 0.47;
            if age < 0. || age >= life {
                continue;
            }
            let u = age / life;
            let q = delay / 1.95;
            let edge = burst.from + (burst.to - burst.from) * q * q * (3. - 2. * q);
            let drift = (hash(n, 83) - 0.5) * 48.;
            let x = r.left() + r.width() * edge + drift * u + 3. * (n as f32 + age * 9.).sin();
            let y = r.top() + hash(n, 35) * r.height() - u * (42. + 50. * hash(n, 6));
            let side = (1.7 + hash(n, 25) * 2.4) * (1. - 0.7 * u);
            let c = pos2(x, y);
            air.circle_filled(c, side * 1.6, color.gamma_multiply(0.16 * (1. - u)));
            let spark = if n % 5 == 0 { Color32::WHITE } else { color };
            air.rect_filled(
                Rect::from_center_size(c, vec2(side, side)),
                1,
                spark.gamma_multiply(1. - u * u),
            );
        }
    }
    p.rect_stroke(
        r,
        10,
        Stroke::new(1_f32, Color32::WHITE.gamma_multiply(0.13)),
        StrokeKind::Inside,
    );
}

pub fn dashboard(app: &mut App, ui: &mut Ui) -> bool {
    let home = app.storage.stack.first();
    let disk = app.storage.disk;
    let scanning = home.is_none();
    let now = ui.input(|i| i.time);
    let mut amounts = home.map_or(app.storage.measured, |h| {
        CATEGORIES.map(|kind| h.groups[kind as usize].bytes)
    });
    let measured = amounts[..Other as usize].iter().sum::<u64>();
    let used = if scanning {
        measured
    } else {
        disk.map_or_else(|| home.map_or(0, |h| h.total), Disk::used)
    };
    let capacity = disk.map_or(used, |d| d.total);
    amounts[Other as usize] = used.saturating_sub(measured);
    let motion = &mut app.storage.motion;
    let updating = motion.transfer.is_some();
    let target = motion.transfer.unwrap_or(amounts);
    let amounts = motion.update(now, target, capacity, scanning && !updating);
    let overcount = !scanning && used < measured;
    let used = amounts.iter().sum::<u64>().min(capacity);
    let amount = |kind: Category| {
        let n = amounts[kind as usize];
        let partial = home.is_some_and(|h| h.groups[kind as usize].partial) && kind != Other;
        if (partial || scanning) && n == 0 {
            "—".to_string()
        } else if partial {
            format!("≥ {}", size(n))
        } else {
            size(n)
        }
    };
    let mut rescan = false;
    let mut selected = app.storage.category;
    card()
        .inner_margin(egui::Margin::same(20))
        .corner_radius(16)
        .stroke(Stroke::new(1_f32, Color32::WHITE.gamma_multiply(0.07)))
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.horizontal(|ui| {
                ui.label(title(&size(used), 25.));
                ui.label(
                    RichText::new(disk.map_or("in Home".into(), |d| {
                        format!(
                            "of {} {}",
                            size(d.total),
                            if scanning && !updating { "measured" } else { "used" }
                        )
                    }))
                    .size(13.)
                    .color(TEXT2),
                );
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if scanning || app.clean.scanning {
                        ui.spinner();
                        ui.label("Measuring…");
                    } else if button(ui, Role::Secondary, "⟳ Rescan").clicked() {
                        rescan = true;
                    }
                });
            });
            let (detail, _) = ui.allocate_exact_size(vec2(ui.available_width(), 16.), Sense::hover());
            let (track, bar) = ui.allocate_exact_size(vec2(ui.available_width(), 102.), Sense::click());
            let cols = (track.width() / 6.).round().max(1.) as usize;
            let segments = bands(&amounts, used, capacity, cols);
            let mut hot = bar.hover_pos().and_then(|pos| {
                let col = ((pos.x - track.left()) / track.width() * cols as f32) as usize;
                segments.iter().find(|(_, b)| b.contains(&col)).map(|(k, _)| *k)
            });
            if hot.is_some() && !scanning {
                ui.ctx().set_cursor_icon(egui::CursorIcon::PointingHand);
                if bar.clicked() {
                    selected = hot;
                }
            }
            ui.add_space(8.);
            let columns = if ui.available_width() < 650. { 2 } else { 3 };
            for kinds in CATEGORIES.chunks(columns) {
                ui.columns(columns, |cells| {
                    for (cell, &kind) in cells.iter_mut().zip(kinds) {
                        let (rect, response) =
                            cell.allocate_exact_size(vec2(cell.available_width(), 25.), Sense::click());
                        if response.hovered() && !scanning {
                            hot = Some(kind);
                        }
                        if response.on_hover_cursor(egui::CursorIcon::PointingHand).clicked() && !scanning {
                            selected = Some(kind);
                        }
                        let mut p = cell.painter_at(rect);
                        if !scanning {
                            let f = motion.hover;
                            let peak = f.into_iter().fold(0_f32, f32::max);
                            p.set_opacity(1. - 0.70 * (peak - f[kind as usize]));
                        }
                        let (name, color, _) = style(kind);
                        let active = hot == Some(kind) && !scanning;
                        if active {
                            p.rect_filled(rect, 7, Color32::WHITE.gamma_multiply(0.06));
                        }
                        let c = rect.left_center() + vec2(11., 0.);
                        symbol(cell, kind, c);
                        p.text(
                            rect.right_center() - vec2(5., 0.),
                            Align2::RIGHT_CENTER,
                            "›",
                            FontId::proportional(14.),
                            if active { color } else { TEXT3 },
                        );
                        let bytes = p.text(
                            rect.right_center() - vec2(19., 0.),
                            Align2::RIGHT_CENTER,
                            amount(kind),
                            FontId::monospace(11.5),
                            TEXT2,
                        );
                        let mut job = egui::text::LayoutJob::simple_singleline(
                            name.into(),
                            FontId::proportional(12.5),
                            TEXT,
                        );
                        job.wrap = egui::text::TextWrapping::truncate_at_width(bytes.left() - c.x - 18.);
                        let galley = p.layout_job(job);
                        p.galley(c + vec2(13., -galley.size().y / 2.), galley, TEXT);
                    }
                });
            }
            if scanning {
                hot = None;
            }
            paint(ui, track, cols, &segments, motion, hot);
            let hint = if updating {
                "Moved to Trash · Checking disk usage…".into()
            } else if scanning {
                let changing = CATEGORIES
                    .into_iter()
                    .max_by_key(|k| target[*k as usize].abs_diff(amounts[*k as usize]));
                if let Some(k) = changing.filter(|k| target[*k as usize] > amounts[*k as usize]) {
                    format!("Measuring   {}", style(k).0)
                } else {
                    "Measuring your home folder…".into()
                }
            } else if let Some(kind) = hot {
                let (name, _, info) = style(kind);
                format!("{name}   {}    {info}", amount(kind))
            } else if let Some(disk) = disk {
                format!("{} available", size(disk.total.saturating_sub(used)))
            } else {
                String::new()
            };
            ui.painter_at(detail).text(
                detail.left_center(),
                Align2::LEFT_CENTER,
                hint,
                FontId::proportional(12.),
                TEXT2,
            );
            ui.add_space(5.);
            ui.label(
                RichText::new(if home.is_some_and(|h| h.partial) {
                    "Some folders couldn’t be read. ≥ marks a lower estimate and — means the size is unknown."
                } else if overcount {
                    "Folder sizes may exceed disk usage when files share space."
                } else {
                    "Categories cover Home. System & other includes the rest of the drive."
                })
                .size(11.)
                .color(TEXT2),
            );
        });
    if rescan {
        motion.rescan(now);
    }
    let mut target = None;
    if let (Some(kind), Some(h)) = (selected, home) {
        let group = &h.groups[kind as usize];
        let mut close = false;
        let modal=egui::Modal::new(egui::Id::new("storage-category")).frame(egui::Frame::window(ui.style()).inner_margin(22)).show(ui.ctx(),|ui|{
            ui.set_width(510.);
            ui.horizontal(|ui|{
                ui.label(title(style(kind).0,21.));
                ui.label(mono(amount(kind),13.,TEXT2));
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center),|ui|{close=button(ui,Role::Secondary,"Done").clicked();});
            });
            ui.label(RichText::new(style(kind).2).color(TEXT2));
            if kind==Other{
                ui.label(format!("{} in Home. The remaining space can include installed programs, other accounts, protected folders and the operating system.",size(group.bytes)));
            } else if group.partial{ui.colored_label(REVIEW,"Some items couldn’t be read.");}else if group.items.is_empty(){ui.label("No matching items measured in Home.");}
            ui.add_space(6.);
            egui::ScrollArea::vertical().id_salt(kind as usize).max_height(310.).show_rows(ui,32.,group.items.len(),|ui,range|{
                for e in &group.items[range]{
                    ui.horizontal(|ui|{
                        let label=egui::Button::new(RichText::new(short(&e.path)).color(TEXT)).truncate().fill(CARD_HI);
                        if ui.add_sized([385.,32.],label).on_hover_text(if e.folder{"Open in Storage Map"}else{"Show in folder"}).clicked(){
                            target=Some((e.path.clone(),e.folder));close=true;
                        }
                        ui.label(mono(size(e.bytes),12.,TEXT2));
                    });
                }
            });
        });
        if close || modal.should_close() {
            selected = None;
        }
    }
    app.storage.category = selected;
    if let Some((path, folder)) = target {
        if folder {
            app.storage.stack.truncate(1);
        }
        open(app, path, folder);
    }
    rescan
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rounded_ranges_leave_free_space_and_skip_empty_slices() {
        let b = bands(&[20, 0, 1, 41], 62, 100, 10);
        assert_eq!(b, vec![(Apps, 0..2), (Documents, 2..6)]);
        assert_eq!(bands(&[100, 150], 30, 100, 10), vec![(Apps, 0..3)]);
    }
    #[test]
    fn disk_precision() {
        assert_eq!(size(421_260_000_000), "421.26 GB");
        assert_eq!(size(54_200_000_000), "54.2 GB");
    }
}
