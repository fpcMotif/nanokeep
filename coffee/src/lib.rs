pub mod format;
pub mod groups;
pub mod procs;
pub mod sample;
pub mod state;
mod view;

use coffee::{Cx, Entity, Window};

use crate::state::State;

pub fn open(cx: &mut Cx, state: State) -> Entity<State> {
    let root = cx.new(state);
    cx.window(
        Window::new("nanokeep Coffee")
            .size(1100, 720)
            .min_size(860, 520)
            .transparent_titlebar()
            .traffic_lights(14, 20),
        root,
    );
    root.update(cx, |s, cx| s.tick(cx));
    root
}
