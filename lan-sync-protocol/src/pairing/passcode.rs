//! Six-digit passcode generation.

use crate::constants::PASSCODE_DIGITS;
use rand::Rng;

/// Generate a uniform 6-digit ASCII passcode (`000000`..=`999999`).
pub fn generate_passcode() -> String {
    let n: u32 = rand::thread_rng().gen_range(0..1_000_000);
    format!("{n:0width$}", width = PASSCODE_DIGITS)
}

/// Validate passcode format.
pub fn validate_passcode(code: &str) -> bool {
    code.len() == PASSCODE_DIGITS && code.bytes().all(|b| b.is_ascii_digit())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn passcode_format() {
        for _ in 0..20 {
            let c = generate_passcode();
            assert!(validate_passcode(&c));
        }
    }
}
