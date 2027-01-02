pub mod apps;
pub mod bench;
pub mod cleaner;
pub mod fda;
pub mod format;
pub mod fuzzy;
pub mod groups;
pub mod iokit;
pub mod machine;
pub mod metrics;
pub mod objc;
pub mod plist;
pub mod procs;
pub mod sample;
pub mod state;
mod view;
mod view_about;
mod view_apps;
mod view_card;
mod view_clean;
mod view_hw;
mod view_procs;
pub mod walk;
pub mod worktree;

use coffee::{Cx, Entity, Window};

use crate::state::State;

pub fn open(cx: &mut Cx, state: State) -> Entity<State> {
    let live = state.is_live_mode();
    let bench = state.is_bench_mode();
    let root = cx.new(state);
    let window = cx.window(
        Window::new("nanokeep Coffee")
            .size(1100, 720)
            .min_size(860, 520)
            .transparent_titlebar()
            .traffic_lights(14, 20),
        root,
    );
    cx.on_quit(&root, |s, _| {
        if s.usage.dirty {
            let _ = s.usage.save();
        }
    });
    root.update(cx, |s, cx| {
        s.set_window(window);
        if live {
            s.tick(cx);
            if !bench {
                s.start_machine_lookup(cx);
                s.load_apps(cx);
            }
        }
    });
    root
}
