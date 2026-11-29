//! File chunk AEAD (§6.6).

use crate::constants::{KEY_LEN, NONCE_LEN, TAG_LEN};
use crate::error::{Error, ErrorCode, Result};
use crate::ids::TransferId;
use crate::types::file::TransferDirection;
use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Key, Nonce};
use hkdf::Hkdf;
use sha2::Sha256;
use zeroize::{Zeroize, ZeroizeOnDrop};

/// Parameters bound into chunk AAD.
#[derive(Debug, Clone)]
pub struct ChunkAad<'a> {
    /// Transfer id.
    pub transfer_id: &'a TransferId,
    /// Zero-based chunk index.
    pub chunk_index: u32,
    /// Total chunks.
    pub total_chunks: u32,
    /// Whole file size.
    pub file_size: u64,
    /// Whole-file SHA-256 hex.
    pub file_sha256: &'a str,
    /// Transfer direction.
    pub direction: TransferDirection,
}

impl ChunkAad<'_> {
    /// Serialize AAD bytes.
    pub fn to_bytes(&self) -> Vec<u8> {
        let direction = match self.direction {
            TransferDirection::Upload => "upload",
            TransferDirection::Download => "download",
        };
        format!(
            "{}\n{}\n{}\n{}\n{}\n{}\n{}",
            crate::constants::CHUNK_AAD_DOMAIN,
            self.transfer_id.as_str(),
            self.chunk_index,
            self.total_chunks,
            self.file_size,
            self.file_sha256,
            direction
        )
        .into_bytes()
    }
}

/// Transfer key derived from a directional session key.
#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct TransferKey(pub [u8; KEY_LEN]);

/// Derive the per-transfer key.
pub fn derive_transfer_key(
    session_key_for_direction: &[u8; KEY_LEN],
    transfer_id: &TransferId,
) -> Result<TransferKey> {
    let salt = transfer_id.as_str().as_bytes();
    let hk = Hkdf::<Sha256>::new(Some(salt), session_key_for_direction);
    let mut out = [0u8; KEY_LEN];
    hk.expand(crate::constants::hkdf_info::FILE, &mut out)
        .map_err(|_| Error::Crypto("transfer key hkdf failed".into()))?;
    Ok(TransferKey(out))
}

fn chunk_nonce(chunk_index: u32) -> [u8; NONCE_LEN] {
    let mut nonce = [0u8; NONCE_LEN];
    nonce[4..12].copy_from_slice(&(chunk_index as u64).to_be_bytes());
    nonce
}

/// Encrypt a plaintext chunk; returns `ciphertext || tag`.
pub fn encrypt_chunk(key: &TransferKey, aad: &ChunkAad<'_>, plaintext: &[u8]) -> Result<Vec<u8>> {
    let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(&key.0));
    let nonce = chunk_nonce(aad.chunk_index);
    let aad_bytes = aad.to_bytes();
    cipher
        .encrypt(
            Nonce::from_slice(&nonce),
            Payload {
                msg: plaintext,
                aad: &aad_bytes,
            },
        )
        .map_err(|_| Error::Crypto("chunk encrypt failed".into()))
}

/// Decrypt a chunk body (`ciphertext || tag`).
pub fn decrypt_chunk(key: &TransferKey, aad: &ChunkAad<'_>, body: &[u8]) -> Result<Vec<u8>> {
    if body.len() < TAG_LEN {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "chunk body too short",
        ));
    }
    let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(&key.0));
    let nonce = chunk_nonce(aad.chunk_index);
    let aad_bytes = aad.to_bytes();
    cipher
        .decrypt(
            Nonce::from_slice(&nonce),
            Payload {
                msg: body,
                aad: &aad_bytes,
            },
        )
        .map_err(|_| {
            Error::protocol(
                ErrorCode::BadRequest,
                "chunk authentication failed",
            )
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chunk_roundtrip() {
        let tid = TransferId::generate();
        let session = [3u8; 32];
        let key = derive_transfer_key(&session, &tid).unwrap();
        let aad = ChunkAad {
            transfer_id: &tid,
            chunk_index: 2,
            total_chunks: 10,
            file_size: 10 * 1024 * 1024,
            file_sha256: "e3b0c44298fc1c149afbf4c8996fb924",
            direction: TransferDirection::Upload,
        };
        let plain = vec![0xABu8; 1024];
        let ct = encrypt_chunk(&key, &aad, &plain).unwrap();
        let out = decrypt_chunk(&key, &aad, &ct).unwrap();
        assert_eq!(out, plain);

        let mut bad_aad = aad.clone();
        bad_aad.chunk_index = 3;
        assert!(decrypt_chunk(&key, &bad_aad, &ct).is_err());
    }
}
