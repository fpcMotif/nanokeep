use coffee::*;

use crate::format::{bytes, rate, uptime};
use crate::state::{Dialog, Page, State};
use crate::view_card::{ACCENT, BG, MUTED, RULE, TEXT, label, mono, toasts};
use crate::{view_about, view_apps, view_clean, view_hw, view_procs};

const SIDEBAR_W: f32 = 212.0;

const PAGE_SHORTCUTS: [(&str, usize); 9] = [
    ("cmd-1", 0),
    ("cmd-2", 1),
    ("cmd-3", 2),
    ("cmd-4", 3),
    ("cmd-5", 4),
    ("cmd-6", 5),
    ("cmd-7", 6),
    ("cmd-8", 7),
    ("cmd-9", 8),
];

impl View for State {
    fn render(&mut self, _: &mut Cx) -> Node {
        let mut root = stack()
            .size_full()
            .bg(rgb(BG))
            .on_key("cmd-f", |s: &mut State, _, cx| match s.page {
                Page::Processes => cx.focus("search"),
                Page::Apps => cx.focus("app-search"),
                _ => {}
            })
            .on_key("cmd-r", |s: &mut State, _, cx| s.start_scan(cx))
            .on_key("escape", |s: &mut State, _, cx| {
                if s.active_dialog().is_some() {
                    s.close_dialog();
                    return;
                }
                match s.page {
                    Page::Processes => {
                        s.find("");
                        cx.blur();
                    }
                    Page::Apps => {
                        s.find_app("");
                        cx.blur();
                    }
                    _ => cx.blur(),
                }
            });

        for (chord, idx) in PAGE_SHORTCUTS {
            if let Some(&page) = Page::ALL.get(idx) {
                root = root.on_key(chord, move |s: &mut State, _, cx| s.switch_page(page, cx));
            }
        }

        let main = col()
            .grow()
            .min_w(0)
            .h_full()
            .bg(rgb(BG))
            .child(self.active_page());

        let dialog = match self.active_dialog() {
            Some(Dialog::Quit) => Some(view_procs::dialog(self)),
            Some(Dialog::Uninstall) => Some(view_apps::dialog(self)),
            Some(Dialog::Clean) => Some(view_clean::dialog(self)),
            None => None,
        };

        root.child(row().size_full().child(self.sidebar()).child(main))
            .child(dialog)
            .child(toasts(self))
    }
}

impl State {
    fn active_page(&self) -> Node {
        match self.page {
            Page::Overview => view_hw::overview_page(self),
            Page::Processes => view_procs::page(self),
            Page::Cpu => view_hw::cpu_page(self),
            Page::Memory => view_hw::memory_page(self),
            Page::Gpu => view_hw::gpu_page(self),
            Page::Disk => view_hw::disk_page(self),
            Page::Network => view_hw::network_page(self),
            Page::Energy => view_hw::energy_page(self),
            Page::Apps => view_apps::page(self),
            Page::Cleanup => view_clean::page(self),
            Page::About => view_about::page(self),
        }
    }

    fn sidebar(&self) -> Node {
        let m = &self.metrics;
        let mem_pct = (m.memory.used() as f64 / m.memory.total.max(1) as f64) * 100.0;
        let apps_fig = if self.apps_loaded {
            self.apps.len().to_string()
        } else {
            String::new()
        };
        let clean_fig = if self.cleaner.scanned {
            bytes(self.cleaner.total())
        } else {
            String::new()
        };

        let meta = match (self.machine.chip.is_empty(), self.machine.boot > 0) {
            (false, true) => format!(
                "{} · Up {}",
                self.machine.chip,
                uptime(self.now_unix().saturating_sub(self.machine.boot))
            ),
            (false, false) => self.machine.chip.clone(),
            (true, true) => format!(
                "Up {}",
                uptime(self.now_unix().saturating_sub(self.machine.boot))
            ),
            (true, false) => String::new(),
        };

        let nav = col()
            .size_full()
            .above_native()
            .border_r(1, rgb(RULE))
            .px(10)
            .pb(10)
            .gap(1)
            .child(row().w_full().h(44).shrink(0.0).titlebar_drag())
            .child(self.nav_item(Page::Overview, ""))
            .child(self.nav_item(Page::Processes, &self.procs.len().to_string()))
            .child(section_label("Hardware"))
            .child(self.nav_item(Page::Cpu, &format!("{:.0}%", m.cpu.busy())))
            .child(self.nav_item(Page::Memory, &format!("{mem_pct:.0}%")))
            .child(self.nav_item(Page::Gpu, &format!("{:.0}%", m.gpu.device)))
            .child(self.nav_item(Page::Disk, &rate(m.disk.read + m.disk.write)))
            .child(self.nav_item(Page::Network, &rate(m.net.in_rate + m.net.out_rate)))
            .child(self.nav_item(Page::Energy, ""))
            .child(section_label("System"))
            .child(self.nav_item(Page::Apps, &apps_fig))
            .child(self.nav_item(Page::Cleanup, &clean_fig))
            .child(self.nav_item(Page::About, ""))
            .child(spacer())
            .child(
                col()
                    .w_full()
                    .px(8)
                    .gap(2)
                    .when(!self.machine.name.is_empty(), |n| {
                        n.child(label(&self.machine.name, 12.0, TEXT).weight(600).truncate())
                    })
                    .when(!meta.is_empty(), |n| {
                        n.child(label(meta, 10.5, MUTED).truncate())
                    })
                    .child(
                        row()
                            .key("sidebar-credit")
                            .ax(Role::Button)
                            .label("Made with Coffee")
                            .cursor(Cursor::Pointer)
                            .pt(3)
                            .on_click(|_: &mut State, _, cx| cx.open_url("https://instant.coffee"))
                            .child(label("Made with Coffee", 10.0, MUTED)),
                    ),
            );

        stack()
            .w(SIDEBAR_W)
            .h_full()
            .shrink(0.0)
            .child(native::sidebar_glass().size_full())
            .child(nav)
    }

    fn nav_item(&self, page: Page, figure: &str) -> Node {
        let on = self.page == page;
        row()
            .key(format!("nav-{}", page.id()))
            .ax(Role::Button)
            .ax_selected(on)
            .label(page.title())
            .w_full()
            .h(28)
            .shrink(0.0)
            .px(8)
            .gap(8)
            .items_center()
            .rounded(8)
            .cursor(Cursor::Pointer)
            .when(on, |n| n.bg(rgb(ACCENT).alpha(0.16)))
            .when(!on, |n| n.hover(|h| h.bg(rgb(TEXT).alpha(0.06))))
            .on_click(move |s: &mut State, _, cx| s.switch_page(page, cx))
            .child(
                row()
                    .w(20)
                    .h(20)
                    .shrink(0.0)
                    .items_center()
                    .justify_center()
                    .rounded(5)
                    .bg(rgb(page.tint()))
                    .child(symbol(page.icon()).size(10).color(Color::WHITE)),
            )
            .child(
                label(page.title(), 12.5, if on { ACCENT } else { TEXT })
                    .weight(if on { 600 } else { 400 })
                    .truncate(),
            )
            .child(spacer())
            .when(!figure.is_empty(), |n| {
                n.child(mono(figure, 10.5, if on { ACCENT } else { MUTED }).shrink(0.0))
            })
    }
}

fn section_label(title: &str) -> Node {
    row()
        .w_full()
        .shrink(0.0)
        .px(10)
        .pt(10)
        .pb(3)
        .child(label(title, 10.5, MUTED).weight(600))
}
