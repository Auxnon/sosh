//! Which sosh server to be on (the live one, the test one, your own), from the
//! sign-in page, the drawer or the update page. As `ServerScreen.kt`.

use egui::{Align2, Rect, RichText, Sense, Ui, UiBuilder, pos2, vec2};

use super::View;
use crate::state::State;
use crate::theme::*;

pub fn draw(root: &mut Ui, st: &mut State, v: &mut View, full: Rect) {
    let list = st.server_list();
    let w = 440.0f32.min(full.width() - 32.0);
    let h = (250.0 + 62.0 * list.len() as f32).min(full.height() - 24.0);
    let card = Rect::from_center_size(full.center(), vec2(w, h));
    plastic(root.painter(), card, 28.0, PAPER, EDGE, 5.0, 0.0);
    root.scope_builder(UiBuilder::new().max_rect(card.shrink(20.0)), |ui| {
        ui.spacing_mut().item_spacing = vec2(8.0, 10.0);
        ui.horizontal(|ui| {
            ui.label(RichText::new("Which sosh?").font(font(EXTRA, 22.0)).color(INK));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if link(ui, "Back").clicked() {
                    st.picking = false;
                }
            });
        });
        ui.label(RichText::new("Each has its own accounts and worlds. You stay signed in on the others.").font(font(MEDIUM, 13.0)).color(INK_DIM));
        let here = st.server_url().to_owned();
        egui::ScrollArea::vertical().max_height((ui.available_height() - 112.0).max(60.0)).show(ui, |ui| {
            for (name, url, signed_in) in &list {
                if row(ui, name, url, *signed_in, *url == here) {
                    st.set_server(url);
                }
            }
        });
        let go = super::auth::field(ui, "another address", &mut v.server_field, false);
        let label = if st.checking { "Looking…" } else { "Use it" };
        if text_button(ui, label, vec2(ui.available_width(), 46.0), Tone::Green).clicked() || go {
            let typed = v.server_field.clone();
            st.set_server(&typed);
        }
    });
    if root.input(|i| i.key_pressed(egui::Key::Escape)) {
        st.picking = false;
    }
}

/// A server to pick: its name and address, and how things stand there.
fn row(ui: &mut Ui, name: &str, url: &str, signed_in: bool, here: bool) -> bool {
    let (r, resp) = ui.allocate_exact_size(vec2(ui.available_width(), 52.0), Sense::click());
    let p = ui.painter();
    let fill = if here || resp.hovered() { PAPER_DEEP } else { PAPER };
    p.rect(r, egui::CornerRadius::same(16), fill, egui::Stroke::new(2.0, if here { GOOD_EDGE } else { PAPER_EDGE }), egui::StrokeKind::Inside);
    p.text(pos2(r.left() + 14.0, r.top() + 17.0), Align2::LEFT_CENTER, name, font(EXTRA, 15.0), INK);
    let address = url.trim_start_matches("https://");
    p.text(pos2(r.left() + 14.0, r.top() + 36.0), Align2::LEFT_CENTER, address, font(MEDIUM, 12.0), INK_DIM);
    let says = match (here, signed_in) {
        (true, _) => "you're here",
        (_, true) => "signed in",
        _ => "",
    };
    p.text(pos2(r.right() - 14.0, r.center().y), Align2::RIGHT_CENTER, says, font(BOLD, 12.0), GOOD_EDGE);
    if resp.hovered() {
        ui.ctx().set_cursor_icon(egui::CursorIcon::PointingHand);
    }
    resp.clicked()
}
