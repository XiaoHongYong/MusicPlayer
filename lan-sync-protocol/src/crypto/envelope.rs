//! AES-256-GCM application-layer Envelope (§5.3).

use crate::constants::{KEY_LEN, MAX_ENVELOPE_PLAINTEXT, NONCE_LEN, TAG_LEN};
use crate::error::{Error, ErrorCode, Result};
use crate::ids::SessionId;
use crate::util::{b64url_decode, b64url_encode};
use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Key, Nonce};
use serde::{Deserialize, Serialize};
use zeroize::Zeroize;

/// Wire Envelope JSON body.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Envelope {
    /// Crypto protocol version (always 1).
    pub v: u16,
    /// Session id.
    pub sid: SessionId,
    /// Directional sequence number (starts at 1).
    pub seq: u64,
    /// Nonce as base64url (`0x00000000 || uint64be(seq)`).
    pub nonce: String,
    /// Ciphertext || tag as base64url.
    pub ct: String,
}

/// Construct the deterministic nonce from a sequence number.
pub fn nonce_from_seq(seq: u64) -> [u8; NONCE_LEN] {
    let mut nonce = [0u8; NONCE_LEN];
    nonce[4..12].copy_from_slice(&seq.to_be_bytes());
    nonce
}

/// Build AAD bytes for an envelope.
///
/// Format:
/// ```text
/// LAN-SYNC-AAD/1\n
/// {v}\n
/// {sid}\n
/// {seq}\n
/// {METHOD}\n
/// {path}
/// ```
pub fn build_aad(v: u16, sid: &SessionId, seq: u64, method: &str, path: &str) -> Vec<u8> {
    format!(
        "{}\n{}\n{}\n{}\n{}\n{}",
        crate::constants::AAD_DOMAIN,
        v,
        sid.as_str(),
        seq,
        method.to_ascii_uppercase(),
        path
    )
    .into_bytes()
}

/// Encrypt plaintext into an Envelope.
pub fn encrypt_envelope(
    key: &[u8; KEY_LEN],
    sid: &SessionId,
    seq: u64,
    method: &str,
    path: &str,
    plaintext: &[u8],
) -> Result<Envelope> {
    if plaintext.len() > MAX_ENVELOPE_PLAINTEXT {
        return Err(Error::protocol(
            ErrorCode::PayloadTooLarge,
            "envelope plaintext exceeds 4 MiB",
        ));
    }
    if seq == 0 {
        return Err(Error::InvalidState("seq must start at 1".into()));
    }

    let v = 1u16;
    let nonce = nonce_from_seq(seq);
    let aad = build_aad(v, sid, seq, method, path);
    let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(key));
    let ct = cipher
        .encrypt(
            Nonce::from_slice(&nonce),
            Payload {
                msg: plaintext,
                aad: &aad,
            },
        )
        .map_err(|_| Error::Crypto("envelope encrypt failed".into()))?;

    Ok(Envelope {
        v,
        sid: sid.clone(),
        seq,
        nonce: b64url_encode(&nonce),
        ct: b64url_encode(&ct),
    })
}

/// Decrypt an Envelope, validating nonce construction and AAD.
pub fn decrypt_envelope(
    key: &[u8; KEY_LEN],
    method: &str,
    path: &str,
    envelope: &Envelope,
) -> Result<Vec<u8>> {
    if envelope.v != 1 {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "unsupported envelope version",
        ));
    }
    if envelope.seq == 0 {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "seq must be >= 1",
        ));
    }

    let nonce_bytes = b64url_decode(&envelope.nonce)?;
    if nonce_bytes.len() != NONCE_LEN {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "nonce must be 12 bytes",
        ));
    }
    let expected = nonce_from_seq(envelope.seq);
    if nonce_bytes.as_slice() != expected.as_slice() {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "nonce does not match seq",
        ));
    }

    let ct = b64url_decode(&envelope.ct)?;
    if ct.len() < TAG_LEN {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "ciphertext too short",
        ));
    }
    if ct.len() - TAG_LEN > MAX_ENVELOPE_PLAINTEXT {
        return Err(Error::protocol(
            ErrorCode::PayloadTooLarge,
            "envelope ciphertext exceeds limit",
        ));
    }

    let aad = build_aad(envelope.v, &envelope.sid, envelope.seq, method, path);
    let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(key));
    cipher
        .decrypt(
            Nonce::from_slice(&expected),
            Payload {
                msg: &ct,
                aad: &aad,
            },
        )
        .map_err(|_| {
            Error::protocol(
                ErrorCode::BadRequest,
                "envelope authentication failed",
            )
        })
}

/// Zeroizing helper for session keys used with envelopes.
#[derive(Clone, Zeroize, zeroize::ZeroizeOnDrop)]
pub struct DirectionKey(pub [u8; KEY_LEN]);

impl DirectionKey {
    /// Wrap raw key bytes.
    pub fn new(bytes: [u8; KEY_LEN]) -> Self {
        Self(bytes)
    }

    /// Borrow key bytes.
    pub fn as_bytes(&self) -> &[u8; KEY_LEN] {
        &self.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::SessionId;

    #[test]
    fn roundtrip_and_aad_binding() {
        let key = [7u8; 32];
        let sid = SessionId::generate();
        let plain = br#"{"after_sequence":1200,"limit":500}"#;
        let env = encrypt_envelope(&key, &sid, 1002, "POST", "/api/v1/sync/pull", plain).unwrap();
        let out = decrypt_envelope(&key, "POST", "/api/v1/sync/pull", &env).unwrap();
        assert_eq!(out, plain);

        let bad = decrypt_envelope(&key, "GET", "/api/v1/sync/pull", &env);
        assert!(bad.is_err());
    }

    #[test]
    fn rejects_tampered_nonce() {
        let key = [9u8; 32];
        let sid = SessionId::generate();
        let mut env = encrypt_envelope(&key, &sid, 1, "POST", "/api/v1/device/heartbeat", b"{}")
            .unwrap();
        env.nonce = b64url_encode(&[1u8; 12]);
        assert!(decrypt_envelope(&key, "POST", "/api/v1/device/heartbeat", &env).is_err());
    }
}
