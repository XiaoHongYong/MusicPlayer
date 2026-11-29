//! File transfer coordination.

use crate::constants::{FILE_CHUNK_SIZE, FILE_TRANSFER_TTL_MS, KEY_LEN, MAX_FILE_CHUNKS, MAX_FILE_SIZE};
use crate::crypto::chunk::{decrypt_chunk, derive_transfer_key, encrypt_chunk, ChunkAad, TransferKey};
use crate::error::{Error, ErrorCode, Result};
use crate::ids::TransferId;
use crate::node::{FileProvider, FileReceiver};
use crate::store::TransferStore;
use crate::types::file::{TransferDirection, TransferRecord, TransferState};
use crate::util::now_ms;
use std::sync::Arc;

/// File transfer manager used by both server and client roles.
pub struct FileTransferManager<S: TransferStore> {
    store: Arc<S>,
}

impl<S: TransferStore> FileTransferManager<S> {
    /// Create a manager.
    pub fn new(store: Arc<S>) -> Self {
        Self { store }
    }

    /// Prepare an upload transfer.
    pub async fn prepare_upload(
        &self,
        receiver: &impl FileReceiver,
        file_id: &str,
        size: u64,
        sha256: &str,
        chunk_size: u64,
        total_chunks: u32,
    ) -> Result<TransferRecord> {
        validate_file_params(size, chunk_size, total_chunks)?;
        if let Some(existing) = self.store.find_by_file(file_id, sha256).await? {
            if existing.direction == TransferDirection::Upload
                && existing.state != TransferState::Cancelled
                && existing.state != TransferState::Expired
                && now_ms() < existing.expires_at
            {
                return Ok(existing);
            }
        }

        let meta = crate::types::file::FileStat {
            file_id: file_id.to_string(),
            size,
            sha256: sha256.to_string(),
            chunk_size,
            total_chunks,
        };
        receiver.begin(&meta).await?;

        let record = TransferRecord {
            transfer_id: TransferId::generate(),
            file_id: file_id.to_string(),
            direction: TransferDirection::Upload,
            size,
            sha256: sha256.to_string(),
            chunk_size,
            total_chunks,
            received_chunks: vec![],
            expires_at: now_ms() + FILE_TRANSFER_TTL_MS,
            state: TransferState::Uploading,
        };
        self.store.put(&record).await?;
        Ok(record)
    }

    /// Prepare a download transfer from a provider.
    pub async fn prepare_download(
        &self,
        provider: &impl FileProvider,
        file_id: &str,
    ) -> Result<TransferRecord> {
        let stat = provider.stat(file_id).await?;
        validate_file_params(stat.size, stat.chunk_size, stat.total_chunks)?;
        let record = TransferRecord {
            transfer_id: TransferId::generate(),
            file_id: stat.file_id,
            direction: TransferDirection::Download,
            size: stat.size,
            sha256: stat.sha256,
            chunk_size: stat.chunk_size,
            total_chunks: stat.total_chunks,
            received_chunks: vec![],
            expires_at: now_ms() + FILE_TRANSFER_TTL_MS,
            state: TransferState::Downloading,
        };
        self.store.put(&record).await?;
        Ok(record)
    }

    /// Derive the transfer key for a direction.
    pub fn transfer_key(
        &self,
        session_dir_key: &[u8; KEY_LEN],
        transfer_id: &TransferId,
    ) -> Result<TransferKey> {
        derive_transfer_key(session_dir_key, transfer_id)
    }

    /// Encrypt an outbound chunk.
    pub fn seal_chunk(
        &self,
        key: &TransferKey,
        record: &TransferRecord,
        chunk_index: u32,
        plaintext: &[u8],
    ) -> Result<Vec<u8>> {
        let aad = chunk_aad(record, chunk_index);
        encrypt_chunk(key, &aad, plaintext)
    }

    /// Decrypt an inbound chunk and deliver to FileReceiver.
    pub async fn open_chunk(
        &self,
        key: &TransferKey,
        receiver: &impl FileReceiver,
        record: &TransferRecord,
        chunk_index: u32,
        body: &[u8],
    ) -> Result<()> {
        self.ensure_active(record)?;
        let aad = chunk_aad(record, chunk_index);
        let plain = decrypt_chunk(key, &aad, body)?;
        receiver
            .write_chunk(&record.file_id, chunk_index, &plain)
            .await?;
        self.store.mark_chunk(&record.transfer_id, chunk_index).await?;
        Ok(())
    }

    /// Read and encrypt a chunk from FileProvider.
    pub async fn read_sealed_chunk(
        &self,
        key: &TransferKey,
        provider: &impl FileProvider,
        record: &TransferRecord,
        chunk_index: u32,
    ) -> Result<Vec<u8>> {
        self.ensure_active(record)?;
        let plain = provider.read_chunk(&record.file_id, chunk_index).await?;
        self.seal_chunk(key, record, chunk_index, &plain)
    }

    /// Complete a transfer after all chunks.
    pub async fn complete(
        &self,
        receiver: &impl FileReceiver,
        transfer_id: &TransferId,
        sha256: &str,
    ) -> Result<TransferRecord> {
        let mut record = self
            .store
            .get(transfer_id)
            .await?
            .ok_or_else(|| Error::protocol(ErrorCode::NotFound, "transfer not found"))?;
        self.ensure_active(&record)?;
        if sha256 != record.sha256 {
            return Err(Error::protocol(
                ErrorCode::Conflict,
                "sha256 mismatch",
            ));
        }
        if record.received_chunks.len() as u32 != record.total_chunks
            && record.direction == TransferDirection::Upload
        {
            // For upload, server must have all chunks. Download completion is client-local.
            return Err(Error::protocol(
                ErrorCode::Conflict,
                "missing chunks",
            ));
        }
        receiver.complete(&record.file_id, sha256).await?;
        record.state = TransferState::Complete;
        self.store.put(&record).await?;
        Ok(record)
    }

    /// Cancel a transfer.
    pub async fn cancel(
        &self,
        receiver: &impl FileReceiver,
        transfer_id: &TransferId,
    ) -> Result<()> {
        let mut record = self
            .store
            .get(transfer_id)
            .await?
            .ok_or_else(|| Error::protocol(ErrorCode::NotFound, "transfer not found"))?;
        let _ = receiver.abort(&record.file_id).await;
        record.state = TransferState::Cancelled;
        self.store.put(&record).await?;
        Ok(())
    }

    /// Load a transfer record.
    pub async fn get(&self, transfer_id: &TransferId) -> Result<Option<TransferRecord>> {
        self.store.get(transfer_id).await
    }

    fn ensure_active(&self, record: &TransferRecord) -> Result<()> {
        if now_ms() >= record.expires_at {
            return Err(Error::protocol(ErrorCode::Conflict, "transfer expired"));
        }
        if matches!(
            record.state,
            TransferState::Cancelled | TransferState::Expired | TransferState::Complete
        ) {
            return Err(Error::protocol(
                ErrorCode::Conflict,
                "transfer not active",
            ));
        }
        Ok(())
    }
}

fn chunk_aad(record: &TransferRecord, chunk_index: u32) -> ChunkAad<'_> {
    ChunkAad {
        transfer_id: &record.transfer_id,
        chunk_index,
        total_chunks: record.total_chunks,
        file_size: record.size,
        file_sha256: &record.sha256,
        direction: record.direction,
    }
}

fn validate_file_params(size: u64, chunk_size: u64, total_chunks: u32) -> Result<()> {
    if size > MAX_FILE_SIZE {
        return Err(Error::protocol(
            ErrorCode::PayloadTooLarge,
            "file too large",
        ));
    }
    if chunk_size == 0 || chunk_size > FILE_CHUNK_SIZE {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "invalid chunk_size",
        ));
    }
    if total_chunks == 0 || total_chunks > MAX_FILE_CHUNKS {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "invalid total_chunks",
        ));
    }
    let expected = size.div_ceil(chunk_size) as u32;
    if expected != total_chunks && !(size == 0 && total_chunks == 1) {
        // Allow empty file as 1 empty chunk or 0 — require consistency for non-empty.
        if size > 0 {
            return Err(Error::protocol(
                ErrorCode::BadRequest,
                "total_chunks inconsistent with size",
            ));
        }
    }
    Ok(())
}
