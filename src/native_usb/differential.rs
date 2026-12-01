//! Differential tests against the Lean specification (`spec/`, `docs/lean-verification.md`).
use super::*;
use crate::oracle_client::{Rng, assert_agrees, hex, list};
use std::collections::VecDeque;

/// Status record observed on SR-MK2 with 24 mm tape (`docs/usb-protocol.md`).
const OBSERVED: [u8; 22] = [
    22, 0, 0, 0, 0, 0, 5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0,
];

fn with(st: u8, er: u8) -> Vec<u8> {
    let mut data = OBSERVED.to_vec();
    data[1] = st;
    data[2] = er;
    data
}

fn outcome<T>(result: Result<T>, ok: impl FnOnce(T) -> String) -> String {
    match result {
        Ok(value) => ok(value),
        Err(e) => format!("err {}", e.exit_code),
    }
}

/// Status records around the observed one, plus malformed and random records.
fn status_samples(rng: &mut Rng) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    for st in 0..=255 {
        for er in 0..=255 {
            out.push(with(st, er));
        }
    }
    for first in 0..=255 {
        let mut data = OBSERVED.to_vec();
        data[0] = first;
        out.push(data);
    }
    for len in 0..=30 {
        let mut data = vec![0; len];
        if let Some(first) = data.first_mut() {
            *first = 22;
        }
        out.push(data);
    }
    for _ in 0..4000 {
        let mut data: Vec<u8> = (0..22).map(|_| rng.byte()).collect();
        if rng.chance(75) {
            data[0] = 22;
        }
        if rng.chance(50) {
            data[1] = rng.below(8) as u8;
            data[2] = if rng.chance(70) { 0 } else { rng.byte() };
        }
        out.push(data);
    }
    out
}

#[test]
#[ignore]
fn differential_runtime_status() {
    let cases = status_samples(&mut Rng::new(1))
        .into_iter()
        .map(|data| {
            (
                format!("runtime_status {}", hex(&data)),
                outcome(validate_runtime_status(&data), |st| format!("ok {st}")),
            )
        })
        .collect();
    assert_agrees("runtime_status", cases);
}

#[test]
#[ignore]
fn differential_preflight() {
    let mut rng = Rng::new(2);
    let mut inputs: Vec<(u8, Vec<u8>)> = status_samples(&mut rng)
        .into_iter()
        .map(|data| (5, data))
        .collect();
    for tape in 0..=255 {
        inputs.push((tape, OBSERVED.to_vec()));
    }
    for offset in 3..22 {
        for value in 0..=255 {
            let mut data = OBSERVED.to_vec();
            data[offset] = value;
            inputs.push((5, data));
        }
    }
    let cases = inputs
        .into_iter()
        .map(|(tape, data)| {
            (
                format!("preflight {tape} {}", hex(&data)),
                outcome(validate_preflight(&data, tape), |()| "ok".into()),
            )
        })
        .collect();
    assert_agrees("preflight", cases);
}

fn completion(sequence: &[Vec<u8>]) -> String {
    let mut state = CompletionState::default();
    for (i, data) in sequence.iter().enumerate() {
        match state.observe(data) {
            Ok(true) => {
                return format!(
                    "done {i} {} {}",
                    list(&state.transitions),
                    u8::from(state.transitions_truncated)
                );
            }
            Ok(false) => {}
            Err(e) => return format!("err {i} {}", e.exit_code),
        }
    }
    format!(
        "pending {} {}",
        list(&state.transitions),
        u8::from(state.transitions_truncated)
    )
}

#[test]
#[ignore]
fn differential_completion() {
    // Every ST value the protocol defines, one unexpected value, two error records
    // and a malformed record.
    let alphabet: Vec<Vec<u8>> = (0..=6)
        .map(|st| with(st, 0))
        .chain([with(0, 6), with(2, 35), OBSERVED[..21].to_vec()])
        .collect();
    let mut sequences: Vec<Vec<Vec<u8>>> = vec![Vec::new()];
    let mut frontier = sequences.clone();
    for _ in 0..5 {
        frontier = frontier
            .iter()
            .flat_map(|s| {
                alphabet.iter().map(move |symbol| {
                    let mut next = s.clone();
                    next.push(symbol.clone());
                    next
                })
            })
            .collect();
        sequences.extend(frontier.iter().cloned());
    }
    // Long runs exceed the transition record limit before completing.
    let mut rng = Rng::new(3);
    for _ in 0..2000 {
        let len = 10 + rng.below(40) as usize;
        let sequence = (0..len)
            .map(|_| {
                if rng.chance(2) {
                    with(rng.below(6) as u8, 6)
                } else {
                    with([0, 1, 2, 3, 4, 5][rng.below(6) as usize], 0)
                }
            })
            .collect();
        sequences.push(sequence);
    }
    let cases = sequences
        .iter()
        .map(|s| {
            (
                format!("completion {}", list(s.iter().map(|d| hex(d)))),
                completion(s),
            )
        })
        .collect();
    assert_agrees("completion", cases);
}

#[test]
#[ignore]
fn differential_command() {
    let mut rng = Rng::new(4);
    let mut inputs: Vec<(u8, Vec<u8>)> = (0..=255).map(|op| (op, Vec::new())).collect();
    for _ in 0..3000 {
        let len = rng.below(253) as usize;
        inputs.push((rng.byte(), (0..len).map(|_| rng.byte()).collect()));
    }
    let cases = inputs
        .into_iter()
        .map(|(op, data)| {
            (
                format!("command {op:02x} {}", hex(&data)),
                hex(&command(op, &data)),
            )
        })
        .collect();
    assert_agrees("command", cases);
}

fn widths_and_margins(rng: &mut Rng) -> Vec<(u32, u16)> {
    let widths = [0, 1, 8, 13, 14, 15, 255, 256, 709, 1024, 1417, 65535, 65536];
    let margins = [0, 1, 13, 14, 15, 141, 297, 1417, u16::MAX];
    let mut out: Vec<(u32, u16)> = widths
        .iter()
        .flat_map(|&w| margins.iter().map(move |&m| (w, m)))
        .collect();
    out.push((u32::MAX, u16::MAX));
    for _ in 0..2000 {
        let width = if rng.chance(50) {
            rng.below(2000) as u32
        } else {
            rng.next() as u32
        };
        out.push((width, rng.next() as u16));
    }
    out
}

#[test]
#[ignore]
fn differential_header_and_page_header() {
    let mut cases = Vec::new();
    for (width, margin) in widths_and_margins(&mut Rng::new(5)) {
        cases.push((
            format!("header {width} {margin}"),
            hex(&header(width, margin)),
        ));
        cases.push((
            format!("page_header {width} {margin}"),
            hex(&page_header(width, margin)),
        ));
    }
    assert_agrees("header/page_header", cases);
}

fn random_raster(rng: &mut Rng, width: u32) -> Raster {
    let black_percent = rng.below(101);
    Raster {
        width,
        pixels: (0..width * HEAD)
            .map(|_| if rng.chance(black_percent) { 0 } else { 255 })
            .collect(),
    }
}

#[test]
#[ignore]
fn differential_rows() {
    let mut rng = Rng::new(6);
    let mut cases = Vec::new();
    for width in 1..=8 {
        for _ in 0..3 {
            let raster = random_raster(&mut rng, width);
            for start in 0..=width {
                for end in start..=width {
                    cases.push((
                        format!("rows {width} {start} {end} {}", hex(&raster.pixels)),
                        hex(&rows(&raster, start, end)),
                    ));
                }
            }
        }
    }
    let wide = random_raster(&mut rng, MAX_LENGTH);
    for (start, end) in [(0, 1024), (1024, MAX_LENGTH), (0, MAX_LENGTH), (700, 701)] {
        cases.push((
            format!("rows {MAX_LENGTH} {start} {end} {}", hex(&wide.pixels)),
            hex(&rows(&wide, start, end)),
        ));
    }
    assert_agrees("rows", cases);
}

/// Transport that records every bulk transfer and replays scripted status records.
/// When the script runs out the status read never answers, so the job deadline expires.
struct Recorder {
    writes: Vec<Vec<u8>>,
    statuses: VecDeque<Vec<u8>>,
}
impl Transport for Recorder {
    async fn send(
        &mut self,
        data: Vec<u8>,
        progress: &PrintProgress,
        deadline: tokio::time::Instant,
    ) -> Result<()> {
        progress.start_before(deadline)?;
        self.writes.push(data);
        Ok(())
    }
    async fn status(&mut self) -> Result<Vec<u8>> {
        match self.statuses.pop_front() {
            Some(data) => Ok(data),
            None => std::future::pending().await,
        }
    }
}

fn run_job_case(raster: &Raster, margin: u16, copies: u32, statuses: &[Vec<u8>]) -> String {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_time()
        .start_paused(true)
        .build()
        .unwrap();
    let mut transport = Recorder {
        writes: Vec::new(),
        statuses: statuses.iter().cloned().collect(),
    };
    let progress = PrintProgress::default();
    let result = runtime.block_on(execute_job(
        &mut transport,
        raster,
        "job",
        "usb:test",
        PrintSettings { margin, copies },
        &progress,
        tokio::time::Instant::now() + Duration::from_secs(3600),
    ));
    let submitted = progress.snapshot()["copies_submitted"].as_u64().unwrap();
    let outcome = match result {
        Ok(value) => format!(
            "completed:{}:{}",
            list(
                value["observed_st_transitions"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|v| v.as_u64().unwrap())
            ),
            u8::from(
                value["observed_st_transitions_truncated"]
                    .as_bool()
                    .unwrap()
            )
        ),
        Err(e) if e.message.contains("timed out") => "pending".into(),
        Err(e) => format!("err:{}", e.exit_code),
    };
    format!(
        "{outcome} {submitted} {}",
        list(transport.writes.iter().map(|w| hex(w)))
    )
}

fn random_status(rng: &mut Rng) -> Vec<u8> {
    match rng.below(100) {
        0..=2 => with(rng.below(6) as u8, [6, 33, 35, 200][rng.below(4) as usize]),
        3..=4 => with(6 + rng.below(250) as u8, 0),
        5 => OBSERVED[..21].to_vec(),
        _ => with(rng.below(6) as u8, 0),
    }
}

#[test]
#[ignore]
fn differential_job() {
    let mut rng = Rng::new(7);
    let mut cases = Vec::new();
    for case in 0..1500 {
        let width = match case % 50 {
            0 => 1024,
            1 => 1025,
            2 => MAX_LENGTH,
            _ => 1 + rng.below(16) as u32,
        };
        let copies = match rng.below(20) {
            0 => 0,
            1 => 21,
            2..=5 => 1 + rng.below(20) as u32,
            _ => 1 + rng.below(3) as u32,
        };
        let margin = [0, 14, 141, 2000][rng.below(4) as usize];
        let raster = random_raster(&mut rng, width);
        let chunks = width.div_ceil(1024) * copies.min(20);
        let mut statuses: Vec<Vec<u8>> = (0..chunks).map(|_| random_status(&mut rng)).collect();
        // Completion phase: a short busy/idle walk, sometimes long enough to truncate
        // the transition record, sometimes cut off before completion.
        let completion_len = if rng.chance(10) {
            20 + rng.below(30)
        } else {
            rng.below(6)
        };
        for _ in 0..completion_len {
            statuses.push(random_status(&mut rng));
        }
        if rng.chance(70) {
            statuses.push(with(1 + rng.below(2) as u8, 0));
            statuses.push(with(0, 0));
        }
        cases.push((
            format!(
                "job {width} {margin} {copies} {} {}",
                hex(&raster.pixels),
                list(statuses.iter().map(|d| hex(d)))
            ),
            run_job_case(&raster, margin, copies, &statuses),
        ));
    }
    assert_agrees("job", cases);
}

#[test]
#[ignore]
fn differential_copies_and_dimensions() {
    let mut cases = Vec::new();
    for copies in (0..=30).chain([100, u32::MAX]) {
        cases.push((
            format!("copies {copies}"),
            outcome(validate_copies(copies), |()| "ok".into()),
        ));
    }
    let widths = [0, 1, 2, 709, 1416, 1417, 1418, 65536, u32::MAX];
    let heights = [0, 1, 255, 256, 257, 1417, u32::MAX];
    for width in widths {
        for height in heights {
            cases.push((
                format!("dimensions {width} {height}"),
                outcome(validate_dimensions(width, height), |()| "ok".into()),
            ));
        }
    }
    assert_agrees("copies/dimensions", cases);
}
