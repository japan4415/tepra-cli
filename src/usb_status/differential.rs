//! Differential tests against the Lean specification (`spec/`, `docs/lean-verification.md`).
use super::*;
use crate::oracle_client::{Rng, assert_agrees, hex, list};

const FIELDS: [&str; 16] = [
    "ST", "ER", "ER2", "EI2", "EJ2", "TW", "TR", "TS", "T8S", "T8O", "T8T", "PP", "RB", "WA",
    "VER", "RES",
];

fn describe(data: &[u8]) -> String {
    match decode_status(data) {
        Err(e) => format!("err {}", e.exit_code),
        Ok(status) => {
            let summary = &status["summary"];
            let fields = list(
                FIELDS
                    .iter()
                    .map(|key| format!("{key}={}", status["raw_fields"][key])),
            );
            format!(
                "ok {} {} {} {} {} {} {fields}",
                summary["activity"].as_str().unwrap(),
                summary["error"].as_str().unwrap(),
                summary["error_code"],
                summary["cartridge_profile"].as_str().unwrap(),
                u8::from(
                    summary["experimental_usb_preflight_matches"]
                        .as_bool()
                        .unwrap()
                ),
                status["tape_width_mm"],
            )
        }
    }
}

#[test]
#[ignore]
fn differential_status() {
    let observed: [u8; 22] = [
        22, 0, 0, 0, 0, 0, 5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0,
    ];
    let mut inputs = Vec::new();
    for offset in 0..22 {
        for value in 0..=255 {
            let mut data = observed.to_vec();
            data[offset] = value;
            inputs.push(data);
        }
    }
    for len in 0..=30 {
        let mut data = vec![0; len];
        if let Some(first) = data.first_mut() {
            *first = 22;
        }
        inputs.push(data);
    }
    let mut rng = Rng::new(11);
    for _ in 0..5000 {
        let mut data: Vec<u8> = (0..22).map(|_| rng.byte()).collect();
        data[0] = 22;
        inputs.push(data);
    }
    let cases = inputs
        .into_iter()
        .map(|data| (format!("status {}", hex(&data)), describe(&data)))
        .collect();
    assert_agrees("status", cases);
}
