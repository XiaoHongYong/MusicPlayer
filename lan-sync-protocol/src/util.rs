//! Shared encoding and time helpers.

use crate::error::{Error, Result};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use rand::RngCore;
use sha2::{Digest, Sha256};
use std::time::{SystemTime, UNIX_EPOCH};

/// Current Unix time in milliseconds.
pub fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Length-prefixed encoding: 2-byte big-endian length + bytes.
pub fn lp(data: &[u8]) -> Vec<u8> {
    let len = u16::try_from(data.len()).expect("lp length exceeds u16");
    let mut out = Vec::with_capacity(2 + data.len());
    out.extend_from_slice(&len.to_be_bytes());
    out.extend_from_slice(data);
    out
}

/// Encode bytes as lowercase hex.
pub fn hex_encode(bytes: &[u8]) -> String {
    hex::encode(bytes)
}

/// Decode lowercase or uppercase hex.
pub fn hex_decode(s: &str) -> Result<Vec<u8>> {
    hex::decode(s).map_err(|e| Error::Encoding(format!("hex decode: {e}")))
}

/// Generate `byte_len` random bytes and return lowercase hex (2 * byte_len chars).
pub fn random_hex(byte_len: usize) -> String {
    let mut buf = vec![0u8; byte_len];
    rand::thread_rng().fill_bytes(&mut buf);
    hex_encode(&buf)
}

/// Fill a buffer with OS CSPRNG bytes.
pub fn fill_random(buf: &mut [u8]) {
    rand::thread_rng().fill_bytes(buf);
}

/// Generate a random byte array.
pub fn random_bytes<const N: usize>() -> [u8; N] {
    let mut buf = [0u8; N];
    fill_random(&mut buf);
    buf
}

/// Base64url (no padding) encode.
pub fn b64url_encode(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

/// Base64url (no padding) decode.
pub fn b64url_decode(s: &str) -> Result<Vec<u8>> {
    URL_SAFE_NO_PAD
        .decode(s)
        .map_err(|e| Error::Encoding(format!("base64url decode: {e}")))
}

/// SHA-256 digest.
pub fn sha256(data: &[u8]) -> [u8; 32] {
    let d = Sha256::digest(data);
    let mut out = [0u8; 32];
    out.copy_from_slice(&d);
    out
}

/// SHA-256 hex fingerprint (64 hex chars).
pub fn sha256_hex(data: &[u8]) -> String {
    hex_encode(&sha256(data))
}

/// Constant-time equality for equal-length slices.
pub fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    use subtle::ConstantTimeEq;
    if a.len() != b.len() {
        return false;
    }
    bool::from(a.ct_eq(b))
}

/// Validate a human-readable name length.
pub fn validate_name(name: &str, field: &str, max: usize) -> Result<()> {
    let len = name.len();
    if len == 0 || len > max {
        return Err(Error::protocol(
            crate::error::ErrorCode::BadRequest,
            format!("{field} length must be 1..={max}"),
        ));
    }
    Ok(())
}

/// Validate collection name charset and length.
pub fn validate_collection_name(name: &str) -> Result<()> {
    use crate::constants::MAX_COLLECTION_LEN;
    validate_name(name, "collection", MAX_COLLECTION_LEN)?;
    if !name
        .bytes()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'_' | b'.' | b'-'))
    {
        return Err(Error::protocol(
            crate::error::ErrorCode::BadRequest,
            "collection name has invalid characters",
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lp_encoding() {
        assert_eq!(lp(b"ab"), vec![0, 2, b'a', b'b']);
    }

    #[test]
    fn b64url_roundtrip() {
        let data = b"hello world!";
        let enc = b64url_encode(data);
        assert!(!enc.contains('='));
        assert_eq!(b64url_decode(&enc).unwrap(), data);
    }
}
