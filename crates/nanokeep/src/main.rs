use rune::tok::{self, type_};
use rune::{AppSpec, Cx, El, col, text};
use std::sync::OnceLock;
use std::time::Duration;

#[derive(Default)]
struct State;

static BOOT: OnceLock<(rune::time::Instant, Duration)> = OnceLock::new();

fn view(_: &State, _: &mut Cx<State>) -> El {
    let t = tok::theme(true);
    col().w_full().h_full().center().fill(t.bg).child(text("nanokeep").font(type_::TITLE).color(t.text))
}

fn report() {
    let Some(&(main_at, age)) = BOOT.get() else { return };
    let mut out = String::new();
    for (name, at) in rune::marks::marks() {
        out.push_str(&format!("mark {name} {}\n", (age + at.saturating_duration_since(main_at)).as_micros()));
    }
    for (name, total) in rune::marks::metrics() {
        out.push_str(&format!("metric {name} {total}\n"));
    }
    eprint!("{out}");
}

fn main() {
    let age = rune::process_age().unwrap_or_default();
    BOOT.get_or_init(|| (rune::time::now(), age));
    rune::marks::mark("main.entered");
    let app = rune::App::new(AppSpec::new("nanokeep", (960.0, 600.0), State::default, view));
    let app = if rune::env::var_os("NANOKEEP_LAUNCH_MARKS").is_some() {
        app.on_ready(|_| {
            std::thread::spawn(|| {
                std::thread::sleep(Duration::from_millis(300));
                report();
            });
        })
    } else {
        app
    };
    app.run();
}
