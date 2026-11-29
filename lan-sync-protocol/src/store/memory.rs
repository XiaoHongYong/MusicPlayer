//! In-memory store implementations for tests.

use super::*;
use crate::types::sync::OutboxStatus;
use std::collections::HashMap;
use std::sync::Mutex;

/// In-memory device store.
#[derive(Default)]
pub struct MemoryDeviceStore {
    inner: Mutex<HashMap<String, DeviceRecord>>,
}

#[async_trait]
impl DeviceStore for MemoryDeviceStore {
    async fn put_device(&self, record: &DeviceRecord) -> Result<()> {
        self.inner
            .lock()
            .unwrap()
            .insert(record.device_id.as_str().to_string(), record.clone());
        Ok(())
    }

    async fn get_device(&self, device_id: &DeviceId) -> Result<Option<DeviceRecord>> {
        Ok(self.inner.lock().unwrap().get(device_id.as_str()).cloned())
    }

    async fn list_devices(&self) -> Result<Vec<DeviceRecord>> {
        Ok(self.inner.lock().unwrap().values().cloned().collect())
    }

    async fn active_count(&self) -> Result<usize> {
        Ok(self
            .inner
            .lock()
            .unwrap()
            .values()
            .filter(|d| d.status == crate::types::device::DeviceStatus::Active)
            .count())
    }
}

/// In-memory pairing store.
#[derive(Default)]
pub struct MemoryPairingStore {
    inner: Mutex<Option<PairingRecord>>,
}

#[async_trait]
impl PairingStore for MemoryPairingStore {
    async fn save_pairing(&self, record: &PairingRecord) -> Result<()> {
        *self.inner.lock().unwrap() = Some(record.clone());
        Ok(())
    }

    async fn load_pairing(&self) -> Result<Option<PairingRecord>> {
        Ok(self.inner.lock().unwrap().clone())
    }

    async fn clear_pairing(&self) -> Result<()> {
        *self.inner.lock().unwrap() = None;
        Ok(())
    }
}

/// In-memory change log.
#[derive(Default)]
pub struct MemoryChangeLogStore {
    changes: Mutex<Vec<Change>>,
    idempotent: Mutex<HashMap<(String, String), Change>>,
}

#[async_trait]
impl ChangeLogStore for MemoryChangeLogStore {
    async fn next_sequence(&self) -> Result<u64> {
        Ok(self.latest_sequence().await? + 1)
    }

    async fn latest_sequence(&self) -> Result<u64> {
        Ok(self
            .changes
            .lock()
            .unwrap()
            .last()
            .map(|c| c.server_sequence)
            .unwrap_or(0))
    }

    async fn oldest_sequence(&self) -> Result<u64> {
        Ok(self
            .changes
            .lock()
            .unwrap()
            .first()
            .map(|c| c.server_sequence)
            .unwrap_or(0))
    }

    async fn append(&self, change: &Change) -> Result<()> {
        self.changes.lock().unwrap().push(change.clone());
        Ok(())
    }

    async fn read_after(
        &self,
        after: u64,
        limit: usize,
        collections: Option<&[String]>,
    ) -> Result<Vec<Change>> {
        let changes = self.changes.lock().unwrap();
        let out: Vec<_> = changes
            .iter()
            .filter(|c| c.server_sequence > after)
            .filter(|c| {
                collections
                    .map(|cols| cols.iter().any(|n| n == &c.collection))
                    .unwrap_or(true)
            })
            .take(limit)
            .cloned()
            .collect();
        Ok(out)
    }

    async fn find_idempotent(
        &self,
        origin_id: &OriginId,
        operation_id: &OperationId,
    ) -> Result<Option<Change>> {
        let key = (
            origin_id.as_str().to_string(),
            operation_id.to_string(),
        );
        Ok(self.idempotent.lock().unwrap().get(&key).cloned())
    }

    async fn put_idempotent(
        &self,
        origin_id: &OriginId,
        operation_id: &OperationId,
        change: &Change,
    ) -> Result<()> {
        let key = (
            origin_id.as_str().to_string(),
            operation_id.to_string(),
        );
        self.idempotent
            .lock()
            .unwrap()
            .insert(key, change.clone());
        Ok(())
    }
}

/// In-memory device sync store.
#[derive(Default)]
pub struct MemoryDeviceSyncStore {
    acked: Mutex<HashMap<String, u64>>,
}

#[async_trait]
impl DeviceSyncStore for MemoryDeviceSyncStore {
    async fn last_acked(&self, device_id: &DeviceId) -> Result<u64> {
        Ok(*self
            .acked
            .lock()
            .unwrap()
            .get(device_id.as_str())
            .unwrap_or(&0))
    }

    async fn set_last_acked(&self, device_id: &DeviceId, sequence: u64) -> Result<()> {
        self.acked
            .lock()
            .unwrap()
            .insert(device_id.as_str().to_string(), sequence);
        Ok(())
    }

    async fn clear(&self, device_id: &DeviceId) -> Result<()> {
        self.acked.lock().unwrap().remove(device_id.as_str());
        Ok(())
    }
}

/// In-memory snapshot store.
#[derive(Default)]
pub struct MemorySnapshotStore {
    metas: Mutex<HashMap<String, SnapshotMeta>>,
    entities: Mutex<HashMap<String, Vec<Entity>>>,
}

#[async_trait]
impl SnapshotStore for MemorySnapshotStore {
    async fn put_meta(&self, meta: &SnapshotMeta) -> Result<()> {
        self.metas
            .lock()
            .unwrap()
            .insert(meta.snapshot_id.as_str().to_string(), meta.clone());
        Ok(())
    }

    async fn get_meta(&self, snapshot_id: &SnapshotId) -> Result<Option<SnapshotMeta>> {
        Ok(self
            .metas
            .lock()
            .unwrap()
            .get(snapshot_id.as_str())
            .cloned())
    }

    async fn put_entities(&self, snapshot_id: &SnapshotId, entities: &[Entity]) -> Result<()> {
        let mut sorted = entities.to_vec();
        sorted.sort_by(|a, b| {
            (&a.collection, &a.entity_id).cmp(&(&b.collection, &b.entity_id))
        });
        self.entities
            .lock()
            .unwrap()
            .insert(snapshot_id.as_str().to_string(), sorted);
        Ok(())
    }

    async fn read_page(
        &self,
        snapshot_id: &SnapshotId,
        cursor: Option<&str>,
        limit: usize,
    ) -> Result<(Vec<Entity>, Option<String>, bool)> {
        let entities = self.entities.lock().unwrap();
        let all = entities
            .get(snapshot_id.as_str())
            .cloned()
            .unwrap_or_default();
        let start = cursor
            .and_then(|c| {
                // cursor format: collection\0entity_id
                let parts: Vec<_> = c.split('\0').collect();
                if parts.len() != 2 {
                    return None;
                }
                all.iter().position(|e| {
                    e.collection.as_str() > parts[0]
                        || (e.collection == parts[0] && e.entity_id.as_str() > parts[1])
                })
            })
            .unwrap_or(0);
        let end = (start + limit).min(all.len());
        let page = all[start..end].to_vec();
        let done = end >= all.len();
        let next = if done {
            None
        } else {
            page.last()
                .map(|e| format!("{}\0{}", e.collection, e.entity_id))
        };
        Ok((page, next, done))
    }

    async fn delete(&self, snapshot_id: &SnapshotId) -> Result<()> {
        self.metas.lock().unwrap().remove(snapshot_id.as_str());
        self.entities.lock().unwrap().remove(snapshot_id.as_str());
        Ok(())
    }

    async fn list_metas(&self) -> Result<Vec<SnapshotMeta>> {
        let mut v: Vec<_> = self.metas.lock().unwrap().values().cloned().collect();
        v.sort_by_key(|m| m.created_at);
        Ok(v)
    }
}

/// In-memory outbox.
#[derive(Default)]
pub struct MemoryOutboxStore {
    entries: Mutex<Vec<OutboxEntry>>,
}

#[async_trait]
impl OutboxStore for MemoryOutboxStore {
    async fn put(&self, entry: &OutboxEntry) -> Result<()> {
        let mut entries = self.entries.lock().unwrap();
        if let Some(existing) = entries
            .iter_mut()
            .find(|e| e.change.operation_id == entry.change.operation_id)
        {
            *existing = entry.clone();
        } else {
            entries.push(entry.clone());
        }
        Ok(())
    }

    async fn list_pending(&self, limit: usize) -> Result<Vec<OutboxEntry>> {
        Ok(self
            .entries
            .lock()
            .unwrap()
            .iter()
            .filter(|e| e.status == OutboxStatus::Pending)
            .take(limit)
            .cloned()
            .collect())
    }

    async fn update_status(&self, operation_id: &OperationId, status: OutboxStatus) -> Result<()> {
        if let Some(e) = self
            .entries
            .lock()
            .unwrap()
            .iter_mut()
            .find(|e| &e.change.operation_id == operation_id)
        {
            e.status = status;
        }
        Ok(())
    }
}

/// In-memory cursor store.
#[derive(Default)]
pub struct MemoryCursorStore {
    seq: Mutex<u64>,
}

#[async_trait]
impl CursorStore for MemoryCursorStore {
    async fn last_applied(&self) -> Result<u64> {
        Ok(*self.seq.lock().unwrap())
    }

    async fn set_last_applied(&self, sequence: u64) -> Result<()> {
        *self.seq.lock().unwrap() = sequence;
        Ok(())
    }
}

/// In-memory transfer store.
#[derive(Default)]
pub struct MemoryTransferStore {
    inner: Mutex<HashMap<String, TransferRecord>>,
}

#[async_trait]
impl TransferStore for MemoryTransferStore {
    async fn put(&self, record: &TransferRecord) -> Result<()> {
        self.inner
            .lock()
            .unwrap()
            .insert(record.transfer_id.as_str().to_string(), record.clone());
        Ok(())
    }

    async fn get(&self, transfer_id: &TransferId) -> Result<Option<TransferRecord>> {
        Ok(self
            .inner
            .lock()
            .unwrap()
            .get(transfer_id.as_str())
            .cloned())
    }

    async fn find_by_file(&self, file_id: &str, sha256: &str) -> Result<Option<TransferRecord>> {
        Ok(self
            .inner
            .lock()
            .unwrap()
            .values()
            .find(|r| r.file_id == file_id && r.sha256 == sha256)
            .cloned())
    }

    async fn mark_chunk(&self, transfer_id: &TransferId, chunk_index: u32) -> Result<()> {
        if let Some(r) = self.inner.lock().unwrap().get_mut(transfer_id.as_str()) {
            if !r.received_chunks.contains(&chunk_index) {
                r.received_chunks.push(chunk_index);
                r.received_chunks.sort_unstable();
            }
        }
        Ok(())
    }
}
