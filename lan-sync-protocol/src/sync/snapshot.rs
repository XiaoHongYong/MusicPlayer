//! Snapshot creation and paging.

use crate::constants::{MAX_SNAPSHOTS, MAX_SNAPSHOT_PAGE, SNAPSHOT_TTL_MS};
use crate::error::{Error, ErrorCode, Result};
use crate::ids::SnapshotId;
use crate::node::{ContentProvider, Tx};
use crate::store::SnapshotStore;
use crate::types::sync::SnapshotMeta;
use crate::util::now_ms;
use std::sync::Arc;

/// Snapshot manager backed by ContentProvider + SnapshotStore.
pub struct SnapshotManager<S: SnapshotStore> {
    store: Arc<S>,
}

impl<S: SnapshotStore> SnapshotManager<S> {
    /// Create a manager.
    pub fn new(store: Arc<S>) -> Self {
        Self { store }
    }

    /// Create a new snapshot for the given collections.
    pub async fn create<P, T>(
        &self,
        provider: &P,
        tx: &mut T,
        collections: &[String],
        snapshot_sequence: u64,
    ) -> Result<SnapshotMeta>
    where
        P: ContentProvider<Tx = T>,
        T: Tx,
    {
        self.gc_expired().await?;
        let snapshot_id = SnapshotId::generate();
        let mut all = Vec::new();
        for collection in collections {
            let mut cursor: Option<String> = None;
            loop {
                let page = provider
                    .read_snapshot(tx, collection, cursor.as_deref(), MAX_SNAPSHOT_PAGE)
                    .await?;
                all.extend(page.items);
                if page.done {
                    break;
                }
                cursor = page.next_cursor;
                if cursor.is_none() {
                    break;
                }
            }
        }
        if all.len() > crate::constants::MAX_SNAPSHOT_ENTITIES {
            return Err(Error::protocol(
                ErrorCode::PayloadTooLarge,
                "snapshot exceeds entity limit",
            ));
        }
        let now = now_ms();
        let meta = SnapshotMeta {
            snapshot_id: snapshot_id.clone(),
            snapshot_sequence,
            collections: collections.to_vec(),
            expires_at: now + SNAPSHOT_TTL_MS,
            created_at: now,
        };
        self.store.put_entities(&snapshot_id, &all).await?;
        self.store.put_meta(&meta).await?;

        // Enforce max retained snapshots.
        let metas = self.store.list_metas().await?;
        if metas.len() > MAX_SNAPSHOTS {
            let overflow = metas.len() - MAX_SNAPSHOTS;
            for old in metas.into_iter().take(overflow) {
                self.store.delete(&old.snapshot_id).await?;
            }
        }
        Ok(meta)
    }

    /// Read a snapshot page.
    pub async fn read_page(
        &self,
        snapshot_id: &SnapshotId,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<(SnapshotMeta, Vec<crate::types::change::Entity>, Option<String>, bool)> {
        let meta = self
            .store
            .get_meta(snapshot_id)
            .await?
            .ok_or_else(|| Error::protocol(ErrorCode::NotFound, "snapshot not found"))?;
        if now_ms() >= meta.expires_at {
            return Err(Error::protocol(
                ErrorCode::ResetRequired,
                "snapshot expired",
            ));
        }
        let limit = limit.min(MAX_SNAPSHOT_PAGE);
        let (items, next, done) = self.store.read_page(snapshot_id, cursor, limit).await?;
        Ok((meta, items, next, done))
    }

    async fn gc_expired(&self) -> Result<()> {
        let now = now_ms();
        for meta in self.store.list_metas().await? {
            if now >= meta.expires_at {
                self.store.delete(&meta.snapshot_id).await?;
            }
        }
        Ok(())
    }
}
