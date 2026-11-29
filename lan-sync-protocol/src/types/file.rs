//! File transfer types.

use crate::ids::TransferId;
use serde::{Deserialize, Serialize};

/// File transfer direction.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransferDirection {
    /// Client uploads to server.
    Upload,
    /// Client downloads from server.
    Download,
}

/// File metadata from `FileProvider::stat`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FileStat {
    /// Application-level file id (not a filesystem path).
    pub file_id: String,
    /// Total size in bytes.
    pub size: u64,
    /// Whole-file SHA-256 hex.
    pub sha256: String,
    /// Chunk size in bytes.
    pub chunk_size: u64,
    /// Total number of chunks.
    pub total_chunks: u32,
}

/// Transfer record persisted by the server / client.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransferRecord {
    /// Transfer id.
    pub transfer_id: TransferId,
    /// Application file id.
    pub file_id: String,
    /// Direction.
    pub direction: TransferDirection,
    /// Total size.
    pub size: u64,
    /// Expected whole-file SHA-256 hex.
    pub sha256: String,
    /// Chunk size.
    pub chunk_size: u64,
    /// Total chunks.
    pub total_chunks: u32,
    /// Indices already received (upload) or acknowledged.
    pub received_chunks: Vec<u32>,
    /// Expiration time (ms).
    pub expires_at: i64,
    /// Current state.
    pub state: TransferState,
}

/// Transfer lifecycle state.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransferState {
    /// Upload in progress.
    Uploading,
    /// Download in progress.
    Downloading,
    /// Successfully completed.
    Complete,
    /// Cancelled by either side.
    Cancelled,
    /// Expired.
    Expired,
}
