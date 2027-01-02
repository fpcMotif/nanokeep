use std::sync::OnceLock;
use std::time::{Duration, Instant};

use coffee::Cx;
use nanokeep_coffee::{
    groups::{Show, Sort},
    open, procs,
    sample::Sampler,
    state::State,
};

static SORTS: OnceLock<usize> = OnceLock::new();

const HELP: &str = "nanokeep Coffee
  --bench-sort N   Sort one held sample N times in a hidden window and print sort_work_ms= for each

Cmd-F search · Cmd-Q quit";

fn parse() -> Result<(), String> {
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--help" | "-h" => {
                println!("{HELP}");
                std::process::exit(0);
            }
            "--bench-sort" => {
                let count = args.next().and_then(|n| n.parse().ok()).filter(|n| *n > 0);
                SORTS.get_or_init(|| count.unwrap_or_default());
                count.ok_or("--bench-sort needs a positive count")?;
            }
            other => return Err(format!("Unknown option `{other}` (try --help)")),
        }
    }
    Ok(())
}

fn held() -> std::io::Result<State> {
    let mut sampler = Sampler::default();
    sampler.next(procs::read()?, Instant::now());
    std::thread::sleep(Duration::from_secs(1));
    let procs = sampler.next(procs::read()?, Instant::now());
    let mut state = State::held(procs, procs::own_uid());
    state.show_only(Show::All);
    Ok(state)
}

fn bench(cx: &mut Cx, sorts: usize) {
    let state = match held() {
        Ok(state) => state,
        Err(error) => {
            eprintln!("could not read processes: {error}");
            std::process::exit(1);
        }
    };
    println!("processes={}", state.procs.len());
    let root = open(cx, state);
    let Some(window) = cx.windows().last().copied() else {
        return;
    };
    let mut driver = cx.driver(window);
    driver.settle();
    for at in 0..sorts {
        let sort = Sort::ALL[at % Sort::ALL.len()];
        let started = Instant::now();
        root.update(driver.cx(), |s, _| s.sort_by(sort));
        driver.settle();
        println!("sort_work_ms={:.3}", started.elapsed().as_secs_f64() * 1e3);
    }
}

fn prepare() {
    if let Err(error) = parse() {
        eprintln!("{error}");
        std::process::exit(2);
    }
    if let Some(&sorts) = SORTS.get() {
        coffee::run_test(
            |cx| cx.stay_open_without_windows(),
            move |cx| bench(cx, sorts),
        );
    }
}

coffee::app!(before: || prepare(), |cx| {
    open(cx, State::live());
});
