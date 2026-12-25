use crate::{ui::*, App, Tool};
use eframe::egui::{self, RichText};
use std::{
    path::PathBuf,
    sync::mpsc::{channel, Receiver},
};
use sweep_core::{fs, outline::Outline};

enum Phase {
    Preview(Outline),
    Answer(String),
    Error(String),
}
pub struct Ask {
    name: String,
    phase: Option<Phase>,
    rx: Receiver<Phase>,
}
impl Ask {
    pub fn ready(&self) -> bool {
        self.phase.is_some()
    }
    pub fn new(app: &App, path: PathBuf) -> Self {
        let name = fs::name(&path);
        let (tx, rx) = channel();
        app.spawn(move |_| {
            let _ = tx.send(match Outline::preview(&path) {
                Ok(data) => Phase::Preview(data),
                Err(e) => Phase::Error(e),
            });
        });
        Self {
            name,
            rx,
            phase: None,
        }
    }
    fn send(&mut self, app: &App) {
        let Some(Phase::Preview(data)) = self.phase.take() else {
            return;
        };
        let (tx, rx) = channel();
        self.rx = rx;
        app.spawn(move |_| {
            let _ = tx.send(match data.explain() {
                Ok(reply) => Phase::Answer(reply),
                Err(e) => Phase::Error(e),
            });
        });
    }
    pub fn show(mut self, app: &mut App, ctx: &egui::Context) {
        if let Ok(phase) = self.rx.try_recv() {
            self.phase = Some(phase);
        }
        let mut close = false;
        let mut send = false;
        let frame = egui::Frame::window(&ctx.style())
            .inner_margin(egui::Margin::same(22))
            .corner_radius(18);
        let modal = egui::Modal::new(egui::Id::new("ask_sweep"))
            .frame(frame)
            .show(ctx, |ui| {
                ui.spacing_mut().item_spacing.y = 12.;
                ui.set_width(510.);
                ui.horizontal(|ui| {
                    ui.label(title("Ask Sweep", 21.));
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        close = button(
                            ui,
                            Role::Secondary,
                            if matches!(self.phase, Some(Phase::Preview(_))) {
                                "Cancel"
                            } else {
                                "Close"
                            },
                        )
                        .clicked();
                    });
                });
                ui.add(egui::Label::new(title(&self.name, 15.)).truncate());

                match &self.phase {
                    None => {
                        ui.spinner();
                    }
                    Some(Phase::Preview(data)) => {
                        let message = format!(
                            "Review the names and relative paths you’ll share with {} \
                             and the model provider. File contents stay on this computer.",
                            sweep_core::ai::provider().name()
                        );
                        ui.label(RichText::new(message).color(TEXT2));
                        card()
                            .fill(BG)
                            .inner_margin(egui::Margin::same(14))
                            .show(ui, |ui| {
                                ui.set_width(ui.available_width());
                                egui::ScrollArea::vertical()
                                    .max_height(210.)
                                    .show(ui, |ui| {
                                        ui.add(
                                            egui::Label::new(mono(
                                                data.facts.trim_end(),
                                                12.,
                                                TEXT,
                                            ))
                                            .wrap(),
                                        );
                                    });
                            });
                        ui.horizontal(|ui| {
                            ui.small("Sample of file and folder names");
                            ui.with_layout(
                                egui::Layout::right_to_left(egui::Align::Center),
                                |ui| {
                                    send =
                                        button(ui, Role::Primary, &format!("Send to {}", sweep_core::ai::provider().name()))
                                            .clicked();
                                },
                            );
                        });
                    }
                    Some(Phase::Answer(text)) => {
                        egui::ScrollArea::vertical()
                            .max_height(250.)
                            .show(ui, |ui| {
                                ui.label(
                                    RichText::new(text.replace("**", "").replace('`', ""))
                                        .size(14.),
                                );
                            });
                        ui.small("Based on names only. Sweep can make mistakes.");
                    }
                    Some(Phase::Error(e)) => {
                        ui.colored_label(REVIEW, e);
                        if button(ui, Role::Secondary, "Open Settings").clicked() {
                            app.tool = Tool::Settings;
                            close = true;
                        }
                    }
                }
            });
        if !close && !modal.should_close() {
            if send {
                self.send(app);
            }
            app.ask = Some(self);
        }
    }
}
