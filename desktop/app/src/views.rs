//! One function per tool.

use crate::hold::{hold, Status};
use crate::ui::*;
use crate::{App, Msg, Tool};
use eframe::egui::{self, Color32, RichText, ScrollArea, Ui};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use sweep_core::triage::Verdict;
use sweep_core::{ai, clean, files, fs, history, never, triage, uninstall};

/// Lowercase names of installed programs, for spotting installers of apps you already have.
pub fn app_names(programs: &[uninstall::Program]) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for p in programs {
        map.insert(uninstall::squash(&p.name), p.name.clone());
        if let Some(first) = p.name.split_whitespace().next() {
            if first.len() >= 4 {
                map.insert(first.to_lowercase(), p.name.clone());
            }
        }
    }
    map
}

/// The selection total and hold-to-trash bar at the bottom of a list.
fn bottom_bar(app: &mut App, ui: &mut Ui, picked: Vec<(PathBuf, u64)>, source: &'static str, label: &str) {
    let total: u64 = picked.iter().map(|p| p.1).sum();
    let status = app.trash_status.for_source(source);
    let enabled = !picked.is_empty() && !app.busy && !(source == "Clean Up" && app.clean.scanning);
    let width = (ui.available_width() - 44.).min(650.);
    let button_width = (width - 238.).min(334.);
    let inset = (ui.available_width() - width) / 2.;
    ui.add_space(8.);
    let (_, slot) = ui.allocate_space(egui::vec2(ui.available_width(), 60.));
    let area = egui::Rect::from_min_size(slot.min + egui::vec2(inset, 0.), egui::vec2(width, 60.));
    let painter = ui.painter();
    let shape = egui::epaint::Shadow {
        offset: [0, 6],
        blur: 14,
        spread: 0,
        color: Color32::from_black_alpha(82),
    };
    painter.add(shape.as_shape(area, egui::CornerRadius::same(24)));
    painter.rect_filled(area, 24, Color32::from_rgb(23, 23, 27));
    painter.rect_stroke(
        area,
        24,
        egui::Stroke::new(1_f32, Color32::from_rgba_premultiplied(24, 24, 24, 24)),
        egui::StrokeKind::Inside,
    );
    let mut left = area.left_center() + egui::vec2(20., 0.);
    if source == "Clean Up" {
        let icon = left + egui::vec2(18., 0.);
        painter.rect_filled(
            egui::Rect::from_center_size(icon, egui::vec2(36., 36.)),
            10,
            DANGER.gamma_multiply(0.1),
        );
        crate::art::icon(painter, icon, Tool::Apps, DANGER);
        left.x += 50.;
    }
    let count = picked.len();
    if matches!(source, "Clean Up" | "Smart Cleanup") {
        painter.text(
            left - egui::vec2(0., 9.),
            egui::Align2::LEFT_CENTER,
            fs::format(total),
            heading(18.),
            TEXT,
        );
        painter.text(
            left + egui::vec2(0., 11.),
            egui::Align2::LEFT_CENTER,
            format!("{} {} selected", count, if count == 1 { "item" } else { "items" }),
            egui::FontId::proportional(12.),
            TEXT2,
        );
    } else {
        let value = painter.text(
            left,
            egui::Align2::LEFT_CENTER,
            fs::format(total),
            heading(19.),
            TEXT,
        );
        painter.text(
            value.right_center() + egui::vec2(10., 0.),
            egui::Align2::LEFT_CENTER,
            format!("·  {count} selected"),
            egui::FontId::proportional(12.),
            TEXT2,
        );
    }
    let button_rect = egui::Rect::from_center_size(
        area.right_center() - egui::vec2(10. + button_width / 2., 0.),
        egui::vec2(button_width, 38.),
    );
    let mut child = ui.new_child(
        egui::UiBuilder::new()
            .max_rect(button_rect)
            .layout(egui::Layout::top_down(egui::Align::Min)),
    );
    if hold(&mut child, source, label, enabled, button_width, status) {
        app.trash(picked, source);
    }
}

/// A name over a detail line, cut with "…" so long names never widen the window.
fn name_and_detail(
    ui: &mut Ui,
    name: RichText,
    detail: RichText,
    hover: String,
    reserve: f32,
    extra: impl FnOnce(&mut Ui),
) {
    let width = (ui.available_width() - reserve).max(120.0);
    ui.allocate_ui_with_layout(
        egui::vec2(width, 0.0),
        egui::Layout::top_down(egui::Align::Min),
        |ui| {
            ui.set_width(width);
            ui.horizontal(|ui| {
                ui.add(egui::Label::new(name).truncate()).on_hover_text(hover);
                extra(ui);
            });
            ui.add(egui::Label::new(detail).truncate());
        },
    );
}

fn size_label(ui: &mut Ui, bytes: u64) {
    ui.label(mono(fs::format(bytes), 12.0, TEXT2));
}

// MARK: Clean Up

pub fn scan_clean(app: &mut App) {
    if app.clean.scanning {
        return;
    }
    app.clean.scanning = true;
    let ctx = app.ctx.clone();
    let stop = app.stop.clone();
    app.spawn(move |tx| App::send_repaint(&ctx, tx, Msg::Clean(clean::scan(&stop))));
}

pub fn clean_up(app: &mut App, ui: &mut Ui) {
    let bar_h = 74.;
    ScrollArea::vertical()
        .id_salt("cleanup")
        .max_height(ui.available_height() - bar_h)
        .auto_shrink([false; 2])
        .show(ui, |ui| {
            if crate::storage::dashboard(app, ui) {
                crate::storage::refresh(app);
                scan_clean(app);
            }
            ui.add_space(12.);
            if app.clean.categories.is_empty() {
                ui.label(
                    RichText::new(if app.clean.scanning {
                        "Looking for space you can free…"
                    } else {
                        "No cleanup items found."
                    })
                    .color(TEXT2),
                );
            }
            let st = &mut app.clean;
            for safe in [true, false] {
                let cats: Vec<_> = st.categories.iter().filter(|c| c.safe == safe).collect();
                if cats.is_empty() {
                    continue;
                }
                let color = if safe { ACCENT } else { REVIEW };
                ui.horizontal(|ui| {
                    dot(ui, if safe { SAFE } else { REVIEW });
                    ui.label(title(
                        if safe {
                            "Safe to remove"
                        } else {
                            "Review before removing"
                        },
                        15.,
                    ));
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        size_label(ui, cats.iter().map(|c| c.total()).sum())
                    });
                });
                card()
                    .inner_margin(egui::Margin::symmetric(14, 12))
                    .show(ui, |ui| {
                        ui.set_width(ui.available_width());
                        for (idx, cat) in cats.iter().enumerate() {
                            if idx > 0 {
                                ui.add_space(2.);
                                ui.separator();
                                ui.add_space(2.);
                            }
                            let paths: Vec<PathBuf> = cat.items.iter().map(|i| i.path.clone()).collect();
                            let count = paths.iter().filter(|p| st.selected.contains(*p)).count();
                            ui.horizontal(|ui| {
                                ui.set_height(42.);
                                ui.spacing_mut().item_spacing.y = 3.;
                                if check(ui, count == paths.len(), count > 0 && count < paths.len(), color) {
                                    if count == paths.len() {
                                        for p in &paths {
                                            st.selected.remove(p);
                                        }
                                    } else {
                                        st.selected.extend(paths.iter().cloned());
                                    }
                                }
                                crate::art::chip(
                                    ui,
                                    match cat.id {
                                        "projects" => Tool::Map,
                                        "trash" => Tool::Apps,
                                        "browser" => Tool::Smart,
                                        _ => Tool::Duplicates,
                                    },
                                    color,
                                );
                                let width = (ui.available_width() - 144.).max(100.);
                                ui.allocate_ui_with_layout(
                                    egui::vec2(width, 38.),
                                    egui::Layout::top_down(egui::Align::Min),
                                    |ui| {
                                        ui.set_width(width);
                                        ui.add(egui::Label::new(title(cat.name, 14.)).truncate());
                                        ui.add(
                                            egui::Label::new(RichText::new(cat.why).size(12.).color(TEXT2))
                                                .truncate(),
                                        )
                                        .on_hover_text(cat.why);
                                    },
                                );
                                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                    let open = st.open.contains(cat.id);
                                    if button(ui, Role::Icon, if open { "↓" } else { "›" })
                                        .on_hover_text("Show items")
                                        .clicked()
                                    {
                                        if open {
                                            st.open.remove(cat.id);
                                        } else {
                                            st.open.insert(cat.id);
                                        }
                                    }
                                    size_label(ui, cat.total());
                                });
                            });
                            if st.open.contains(cat.id) {
                                ui.add_space(4.0);
                                for item in cat.items.iter().take(300) {
                                    ui.horizontal(|ui| {
                                        ui.add_space(26.0);
                                        let on = st.selected.contains(&item.path);
                                        if check(ui, on, false, color) {
                                            if on {
                                                st.selected.remove(&item.path);
                                            } else {
                                                st.selected.insert(item.path.clone());
                                            }
                                        }
                                        let w = (ui.available_width() - 150.0).max(120.0);
                                        ui.add_sized(
                                            [w, 20.0],
                                            egui::Label::new(
                                                RichText::new(short(&item.path)).size(12.0).color(TEXT2),
                                            )
                                            .truncate(),
                                        )
                                        .on_hover_text(item.path.display().to_string());
                                        ui.with_layout(
                                            egui::Layout::right_to_left(egui::Align::Center),
                                            |ui| {
                                                if button(ui, Role::Plain, "Show").clicked() {
                                                    reveal(&item.path);
                                                }
                                                size_label(ui, item.size);
                                            },
                                        );
                                    });
                                }
                            }
                        }
                    });
                ui.add_space(12.);
            }
        });
    let picked: Vec<(PathBuf, u64)> = app
        .clean
        .categories
        .iter()
        .flat_map(|c| c.items.iter())
        .filter(|i| app.clean.selected.contains(&i.path))
        .map(|i| (i.path.clone(), i.size))
        .collect();
    bottom_bar(app, ui, picked, "Clean Up", "Hold to move to Trash");
}

// MARK: Smart Cleanup

fn verdict_color(v: Verdict) -> Color32 {
    match v {
        Verdict::Trash => SAFE,
        Verdict::Probably => BLUE,
        Verdict::Yours => ACCENT,
        Verdict::Keep => REVIEW,
        Verdict::Belongs => APPS,
    }
}

fn ask_ai(app: &mut App) {
    let st = &mut app.smart;
    if st.asking || st.items.is_empty() {
        return;
    }
    st.asking = true;
    st.error = None;
    let batches: Vec<Vec<triage::Item>> = st.items.chunks(35).map(|c| c.to_vec()).collect();
    st.total = batches.len();
    st.asked = 0;
    let names = st.names;
    let installed: Vec<String> = app.apps.programs.iter().map(|p| p.name.clone()).collect();
    let stop = st.stop.clone();
    let ctx = app.ctx.clone();
    app.spawn(move |tx| {
        let queue = Arc::new(std::sync::Mutex::new(batches.into_iter()));
        let failed = Arc::new(std::sync::atomic::AtomicBool::new(false));
        std::thread::scope(|s| {
            for _ in 0..3 {
                let (queue, failed, tx, ctx, stop, installed) = (
                    queue.clone(),
                    failed.clone(),
                    tx.clone(),
                    ctx.clone(),
                    stop.clone(),
                    &installed,
                );
                s.spawn(move || loop {
                    if stop.load(Ordering::Relaxed) || failed.load(Ordering::Relaxed) {
                        break;
                    }
                    let Some(batch) = queue.lock().unwrap().next() else {
                        break;
                    };
                    let paths: Vec<PathBuf> = batch.iter().map(|i| i.path.clone()).collect();
                    let facts = triage::payload(&batch, names, if names { installed } else { &[] });
                    match ai::complete(triage::PROMPT, &facts, &paths, 2200) {
                        Ok(reply) => match triage::apply(&reply, &batch) {
                            Some(done) => App::send_repaint(&ctx, &tx, Msg::SmartReviewed(done)),
                            None => {
                                App::send_repaint(&ctx, &tx, Msg::SmartError(ai::Error::Invalid.to_string()))
                            }
                        },
                        Err(e) => {
                            failed.store(true, Ordering::Relaxed);
                            App::send_repaint(&ctx, &tx, Msg::SmartError(e.to_string()));
                        }
                    }
                });
            }
        });
        App::send_repaint(&ctx, tx, Msg::SmartDone);
    });
}

pub fn smart(app: &mut App, ui: &mut Ui) {
    if app.smart.scanning || !app.smart.scanned {
        let go = start(ui, if app.smart.scanning { "Looking through your files" } else { "Find what you can let go" },
            "Sweep sorts Downloads, Desktop and big files into plain-language piles. Drop files or folders on the window to review them instead.",
            app.smart.scanning, "Start");
        if go {
            app.scan_smart(Vec::new());
        }
        return;
    }
    if app.smart.items.is_empty() && !app.trash_status.for_source("Smart Cleanup").completed() {
        if start(
            ui,
            "Nothing to review",
            "There's nothing here Sweep can sort.",
            false,
            "Scan again",
        ) {
            let scope = app.smart.scope.clone();
            app.scan_smart(scope);
        }
        return;
    }
    let key_saved = *app
        .settings
        .key_saved
        .get_or_insert_with(|| ai::key::read().ok().flatten().is_some());
    let mut rescan = None;
    ui.horizontal(|ui| {
        let st = &app.smart;
        let scope = match st.scope.len() {
            0 => "Home folder".to_string(),
            1 => fs::name(&st.scope[0]),
            n => format!("{n} items"),
        };
        ui.menu_button(RichText::new(format!("📂 {scope} ⏷")).color(ACCENT), |ui| {
            if ui.button("Home folder").clicked() {
                rescan = Some(Vec::new());
                ui.close_menu();
            }
            if ui.button("Choose folder…").clicked() {
                ui.close_menu();
                if let Some(dir) = rfd::FileDialog::new().pick_folder() {
                    rescan = Some(vec![dir]);
                }
            }
            if ui.button("Choose files…").clicked() {
                ui.close_menu();
                if let Some(files) = rfd::FileDialog::new().pick_files() {
                    rescan = Some(files);
                }
            }
        });
        let total: u64 = st.items.iter().map(|i| i.size).sum();
        ui.label(
            RichText::new(format!("{} items · {}", st.items.len(), fs::format(total)))
                .color(TEXT2)
                .size(12.0),
        );
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            if button(ui, Role::Icon, "⟳").on_hover_text("Rescan").clicked() && !app.smart.asking {
                rescan = Some(app.smart.scope.clone());
            }
            if app.smart.asking {
                if button(ui, Role::Secondary, "Stop").clicked() {
                    app.smart.stop.store(true, Ordering::Relaxed);
                    app.smart.asking = false;
                }
                ui.add(
                    egui::ProgressBar::new(app.smart.asked as f32 / app.smart.total.max(1) as f32)
                        .desired_width(90.0)
                        .fill(ACCENT),
                );
            } else if key_saved {
                if button(ui, Role::Primary, "✨ Ask an AI").clicked() {
                    ask_ai(app);
                }
                ui.checkbox(&mut app.smart.names, "Send names").on_hover_text(
                    "Send file names and folders to the AI. Without them it sees only types, sizes and dates.",
                );
            } else if button(ui, Role::Secondary, "✨ Set up AI")
                .on_hover_text(format!("Add an {} key in Settings", ai::provider().name()))
                .clicked()
            {
                app.tool = crate::Tool::Settings;
            }
        });
    });
    if let Some(scope) = rescan {
        app.scan_smart(scope);
        return;
    }
    if let Some(e) = &app.smart.error {
        ui.label(RichText::new(e).color(REVIEW).size(12.0));
    }
    ui.add_space(6.0);
    let st = &mut app.smart;
    ScrollArea::vertical()
        .max_height(ui.available_height() - 74.0)
        .auto_shrink([false; 2])
        .show(ui, |ui| {
            for v in Verdict::ALL {
                let idx: Vec<usize> = (0..st.items.len())
                    .filter(|&i| st.items[i].verdict == v)
                    .collect();
                if idx.is_empty() {
                    continue;
                }
                let color = verdict_color(v);
                let count = idx
                    .iter()
                    .filter(|&&i| st.selected.contains(&st.items[i].path))
                    .count();
                ui.add_space(10.0);
                ui.horizontal(|ui| {
                    if check(ui, count == idx.len(), count > 0 && count < idx.len(), color) {
                        let all = count == idx.len();
                        for &i in &idx {
                            let p = st.items[i].path.clone();
                            if all {
                                st.selected.remove(&p);
                            } else {
                                st.selected.insert(p);
                            }
                        }
                    }
                    dot(ui, color);
                    ui.label(RichText::new(v.title()).size(15.0).strong());
                    ui.label(mono(idx.len().to_string(), 11.0, TEXT3));
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        size_label(ui, idx.iter().map(|&i| st.items[i].size).sum());
                    });
                });
                ui.add_space(4.0);
                card().show(ui, |ui| {
                    ui.set_width(ui.available_width());
                    for (n, &i) in idx.iter().enumerate() {
                        if n > 0 {
                            ui.separator();
                        }
                        let item = &st.items[i];
                        let on = st.selected.contains(&item.path);
                        let mut toggle = false;
                        ui.horizontal(|ui| {
                            ui.add_space(6.0);
                            toggle = check(ui, on, false, color);
                            file_glyph(ui, &item.path, color);
                            name_and_detail(
                                ui,
                                RichText::new(item.name()).strong().size(13.0),
                                RichText::new(&item.note).color(TEXT2).size(12.0),
                                short(&item.path),
                                150.0,
                                |ui| {
                                    if let Some(app_name) = &item.app {
                                        tag(ui, app_name);
                                    }
                                    if item.reviewed {
                                        ui.label(RichText::new("✨").color(ACCENT).size(10.0))
                                            .on_hover_text("Sorted by AI");
                                    }
                                },
                            );
                            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                ui.add_space(4.0);
                                if button(ui, Role::Icon, "↗")
                                    .on_hover_text("Show in folder")
                                    .clicked()
                                {
                                    reveal(&item.path);
                                }
                                size_label(ui, item.size);
                            });
                        });
                        if toggle {
                            let p = item.path.clone();
                            if on {
                                st.selected.remove(&p);
                            } else {
                                st.selected.insert(p);
                            }
                        }
                    }
                });
            }
        });
    let picked: Vec<(PathBuf, u64)> = app
        .smart
        .items
        .iter()
        .filter(|i| app.smart.selected.contains(&i.path))
        .map(|i| (i.path.clone(), i.size))
        .collect();
    if !app.smart.asking {
        bottom_bar(app, ui, picked, "Smart Cleanup", "Hold to move to Trash");
    }
}

// MARK: Uninstall Apps

fn open_program(app: &mut App, id: String) {
    app.apps.current = Some(id.clone());
    app.apps.leftovers.clear();
    app.apps.picked.clear();
    app.apps.error = None;
    app.apps.finding = true;
    let Some(program) = app.apps.programs.iter().find(|p| p.id == id).cloned() else {
        return;
    };
    let ctx = app.ctx.clone();
    app.spawn(move |tx| App::send_repaint(&ctx, tx, Msg::Leftovers(id, uninstall::leftovers(&program))));
}

pub fn apps(app: &mut App, ui: &mut Ui) {
    if !app.apps.loaded && !app.apps.loading {
        app.apps.loading = true;
        let ctx = app.ctx.clone();
        app.spawn(move |tx| App::send_repaint(&ctx, tx, Msg::Programs(uninstall::installed())));
    }
    if app.apps.loading && app.apps.programs.is_empty() {
        start(ui, "Reading installed apps", "", true, "");
        return;
    }
    let mut chosen = None;
    egui::SidePanel::left("programs")
        .show_separator_line(false)
        .exact_width(290.0)
        .resizable(false)
        .frame(egui::Frame::new())
        .show_inside(ui, |ui| {
            ui.add(
                egui::TextEdit::singleline(&mut app.apps.query)
                    .hint_text("🔍  Search apps")
                    .desired_width(270.0)
                    .margin(egui::Margin::symmetric(10, 8)),
            );
            ui.add_space(6.0);
            let q = app.apps.query.to_lowercase();
            if app.apps.programs.is_empty() {
                ui.add_space(20.0);
                ui.label(RichText::new("No installed apps found").color(TEXT2));
            }
            ScrollArea::vertical().auto_shrink([false; 2]).show(ui, |ui| {
                for p in app
                    .apps
                    .programs
                    .iter()
                    .filter(|p| q.is_empty() || p.name.to_lowercase().contains(&q))
                {
                    let on = app.apps.current.as_deref() == Some(p.id.as_str());
                    let resp = ui.add_sized(
                        [270.0, 40.0],
                        egui::Button::new(
                            RichText::new(format!("{}\n{}", p.name, p.version.clone().unwrap_or_default()))
                                .size(12.5),
                        )
                        .fill(if on {
                            Color32::from_white_alpha(22)
                        } else {
                            Color32::TRANSPARENT
                        })
                        .corner_radius(egui::CornerRadius::same(9)),
                    );
                    if resp.clicked() {
                        chosen = Some(p.id.clone());
                    }
                }
            });
        });
    if let Some(id) = chosen {
        open_program(app, id);
    }

    egui::CentralPanel::default().frame(egui::Frame::new().inner_margin(egui::Margin { left: 20, ..Default::default() })).show_inside(ui, |ui| {
        let Some(program) = app.apps.current.as_ref().and_then(|id| app.apps.programs.iter().find(|p| &p.id == id)).cloned() else {
            start(ui, "Uninstall apps completely", "Pick an app. Sweep runs its own uninstaller, then clears the settings and caches it leaves behind.", false, "");
            return;
        };
        ui.label(title(&program.name, 21.0));
        let mut facts = Vec::new();
        if let Some(v) = &program.version { facts.push(format!("Version {v}")); }
        if let Some(p) = &program.publisher { facts.push(p.clone()); }
        if let Some(s) = program.size { facts.push(fs::format(s)); }
        facts.push(match &program.remover {
            uninstall::Remover::Command(_) => "Windows installer".into(),
            uninstall::Remover::Flatpak { .. } => "Flatpak".into(),
            uninstall::Remover::Snap(_) => "Snap".into(),
            uninstall::Remover::Package { manager, .. } => format!("{manager} package"),
            uninstall::Remover::File(_) => "AppImage".into(),
        });
        ui.label(mono(facts.join(" · "), 11.0, TEXT2));
        ui.add_space(10.0);
        if let Some(e) = &app.apps.error {
            card().fill(REVIEW.linear_multiply(0.08)).inner_margin(egui::Margin::same(10)).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.label(RichText::new(format!("{e} Nothing else was removed.")).color(REVIEW));
            });
            ui.add_space(8.0);
        }
        let st = &mut app.apps;
        ui.horizontal(|ui| {
            ui.label(RichText::new(if st.finding { "Looking for related files…" } else if st.leftovers.is_empty() { "No related files found" } else { "Related files" }).strong());
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| size_label(ui, st.leftovers.iter().map(|l| l.size).sum()));
        });
        ScrollArea::vertical().max_height(ui.available_height() - 80.0).auto_shrink([false; 2]).show(ui, |ui| {
            if st.leftovers.is_empty() { return; }
            card().show(ui, |ui| {
                ui.set_width(ui.available_width());
                for (n, l) in st.leftovers.iter().enumerate() {
                    if n > 0 { ui.separator(); }
                    ui.horizontal(|ui| {
                        ui.add_space(6.0);
                        let on = st.picked.contains(&l.path);
                        if check(ui, on, false, APPS) {
                            if on { st.picked.remove(&l.path); } else { st.picked.insert(l.path.clone()); }
                        }
                        file_glyph(ui, &l.path, APPS);
                        name_and_detail(ui, RichText::new(fs::name(&l.path)).strong().size(12.5), RichText::new(l.kind).color(TEXT2).size(11.5),
                            short(&l.path), 140.0, |_| {});
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            if button(ui, Role::Icon, "↗").clicked() { reveal(&l.path); }
                            size_label(ui, l.size);
                        });
                    });
                }
            });
        });
        let picked: Vec<(PathBuf, u64)> = app.apps.leftovers.iter().filter(|l| app.apps.picked.contains(&l.path)).map(|l| (l.path.clone(), l.size)).collect();
        let total = picked.iter().map(|p| p.1).sum::<u64>() + program.size.unwrap_or(0);
        ui.add_space(6.0);
        ui.horizontal(|ui| {
            ui.vertical(|ui| {
                counter(ui, total, 21.0);
                ui.label(RichText::new(format!("App and {} related {}", picked.len(), if picked.len() == 1 { "item" } else { "items" })).color(TEXT2).size(12.0));
            });
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                let enabled = !app.busy && !app.apps.finding && !app.apps.working;
                if app.apps.working {
                    ui.add(egui::Spinner::new().color(ACCENT));
                    ui.label(RichText::new("Waiting for the uninstaller…").color(TEXT2));
                } else if hold(ui, "uninstall", "Hold to uninstall", enabled, 280.0, Status::Idle) {
                    app.apps.working = true;
                    app.apps.error = None;
                    app.busy = true;
                    let ctx = app.ctx.clone();
                    app.spawn(move |tx| {
                        // The app's own uninstaller goes first; its files are removed only once it's gone.
                        let result = uninstall::run(&program).and_then(|()| {
                            if uninstall::still_installed(&program) {
                                Err(format!("{} is still installed. The uninstaller may have been cancelled.", program.name))
                            } else {
                                Ok(history::trash(&picked, "Uninstaller"))
                            }
                        });
                        App::send_repaint(&ctx, tx, Msg::Uninstalled { id: program.id.clone(), result });
                    });
                }
            });
        });
    });
}

// MARK: Large Files

pub fn scan_large(app: &mut App) {
    if app.large.scanning {
        return;
    }
    app.large.scanning = true;
    app.large.progress = 0;
    let ctx = app.ctx.clone();
    let stop = app.stop.clone();
    app.spawn(move |tx| {
        let found = files::large(100_000_000, &stop, |n| {
            App::send_repaint(&ctx, tx, Msg::LargeProgress(n))
        });
        App::send_repaint(&ctx, tx, Msg::Large(found));
    });
}

fn file_color(ext: &str) -> Color32 {
    use crate::art::COLORS;
    match ext {
        "ZIP" | "TAR" | "GZ" | "RAR" | "7Z" => COLORS[3],
        "MP4" | "MOV" | "MKV" | "WEBM" => COLORS[0],
        "PNG" | "PSD" | "JPG" | "HEIC" | "JPEG" => COLORS[4],
        "MP3" | "WAV" | "FLAC" | "AIFF" => COLORS[6],
        "PDF" | "DOCX" | "XLSX" => COLORS[1],
        _ => APPS,
    }
}

pub fn large(app: &mut App, ui: &mut Ui) {
    let st = &mut app.large;
    if st.scanning || st.files.is_empty() && !app.trash_status.for_source("Large Files").completed() {
        let detail = if st.scanning {
            format!("Read {} files", st.progress)
        } else if st.scanned {
            "No files of 100 MB or more were found.".into()
        } else {
            "Files of 100 MB or more in your home folder, outside app data.".into()
        };
        if start(
            ui,
            if st.scanning {
                "Looking for large files"
            } else {
                "Files of 100 MB or more"
            },
            &detail,
            st.scanning,
            "Start scan",
        ) {
            scan_large(app);
        }
        return;
    }
    let mut rescan = false;
    let mut sort = false;
    ui.horizontal(|ui| {
        counter(ui, st.files.iter().map(|f| f.size).sum(), 21.);
        ui.label(RichText::new(format!("across {} files", st.files.len())).color(TEXT2));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            rescan = button(ui, Role::Secondary, "⟳ Rescan").clicked();
            if button(ui, Role::Icon, if st.reverse { "↑" } else { "↓" })
                .on_hover_text("Reverse order")
                .clicked()
            {
                st.reverse = !st.reverse;
                sort = true;
            }
            egui::ComboBox::from_id_salt("file_order")
                .selected_text(st.order)
                .show_ui(ui, |ui| {
                    for name in ["Size", "Name", "Modified"] {
                        sort |= ui.selectable_value(&mut st.order, name, name).changed();
                    }
                });
        });
    });
    if sort {
        st.files.sort_by(|a, b| match st.order {
            "Name" => a.path.file_name().cmp(&b.path.file_name()),
            "Modified" => b.modified.cmp(&a.modified),
            _ => b.size.cmp(&a.size),
        });
        if st.reverse {
            st.files.reverse();
        }
    }
    ui.add_space(6.);
    let largest = st.files.iter().map(|f| f.size).max().unwrap_or(1).max(1);
    let cols = ((ui.available_width() / 245.) as usize).clamp(2, 5);
    ScrollArea::vertical()
        .max_height(ui.available_height() - 74.)
        .auto_shrink([false; 2])
        .show_rows(ui, 218., st.files.len().div_ceil(cols), |ui, range| {
            for row in range {
                ui.columns(cols, |cells| {
                    for (idx, cell) in cells.iter_mut().enumerate() {
                        let Some(f) = st.files.get(row * cols + idx) else {
                            break;
                        };
                        let ext = f
                            .path
                            .extension()
                            .unwrap_or_default()
                            .to_string_lossy()
                            .to_uppercase();
                        let color = file_color(&ext);
                        let on = st.selected.contains(&f.path);
                        let mut frame = card().inner_margin(egui::Margin::same(12));
                        if on {
                            frame = frame.stroke(egui::Stroke::new(1_f32, color));
                        }
                        frame.show(cell, |ui| {
                            ui.set_width(ui.available_width());
                            ui.set_min_height(192.);
                            let caption = if ext.is_empty() {
                                "FILE".to_owned()
                            } else {
                                ext.chars().take(6).collect()
                            };
                            if crate::art::document(ui, &caption, color) {
                                reveal(&f.path);
                            }
                            ui.add_space(2.);
                            ui.horizontal(|ui| {
                                let toggle = check(ui, on, false, color);
                                let label = ui
                                    .add(
                                        egui::Label::new(title(&f.name(), 13.))
                                            .truncate()
                                            .sense(egui::Sense::click()),
                                    )
                                    .on_hover_text(short(&f.path));
                                if toggle || label.clicked() {
                                    if on {
                                        st.selected.remove(&f.path);
                                    } else {
                                        st.selected.insert(f.path.clone());
                                    }
                                }
                            });
                            ui.add(
                                egui::Label::new(mono(short(f.path.parent().unwrap_or(&f.path)), 11., TEXT2))
                                    .truncate(),
                            );
                            ui.horizontal(|ui| {
                                ui.label(mono(fs::format(f.size), 12., color));
                                if f.modified.is_some() {
                                    let days = fs::days_since(f.modified) as u64;
                                    let age = match days {
                                        0 => "Today".into(),
                                        1 => "Yesterday".into(),
                                        _ => format!("{days} days ago"),
                                    };
                                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                        ui.small(RichText::new(age).color(TEXT2))
                                            .on_hover_text("Last modified");
                                    });
                                }
                            });
                            let (r, _) = ui.allocate_exact_size(
                                egui::vec2(ui.available_width(), 6.),
                                egui::Sense::hover(),
                            );
                            crate::art::particles(
                                ui.painter(),
                                r,
                                1,
                                &[(f.size as f32 / largest as f32, color)],
                            );
                        });
                    }
                });
            }
        });
    if rescan {
        scan_large(app);
        return;
    }
    let picked: Vec<(PathBuf, u64)> = app
        .large
        .files
        .iter()
        .filter(|f| app.large.selected.contains(&f.path))
        .map(|f| (f.path.clone(), f.size))
        .collect();
    bottom_bar(app, ui, picked, "Large Files", "Hold to move to Trash");
}

// MARK: Duplicates

pub fn duplicates(app: &mut App, ui: &mut Ui) {
    let st = &mut app.dups;
    if st.scanning || st.groups.is_empty() && !app.trash_status.for_source("Duplicates").completed() {
        let detail = if st.scanning {
            st.status.clone()
        } else if st.scanned {
            "No duplicate files were found.".into()
        } else {
            "Identical files of 1 MB or more in Downloads, Documents, Desktop, Pictures, Videos and Music."
                .into()
        };
        if start(
            ui,
            if st.scanning {
                "Comparing files"
            } else {
                "Find duplicate files"
            },
            &detail,
            st.scanning,
            "Start scan",
        ) {
            st.scanning = true;
            let ctx = app.ctx.clone();
            let stop = app.stop.clone();
            app.spawn(move |tx| {
                let groups = files::duplicates(&files::duplicate_roots(), 1_000_000, &stop, |s| {
                    let _ = tx.send(Msg::DupStatus(s));
                    ctx.request_repaint();
                });
                App::send_repaint(&ctx, tx, Msg::Dupes(groups));
            });
        }
        return;
    }
    ScrollArea::vertical()
        .max_height(ui.available_height() - 74.0)
        .auto_shrink([false; 2])
        .show(ui, |ui| {
            for g in &st.groups {
                card().inner_margin(egui::Margin::same(10)).show(ui, |ui| {
                    ui.set_width(ui.available_width());
                    ui.horizontal(|ui| {
                        ui.add(egui::Label::new(RichText::new(g.files[0].name()).strong()).truncate());
                        ui.label(mono(
                            format!("{} copies · {} each", g.files.len(), fs::format(g.len)),
                            11.0,
                            TEXT2,
                        ));
                    });
                    let kept = g.files.iter().filter(|f| !st.trash.contains(&f.path)).count();
                    for f in &g.files {
                        ui.horizontal(|ui| {
                            let trash = st.trash.contains(&f.path);
                            let label = if trash { "🗑 Move to Trash" } else { "✔ Keep" };
                            let resp = ui.add_enabled(
                                trash || kept > 1,
                                egui::Button::new(RichText::new(label).size(12.0).color(if trash {
                                    DANGER
                                } else {
                                    SAFE
                                }))
                                .fill(if trash {
                                    DANGER.linear_multiply(0.1)
                                } else {
                                    SAFE.linear_multiply(0.1)
                                })
                                .min_size(egui::vec2(140.0, 26.0))
                                .corner_radius(egui::CornerRadius::same(13)),
                            );
                            if resp.clicked() {
                                if trash {
                                    st.trash.remove(&f.path);
                                } else {
                                    st.trash.insert(f.path.clone());
                                }
                            }
                            let w = (ui.available_width() - 50.0).max(120.0);
                            ui.add_sized(
                                [w, 20.0],
                                egui::Label::new(RichText::new(short(&f.path)).color(TEXT2).size(12.0))
                                    .truncate(),
                            );
                            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                if button(ui, Role::Icon, "↗").clicked() {
                                    reveal(&f.path);
                                }
                            });
                        });
                    }
                });
                ui.add_space(8.0);
            }
        });
    let picked: Vec<(PathBuf, u64)> = app
        .dups
        .groups
        .iter()
        .flat_map(|g| g.files.iter())
        .filter(|f| app.dups.trash.contains(&f.path))
        .map(|f| (f.path.clone(), f.size))
        .collect();
    bottom_bar(app, ui, picked, "Duplicates", "Hold to move to Trash");
}

// MARK: Recently Removed

pub fn history(app: &mut App, ui: &mut Ui) {
    if !app.history_loaded {
        app.history = history::in_trash();
        app.history_loaded = true;
    }
    if app.history.is_empty() {
        start(
            ui,
            "Nothing to put back",
            "Items Sweep moves to the Trash show up here until you empty it.",
            false,
            "",
        );
        return;
    }
    let mut restore: Option<Vec<history::Entry>> = None;
    ui.horizontal(|ui| {
        counter(ui, app.history.iter().map(|e| e.size).sum(), 21.0);
        ui.label(RichText::new("in the Trash").color(TEXT2));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            if button(ui, Role::Secondary, "⟲ Put all back").clicked() && !app.busy {
                restore = Some(app.history.clone());
            }
        });
    });
    ui.add_space(6.0);
    ScrollArea::vertical().auto_shrink([false; 2]).show(ui, |ui| {
        card().show(ui, |ui| {
            ui.set_width(ui.available_width());
            for (n, e) in app.history.iter().enumerate() {
                if n > 0 {
                    ui.separator();
                }
                ui.horizontal(|ui| {
                    ui.add_space(6.0);
                    file_glyph(ui, &e.path, TEXT2);
                    name_and_detail(
                        ui,
                        RichText::new(e.name()).strong().size(12.5),
                        RichText::new(format!(
                            "{} · {}",
                            e.source,
                            short(e.path.parent().unwrap_or(&e.path))
                        ))
                        .color(TEXT3)
                        .size(11.0),
                        short(&e.path),
                        190.0,
                        |_| {},
                    );
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        if button(ui, Role::Secondary, "Put back").clicked() && !app.busy {
                            restore = Some(vec![e.clone()]);
                        }
                        size_label(ui, e.size);
                    });
                });
            }
        });
    });
    if let Some(entries) = restore {
        app.busy = true;
        let ctx = app.ctx.clone();
        app.spawn(move |tx| App::send_repaint(&ctx, tx, Msg::Restored(history::put_back(&entries))));
    }
}

// MARK: Settings

pub fn settings(app: &mut App, ui: &mut Ui) {
    let st = &mut app.settings;
    let mut changed = false;
    let saved = *st
        .key_saved
        .get_or_insert_with(|| ai::key::read().ok().flatten().is_some());
    ScrollArea::vertical().auto_shrink([false; 2]).show(ui, |ui| {
        card().inner_margin(egui::Margin::same(16)).show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.label(title("Ask an AI", 15.0));
            let current = ai::provider();
            ui.label(RichText::new(format!("Smart Cleanup and Ask Sweep use your {} key. Ask Sweep previews names and relative paths before sending. The key is kept in your system's password store.", current.name())).color(TEXT2).size(12.0));
            ui.add_space(8.0);
            ui.horizontal(|ui| {
                let mut chosen = current;
                egui::ComboBox::from_id_salt("ai_provider")
                    .selected_text(chosen.name())
                    .show_ui(ui, |ui| {
                        for p in ai::Provider::ALL {
                            ui.selectable_value(&mut chosen, p, p.name());
                        }
                    });
                if chosen != current {
                    ai::set_provider(chosen);
                    st.key_input.clear();
                    st.key_saved = None;
                    st.message = None;
                }
                ui.hyperlink_to("Get API key ↗", chosen.keys_page());
            });
            ui.add_space(6.0);
            ui.horizontal(|ui| {
                ui.add(egui::TextEdit::singleline(&mut st.key_input).password(true).hint_text(if saved { "Key saved" } else { current.hint() }).desired_width(320.0).margin(egui::Margin::symmetric(10, 8)));
                if button(ui, Role::Primary, if saved { "Replace" } else { "Save key" }).clicked() {
                    match ai::key::save(&st.key_input) {
                        Ok(()) => { st.key_input.clear(); st.key_saved = Some(true); st.message = Some("Saved".into()); }
                        Err(e) => st.message = Some(e.to_string()),
                    }
                }
                if saved && button(ui, Role::Destructive, "Remove key").clicked() {
                    st.message = Some(match ai::key::remove() { Ok(()) => "Removed".into(), Err(e) => e.to_string() });
                    st.key_saved = Some(false);
                }
            });
            if let Some(m) = &st.message { ui.label(RichText::new(m).color(TEXT2).size(12.0)); }
        });
        ui.add_space(10.0);
        card().inner_margin(egui::Margin::same(16)).show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.horizontal(|ui| {
                ui.label(title("Never Touch", 15.0));
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if button(ui, Role::Secondary, "+ Add…").clicked() {
                        if let Some(dir) = rfd::FileDialog::new().pick_folder() { never::add(&dir);changed=true; }
                    }
                });
            });
            ui.label(RichText::new("Sweep never lists, sends or removes anything in these folders.").color(TEXT2).size(12.0));
            let list = never::paths();
            let mut remove = None;
            for p in &list {
                ui.horizontal(|ui| {
                    ui.add_sized([ui.available_width()-85.,22.],egui::Label::new(mono(short(p),11.5,TEXT)).truncate()).on_hover_text(short(p));
                    if button(ui, Role::Plain, "Remove").clicked() { remove = Some(p.clone()); }
                });
            }
            if let Some(p) = remove { never::remove(&p);changed=true; }
        });
        ui.add_space(10.0);
        ui.label(RichText::new(format!("Sweep {} · GPL-3.0 · github.com/Lunarion31/Sweep", env!("CARGO_PKG_VERSION"))).color(TEXT3).size(11.5));
    });
    if changed {
        let protected = never::paths().into_iter().collect();
        app.forget(&protected);
        scan_clean(app);
    }
}
