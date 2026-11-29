//! LAN Sync Protocol core library.
//!
//! Provides discovery helpers, SPAKE2 pairing, session authentication,
//! AES-256-GCM envelopes, sync engine logic, and file chunk crypto.
//! Applications implement the four node interfaces and storage traits.

#![cfg_attr(docsrs, feature(doc_cfg))]
#![deny(missing_docs)]
#![forbid(unsafe_code)]

pub mod api;
pub mod auth;
pub mod constants;
pub mod crypto;
pub mod discovery;
pub mod error;
pub mod file_transfer;
pub mod ids;
pub mod node;
pub mod pairing;
pub mod store;
pub mod sync;
pub mod types;
pub mod util;

pub use error::{Error, ErrorCode, Result};
pub use ids::{
    DeviceId, KeyId, OperationId, PairingId, ServerId, SessionId, SnapshotId, TransferId,
};
