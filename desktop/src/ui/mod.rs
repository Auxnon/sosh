//! The screens, laid out like the Android app's (`android/.../ui/`): sign
//! in; then the rail of servers with its page (docked beside the chat on a
//! wide window, sliding over it on a narrow one), and the open place: a
//! server's chat and world, or a conversation.

mod auth;
mod book;
mod chat;
mod drawer;
mod pages;
mod servers;

use egui::{Align2, Area, CornerRadius, Frame, Id, Margin, Order, Rect, RichText, Ui, UiBuilder, pos2, vec2};

use crate::state::{Screen, State};
use crate::theme::{self, *};

/// Wider than this (logical px), the rail and its page stay open beside the chat.
pub const DOCK_W: f32 = 840.0;
/// The rail and its page.
pub const DRAWER_W: f32 = 340.0;

/// What the screens remember between frames that the app state doesn't.
#[derive(Default)]
pub struct View {
    pub auth: auth::Auth,
    pub drawer_open: bool,
    /// In the drawer: conversations rather than the server's page.
    pub dms: bool,
    pub composer: String,
    pub gift: Option<chat::GiftForm>,
    pub big_picture: Option<crate::models::Media>,
    pub friend_field: String,
    pub world_form: pages::WorldForm,
    pub server_field: String,
    pub invite_field: String,
    /// The pocket being dragged.
    pub dragging: Option<usize>,
    /// A pocket being split, and how many off.
    pub split: Option<(usize, i64)>,
    /// How many marbles to take out of the wallet, when it's not 100 or 1000.
    pub withdraw_field: String,
    pub withdraw_custom: bool,
    pub last_gen: u64,
    /// Our message being edited in place, and its text so far.
    pub editing: Option<(i64, String)>,
    /// The book page's search, and the one over the world's book.
    pub book_query: String,
    pub world_query: String,
    /// The pass the book page was last drawn in (it takes the keys when it
    /// comes up).
    pub book_pass: u64,
}

/// The server needs a newer app (`Sosh.Clients`): nothing else works until
/// then, so this is all there is, with the way to the download.
fn update(root: &mut Ui, st: &mut State, full: Rect, u: &crate::state::Update) {
    let w = 440.0f32.min(full.width() - 32.0);
    let card = Rect::from_center_size(full.center(), vec2(w, 230.0));
    plastic(root.painter(), card, 28.0, PAPER, EDGE, 5.0, 0.0);
    root.scope_builder(UiBuilder::new().max_rect(card.shrink(20.0)), |ui| {
        ui.spacing_mut().item_spacing = vec2(8.0, 12.0);
        ui.label(RichText::new("Time to update").font(font(EXTRA, 22.0)).color(INK));
        let server = st.server_url().trim_start_matches("https://").to_owned();
        let have = crate::net::CLIENT;
        ui.label(RichText::new(format!("{server} needs sosh {} or newer. This is {have}.", u.min)).font(font(MEDIUM, 15.0)).color(INK_DIM));
        let full_w = ui.available_width();
        if text_button(ui, "Get the new version", vec2(full_w, 48.0), Tone::Orange).clicked() {
            ui.ctx().open_url(egui::OpenUrl::new_tab(&u.download));
        }
        if ui.add(egui::Label::new(RichText::new("Use another server").font(font(BOLD, 13.0)).color(INK_LINK)).sense(egui::Sense::click())).clicked() {
            st.picking = true;
        }
    });
}

pub fn draw(root: &mut Ui, st: &mut State, v: &mut View) {
    let ctx = root.ctx().clone();
    let full = root.max_rect();
    // shown this frame only if something puts them somewhere
    st.world.rect = None;
    st.play.rect = None;
    st.book.rect = None;
    st.world.hover = false;
    st.play.hover = false;
    st.book.hover = false;
    theme::ground(root.painter(), full);

    if st.picking {
        servers::draw(root, st, v, full);
        notice(&ctx, st);
        return;
    }

    if let Some(u) = st.update.clone() {
        update(root, st, full, &u);
        notice(&ctx, st);
        return;
    }

    if st.me.is_none() {
        if st.restoring {
            root.scope_builder(UiBuilder::new().max_rect(full), |ui| {
                ui.centered_and_justified(|ui| {
                    ui.label(RichText::new("signing in…").font(font(TECH, 12.0)).color(TEXT_DIM));
                });
            });
        } else {
            backdrop(root.painter(), st, full);
            auth::draw(root, st, v, full);
        }
        notice(&ctx, st);
        return;
    }

    let docked = full.width() >= DOCK_W;
    let pad = 10.0;
    let body = if docked {
        let rail = Rect::from_min_max(full.min, pos2(full.left() + DRAWER_W, full.bottom()));
        root.scope_builder(UiBuilder::new().max_rect(rail), |ui| drawer::draw(ui, st, v, rail));
        Rect::from_min_max(pos2(rail.right(), full.top()), full.max)
    } else {
        full
    };
    let body = body.shrink2(vec2(pad, 0.0));
    let body = Rect::from_min_max(pos2(body.left(), body.top() + 8.0), pos2(body.right(), body.bottom() - 12.0));
    root.scope_builder(UiBuilder::new().max_rect(body), |ui| match st.screen {
        Screen::Chat => chat::place(ui, st, v, !docked),
        Screen::Explore => pages::explore(ui, st, v),
        Screen::Friends => pages::friends(ui, st, v),
        Screen::Bag => pages::bag(ui, st, v),
        Screen::Members => pages::members(ui, st, v),
        Screen::World => pages::world(ui, st, v),
        Screen::Book => book::page(ui, st, v),
    });

    // narrow: the drawer slides in over everything, the rest dimmed
    if !docked && v.drawer_open {
        let dim = Area::new(Id::unique("drawer-dim")).order(Order::Foreground).fixed_pos(full.min).show(&ctx, |ui| {
            let (r, resp) = ui.allocate_exact_size(full.size(), egui::Sense::click());
            ui.painter().rect_filled(r, 0.0, egui::Color32::from_black_alpha(140));
            resp
        });
        if dim.inner.clicked() {
            v.drawer_open = false;
        }
        Area::new(Id::unique("drawer")).order(Order::Foreground).fixed_pos(full.min).show(&ctx, |ui| {
            let r = Rect::from_min_size(full.min, vec2(DRAWER_W.min(full.width()), full.height()));
            ui.scope_builder(UiBuilder::new().max_rect(r), |ui| {
                ui.set_min_size(r.size());
                drawer::draw(ui, st, v, r)
            });
        });
        if ctx.input(|i| i.key_pressed(egui::Key::Escape)) {
            v.drawer_open = false;
        }
    }

    chat::dialogs(&ctx, st, v);
    ring(&ctx, st);
    notice(&ctx, st);
}

/// The line to show briefly (errors, confirmations), on paper at the bottom.
/// Someone calling us in a DM: for half a minute, answer or not.
fn ring(ctx: &egui::Context, st: &mut State) {
    let Some((place, from, since)) = st.ringing.clone() else { return };
    if since.elapsed().as_secs() >= 30 {
        st.ringing = None;
        return;
    }
    ctx.request_repaint_after(std::time::Duration::from_secs(1));
    let modal = egui::Modal::new(Id::unique("ring")).frame(Frame::new().fill(PAPER).corner_radius(CornerRadius::same(24)).inner_margin(egui::Margin::same(20)));
    let resp = modal.show(ctx, |ui| {
        ui.set_width(320.0);
        ui.label(RichText::new(format!("@{from} is calling")).font(font(EXTRA, 22.0)).color(INK));
        ui.label(RichText::new("The call opens in your browser, and asks about your IP address before you join.").font(font(MEDIUM, 14.0)).color(INK_DIM));
        ui.add_space(8.0);
        ui.horizontal(|ui| {
            if text_button(ui, "Answer", vec2(150.0, 46.0), Tone::Green).clicked() {
                st.start_call(Some(place));
            }
            if theme::link(ui, "Not now").clicked() {
                st.ringing = None;
            }
        });
    });
    if resp.should_close() {
        st.ringing = None;
    }
}

fn notice(ctx: &egui::Context, st: &State) {
    let Some(text) = st.notice().map(str::to_owned) else { return };
    Area::new(Id::unique("notice")).anchor(Align2::CENTER_BOTTOM, vec2(0.0, -96.0)).order(Order::Tooltip).interactable(false).show(ctx, |ui| {
        Frame::new()
            .fill(PAPER)
            .stroke(egui::Stroke::new(2.0, PAPER_EDGE))
            .corner_radius(CornerRadius::same(14))
            .inner_margin(Margin::symmetric(16, 10))
            .show(ui, |ui| {
                ui.label(RichText::new(text).font(font(BOLD, 14.0)).color(INK));
            });
    });
}

/// A page over the chat: plastic bar with back and a title, then paper.
pub fn page(ui: &mut Ui, st: &mut State, title: &str, body: impl FnOnce(&mut Ui, &mut State)) {
    let r = ui.max_rect();
    let below = page_bar(ui, st, title);
    let sheet = Rect::from_min_max(below.min, r.max);
    paper(ui.painter(), sheet, 24.0);
    ui.scope_builder(UiBuilder::new().max_rect(sheet.shrink(18.0)), |ui| {
        egui::ScrollArea::vertical().auto_shrink([false, false]).show(ui, |ui| {
            ui.set_width(ui.available_width());
            body(ui, st)
        });
    });
}

/// A page's plastic bar, with back and a title; returns what's below it.
pub fn page_bar(ui: &mut Ui, st: &mut State, title: &str) -> Rect {
    let r = ui.max_rect();
    let bar = Rect::from_min_size(r.min, vec2(r.width(), 60.0));
    plastic(ui.painter(), bar, 22.0, PANEL, EDGE, 4.0, 0.2);
    ui.scope_builder(UiBuilder::new().max_rect(bar.shrink2(vec2(8.0, 8.0))), |ui| {
        ui.horizontal_centered(|ui| {
            if icon_button(ui, Icon::Back, Tone::Plastic, "back").clicked() {
                st.screen = Screen::Chat;
            }
            ui.label(RichText::new(title).font(font(EXTRA, 20.0)).color(TEXT));
        });
    });
    Rect::from_min_max(pos2(r.left(), bar.bottom() + 14.0), r.max)
}

/// A section's heading on paper.
pub fn section(ui: &mut Ui, title: &str) {
    ui.add_space(6.0);
    label(ui, title, INK_FAINT);
}

/// The game's sea and sky, slowly turning, under the sign-in page (once
/// it's running: the ground until then), dimmed so the page reads over it.
fn backdrop(p: &egui::Painter, st: &mut State, full: Rect) {
    st.world.rect = Some(full);
    if let Some(tex) = st.world.tex {
        p.image(tex, full, Rect::from_min_max(pos2(0.0, 0.0), pos2(1.0, 1.0)), egui::Color32::WHITE);
        p.rect_filled(full, 0.0, NIGHT.gamma_multiply(0.35));
    }
}
