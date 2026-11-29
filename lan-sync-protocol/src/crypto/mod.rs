//! Cryptographic primitives for the LAN Sync Protocol.

pub mod chunk;
pub mod envelope;
pub mod identity;
pub mod pairing_keys;
pub mod replay;
pub mod session_keys;
pub mod spake2;

pub use chunk::{decrypt_chunk, derive_transfer_key, encrypt_chunk, ChunkAad};
pub use envelope::{build_aad, decrypt_envelope, encrypt_envelope, nonce_from_seq, Envelope};
pub use identity::{DeviceIdentity, ServerIdentity, VerifyingKeyBytes};
pub use pairing_keys::{
    compute_pair_macs, derive_pairing_confirm_keys, pair_transcript, PairConfirmKeys,
};
pub use replay::ReplayWindow;
pub use session_keys::{
    auth_transcript, compute_session_macs, derive_session_keys, SessionKeys, SessionMacs,
};
pub use spake2::{ClientSpake2, ServerSpake2, Spake2SharedKey};
