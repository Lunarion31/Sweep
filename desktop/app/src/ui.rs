//! Sweep's look: colors, fonts and the few custom controls every screen shares.

use eframe::egui::{
    self, Align2, Color32, CornerRadius, FontData, FontDefinitions, FontFamily, FontId, Frame, Margin, Pos2,
    Rect, Response, RichText, Sense, Stroke, Ui, Vec2,
};
use std::path::Path;

pub const BG: Color32 = Color32::from_rgb(0x0A, 0x0A, 0x0C);
pub const SIDEBAR: Color32 = Color32::from_rgb(0x29, 0x29, 0x2B);
pub const CARD: Color32 = Color32::from_rgb(0x14, 0x14, 0x18);
pub const CARD_HI: Color32 = Color32::from_rgb(0x1C, 0x1C, 0x21);
pub const LINE: Color32 = Color32::from_rgba_premultiplied(18, 18, 18, 18);
pub const TEXT: Color32 = Color32::from_rgb(0xF2, 0xF2, 0xF4);
pub const TEXT2: Color32 = Color32::from_rgb(0xAD, 0xAD, 0xB2);
pub const TEXT3: Color32 = Color32::from_rgb(0x82, 0x82, 0x88);
pub const ACCENT: Color32 = Color32::from_rgb(0xB5, 0xAB, 0xFF);
pub const EMBER: Color32 = Color32::from_rgb(0xFF, 0x93, 0x6B);
pub const SAFE: Color32 = Color32::from_rgb(0x3D, 0xDC, 0x97);
pub const REVIEW: Color32 = Color32::from_rgb(0xFF, 0xB5, 0x47);
pub const DANGER: Color32 = Color32::from_rgb(0xFF, 0x5A, 0x5F);
pub const BLUE: Color32 = Color32::from_rgb(0x76, 0xBF, 0xFF);
pub const APPS: Color32 = Color32::from_rgb(0x4F, 0x8C, 0xFF);

pub fn setup(ctx: &egui::Context) {
    let mut fonts = FontDefinitions::default();
    fonts.font_data.insert(
        "grotesk".into(),
        FontData::from_static(include_bytes!("../../packaging/SpaceGrotesk-500.ttf")).into(),
    );
    fonts.font_data.insert(
        "mono".into(),
        FontData::from_static(include_bytes!("../../../Fonts/JetBrainsMono.ttf")).into(),
    );
    fonts
        .families
        .entry(FontFamily::Proportional)
        .or_default()
        .insert(0, "grotesk".into());
    fonts
        .families
        .entry(FontFamily::Monospace)
        .or_default()
        .insert(0, "mono".into());
    // egui uses the lightest weight of the variable font. Embed two static instances.
    fonts.font_data.insert(
        "semibold".into(),
        FontData::from_static(include_bytes!("../../packaging/SpaceGrotesk-650.ttf")).into(),
    );
    let mut headings = fonts.families[&FontFamily::Proportional].clone();
    headings.insert(0, "semibold".into());
    fonts
        .families
        .insert(FontFamily::Name("semibold".into()), headings);
    ctx.set_fonts(fonts);

    let mut v = egui::Visuals::dark();
    v.panel_fill = BG;
    v.window_fill = CARD;
    v.extreme_bg_color = Color32::from_rgb(0x1A, 0x1A, 0x1F);
    v.faint_bg_color = CARD;
    v.override_text_color = Some(TEXT);
    v.selection.bg_fill = ACCENT.linear_multiply(0.35);
    v.selection.stroke = Stroke::new(1.0_f32, ACCENT);
    v.hyperlink_color = ACCENT;
    v.window_corner_radius = CornerRadius::same(14);
    for w in [
        &mut v.widgets.inactive,
        &mut v.widgets.hovered,
        &mut v.widgets.active,
        &mut v.widgets.open,
    ] {
        w.corner_radius = CornerRadius::same(8);
    }
    v.widgets.inactive.weak_bg_fill = CARD_HI;
    v.widgets.inactive.bg_fill = CARD_HI;
    v.widgets.hovered.weak_bg_fill = Color32::from_rgb(0x26, 0x26, 0x2C);
    v.widgets.active.weak_bg_fill = Color32::from_rgb(0x2E, 0x2E, 0x35);
    // Text fields: a visible outline, accent when focused.
    v.widgets.inactive.bg_stroke = Stroke::new(1.0_f32, Color32::from_white_alpha(22));
    v.widgets.hovered.bg_stroke = Stroke::new(1.0_f32, Color32::from_white_alpha(40));
    v.widgets.noninteractive.bg_stroke = Stroke::new(1.0_f32, Color32::from_white_alpha(14));
    ctx.set_visuals(v);

    ctx.style_mut(|s| {
        s.spacing.item_spacing = Vec2::new(8.0, 6.0);
        s.spacing.button_padding = Vec2::new(12.0, 6.0);
        s.spacing.text_edit_width = 280.0;
        s.text_styles
            .insert(egui::TextStyle::Body, FontId::proportional(13.5));
        s.text_styles
            .insert(egui::TextStyle::Button, FontId::proportional(13.0));
        s.text_styles
            .insert(egui::TextStyle::Small, FontId::proportional(11.5));
        s.text_styles
            .insert(egui::TextStyle::Monospace, FontId::monospace(12.0));
        s.text_styles
            .insert(egui::TextStyle::Heading, FontId::proportional(26.0));
    });
}

pub fn card() -> Frame {
    Frame::new()
        .fill(CARD)
        .corner_radius(CornerRadius::same(14))
        .stroke(Stroke::new(1.0_f32, Color32::from_white_alpha(14)))
        .inner_margin(Margin::same(6))
}

pub fn mono(text: impl Into<String>, size: f32, color: Color32) -> RichText {
    RichText::new(text).font(FontId::monospace(size)).color(color)
}

pub fn heading(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("semibold".into()))
}

pub fn title(text: &str, size: f32) -> RichText {
    RichText::new(text).font(heading(size))
}

/// The big number with its unit, as at the top of each tool.
pub fn counter(ui: &mut Ui, bytes: u64, size: f32) {
    let text = sweep_core::fs::format(bytes);
    let (num, unit) = text.split_once(' ').unwrap_or((&text, ""));
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 4.0;
        ui.label(title(num, size));
        ui.label(mono(unit, size * 0.55, TEXT2));
    });
}

/// Button roles, matching Sweep for Mac: primary, secondary, destructive, icon and plain.
#[derive(Clone, Copy, PartialEq)]
pub enum Role {
    Primary,
    Secondary,
    Destructive,
    Icon,
    Plain,
}

pub fn button(ui: &mut Ui, role: Role, text: &str) -> Response {
    let (fill, color) = match role {
        Role::Primary => (ACCENT, BG),
        Role::Secondary => (CARD_HI, TEXT),
        Role::Destructive => (DANGER.linear_multiply(0.28), Color32::from_rgb(0xFF, 0xB3, 0xB5)),
        Role::Icon => (CARD_HI, TEXT),
        Role::Plain => (Color32::TRANSPARENT, ACCENT),
    };
    let rich = RichText::new(text)
        .color(color)
        .size(if role == Role::Icon { 13.0 } else { 12.5 });
    let mut b = egui::Button::new(rich)
        .fill(fill)
        .corner_radius(CornerRadius::same(15));
    if role == Role::Plain {
        b = b.frame(false);
    } else {
        b = b.min_size(Vec2::new(if role == Role::Icon { 30.0 } else { 0.0 }, 30.0));
    }
    ui.add(b)
}

/// A rounded check in a category's color.
pub fn check(ui: &mut Ui, on: bool, mixed: bool, color: Color32) -> bool {
    let (rect, resp) = ui.allocate_exact_size(Vec2::splat(18.0), Sense::click());
    let p = ui.painter();
    let c = rect.center();
    if on || mixed {
        p.rect_filled(rect, 5, color.gamma_multiply(0.22));
        p.rect_stroke(rect, 5, Stroke::new(1.2_f32, color), egui::StrokeKind::Inside);
        if on {
            p.line_segment(
                [Pos2::new(c.x - 3.5, c.y), Pos2::new(c.x - 1.0, c.y + 2.8)],
                Stroke::new(1.8_f32, color),
            );
            p.line_segment(
                [Pos2::new(c.x - 1.0, c.y + 2.8), Pos2::new(c.x + 3.8, c.y - 2.8)],
                Stroke::new(1.8_f32, color),
            );
        } else {
            p.line_segment(
                [Pos2::new(c.x - 3.5, c.y), Pos2::new(c.x + 3.5, c.y)],
                Stroke::new(1.8_f32, color),
            );
        }
    } else {
        p.rect_stroke(
            rect,
            5,
            Stroke::new(1.2_f32, if resp.hovered() { color } else { TEXT3 }),
            egui::StrokeKind::Inside,
        );
    }
    resp.clicked()
}

pub fn dot(ui: &mut Ui, color: Color32) {
    let (rect, _) = ui.allocate_exact_size(Vec2::splat(8.0), Sense::hover());
    ui.painter().circle_filled(rect.center(), 3.5, color);
}

pub fn tag(ui: &mut Ui, text: &str) {
    egui::Frame::new()
        .fill(Color32::from_white_alpha(14))
        .corner_radius(CornerRadius::same(8))
        .inner_margin(Margin::symmetric(6, 1))
        .show(ui, |ui| ui.label(mono(text, 10.0, TEXT2)));
}

pub fn file_glyph(ui: &mut Ui, path: &Path, color: Color32) {
    let (rect, _) = ui.allocate_exact_size(Vec2::new(26.0, 26.0), Sense::hover());
    let p = ui.painter();
    if path.is_dir() {
        crate::art::folder(p, rect.center(), color);
    } else {
        p.rect_filled(
            Rect::from_min_size(rect.min + Vec2::new(4.0, 1.0), Vec2::new(18.0, 24.0)),
            CornerRadius::same(4),
            Color32::from_white_alpha(34),
        );
        let ext = path
            .extension()
            .map(|e| e.to_string_lossy().to_uppercase())
            .unwrap_or_default();
        if !ext.is_empty() {
            p.text(
                rect.center() + Vec2::new(0.0, 3.0),
                Align2::CENTER_CENTER,
                ext.chars().take(4).collect::<String>(),
                FontId::monospace(7.0),
                TEXT2,
            );
        }
    }
}

/// Shows a file in Explorer or the file manager.
pub fn reveal(path: &Path) {
    #[cfg(windows)]
    {
        let _ = std::process::Command::new("explorer")
            .arg(format!("/select,{}", path.display()))
            .spawn();
    }
    #[cfg(not(windows))]
    {
        let uri = format!("file://{}", path.display());
        let shown = std::process::Command::new("dbus-send")
            .args([
                "--session",
                "--dest=org.freedesktop.FileManager1",
                "--type=method_call",
                "/org/freedesktop/FileManager1",
                "org.freedesktop.FileManager1.ShowItems",
                &format!("array:string:{uri}"),
                "string:",
            ])
            .status()
            .is_ok_and(|s| s.success());
        if !shown {
            let _ = open::that(path.parent().unwrap_or(path));
        }
    }
}

pub fn short(path: &Path) -> String {
    let home = sweep_core::fs::home();
    match path.strip_prefix(&home) {
        Ok(rest) => format!("~{}{}", std::path::MAIN_SEPARATOR, rest.display()),
        Err(_) => path.display().to_string(),
    }
}

/// An empty state: a title, one line, and the button that starts things.
pub fn start(ui: &mut Ui, title_text: &str, detail: &str, working: bool, button_text: &str) -> bool {
    let mut go = false;
    ui.vertical_centered(|ui| {
        ui.add_space((ui.available_height() / 2.0 - 90.0).max(20.0));
        ui.label(title(title_text, 22.0));
        ui.add_space(4.0);
        ui.label(RichText::new(detail).color(TEXT2));
        ui.add_space(14.0);
        if working {
            ui.add(egui::Spinner::new().size(22.0).color(ACCENT));
        } else if !button_text.is_empty() {
            go = button(ui, Role::Primary, button_text).clicked();
        }
    });
    go
}
