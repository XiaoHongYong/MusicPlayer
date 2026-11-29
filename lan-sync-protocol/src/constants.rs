//! Protocol constants from the LAN Sync specification §11.

/// Protocol major version.
pub const PROTOCOL_VERSION: u16 = 1;

/// Default HTTPS listen port.
pub const DEFAULT_PORT: u16 = 18443;

/// mDNS service type including local domain suffix.
pub const MDNS_SERVICE_TYPE: &str = "_lansync._tcp.local.";

/// Product capability tokens advertised in mDNS / server info.
pub const CAPABILITY_SYNC_SNAPSHOT: &str = "sync.snapshot";
/// Incremental sync capability.
pub const CAPABILITY_SYNC_INCREMENTAL: &str = "sync.incremental";
/// Bidirectional sync capability.
pub const CAPABILITY_SYNC_BIDIRECTIONAL: &str = "sync.bidirectional";
/// File upload capability.
pub const CAPABILITY_FILE_UPLOAD: &str = "file.upload";
/// File download capability.
pub const CAPABILITY_FILE_DOWNLOAD: &str = "file.download";

/// Default capability set for a full-featured server.
pub const DEFAULT_CAPABILITIES: &[&str] = &[
    CAPABILITY_SYNC_SNAPSHOT,
    CAPABILITY_SYNC_INCREMENTAL,
    CAPABILITY_SYNC_BIDIRECTIONAL,
    CAPABILITY_FILE_UPLOAD,
    CAPABILITY_FILE_DOWNLOAD,
];

/// SPAKE2 prover identity (client).
pub const SPAKE2_ID_PROVER: &[u8] = b"lansync-client";

/// SPAKE2 verifier identity prefix (server); append `server_id`.
pub const SPAKE2_ID_VERIFIER_PREFIX: &str = "lansync-server:";

/// Pairing transcript domain separator.
pub const PAIR_TRANSCRIPT_LABEL: &[u8] = b"LAN-SYNC-PAIR/1";

/// Auth transcript domain separator.
pub const AUTH_TRANSCRIPT_LABEL: &[u8] = b"LAN-SYNC-AUTH/1";

/// Envelope AAD domain separator.
pub const AAD_DOMAIN: &str = "LAN-SYNC-AAD/1";

/// File chunk AAD domain separator.
pub const CHUNK_AAD_DOMAIN: &str = "LAN-SYNC-CHUNK/1";

/// HKDF info labels.
pub mod hkdf_info {
    /// Pairing client→server confirm key.
    pub const PAIR_CONFIRM_C2S: &[u8] = b"lansync/v1/pair/confirm-c2s";
    /// Pairing server→client confirm key.
    pub const PAIR_CONFIRM_S2C: &[u8] = b"lansync/v1/pair/confirm-s2c";
    /// Session client→server encryption key.
    pub const SESSION_C2S: &[u8] = b"lansync/v1/session/c2s";
    /// Session server→client encryption key.
    pub const SESSION_S2C: &[u8] = b"lansync/v1/session/s2c";
    /// Session client→server confirm key.
    pub const SESSION_CONFIRM_C2S: &[u8] = b"lansync/v1/session/confirm-c2s";
    /// Session server→client confirm key.
    pub const SESSION_CONFIRM_S2C: &[u8] = b"lansync/v1/session/confirm-s2c";
    /// File transfer key derivation.
    pub const FILE: &[u8] = b"lansync/v1/file";
    /// SPAKE2 password-to-scalar expansion.
    pub const SPAKE2_W: &[u8] = b"lansync/v1/spake2/w";
}

/// Passcode digit count.
pub const PASSCODE_DIGITS: usize = 6;
/// Maximum failed pairing confirms per session.
pub const PASSCODE_MAX_FAILURES: u32 = 5;
/// Passcode / create→join timeout in milliseconds.
pub const PASSCODE_TTL_MS: i64 = 120_000;
/// Pairing total session lifetime in milliseconds.
pub const PAIRING_TOTAL_TTL_MS: i64 = 5 * 60_000;
/// Approval wait after verified in milliseconds.
pub const PAIRING_APPROVAL_TTL_MS: i64 = 120_000;
/// Completed pairing session retention for idempotent complete.
pub const PAIRING_COMPLETED_RETENTION_MS: i64 = 5 * 60_000;
/// Maximum metadata JSON size (bytes).
pub const PAIRING_METADATA_MAX_BYTES: usize = 4 * 1024;

/// Pending auth session lifetime.
pub const AUTH_PENDING_TTL_MS: i64 = 60_000;
/// Session idle timeout.
pub const SESSION_IDLE_TTL_MS: i64 = 30 * 60_000;
/// Session absolute timeout.
pub const SESSION_ABSOLUTE_TTL_MS: i64 = 24 * 60 * 60_000;
/// Heartbeat interval guidance.
pub const HEARTBEAT_INTERVAL_MS: i64 = 10 * 60_000;
/// Max concurrent sessions per device.
pub const MAX_SESSIONS_PER_DEVICE: usize = 4;
/// Max messages per direction before re-auth required.
pub const MAX_MESSAGES_PER_DIRECTION: u64 = 1 << 31;

/// Replay window size.
pub const REPLAY_WINDOW_SIZE: u64 = 1024;

/// Maximum envelope plaintext size.
pub const MAX_ENVELOPE_PLAINTEXT: usize = 4 * 1024 * 1024;
/// Maximum sync batch size.
pub const MAX_SYNC_BATCH: usize = 500;
/// Snapshot page entity limit.
pub const MAX_SNAPSHOT_PAGE: usize = 500;
/// Snapshot TTL.
pub const SNAPSHOT_TTL_MS: i64 = 60 * 60_000;
/// Max retained snapshots.
pub const MAX_SNAPSHOTS: usize = 4;
/// Max entities per snapshot.
pub const MAX_SNAPSHOT_ENTITIES: usize = 1_000_000;
/// Change log retention days.
pub const CHANGE_LOG_RETENTION_DAYS: i64 = 90;
/// Change log max entries.
pub const CHANGE_LOG_MAX_ENTRIES: u64 = 1_000_000;
/// Idempotency retention days.
pub const IDEMPOTENCY_RETENTION_DAYS: i64 = 90;
/// Max paired devices.
pub const MAX_DEVICES: usize = 32;
/// Revoked device retention days.
pub const REVOKED_DEVICE_RETENTION_DAYS: i64 = 90;

/// File chunk size (1 MiB).
pub const FILE_CHUNK_SIZE: u64 = 1024 * 1024;
/// Max file size (10 GiB).
pub const MAX_FILE_SIZE: u64 = 10 * 1024 * 1024 * 1024;
/// Max chunks per file.
pub const MAX_FILE_CHUNKS: u32 = 10_240;
/// Max parallel chunks.
pub const MAX_PARALLEL_CHUNKS: usize = 4;
/// File transfer TTL.
pub const FILE_TRANSFER_TTL_MS: i64 = 24 * 60 * 60_000;

/// Collection name max length.
pub const MAX_COLLECTION_LEN: usize = 64;
/// Entity id max length.
pub const MAX_ENTITY_ID_LEN: usize = 256;
/// Payload max size.
pub const MAX_PAYLOAD_BYTES: usize = 256 * 1024;
/// Device/server name max length.
pub const MAX_NAME_LEN: usize = 64;
/// Device type max length.
pub const MAX_DEVICE_TYPE_LEN: usize = 32;
/// File id max length.
pub const MAX_FILE_ID_LEN: usize = 64;

/// AES-GCM nonce length.
pub const NONCE_LEN: usize = 12;
/// AES-GCM tag length.
pub const TAG_LEN: usize = 16;
/// Symmetric key length.
pub const KEY_LEN: usize = 32;
/// Ed25519 / X25519 public key length.
pub const PUBKEY_LEN: usize = 32;
/// Ed25519 signature length.
pub const SIGNATURE_LEN: usize = 64;
/// Random nonce used in auth handshake.
pub const AUTH_NONCE_LEN: usize = 32;
