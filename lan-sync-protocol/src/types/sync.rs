//! Sync status, snapshot, and apply-result types.

use crate::ids::{OperationId, SnapshotId};
use crate::types::change::{Change, Entity};
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// Collection declaration from `ContentProvider`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CollectionSpec {
    /// Collection name.
    pub name: String,
    /// Schema version understood by the local business layer.
    pub schema_version: u32,
}

/// Collection status entry in sync/status response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CollectionStatus {
    /// Collection name.
    pub name: String,
    /// Schema version from server ContentProvider.
    pub schema_version: u32,
    /// Latest server sequence touching this collection (informational).
    pub latest_sequence: u64,
}

/// Context passed to ContentReceiver.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ApplyContext {
    /// How the content arrived.
    pub source: ApplySource,
    /// Snapshot sequence when source is snapshot.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub snapshot_sequence: Option<u64>,
}

/// Content delivery source.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ApplySource {
    /// Client push to server.
    Push,
    /// Client pull from server.
    Pull,
    /// Snapshot page.
    Snapshot,
}

/// Result of applying a snapshot page.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum SnapshotApplyResult {
    /// Snapshot page applied.
    Applied,
    /// Business rejected the page.
    Rejected {
        /// Opaque business code.
        code: String,
        /// Human-readable message.
        message: String,
    },
    /// Business requires conflict resolution before continuing.
    Conflict {
        /// Opaque business code.
        code: String,
        /// Human-readable message.
        message: String,
    },
}

/// Per-change apply result from ContentReceiver.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum ChangeResult {
    /// Change applied as-is.
    Applied {
        /// Operation id.
        operation_id: OperationId,
    },
    /// Business produced a merged payload.
    Merged {
        /// Operation id of the input change.
        operation_id: OperationId,
        /// New payload to record.
        payload: Value,
    },
    /// Business rejected the change.
    Rejected {
        /// Operation id.
        operation_id: OperationId,
        /// Opaque business code.
        code: String,
        /// Human-readable message.
        message: String,
    },
    /// Business reported a conflict.
    Conflict {
        /// Operation id.
        operation_id: OperationId,
        /// Opaque business code.
        code: String,
        /// Human-readable message.
        message: String,
        /// Current business value for the client.
        current: Value,
    },
}

/// Batch result from `applyChanges`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChangeApplyResult {
    /// Results in the same order as the input changes.
    pub results: Vec<ChangeResult>,
}

/// One page of snapshot entities.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SnapshotPage {
    /// Entities in this page.
    pub items: Vec<Entity>,
    /// Opaque cursor for the next page, if any.
    pub next_cursor: Option<String>,
    /// Whether the snapshot is complete.
    pub done: bool,
}

/// Outbox record status on the client.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum OutboxStatus {
    /// Waiting to upload.
    Pending,
    /// Accepted by server.
    Synced,
    /// Rejected by server/business.
    Rejected,
    /// Conflict reported by server/business.
    Conflict,
}

/// Client outbox entry.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OutboxEntry {
    /// Local change payload.
    pub change: crate::types::change::LocalChange,
    /// Outbox status.
    pub status: OutboxStatus,
}

/// Snapshot session metadata retained by the server.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SnapshotMeta {
    /// Snapshot id.
    pub snapshot_id: SnapshotId,
    /// Server sequence captured at creation.
    pub snapshot_sequence: u64,
    /// Collections included.
    pub collections: Vec<String>,
    /// Expiration time (ms).
    pub expires_at: i64,
    /// Creation time (ms).
    pub created_at: i64,
}

/// Pull response body (plaintext before envelope).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PullResponse {
    /// Changes after the requested sequence.
    pub changes: Vec<Change>,
    /// Highest sequence included in this page.
    pub next_sequence: u64,
    /// Whether more changes remain.
    pub has_more: bool,
}
