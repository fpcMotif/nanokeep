use std::io::Write;
use std::rc::Rc;
use std::time::{Duration, Instant};

use coffee::{Cx, WindowId};

use crate::groups::Sort;

const BETWEEN: Duration = Duration::from_millis(20);

#[derive(Clone)]
pub struct Bench {
    pub actions: usize,
    pub out: Rc<dyn Fn(String)>,
    pub done: Rc<dyn Fn()>,
}

pub fn print(line: String) {
    println!("{line}");
    let _ = std::io::stdout().flush();
}

pub fn ready(cx: &mut Cx, window: WindowId) -> String {
    cx.draw_now(window);
    let epoch = std::time::UNIX_EPOCH
        .elapsed()
        .map_or(0, |since| since.as_millis());
    format!("ready_at_ms={epoch}")
}

pub fn start(cx: &mut Cx, window: WindowId, bench: Bench) {
    cx.draw_now(window);
    let frame = if cx.is_headless() {
        "headless"
    } else {
        "committed"
    };
    (bench.out)(format!("frame={frame}"));
    next(cx, window, bench, 0);
}

fn next(cx: &mut Cx, window: WindowId, bench: Bench, at: usize) {
    if at == bench.actions {
        (bench.done)();
        return;
    }
    cx.spawn_app(
        || std::thread::sleep(BETWEEN),
        move |(), cx| {
            let sort = Sort::ALL[at % Sort::ALL.len()];
            let header = cx.driver(window).anchor(&format!("sort-{}", sort.id()));
            let Some(header) = header else {
                eprintln!("the {} header is not shown", sort.id());
                std::process::exit(1);
            };
            let (x, y) = (header.x + header.w / 2.0, header.y + header.h / 2.0);
            let started = Instant::now();
            cx.driver(window).command(&format!("click {x} {y}"));
            cx.draw_now(window);
            (bench.out)(format!(
                "action_ms={:.3}",
                started.elapsed().as_secs_f64() * 1e3
            ));
            next(cx, window, bench, at + 1);
        },
    );
}
