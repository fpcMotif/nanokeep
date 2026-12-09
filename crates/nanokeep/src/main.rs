mod groups;
mod sample;
mod state;
mod view;

#[cfg(test)]
mod tests;

use rune::AppSpec;
use std::sync::OnceLock;
use std::time::Duration;

use crate::state::State;

static BOOT: OnceLock<(rune::time::Instant, Duration)> = OnceLock::new();
static BENCH_SORTS: OnceLock<usize> = OnceLock::new();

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

fn bench_sorts() -> Result<Option<usize>, String> {
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        if arg == "--bench-sort" {
            let count = args.next().ok_or("--bench-sort needs a count")?;
            return count.parse().map(Some).map_err(|_| format!("--bench-sort needs a count, got {count}"));
        }
    }
    Ok(None)
}

fn init() -> State {
    let s = State::new();
    match BENCH_SORTS.get() {
        Some(&count) => s.bench_sorts(count),
        None => s,
    }
}

fn main() {
    let age = rune::process_age().unwrap_or_default();
    BOOT.get_or_init(|| (rune::time::now(), age));
    rune::marks::mark("main.entered");
    match bench_sorts() {
        Ok(Some(count)) => {
            BENCH_SORTS.get_or_init(|| count);
        }
        Ok(None) => {}
        Err(message) => {
            eprintln!("{message}");
            std::process::exit(2);
        }
    }
    let spec = AppSpec {
        setup: Some(|s: &mut State, waker| s.wire(waker)),
        poll: Some(state::poll),
        min_size: Some((860.0, 520.0)),
        ..AppSpec::new("nanokeep", (1100.0, 720.0), init, view::view)
    };
    let app = rune::App::new(spec);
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
