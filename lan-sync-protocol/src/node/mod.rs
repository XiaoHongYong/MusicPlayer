//! Business node interfaces (§1.6).

use crate::error::Result;
use crate::types::change::{Change, Entity, LocalChange};
use crate::types::file::FileStat;
use crate::types::sync::{
    ApplyContext, ChangeApplyResult, CollectionSpec, SnapshotApplyResult, SnapshotPage,
};
use async_trait::async_trait;

/// Opaque local database transaction handle provided by the application.
///
/// The sync engine never interprets this value; it only threads it through
/// so business data and sync state can commit atomically.
pub trait Tx: Send {}

/// Blanket impl so application-specific wrappers can be used easily.
impl<T: Send> Tx for T {}

/// Business content provider.
#[async_trait]
pub trait ContentProvider: Send + Sync {
    /// Associated transaction type.
    type Tx: Tx;

    /// Declare supported collections.
    async fn collections(&self) -> Result<Vec<CollectionSpec>>;

    /// Read a snapshot page under `tx` isolation.
    async fn read_snapshot(
        &self,
        tx: &mut Self::Tx,
        collection: &str,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<SnapshotPage>;
}

/// Business content receiver.
#[async_trait]
pub trait ContentReceiver: Send + Sync {
    /// Associated transaction type.
    type Tx: Tx;

    /// Apply a snapshot page.
    async fn apply_snapshot(
        &self,
        tx: &mut Self::Tx,
        items: &[Entity],
        context: &ApplyContext,
    ) -> Result<SnapshotApplyResult>;

    /// Apply a batch of changes; results must match input order.
    async fn apply_changes(
        &self,
        tx: &mut Self::Tx,
        changes: &[Change],
        context: &ApplyContext,
    ) -> Result<ChangeApplyResult>;
}

/// File content provider.
#[async_trait]
pub trait FileProvider: Send + Sync {
    /// Stat a file by application id.
    async fn stat(&self, file_id: &str) -> Result<FileStat>;

    /// Read one plaintext chunk.
    async fn read_chunk(&self, file_id: &str, chunk_index: u32) -> Result<Vec<u8>>;
}

/// File content receiver.
#[async_trait]
pub trait FileReceiver: Send + Sync {
    /// Begin receiving a file.
    async fn begin(&self, meta: &FileStat) -> Result<()>;

    /// Write one plaintext chunk.
    async fn write_chunk(&self, file_id: &str, chunk_index: u32, data: &[u8]) -> Result<()>;

    /// Complete and verify whole-file SHA-256 hex.
    async fn complete(&self, file_id: &str, sha256: &str) -> Result<()>;

    /// Abort an in-progress receive.
    async fn abort(&self, file_id: &str) -> Result<()>;
}

/// Local write entrypoint exposed by the sync engine to business code.
#[async_trait]
pub trait SyncEngineSubmit: Send + Sync {
    /// Associated transaction type.
    type Tx: Tx;

    /// Submit a local change inside the same transaction as the business write.
    async fn submit_local_change(&self, tx: &mut Self::Tx, change: LocalChange) -> Result<()>;
}
