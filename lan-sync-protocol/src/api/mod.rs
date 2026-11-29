//! HTTP JSON request / response DTOs for `/api/v1`.

use crate::crypto::envelope::Envelope;
use crate::ids::{DeviceId, KeyId, PairingId, SessionId, SnapshotId, TransferId};
use crate::types::change::PushChange;
use crate::types::file::TransferDirection;
use serde::{Deserialize, Serialize};

/// API version field used on unencrypted handshake bodies.
pub const API_V: u16 = 1;

/// `POST /pairing/join` request.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingJoinRequest {
    /// Protocol field version.
    pub v: u16,
    /// Client SPAKE2 share (base64url).
    pub client_share: String,
}

/// `POST /pairing/join` response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingJoinResponse {
    /// Protocol field version.
    pub v: u16,
    /// Pairing id.
    pub pairing_id: PairingId,
    /// Server SPAKE2 share (base64url).
    pub server_share: String,
}

/// `POST /pairing/confirm` request.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingConfirmRequest {
    /// Protocol field version.
    pub v: u16,
    /// Pairing id.
    pub pairing_id: PairingId,
    /// Client metadata JSON (base64url of raw bytes).
    pub metadata: String,
    /// Client confirmation MAC (base64url).
    pub mac: String,
}

/// `POST /pairing/complete` / cancel request.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingIdRequest {
    /// Protocol field version.
    pub v: u16,
    /// Pairing id.
    pub pairing_id: PairingId,
}

/// Pairing state-only response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingStateResponse {
    /// Wire state.
    pub state: String,
}

/// Approved pairing status response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingApprovedResponse {
    /// `approved`.
    pub state: String,
    /// Server metadata (base64url).
    pub metadata: String,
    /// Server MAC (base64url).
    pub mac: String,
}

/// `POST /device/auth` request.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceAuthRequest {
    /// Protocol field version.
    pub v: u16,
    /// Device id.
    pub device_id: DeviceId,
    /// Key id.
    pub key_id: KeyId,
    /// Client X25519 public (base64url).
    pub client_ephemeral: String,
    /// Client nonce (base64url).
    pub client_nonce: String,
}

/// `POST /device/auth` response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceAuthResponse {
    /// Protocol field version.
    pub v: u16,
    /// Session id.
    pub session_id: SessionId,
    /// Server X25519 public (base64url).
    pub server_ephemeral: String,
    /// Server nonce (base64url).
    pub server_nonce: String,
    /// Server signature (base64url).
    pub server_signature: String,
    /// Pending auth TTL seconds.
    pub expires_in: u64,
}

/// `POST /device/auth/confirm` request.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceAuthConfirmRequest {
    /// Protocol field version.
    pub v: u16,
    /// Session id.
    pub session_id: SessionId,
    /// Client signature (base64url).
    pub client_signature: String,
    /// Client MAC (base64url).
    pub mac: String,
}

/// `POST /device/auth/confirm` response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceAuthConfirmResponse {
    /// Protocol field version.
    pub v: u16,
    /// Server MAC (base64url).
    pub mac: String,
    /// Session expiry (ms).
    pub session_expires_at: i64,
}

/// Encrypted sync status request plaintext.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncStatusRequest {
    /// Client cursor.
    pub cursor: u64,
}

/// Encrypted snapshot request plaintext.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncSnapshotRequest {
    /// Existing snapshot id, if continuing.
    pub snapshot_id: Option<SnapshotId>,
    /// Collections (required on first call).
    #[serde(default)]
    pub collections: Option<Vec<String>>,
    /// Opaque cursor.
    pub cursor: Option<String>,
    /// Page limit.
    #[serde(default = "default_limit")]
    pub limit: usize,
}

fn default_limit() -> usize {
    500
}

/// Encrypted pull request plaintext.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPullRequest {
    /// Last applied sequence.
    pub after_sequence: u64,
    /// Page limit.
    #[serde(default = "default_limit")]
    pub limit: usize,
    /// Optional collection filter.
    #[serde(default)]
    pub collections: Option<Vec<String>>,
}

/// Encrypted push request plaintext.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPushRequest {
    /// Changes to upload.
    pub changes: Vec<PushChange>,
}

/// Encrypted ack request plaintext.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncAckRequest {
    /// Sequence to acknowledge.
    pub sequence: u64,
}

/// Encrypted ack response plaintext.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncAckResponse {
    /// Acked sequence.
    pub acked: u64,
}

/// File prepare request.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FilePrepareRequest {
    /// Direction.
    pub direction: TransferDirection,
    /// File id.
    pub file_id: String,
    /// Size (upload).
    #[serde(default)]
    pub size: Option<u64>,
    /// SHA-256 hex (upload).
    #[serde(default)]
    pub sha256: Option<String>,
    /// Chunk size (upload).
    #[serde(default)]
    pub chunk_size: Option<u64>,
    /// Total chunks (upload).
    #[serde(default)]
    pub total_chunks: Option<u32>,
}

/// File prepare upload response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FilePrepareUploadResponse {
    /// Transfer id.
    pub transfer_id: TransferId,
    /// Already received chunks.
    pub received_chunks: Vec<u32>,
    /// Expiry.
    pub expires_at: i64,
}

/// File prepare download response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FilePrepareDownloadResponse {
    /// Transfer id.
    pub transfer_id: TransferId,
    /// Size.
    pub size: u64,
    /// SHA-256 hex.
    pub sha256: String,
    /// Chunk size.
    pub chunk_size: u64,
    /// Total chunks.
    pub total_chunks: u32,
    /// Expiry.
    pub expires_at: i64,
}

/// File complete request.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FileCompleteRequest {
    /// Whole-file SHA-256 hex.
    pub sha256: String,
}

/// Envelope alias for documentation clarity.
pub type EncryptedBody = Envelope;

/// API path constants.
pub mod paths {
    /// Server info.
    pub const SERVER_INFO: &str = "/api/v1/server/info";
    /// Health.
    pub const SERVER_HEALTH: &str = "/api/v1/server/health";
    /// Pairing join.
    pub const PAIRING_JOIN: &str = "/api/v1/pairing/join";
    /// Pairing confirm.
    pub const PAIRING_CONFIRM: &str = "/api/v1/pairing/confirm";
    /// Pairing status.
    pub const PAIRING_STATUS: &str = "/api/v1/pairing/status";
    /// Pairing complete.
    pub const PAIRING_COMPLETE: &str = "/api/v1/pairing/complete";
    /// Pairing cancel.
    pub const PAIRING_CANCEL: &str = "/api/v1/pairing/cancel";
    /// Device auth.
    pub const DEVICE_AUTH: &str = "/api/v1/device/auth";
    /// Device auth confirm.
    pub const DEVICE_AUTH_CONFIRM: &str = "/api/v1/device/auth/confirm";
    /// Heartbeat.
    pub const DEVICE_HEARTBEAT: &str = "/api/v1/device/heartbeat";
    /// Device info.
    pub const DEVICE_INFO: &str = "/api/v1/device/info";
    /// Unpair.
    pub const DEVICE_UNPAIR: &str = "/api/v1/device/unpair";
    /// Sync status.
    pub const SYNC_STATUS: &str = "/api/v1/sync/status";
    /// Snapshot.
    pub const SYNC_SNAPSHOT: &str = "/api/v1/sync/snapshot";
    /// Pull.
    pub const SYNC_PULL: &str = "/api/v1/sync/pull";
    /// Push.
    pub const SYNC_PUSH: &str = "/api/v1/sync/push";
    /// Ack.
    pub const SYNC_ACK: &str = "/api/v1/sync/ack";
    /// Reset.
    pub const SYNC_RESET: &str = "/api/v1/sync/reset";
    /// File prepare.
    pub const FILES_PREPARE: &str = "/api/v1/files/prepare";
}
