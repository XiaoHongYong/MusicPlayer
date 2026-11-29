//! Device and pairing record types.

use crate::ids::{DeviceId, KeyId, ServerId};
use serde::{Deserialize, Serialize};

/// Authorization status of a paired device.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeviceStatus {
    /// Device may authenticate and sync.
    Active,
    /// Device authorization revoked.
    Revoked,
}

/// Server-side device record.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceRecord {
    /// Device id.
    pub device_id: DeviceId,
    /// Display name.
    pub device_name: String,
    /// Platform / type string.
    pub device_type: String,
    /// Ed25519 public key (base64url).
    pub public_key: String,
    /// Derived key id.
    pub key_id: KeyId,
    /// Pairing completion time (ms).
    pub paired_at: i64,
    /// Last request / heartbeat time (ms).
    pub last_seen_at: i64,
    /// Last ACK time (ms).
    pub last_sync_at: i64,
    /// Authorization status.
    pub status: DeviceStatus,
}

/// Client-side pairing record (single server).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingRecord {
    /// Paired server id.
    pub server_id: ServerId,
    /// Server display name.
    pub server_name: String,
    /// Server Ed25519 public key (base64url).
    pub server_public_key: String,
    /// SHA-256 hex of server identity public key.
    pub server_key_fingerprint: String,
    /// SHA-256 hex of TLS certificate DER.
    pub tls_certificate_sha256: String,
    /// This device's id for the pairing.
    pub device_id: DeviceId,
    /// This device's key id.
    pub key_id: KeyId,
    /// Pairing completion time (ms).
    pub paired_at: i64,
    /// Protocol version at pairing time.
    pub protocol_version: u16,
}

/// Device metadata submitted during pairing confirm.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ClientPairingMetadata {
    /// Newly generated device id.
    pub device_id: DeviceId,
    /// Display name.
    pub device_name: String,
    /// Platform / type.
    pub device_type: String,
    /// Ed25519 public key (base64url).
    pub public_key: String,
    /// Key id derived from the public key.
    pub key_id: KeyId,
}

/// Server metadata returned after pairing approval.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ServerPairingMetadata {
    /// Server id.
    pub server_id: ServerId,
    /// Server display name.
    pub server_name: String,
    /// Protocol version.
    pub protocol_version: u16,
    /// Server Ed25519 public key (base64url).
    pub public_key: String,
    /// Identity public key fingerprint.
    pub key_fingerprint: String,
    /// TLS certificate SHA-256 hex.
    pub tls_certificate_sha256: String,
    /// Advertised capabilities.
    pub capabilities: Vec<String>,
}
