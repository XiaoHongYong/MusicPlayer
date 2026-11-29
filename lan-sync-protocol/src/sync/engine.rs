//! Server and client sync engines.

use crate::constants::{MAX_SYNC_BATCH, PROTOCOL_VERSION};
use crate::error::{Error, ErrorCode, Result};
use crate::ids::{DeviceId, OperationId, OriginId, ServerId, SnapshotId};
use crate::node::{ContentProvider, ContentReceiver, SyncEngineSubmit, Tx};
use crate::store::{
    ChangeLogStore, CursorStore, DeviceSyncStore, OutboxStore, SnapshotStore,
};
use crate::sync::push::{PushAccepted, PushConflict, PushOutcome, PushRejected};
use crate::sync::snapshot::SnapshotManager;
use crate::types::change::{Change, ChangeOp, LocalChange, PushChange};
use crate::types::sync::{
    ApplyContext, ApplySource, ChangeResult, CollectionSpec, CollectionStatus, OutboxEntry,
    OutboxStatus, SnapshotApplyResult,
};
use crate::util::now_ms;
use serde::{Deserialize, Serialize};
use std::sync::Arc;

/// Sync status response payload.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncStatus {
    /// Server id.
    pub server_id: ServerId,
    /// Protocol version.
    pub protocol_version: u16,
    /// Latest change sequence.
    pub latest_sequence: u64,
    /// Oldest retained sequence.
    pub oldest_available_sequence: u64,
    /// Whether the client must snapshot.
    pub reset_required: bool,
    /// Collection declarations.
    pub collections: Vec<CollectionStatus>,
    /// Device ack info.
    pub device: DeviceAckStatus,
}

/// Device ack subsection.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceAckStatus {
    /// Last sequence acked by this device.
    pub last_acked_sequence: u64,
}

/// Server-side sync engine.
pub struct ServerSyncEngine<C, S, D, P>
where
    C: ChangeLogStore,
    S: SnapshotStore,
    D: DeviceSyncStore,
    P: ContentProvider,
{
    server_id: ServerId,
    change_log: Arc<C>,
    snapshots: SnapshotManager<S>,
    device_sync: Arc<D>,
    provider: Arc<P>,
}

impl<C, S, D, P> ServerSyncEngine<C, S, D, P>
where
    C: ChangeLogStore,
    S: SnapshotStore,
    D: DeviceSyncStore,
    P: ContentProvider,
{
    /// Create a server sync engine.
    pub fn new(
        server_id: ServerId,
        change_log: Arc<C>,
        snapshot_store: Arc<S>,
        device_sync: Arc<D>,
        provider: Arc<P>,
    ) -> Self {
        Self {
            server_id,
            change_log,
            snapshots: SnapshotManager::new(snapshot_store),
            device_sync,
            provider,
        }
    }

    /// Build sync status for a device cursor.
    pub async fn status(
        &self,
        device_id: &DeviceId,
        cursor: u64,
        tx: &mut P::Tx,
    ) -> Result<SyncStatus>
    where
        P::Tx: Tx,
    {
        let latest = self.change_log.latest_sequence().await?;
        let oldest = self.change_log.oldest_sequence().await?;
        let reset_required = cursor > 0 && oldest > 0 && cursor < oldest;
        let specs = self.provider.collections().await?;
        let collections = specs
            .into_iter()
            .map(|s| CollectionStatus {
                name: s.name,
                schema_version: s.schema_version,
                latest_sequence: latest,
            })
            .collect();
        let last_acked = self.device_sync.last_acked(device_id).await?;
        let _ = tx; // status does not require business reads in v1 beyond collections
        Ok(SyncStatus {
            server_id: self.server_id.clone(),
            protocol_version: PROTOCOL_VERSION,
            latest_sequence: latest,
            oldest_available_sequence: oldest,
            reset_required,
            collections,
            device: DeviceAckStatus {
                last_acked_sequence: last_acked,
            },
        })
    }

    /// Create or continue a snapshot page.
    pub async fn snapshot_page(
        &self,
        snapshot_id: Option<&SnapshotId>,
        collections: Option<&[String]>,
        cursor: Option<&str>,
        limit: usize,
        tx: &mut P::Tx,
    ) -> Result<SnapshotPageResponse>
    where
        P::Tx: Tx,
    {
        let meta = if let Some(id) = snapshot_id {
            self.snapshots
                .read_page(id, cursor, limit)
                .await
                .map(|(m, items, next, done)| (m, items, next, done))?
        } else {
            let cols = collections.ok_or_else(|| {
                Error::protocol(ErrorCode::BadRequest, "collections required")
            })?;
            let seq = self.change_log.latest_sequence().await?;
            let meta = self.snapshots.create(self.provider.as_ref(), tx, cols, seq).await?;
            let (m, items, next, done) = self
                .snapshots
                .read_page(&meta.snapshot_id, None, limit)
                .await?;
            (m, items, next, done)
        };

        let (meta, items, next_cursor, done) = meta;
        Ok(SnapshotPageResponse {
            snapshot_id: meta.snapshot_id,
            snapshot_sequence: meta.snapshot_sequence,
            items,
            next_cursor,
            done,
            expires_at: meta.expires_at,
        })
    }

    /// Pull changes after a sequence.
    pub async fn pull(
        &self,
        after_sequence: u64,
        limit: usize,
        collections: Option<&[String]>,
    ) -> Result<crate::types::sync::PullResponse> {
        let oldest = self.change_log.oldest_sequence().await?;
        // Spec §6.5: after_sequence < oldest_available_sequence → 409 reset_required.
        // Includes cursor 0 when the log is non-empty (first sync must snapshot).
        if oldest > 0 && after_sequence < oldest {
            return Err(Error::protocol(
                ErrorCode::ResetRequired,
                "cursor behind change log",
            ));
        }
        let limit = limit.min(MAX_SYNC_BATCH);
        let changes = self
            .change_log
            .read_after(after_sequence, limit + 1, collections)
            .await?;
        let has_more = changes.len() > limit;
        let changes: Vec<_> = changes.into_iter().take(limit).collect();
        let next_sequence = changes.last().map(|c| c.server_sequence).unwrap_or(after_sequence);
        Ok(crate::types::sync::PullResponse {
            changes,
            next_sequence,
            has_more,
        })
    }

    /// Apply a client push batch through ContentReceiver and the change log.
    pub async fn push<R>(
        &self,
        receiver: &R,
        tx: &mut R::Tx,
        device_id: &DeviceId,
        changes: &[PushChange],
        known_collections: &[CollectionSpec],
    ) -> Result<PushOutcome>
    where
        R: ContentReceiver,
        R::Tx: Tx,
    {
        if changes.len() > MAX_SYNC_BATCH {
            return Err(Error::protocol(
                ErrorCode::PayloadTooLarge,
                "too many changes",
            ));
        }

        let origin = OriginId::device(device_id);
        let mut accepted = Vec::new();
        let mut conflicts = Vec::new();
        let mut rejected = Vec::new();

        // Process one-by-one so partial success is possible.
        for push in changes {
            if let Some(existing) = self
                .change_log
                .find_idempotent(&origin, &push.operation_id)
                .await?
            {
                // Same content → return first result; different → reject.
                if existing.collection == push.collection
                    && existing.entity_id == push.entity_id
                    && existing.op == push.op
                    && existing.payload == push.payload
                {
                    accepted.push(PushAccepted {
                        operation_id: push.operation_id.clone(),
                        server_sequence: existing.server_sequence,
                        result: "applied".into(),
                        merged_operation_id: None,
                    });
                } else {
                    rejected.push(PushRejected {
                        operation_id: push.operation_id.clone(),
                        code: "operation_id_conflict".into(),
                        message: "same operation_id with different content".into(),
                    });
                }
                continue;
            }

            if !known_collections.iter().any(|c| c.name == push.collection) {
                rejected.push(PushRejected {
                    operation_id: push.operation_id.clone(),
                    code: "collection_unknown".into(),
                    message: "unknown collection".into(),
                });
                continue;
            }

            let staged = Change {
                server_sequence: 0,
                operation_id: push.operation_id.clone(),
                collection: push.collection.clone(),
                entity_id: push.entity_id.clone(),
                op: push.op,
                origin_id: origin.clone(),
                payload: push.payload.clone(),
                server_time: now_ms(),
            };

            let ctx = ApplyContext {
                source: ApplySource::Push,
                snapshot_sequence: None,
            };
            let apply = receiver.apply_changes(tx, &[staged.clone()], &ctx).await?;
            let result = apply.results.into_iter().next().ok_or_else(|| {
                Error::Node("applyChanges returned empty results".into())
            })?;

            match result {
                ChangeResult::Applied { operation_id } => {
                    let seq = self.change_log.next_sequence().await?;
                    let mut recorded = staged;
                    recorded.server_sequence = seq;
                    recorded.operation_id = operation_id.clone();
                    self.change_log.append(&recorded).await?;
                    self.change_log
                        .put_idempotent(&origin, &operation_id, &recorded)
                        .await?;
                    accepted.push(PushAccepted {
                        operation_id,
                        server_sequence: seq,
                        result: "applied".into(),
                        merged_operation_id: None,
                    });
                }
                ChangeResult::Merged {
                    operation_id,
                    payload,
                } => {
                    let merged_id = OperationId::generate();
                    let seq = self.change_log.next_sequence().await?;
                    let recorded = Change {
                        server_sequence: seq,
                        operation_id: merged_id.clone(),
                        collection: push.collection.clone(),
                        entity_id: push.entity_id.clone(),
                        op: ChangeOp::Upsert,
                        origin_id: OriginId::server(&self.server_id),
                        payload: Some(payload),
                        server_time: now_ms(),
                    };
                    self.change_log.append(&recorded).await?;
                    // Idempotency for the client op points at the merged change.
                    self.change_log
                        .put_idempotent(&origin, &operation_id, &recorded)
                        .await?;
                    accepted.push(PushAccepted {
                        operation_id,
                        server_sequence: seq,
                        result: "merged".into(),
                        merged_operation_id: Some(merged_id),
                    });
                }
                ChangeResult::Rejected {
                    operation_id,
                    code,
                    message,
                } => {
                    rejected.push(PushRejected {
                        operation_id,
                        code,
                        message,
                    });
                }
                ChangeResult::Conflict {
                    operation_id,
                    code,
                    message,
                    current,
                } => {
                    conflicts.push(PushConflict {
                        operation_id,
                        collection: push.collection.clone(),
                        entity_id: push.entity_id.clone(),
                        code,
                        message,
                        current,
                    });
                }
            }
        }

        Ok(PushOutcome {
            accepted,
            conflicts,
            rejected,
        })
    }

    /// Record an ACK.
    pub async fn ack(&self, device_id: &DeviceId, sequence: u64) -> Result<u64> {
        self.device_sync.set_last_acked(device_id, sequence).await?;
        Ok(sequence)
    }

    /// Reset device sync state.
    pub async fn reset(&self, device_id: &DeviceId) -> Result<()> {
        self.device_sync.clear(device_id).await
    }

    /// Submit a local server-side change directly into the change log.
    pub async fn submit_server_change(
        &self,
        change: LocalChange,
    ) -> Result<Change> {
        let seq = self.change_log.next_sequence().await?;
        let recorded = Change {
            server_sequence: seq,
            operation_id: change.operation_id,
            collection: change.collection,
            entity_id: change.entity_id,
            op: change.op,
            origin_id: OriginId::server(&self.server_id),
            payload: change.payload,
            server_time: now_ms(),
        };
        self.change_log.append(&recorded).await?;
        Ok(recorded)
    }
}

/// Snapshot page response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SnapshotPageResponse {
    /// Snapshot id.
    pub snapshot_id: SnapshotId,
    /// Captured sequence.
    pub snapshot_sequence: u64,
    /// Entities.
    pub items: Vec<crate::types::change::Entity>,
    /// Next cursor.
    pub next_cursor: Option<String>,
    /// Done flag.
    pub done: bool,
    /// Expiry.
    pub expires_at: i64,
}

/// Client-side sync engine (outbox + cursor + apply).
pub struct ClientSyncEngine<O, U, R>
where
    O: OutboxStore,
    U: CursorStore,
    R: ContentReceiver,
{
    device_id: DeviceId,
    outbox: Arc<O>,
    cursor: Arc<U>,
    receiver: Arc<R>,
}

impl<O, U, R> ClientSyncEngine<O, U, R>
where
    O: OutboxStore,
    U: CursorStore,
    R: ContentReceiver,
{
    /// Create a client sync engine.
    pub fn new(device_id: DeviceId, outbox: Arc<O>, cursor: Arc<U>, receiver: Arc<R>) -> Self {
        Self {
            device_id,
            outbox,
            cursor,
            receiver,
        }
    }

    /// Pending outbox changes for push.
    pub async fn pending_push(&self, limit: usize) -> Result<Vec<PushChange>> {
        let entries = self.outbox.list_pending(limit.min(MAX_SYNC_BATCH)).await?;
        Ok(entries.into_iter().map(|e| e.change.into()).collect())
    }

    /// Apply push outcome to outbox statuses.
    pub async fn apply_push_outcome(&self, outcome: &PushOutcome) -> Result<()> {
        for a in &outcome.accepted {
            self.outbox
                .update_status(&a.operation_id, OutboxStatus::Synced)
                .await?;
        }
        for r in &outcome.rejected {
            self.outbox
                .update_status(&r.operation_id, OutboxStatus::Rejected)
                .await?;
        }
        for c in &outcome.conflicts {
            self.outbox
                .update_status(&c.operation_id, OutboxStatus::Conflict)
                .await?;
        }
        Ok(())
    }

    /// Apply a pulled change batch; returns the new last-applied sequence.
    pub async fn apply_pull(
        &self,
        tx: &mut R::Tx,
        changes: &[Change],
    ) -> Result<u64>
    where
        R::Tx: Tx,
    {
        let mut last = self.cursor.last_applied().await?;
        let mut batch = Vec::new();
        for change in changes {
            if change.origin_id.is_device(&self.device_id) {
                // Echo of our own synced op — advance cursor, skip business.
                last = change.server_sequence;
                continue;
            }
            batch.push(change.clone());
        }

        if !batch.is_empty() {
            let ctx = ApplyContext {
                source: ApplySource::Pull,
                snapshot_sequence: None,
            };
            let apply = self.receiver.apply_changes(tx, &batch, &ctx).await?;
            for (change, result) in batch.iter().zip(apply.results.iter()) {
                match result {
                    ChangeResult::Applied { .. } | ChangeResult::Merged { .. } => {
                        last = change.server_sequence;
                    }
                    ChangeResult::Rejected { .. } | ChangeResult::Conflict { .. } => {
                        // Stop before this change; do not advance further.
                        self.cursor.set_last_applied(last).await?;
                        return Ok(last);
                    }
                }
            }
        }

        self.cursor.set_last_applied(last).await?;
        Ok(last)
    }

    /// Apply a snapshot page.
    pub async fn apply_snapshot_page(
        &self,
        tx: &mut R::Tx,
        items: &[crate::types::change::Entity],
        snapshot_sequence: u64,
        done: bool,
    ) -> Result<SnapshotApplyResult>
    where
        R::Tx: Tx,
    {
        let ctx = ApplyContext {
            source: ApplySource::Snapshot,
            snapshot_sequence: Some(snapshot_sequence),
        };
        let result = self.receiver.apply_snapshot(tx, items, &ctx).await?;
        if matches!(result, SnapshotApplyResult::Applied) && done {
            self.cursor.set_last_applied(snapshot_sequence).await?;
        }
        Ok(result)
    }

    /// Current cursor.
    pub async fn last_applied(&self) -> Result<u64> {
        self.cursor.last_applied().await
    }
}

#[async_trait::async_trait]
impl<O, U, R> SyncEngineSubmit for ClientSyncEngine<O, U, R>
where
    O: OutboxStore + 'static,
    U: CursorStore + 'static,
    R: ContentReceiver + 'static,
{
    type Tx = R::Tx;

    async fn submit_local_change(&self, _tx: &mut Self::Tx, change: LocalChange) -> Result<()> {
        // Caller must include outbox write in the same DB transaction when using
        // a real database; the memory store commits immediately.
        let entry = OutboxEntry {
            change,
            status: OutboxStatus::Pending,
        };
        self.outbox.put(&entry).await
    }
}

/// Intersect client and server collection specs by name + schema_version.
pub fn matching_collections(
    local: &[CollectionSpec],
    remote: &[CollectionStatus],
) -> Vec<String> {
    local
        .iter()
        .filter(|l| {
            remote
                .iter()
                .any(|r| r.name == l.name && r.schema_version == l.schema_version)
        })
        .map(|l| l.name.clone())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::memory::*;
    use crate::types::change::Entity;
    use async_trait::async_trait;
    use std::sync::Mutex;

    struct MemTx;
    struct EchoProvider {
        entities: Mutex<Vec<Entity>>,
    }

    #[async_trait]
    impl ContentProvider for EchoProvider {
        type Tx = MemTx;
        async fn collections(&self) -> Result<Vec<CollectionSpec>> {
            Ok(vec![CollectionSpec {
                name: "notes".into(),
                schema_version: 1,
            }])
        }
        async fn read_snapshot(
            &self,
            _tx: &mut MemTx,
            collection: &str,
            _cursor: Option<&str>,
            _limit: usize,
        ) -> Result<crate::types::sync::SnapshotPage> {
            let items: Vec<_> = self
                .entities
                .lock()
                .unwrap()
                .iter()
                .filter(|e| e.collection == collection)
                .cloned()
                .collect();
            Ok(crate::types::sync::SnapshotPage {
                items,
                next_cursor: None,
                done: true,
            })
        }
    }

    struct AcceptAll;
    #[async_trait]
    impl ContentReceiver for AcceptAll {
        type Tx = MemTx;
        async fn apply_snapshot(
            &self,
            _tx: &mut MemTx,
            _items: &[Entity],
            _ctx: &ApplyContext,
        ) -> Result<SnapshotApplyResult> {
            Ok(SnapshotApplyResult::Applied)
        }
        async fn apply_changes(
            &self,
            _tx: &mut MemTx,
            changes: &[Change],
            _ctx: &ApplyContext,
        ) -> Result<crate::types::sync::ChangeApplyResult> {
            Ok(crate::types::sync::ChangeApplyResult {
                results: changes
                    .iter()
                    .map(|c| ChangeResult::Applied {
                        operation_id: c.operation_id.clone(),
                    })
                    .collect(),
            })
        }
    }

    #[tokio::test]
    async fn push_pull_roundtrip() {
        let server_id = ServerId::generate();
        let change_log = Arc::new(MemoryChangeLogStore::default());
        let snapshots = Arc::new(MemorySnapshotStore::default());
        let device_sync = Arc::new(MemoryDeviceSyncStore::default());
        let provider = Arc::new(EchoProvider {
            entities: Mutex::new(vec![]),
        });
        let engine = ServerSyncEngine::new(
            server_id.clone(),
            change_log.clone(),
            snapshots,
            device_sync,
            provider,
        );
        let device_id = DeviceId::generate();
        let receiver = AcceptAll;
        let mut tx = MemTx;
        let specs = vec![CollectionSpec {
            name: "notes".into(),
            schema_version: 1,
        }];
        let changes = vec![PushChange {
            operation_id: OperationId::generate(),
            collection: "notes".into(),
            entity_id: "n1".into(),
            op: ChangeOp::Upsert,
            payload: Some(serde_json::json!({"t":"hi"})),
            node_time: now_ms(),
        }];
        let outcome = engine
            .push(&receiver, &mut tx, &device_id, &changes, &specs)
            .await
            .unwrap();
        assert_eq!(outcome.accepted.len(), 1);
        // Cursor 0 with a non-empty log requires snapshot before incremental pull.
        let err = engine.pull(0, 100, None).await.unwrap_err();
        assert_eq!(err.code(), Some(ErrorCode::ResetRequired));
        // After "snapshot" to sequence 1, incremental pull is empty (caught up).
        let pull = engine.pull(1, 100, None).await.unwrap();
        assert!(pull.changes.is_empty());
        assert_eq!(change_log.latest_sequence().await.unwrap(), 1);
    }
}
