#![cfg_attr(windows, windows_subsystem = "windows")]
//! Sweep for Windows and Linux.

mod art;
mod ask;
mod hold;
mod shot;
mod storage;
mod ui;
mod views;

use eframe::egui::{self, Color32, CornerRadius, Margin, RichText, Vec2};
use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::atomic::AtomicBool;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::Arc;
use sweep_core::{clean, files, fs, history, triage, uninstall};
use ui::*;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Tool {
    CleanUp,
    Smart,
    Apps,
    Large,
    Duplicates,
    Map,
    History,
    Settings,
}

impl Tool {
    fn name(self) -> &'static str {
        match self {
            Tool::CleanUp => "Clean Up",
            Tool::Smart => "Smart Cleanup",
            Tool::Apps => "Uninstall Apps",
            Tool::Large => "Large Files",
            Tool::Duplicates => "Duplicates",
            Tool::Map => "Storage Map",
            Tool::History => "Recently Removed",
            Tool::Settings => "Settings",
        }
    }
}

/// Results from background work.
pub enum Msg {
    Disk(Option<sweep_core::storage::Disk>),
    Measuring(u64, sweep_core::storage::Totals),
    Folder(
        u64,
        sweep_core::storage::Listing,
        Option<sweep_core::storage::Disk>,
    ),
    Clean(Vec<clean::Category>),
    LargeProgress(usize),
    Large(Vec<fs::Found>),
    DupStatus(String),
    Dupes(Vec<files::Group>),
    Smart(Vec<triage::Item>),
    SmartReviewed(Vec<triage::Item>),
    SmartError(String),
    SmartDone,
    Programs(Vec<uninstall::Program>),
    Leftovers(String, Vec<uninstall::Leftover>),
    Uninstalled {
        id: String,
        result: Result<history::Outcome, String>,
    },
    Removed(history::Outcome, &'static str),
    Restored(usize),
}

pub struct Banner {
    pub text: String,
    pub error: bool,
    pub entries: Vec<history::Entry>,
    pub until: f64,
}

#[derive(Default)]
pub struct CleanState {
    pub scanned: bool,
    pub scanning: bool,
    pub categories: Vec<clean::Category>,
    pub selected: HashSet<PathBuf>,
    pub open: HashSet<&'static str>,
}

#[derive(Default)]
pub struct LargeState {
    pub order: &'static str,
    pub reverse: bool,
    pub scanning: bool,
    pub scanned: bool,
    pub progress: usize,
    pub files: Vec<fs::Found>,
    pub selected: HashSet<PathBuf>,
}

#[derive(Default)]
pub struct DupState {
    pub scanning: bool,
    pub scanned: bool,
    pub status: String,
    pub groups: Vec<files::Group>,
    pub trash: HashSet<PathBuf>,
}

#[derive(Default)]
pub struct SmartState {
    pub scanning: bool,
    pub scanned: bool,
    pub scope: Vec<PathBuf>,
    pub items: Vec<triage::Item>,
    pub selected: HashSet<PathBuf>,
    pub asking: bool,
    pub asked: usize,
    pub total: usize,
    pub error: Option<String>,
    pub names: bool,
    pub stop: Arc<AtomicBool>,
}

#[derive(Default)]
pub struct AppsState {
    pub loading: bool,
    pub loaded: bool,
    pub programs: Vec<uninstall::Program>,
    pub query: String,
    pub current: Option<String>,
    pub leftovers: Vec<uninstall::Leftover>,
    pub picked: HashSet<PathBuf>,
    pub finding: bool,
    pub working: bool,
    pub error: Option<String>,
}

#[derive(Default)]
pub struct SettingsState {
    pub key_input: String,
    pub key_saved: Option<bool>,
    pub message: Option<String>,
}

pub struct App {
    pub tool: Tool,
    ask: Option<ask::Ask>,
    pub tx: Sender<Msg>,
    rx: Receiver<Msg>,
    pub ctx: egui::Context,
    pub busy: bool,
    trash_status: hold::Status,
    pub banner: Option<Banner>,
    pub storage: storage::Storage,
    pub clean: CleanState,
    pub large: LargeState,
    pub dups: DupState,
    pub smart: SmartState,
    pub apps: AppsState,
    pub settings: SettingsState,
    pub history: Vec<history::Entry>,
    pub history_loaded: bool,
    pub stop: Arc<AtomicBool>,
    frames: u32,
}

impl App {
    fn new(cc: &eframe::CreationContext, open: Vec<PathBuf>) -> Self {
        ui::setup(&cc.egui_ctx);
        egui_extras::install_image_loaders(&cc.egui_ctx);
        let (tx, rx) = channel();
        let mut app = App {
            tool: Tool::CleanUp,
            ask: None,
            tx,
            rx,
            ctx: cc.egui_ctx.clone(),
            busy: false,
            trash_status: hold::Status::Idle,
            banner: None,
            storage: storage::Storage::default(),
            clean: CleanState::default(),
            large: LargeState::default(),
            dups: DupState::default(),
            smart: SmartState {
                names: true,
                ..Default::default()
            },
            apps: AppsState::default(),
            settings: SettingsState::default(),
            history: Vec::new(),
            history_loaded: false,
            stop: Arc::new(AtomicBool::new(false)),
            frames: 0,
        };
        if let Some((_, tool)) = shot::wanted() {
            app.tool = [
                Tool::CleanUp,
                Tool::Smart,
                Tool::Apps,
                Tool::Large,
                Tool::Duplicates,
                Tool::History,
                Tool::Settings,
                Tool::Map,
                Tool::Map,
            ][tool.min(8)];
            if tool == 8 {
                app.ask = Some(ask::Ask::new(&app, fs::home().join("Projects/Studio")));
            }
            if tool == 3 {
                views::scan_large(&mut app);
            }
            if tool == 1 {
                app.scan_smart(Vec::new());
            }
        }
        if !open.is_empty() {
            app.tool = Tool::Smart;
            app.scan_smart(open);
        }
        if app.tool == Tool::CleanUp {
            views::scan_clean(&mut app);
        }
        app.spawn(|tx| {
            let _ = tx.send(Msg::Disk(sweep_core::storage::disk(&fs::home())));
        });
        storage::refresh(&mut app);
        app
    }

    /// Runs `work` on a background thread and wakes the window when it sends results.
    pub fn spawn(&self, work: impl FnOnce(&Sender<Msg>) + Send + 'static) {
        let tx = self.tx.clone();
        let ctx = self.ctx.clone();
        std::thread::spawn(move || {
            let tx2 = tx.clone();
            work(&tx2);
            ctx.request_repaint();
        });
        self.ctx.request_repaint();
    }

    pub fn send_repaint(ctx: &egui::Context, tx: &Sender<Msg>, msg: Msg) {
        let _ = tx.send(msg);
        ctx.request_repaint();
    }

    pub fn trash(&mut self, items: Vec<(PathBuf, u64)>, source: &'static str) {
        if items.is_empty() || self.busy {
            return;
        }
        self.trash_status = hold::Status::Moving(source);
        self.busy = true;
        let ctx = self.ctx.clone();
        self.spawn(move |tx| {
            let out = history::trash(&items, source);
            App::send_repaint(&ctx, tx, Msg::Removed(out, source));
        });
    }

    pub fn scan_smart(&mut self, scope: Vec<PathBuf>) {
        self.smart.stop.store(true, std::sync::atomic::Ordering::Relaxed);
        let stop = Arc::new(AtomicBool::new(false));
        self.smart.stop = stop.clone();
        self.smart.scope = scope.clone();
        self.smart.scanning = true;
        self.smart.items.clear();
        self.smart.selected.clear();
        self.smart.error = None;
        self.smart.asking = false;
        let ctx = self.ctx.clone();
        self.spawn(move |tx| {
            let programs = uninstall::installed();
            let apps = views::app_names(&programs);
            let items: Vec<triage::Item> = triage::collect(&scope, &stop)
                .into_iter()
                .map(|i| triage::guess(i, &apps))
                .collect();
            App::send_repaint(&ctx, tx, Msg::Programs(programs));
            App::send_repaint(&ctx, tx, Msg::Smart(items));
        });
    }

    fn forget(&mut self, paths: &HashSet<PathBuf>) {
        storage::refresh(self);
        let gone = |p: &PathBuf| paths.iter().any(|r| p.starts_with(r));
        for c in &mut self.clean.categories {
            c.items.retain(|i| !gone(&i.path));
        }
        self.clean.categories.retain(|c| !c.items.is_empty());
        self.clean.selected.retain(|p| !gone(p));
        self.large.files.retain(|f| !gone(&f.path));
        self.large.selected.retain(|p| !gone(p));
        for g in &mut self.dups.groups {
            g.files.retain(|f| !gone(&f.path));
        }
        self.dups.groups.retain(|g| g.files.len() > 1);
        self.dups.trash.retain(|p| !gone(p));
        self.smart.items.retain(|i| !gone(&i.path));
        self.smart.selected.retain(|p| !gone(p));
        self.apps.leftovers.retain(|l| !gone(&l.path));
        self.apps.picked.retain(|p| !gone(p));
        self.history_loaded = false;
    }

    fn handle(&mut self, msg: Msg, now: f64) {
        match msg {
            Msg::Measuring(id, totals) => self.storage.progress(id, totals),
            Msg::Disk(disk) => self.storage.disk = disk,
            Msg::Folder(id, list, disk) => self.storage.finish(id, list, disk),
            Msg::Clean(cats) => {
                self.clean.selected = cats
                    .iter()
                    .filter(|c| c.safe)
                    .flat_map(|c| c.items.iter().map(|i| i.path.clone()))
                    .collect();
                self.clean.categories = cats;
                self.clean.scanning = false;
                self.clean.scanned = true;
            }
            Msg::LargeProgress(n) => self.large.progress = n,
            Msg::Large(files) => {
                self.large.order = "Size";
                self.large.reverse = false;
                self.large.files = files;
                self.large.selected.clear();
                self.large.scanning = false;
                self.large.scanned = true;
            }
            Msg::DupStatus(s) => self.dups.status = s,
            Msg::Dupes(groups) => {
                // Keep the oldest copy in each group; mark the rest.
                self.dups.trash = groups
                    .iter()
                    .flat_map(|g| g.files.iter().skip(1).map(|f| f.path.clone()))
                    .collect();
                self.dups.groups = groups;
                self.dups.scanning = false;
                self.dups.scanned = true;
            }
            Msg::Smart(items) => {
                self.smart.selected = items
                    .iter()
                    .filter(|i| i.verdict == triage::Verdict::Trash)
                    .map(|i| i.path.clone())
                    .collect();
                self.smart.items = items;
                self.smart.scanning = false;
                self.smart.scanned = true;
            }
            Msg::SmartReviewed(batch) => {
                self.smart.asked += 1;
                for r in batch {
                    if let Some(i) = self.smart.items.iter_mut().find(|i| i.path == r.path) {
                        if r.verdict == triage::Verdict::Trash {
                            self.smart.selected.insert(r.path.clone());
                        } else if i.verdict == triage::Verdict::Trash {
                            self.smart.selected.remove(&r.path);
                        }
                        *i = r;
                    }
                }
            }
            Msg::SmartError(e) => {
                self.smart.asked += 1;
                self.smart.error = Some(e);
            }
            Msg::SmartDone => self.smart.asking = false,
            Msg::Programs(p) => {
                self.apps.programs = p;
                self.apps.loading = false;
                self.apps.loaded = true;
            }
            Msg::Leftovers(id, list) => {
                if self.apps.current.as_deref() == Some(id.as_str()) {
                    self.apps.picked = list.iter().map(|l| l.path.clone()).collect();
                    self.apps.leftovers = list;
                    self.apps.finding = false;
                }
            }
            Msg::Uninstalled { id, result } => {
                self.apps.working = false;
                self.busy = false;
                match result {
                    Ok(out) => {
                        self.apps.programs.retain(|p| p.id != id);
                        if self.apps.current.as_deref() == Some(id.as_str()) {
                            self.apps.current = None;
                            self.apps.leftovers.clear();
                        }
                        let paths: HashSet<PathBuf> = out.removed.iter().map(|e| e.path.clone()).collect();
                        self.storage.moved(&out.removed, now);
                        self.forget(&paths);
                        self.banner = Some(Banner {
                            text: if out.removed.is_empty() {
                                "Uninstalled".into()
                            } else {
                                format!(
                                    "Uninstalled and moved {} of leftovers to the Trash",
                                    fs::format(out.freed())
                                )
                            },
                            error: false,
                            entries: out.removed,
                            until: now + 8.0,
                        });
                    }
                    Err(e) => self.apps.error = Some(e),
                }
            }
            Msg::Removed(out, source) => {
                self.trash_status = if !out.removed.is_empty() && out.failed.is_empty() {
                    hold::Status::Completed(source, now)
                } else {
                    hold::Status::Idle
                };
                self.busy = false;
                let paths: HashSet<PathBuf> = out.removed.iter().map(|e| e.path.clone()).collect();
                self.storage.moved(&out.removed, now);
                self.forget(&paths);
                let mut text = format!("Moved {} to the Trash", fs::format(out.freed()));
                if !out.failed.is_empty() {
                    text += &format!(
                        " · {} couldn't be moved (in use or no permission)",
                        out.failed.len()
                    );
                }
                self.banner = Some(Banner {
                    error: out.removed.is_empty(),
                    text,
                    entries: out.removed,
                    until: now + 8.0,
                });
            }
            Msg::Restored(n) => {
                storage::refresh(self);
                self.busy = false;
                self.history_loaded = false;
                self.banner = Some(Banner {
                    text: if n == 0 {
                        "Couldn't put those back".into()
                    } else {
                        format!("Put back {n} {}", if n == 1 { "item" } else { "items" })
                    },
                    error: n == 0,
                    entries: Vec::new(),
                    until: now + 6.0,
                });
            }
        }
    }

    fn sidebar(&mut self, ui: &mut egui::Ui) {
        ui.add_space(14.0);
        ui.horizontal(|ui| {
            ui.add_space(8.0);
            ui.add(
                egui::Image::new(egui::include_image!("../../packaging/sweep.png"))
                    .fit_to_exact_size(Vec2::splat(28.0)),
            );
            ui.label(title("Sweep", 21.));
        });
        ui.add_space(22.0);
        ui.label(RichText::new("   TOOLS").size(10.0).color(TEXT3));
        ui.add_space(4.0);
        for t in [
            Tool::CleanUp,
            Tool::Smart,
            Tool::Apps,
            Tool::Large,
            Tool::Duplicates,
            Tool::Map,
        ] {
            self.row(ui, t);
        }
        ui.add_space(8.0);
        ui.separator();
        ui.add_space(8.0);
        self.row(ui, Tool::History);
        ui.with_layout(egui::Layout::bottom_up(egui::Align::Min), |ui| {
            ui.add_space(10.0);
            self.row(ui, Tool::Settings);
            if let Some(disk) = self.storage.disk {
                if storage::drive(ui, disk) {
                    self.tool = Tool::Map;
                }
            }
        });
    }

    fn row(&mut self, ui: &mut egui::Ui, t: Tool) {
        let selected = self.tool == t;
        let (rect, resp) = ui.allocate_exact_size(Vec2::new(ui.available_width(), 38.0), egui::Sense::click());
        let p = ui.painter();
        if selected {
            p.rect_filled(rect, CornerRadius::same(12), Color32::from_white_alpha(36));
            p.rect_stroke(
                rect,
                CornerRadius::same(12),
                egui::Stroke::new(1.0_f32, Color32::from_white_alpha(26)),
                egui::StrokeKind::Inside,
            );
        } else if resp.hovered() {
            p.rect_filled(rect, CornerRadius::same(12), Color32::from_white_alpha(10));
        }
        let font = heading(13.5);
        art::icon(
            p,
            rect.left_center() + Vec2::new(21., 0.),
            t,
            if selected { EMBER } else { TEXT },
        );
        let count = match t {
            Tool::Large => self.large.files.len(),
            Tool::Duplicates => self.dups.groups.len(),
            Tool::Smart => self.smart.items.len(),
            _ => 0,
        };
        if count > 0 {
            let c = rect.right_center() - Vec2::new(20., 0.);
            p.rect_filled(
                egui::Rect::from_center_size(c, Vec2::new(30., 19.)),
                10,
                Color32::from_black_alpha(85),
            );
            p.text(
                c,
                egui::Align2::CENTER_CENTER,
                if count > 999 {
                    "999+".into()
                } else {
                    count.to_string()
                },
                egui::FontId::monospace(10.),
                TEXT,
            );
        }
        p.text(
            rect.left_center() + Vec2::new(40.0, 0.0),
            egui::Align2::LEFT_CENTER,
            t.name(),
            font,
            if selected { Color32::WHITE } else { TEXT },
        );
        if resp.on_hover_cursor(egui::CursorIcon::PointingHand).clicked() {
            if t == Tool::CleanUp && !self.clean.scanned {
                views::scan_clean(self);
            }
            self.tool = t;
        }
    }
}

impl eframe::App for App {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        let now = ctx.input(|i| i.time);
        if let hold::Status::Completed(_, t) = self.trash_status {
            if now - t >= 1.2 {
                self.trash_status = hold::Status::Idle;
            }
        }
        if let Some((dir, tool)) = shot::wanted() {
            self.frames += 1;
            let ready = self.ask.as_ref().is_none_or(ask::Ask::ready)
                && self.storage.ready()
                && !self.clean.scanning
                && (tool != 1 || self.smart.scanned)
                && !self.large.scanning;
            if ready && self.frames > 30 {
                ctx.send_viewport_cmd(egui::ViewportCommand::Screenshot(Default::default()));
            }
            let shot = ctx.input(|i| {
                i.events.iter().find_map(|e| {
                    if let egui::Event::Screenshot { image, .. } = e {
                        Some(image.clone())
                    } else {
                        None
                    }
                })
            });
            if let Some(image) = shot {
                shot::save(&image, &dir.join(format!("tool{tool}.png")));
                std::process::exit(0);
            }
            ctx.request_repaint();
        }
        while let Ok(msg) = self.rx.try_recv() {
            self.handle(msg, now);
        }
        // Files dropped on the window go to Smart Cleanup, apps to the uninstaller.
        let dropped: Vec<PathBuf> = ctx.input(|i| {
            i.raw
                .dropped_files
                .iter()
                .filter_map(|f| f.path.clone())
                .collect()
        });
        if !dropped.is_empty() {
            self.tool = Tool::Smart;
            self.scan_smart(dropped);
        }

        ctx.layer_painter(egui::LayerId::background())
            .rect_filled(ctx.screen_rect(), 0, BG);
        egui::SidePanel::left("sidebar")
            .show_separator_line(false)
            .default_width(225.0)
            .width_range(0.0..=225.0)
            .resizable(false)
            .frame(
                egui::Frame::new()
                    .fill(SIDEBAR)
                    .corner_radius(21)
                    .stroke(egui::Stroke::new(1_f32, Color32::from_white_alpha(50)))
                    .inner_margin(Margin::symmetric(10, 6))
                    .outer_margin(Margin::symmetric(9, 10)),
            )
            .show(ctx, |ui| {
                ui.set_width(ui.available_width());
                self.sidebar(ui)
            });

        egui::CentralPanel::default()
            .frame(egui::Frame::new().fill(BG).inner_margin(Margin {
                left: 18,
                right: 26,
                top: 22,
                bottom: 16,
            }))
            .show(ctx, |ui| {
                ui.horizontal(|ui| {
                    ui.heading(title(self.tool.name(), 26.));
                    let mut put_back = None;
                    if let Some(b) = &self.banner {
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            if !b.entries.is_empty()
                                && !self.busy
                                && button(ui, Role::Secondary, "Put Back").clicked()
                            {
                                put_back = Some(b.entries.clone());
                            }
                            ui.label(RichText::new(&b.text).color(if b.error { REVIEW } else { SAFE }));
                        });
                    }
                    if let Some(entries) = put_back {
                        self.busy = true;
                        self.banner = None;
                        let ctx2 = ctx.clone();
                        self.spawn(move |tx| {
                            App::send_repaint(&ctx2, tx, Msg::Restored(history::put_back(&entries)))
                        });
                    }
                });
                ui.add_space(12.0);
                match self.tool {
                    Tool::CleanUp => views::clean_up(self, ui),
                    Tool::Smart => views::smart(self, ui),
                    Tool::Apps => views::apps(self, ui),
                    Tool::Large => views::large(self, ui),
                    Tool::Duplicates => views::duplicates(self, ui),
                    Tool::Map => storage::map(self, ui),
                    Tool::History => views::history(self, ui),
                    Tool::Settings => views::settings(self, ui),
                }
            });

        if let Some(sheet) = self.ask.take() {
            sheet.show(self, ctx);
        }
        if self.banner.as_ref().is_some_and(|b| now > b.until) {
            self.banner = None;
        } else if self.banner.is_some() {
            ctx.request_repaint_after(std::time::Duration::from_millis(500));
        }
    }
}

fn main() -> eframe::Result {
    let open: Vec<PathBuf> = std::env::args_os()
        .skip(1)
        .map(PathBuf::from)
        .filter(|p| p.exists())
        .collect();
    let icon = eframe::icon_data::from_png_bytes(include_bytes!("../../packaging/sweep.png")).ok();
    let mut viewport = egui::ViewportBuilder::default()
        .with_title("Sweep")
        .with_app_id("sweep")
        .with_inner_size(
            if cfg!(debug_assertions) && std::env::var_os("SWEEP_COMPACT").is_some() {
                [900., 600.]
            } else {
                [1120., 780.]
            },
        )
        .with_min_inner_size([900.0, 600.0])
        .with_drag_and_drop(true);
    if let Some(icon) = icon {
        viewport = viewport.with_icon(icon);
    }
    let options = eframe::NativeOptions {
        viewport,
        ..Default::default()
    };
    eframe::run_native(
        "Sweep",
        options,
        Box::new(move |cc| Ok(Box::new(App::new(cc, open)))),
    )
}
