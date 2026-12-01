//! Client for the Lean specification oracle (`spec/`, protocol in `spec/ORACLE.md`).
//!
//! Differential tests are `#[ignore]`d and run with
//! `TEPRA_LEAN_ORACLE=spec/.lake/build/bin/oracle cargo test -- --ignored differential`.
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};

/// Send every request to the oracle in one process and return its responses in order.
pub(crate) fn query(requests: &[String]) -> Vec<String> {
    let path = std::env::var("TEPRA_LEAN_ORACLE")
        .expect("set TEPRA_LEAN_ORACLE to the built Lean oracle (spec/.lake/build/bin/oracle)");
    let mut child = Command::new(&path)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap_or_else(|e| panic!("cannot start Lean oracle {path}: {e}"));
    let mut stdin = child.stdin.take().unwrap();
    let input: String = requests.iter().map(|r| format!("{r}\n")).collect();
    let writer = std::thread::spawn(move || {
        stdin.write_all(input.as_bytes()).unwrap();
    });
    let responses: Vec<String> = BufReader::new(child.stdout.take().unwrap())
        .lines()
        .map(|l| l.unwrap())
        .collect();
    writer.join().unwrap();
    assert!(child.wait().unwrap().success(), "Lean oracle failed");
    assert_eq!(
        responses.len(),
        requests.len(),
        "oracle returned a different number of responses"
    );
    responses
}

/// Compare implementation answers with the oracle and fail with the first mismatches.
pub(crate) fn assert_agrees(name: &str, cases: Vec<(String, String)>) {
    let requests: Vec<String> = cases.iter().map(|(r, _)| r.clone()).collect();
    let expected = query(&requests);
    let mismatches: Vec<String> = cases
        .iter()
        .zip(&expected)
        .filter(|((_, actual), spec)| actual != *spec)
        .map(|((request, actual), spec)| {
            format!(
                "request: {}\n  rust: {}\n  lean: {}",
                abbreviate(request),
                abbreviate(actual),
                abbreviate(spec)
            )
        })
        .collect();
    if let Ok(dir) = std::env::var("TEPRA_DIFF_DUMP") {
        let file = std::path::Path::new(&dir).join(format!("{}.txt", name.replace('/', "_")));
        let all: Vec<String> = cases
            .iter()
            .zip(&expected)
            .filter(|((_, actual), spec)| actual != *spec)
            .map(|((request, actual), spec)| format!("{request}\t{actual}\t{spec}"))
            .collect();
        std::fs::write(file, all.join("\n")).unwrap();
    }
    assert!(
        mismatches.is_empty(),
        "{name}: {} of {} cases differ from the Lean specification\n{}",
        mismatches.len(),
        cases.len(),
        mismatches
            .iter()
            .take(20)
            .cloned()
            .collect::<Vec<_>>()
            .join("\n")
    );
    eprintln!(
        "{name}: {} cases agree with the Lean specification",
        cases.len()
    );
}

fn abbreviate(s: &str) -> String {
    if s.len() <= 400 {
        s.to_string()
    } else {
        format!("{}…({} chars)", &s[..400], s.len())
    }
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    if bytes.is_empty() {
        return "-".into();
    }
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub(crate) fn list<T: ToString>(items: impl IntoIterator<Item = T>) -> String {
    let joined = items
        .into_iter()
        .map(|i| i.to_string())
        .collect::<Vec<_>>()
        .join(",");
    if joined.is_empty() {
        "-".into()
    } else {
        joined
    }
}

/// Small deterministic PRNG so the differential inputs are reproducible without extra crates.
pub(crate) struct Rng(u64);
impl Rng {
    pub(crate) fn new(seed: u64) -> Self {
        Self(seed.max(1))
    }
    pub(crate) fn next(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        x
    }
    /// Uniform value in `0..n`.
    pub(crate) fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }
    pub(crate) fn byte(&mut self) -> u8 {
        self.next() as u8
    }
    pub(crate) fn chance(&mut self, percent: u64) -> bool {
        self.below(100) < percent
    }
}
