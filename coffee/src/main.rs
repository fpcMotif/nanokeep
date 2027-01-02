use std::rc::Rc;
use std::sync::OnceLock;
use std::time::{Duration, Instant};

use coffee::Cx;
use nanokeep_coffee::{
    bench,
    groups::{Show, Sort},
    open, procs,
    sample::Sampler,
    state::State,
};

#[derive(Clone, Copy)]
enum Mode {
    Live,
    BenchReady,
    Bench(usize),
    BenchSort(usize),
}

static MODE: OnceLock<Mode> = OnceLock::new();

const HELP: &str = "nanokeep Coffee
  --bench-ready    Open a visible window, wait for the second sample, and print ready_at_ms=
  --bench N        Open a visible window, wait for the second sample, and click N sort headers printing action_ms=
  --bench-sort N   Sort one held sample N times in a hidden window and print sort_work_ms= for each

Cmd-1..9 pages · Cmd-F search · Cmd-R scan · Cmd-Q quit";

fn parse_count(flag: &str, value: Option<String>) -> Result<usize, String> {
    value
        .and_then(|n| n.parse::<usize>().ok())
        .filter(|&n| n > 0)
        .ok_or_else(|| format!("{flag} needs a positive count"))
}

fn parse() -> Result<Mode, String> {
    let mut mode = Mode::Live;
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--help" | "-h" => {
                println!("{HELP}");
                std::process::exit(0);
            }
            "--bench-ready" => {
                mode = Mode::BenchReady;
            }
            "--bench" => {
                mode = Mode::Bench(parse_count("--bench", args.next())?);
            }
            "--bench-sort" => {
                mode = Mode::BenchSort(parse_count("--bench-sort", args.next())?);
            }
            other => return Err(format!("Unknown option `{other}` (try --help)")),
        }
    }
    Ok(mode)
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

fn bench_sort(cx: &mut Cx, sorts: usize) {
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
    let mode = match parse() {
        Ok(mode) => mode,
        Err(error) => {
            eprintln!("{error}");
            std::process::exit(2);
        }
    };
    let _ = MODE.set(mode);
    if let Mode::BenchSort(sorts) = mode {
        coffee::run_test(
            |cx| cx.stay_open_without_windows(),
            move |cx| bench_sort(cx, sorts),
        );
    }
}

coffee::app!(before: || prepare(), |cx| {
    let state = match MODE.get().copied().unwrap_or(Mode::Live) {
        Mode::Live => State::live(),
        Mode::BenchReady => State::live_bench(|cx, window| {
            bench::print(bench::ready(cx, window));
        }),
        Mode::Bench(actions) => State::live_bench(move |cx, window| {
            let run = bench::Bench {
                actions,
                out: Rc::new(bench::print),
                done: Rc::new(|| std::process::exit(0)),
            };
            bench::start(cx, window, run);
        }),
        Mode::BenchSort(_) => return,
    };
    open(cx, state);
});
