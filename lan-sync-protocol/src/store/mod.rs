//! Persistence abstractions for sync state.

use crate::error::Result;
use crate::ids::{DeviceId, OperationId, OriginId, SnapshotId, TransferId};
use crate::types::change::Change;
use crate::types::device::{DeviceRecord, PairingRecord};
use crate::types::file::TransferRecord;
use crate::types::sync::{OutboxEntry, SnapshotMeta};
use crate::types::change::Entity;
use async_trait::async_trait;

/// Device registry store (server).
#[async_trait]
pub trait DeviceStore: Send + Sync {
    /// Upsert a device record.
    async fn put_device(&self, record: &DeviceRecord) -> Result<()>;
    /// Fetch by id.
    async fn get_device(&self, device_id: &DeviceId) -> Result<Option<DeviceRecord>>;
    /// List all devices.
    async fn list_devices(&self) -> Result<Vec<DeviceRecord>>;
    /// Count active devices.
    async fn active_count(&self) -> Result<usize>;
}

/// Client pairing credential store.
#[async_trait]
pub trait PairingStore: Send + Sync {
    /// Save the single pairing record (replaces any previous).
    async fn save_pairing(&self, record: &PairingRecord) -> Result<()>;
    /// Load pairing record if any.
    async fn load_pairing(&self) -> Result<Option<PairingRecord>>;
    /// Clear pairing record.
    async fn clear_pairing(&self) -> Result<()>;
}

/// Server change log.
#[async_trait]
pub trait ChangeLogStore: Send + Sync {
    /// Next sequence number to allocate (current max + 1, or 1 if empty).
    async fn next_sequence(&self) -> Result<u64>;
    /// Latest sequence (0 if empty).
    async fn latest_sequence(&self) -> Result<u64>;
    /// Oldest retained sequence (0 if empty).
    async fn oldest_sequence(&self) -> Result<u64>;
    /// Append a sequenced change.
    async fn append(&self, change: &Change) -> Result<()>;
    /// Read changes with `server_sequence > after`, optional collection filter.
    async fn read_after(
        &self,
        after: u64,
        limit: usize,
        collections: Option<&[String]>,
    ) -> Result<Vec<Change>>;
    /// Lookup idempotency: origin + operation_id.
    async fn find_idempotent(
        &self,
        origin_id: &OriginId,
        operation_id: &OperationId,
    ) -> Result<Option<Change>>;
    /// Persist idempotent result mapping.
    async fn put_idempotent(
        &self,
        origin_id: &OriginId,
        operation_id: &OperationId,
        change: &Change,
    ) -> Result<()>;
}

/// Per-device sync ack / cursor on server.
#[async_trait]
pub trait DeviceSyncStore: Send + Sync {
    /// Last acked sequence for a device.
    async fn last_acked(&self, device_id: &DeviceId) -> Result<u64>;
    /// Update last acked sequence.
    async fn set_last_acked(&self, device_id: &DeviceId, sequence: u64) -> Result<()>;
    /// Clear device sync state (reset).
    async fn clear(&self, device_id: &DeviceId) -> Result<()>;
}

/// Snapshot persistence.
#[async_trait]
pub trait SnapshotStore: Send + Sync {
    /// Save snapshot metadata.
    async fn put_meta(&self, meta: &SnapshotMeta) -> Result<()>;
    /// Load snapshot metadata.
    async fn get_meta(&self, snapshot_id: &SnapshotId) -> Result<Option<SnapshotMeta>>;
    /// Replace snapshot entities for a snapshot id.
    async fn put_entities(&self, snapshot_id: &SnapshotId, entities: &[Entity]) -> Result<()>;
    /// Read a page of entities ordered by (collection, entity_id).
    async fn read_page(
        &self,
        snapshot_id: &SnapshotId,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<(Vec<Entity>, Option<String>, bool)>;
    /// Delete a snapshot.
    async fn delete(&self, snapshot_id: &SnapshotId) -> Result<()>;
    /// List snapshot metas oldest-first.
    async fn list_metas(&self) -> Result<Vec<SnapshotMeta>>;
}

/// Client outbox store.
#[async_trait]
pub trait OutboxStore: Send + Sync {
    /// Insert or replace an outbox entry.
    async fn put(&self, entry: &OutboxEntry) -> Result<()>;
    /// List pending entries in insertion order.
    async fn list_pending(&self, limit: usize) -> Result<Vec<OutboxEntry>>;
    /// Update status by operation id.
    async fn update_status(
        &self,
        operation_id: &OperationId,
        status: crate::types::sync::OutboxStatus,
    ) -> Result<()>;
}

/// Client sync cursor store.
#[async_trait]
pub trait CursorStore: Send + Sync {
    /// Load last applied sequence (default 0).
    async fn last_applied(&self) -> Result<u64>;
    /// Save last applied sequence.
    async fn set_last_applied(&self, sequence: u64) -> Result<()>;
}

/// File transfer record store.
#[async_trait]
pub trait TransferStore: Send + Sync {
    /// Save transfer record.
    async fn put(&self, record: &TransferRecord) -> Result<()>;
    /// Load by transfer id.
    async fn get(&self, transfer_id: &TransferId) -> Result<Option<TransferRecord>>;
    /// Find resume candidate by file_id + sha256.
    async fn find_by_file(
        &self,
        file_id: &str,
        sha256: &str,
    ) -> Result<Option<TransferRecord>>;
    /// Mark a chunk received.
    async fn mark_chunk(&self, transfer_id: &TransferId, chunk_index: u32) -> Result<()>;
}

/// In-memory stores for tests and simple embeddings.
pub mod memory;
