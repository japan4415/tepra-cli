//! Differential tests against the Lean specification (`spec/`, `docs/lean-verification.md`).
use super::*;
use crate::oracle_client::{Rng, assert_agrees};

/// Mirror the CLI: millimetres arrive as decimal text and are parsed as `f64`.
fn describe(content: &str, padding: &str) -> String {
    let options = RenderOptions {
        content_length_mm: content.parse().unwrap(),
        padding_right_mm: padding.parse().unwrap(),
        fit: Fit::Contain,
        dither: Dither::Threshold,
        threshold: 128,
    };
    match widths(&options) {
        Ok((content_width, output_width)) => format!("ok {content_width} {output_width}"),
        Err(e) => format!("err {}", e.exit_code),
    }
}

fn decimal(rng: &mut Rng, max_integer: u64) -> String {
    let integer = rng.below(max_integer + 1);
    match rng.below(5) {
        0 => integer.to_string(),
        digits => format!(
            "{integer}.{:0width$}",
            rng.below(10u64.pow(digits as u32)),
            width = digits as usize
        ),
    }
}

#[test]
#[ignore]
fn differential_widths() {
    let mut pairs: Vec<(String, String)> = Vec::new();
    let edges = [
        "0",
        "0.01",
        "0.03",
        "0.0352",
        "0.3175",
        "0.635",
        "1.5875",
        "0.0353",
        "0.04",
        "0.07",
        "1",
        "10",
        "50",
        "100",
        "999",
        "999.9",
        "999.99",
        "1000",
        "1000.0001",
        "1001",
        "-0",
        "-1",
        "-0.01",
    ];
    for content in edges {
        for padding in edges {
            pairs.push((content.into(), padding.into()));
        }
    }
    // Sums at the 1000 mm limit, where binary floating point may round either way.
    for hundredths in 1..=10_000u32 {
        let padding = format!("{}.{:02}", hundredths / 100, hundredths % 100);
        let content_hundredths = 100_000 - hundredths;
        let content = format!(
            "{}.{:02}",
            content_hundredths / 100,
            content_hundredths % 100
        );
        pairs.push((content, padding));
    }
    for tenths in 1..=10_000u32 {
        let padding = format!("{}.{}", tenths / 10, tenths % 10);
        let content_tenths = 10_000 - tenths;
        let content = format!("{}.{}", content_tenths / 10, content_tenths % 10);
        pairs.push((content, padding));
    }
    // Exact half-dot ties: odd multiples of 0.3175 mm (1/80 inch) are 4.5, 13.5, ... dots.
    // Binary floating point may land on either side of the tie.
    for k in (1..=3149u32).step_by(2) {
        let tie = format!("{}.{:04}", k * 3175 / 10_000, k * 3175 % 10_000);
        pairs.push((tie.clone(), "0".into()));
        pairs.push(("10".into(), tie.clone()));
        pairs.push(("1".into(), tie));
    }
    let mut rng = Rng::new(12);
    for _ in 0..20_000 {
        let content = decimal(&mut rng, 1000);
        let padding = if rng.chance(30) {
            "0".into()
        } else {
            decimal(&mut rng, 30)
        };
        pairs.push((content, padding));
    }
    let cases = pairs
        .into_iter()
        .map(|(content, padding)| {
            let actual = describe(&content, &padding);
            (format!("widths {content} {padding}"), actual)
        })
        .collect();
    assert_agrees("widths", cases);
}
