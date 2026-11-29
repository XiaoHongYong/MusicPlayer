//! Server pairing manager and client pairing helper.

use crate::constants::{
    PAIRING_APPROVAL_TTL_MS, PAIRING_COMPLETED_RETENTION_MS, PAIRING_METADATA_MAX_BYTES,
    PAIRING_TOTAL_TTL_MS, PASSCODE_MAX_FAILURES, PASSCODE_TTL_MS, PROTOCOL_VERSION,
};
use crate::crypto::identity::{decode_public_key, DeviceIdentity, ServerIdentity};
use crate::crypto::pairing_keys::{
    compute_pair_macs, derive_pairing_confirm_keys, pair_transcript, verify_pair_mac,
    PairConfirmKeys,
};
use crate::crypto::spake2::{ClientSpake2, ServerSpake2, Spake2SharedKey};
use crate::error::{Error, ErrorCode, Result};
use crate::ids::{DeviceId, KeyId, PairingId};
use crate::pairing::passcode::{generate_passcode, validate_passcode};
use crate::pairing::state::PairingState;
use crate::types::device::{
    ClientPairingMetadata, DeviceRecord, DeviceStatus, PairingRecord, ServerPairingMetadata,
};
use crate::util::{b64url_decode, b64url_encode, now_ms, sha256_hex};
use zeroize::Zeroize;

/// Active server-side pairing session (at most one unfinished).
pub struct ServerPairingSession {
    /// Pairing id.
    pub pairing_id: PairingId,
    /// Current state.
    pub state: PairingState,
    /// Creation time (ms).
    pub created_at: i64,
    /// Passcode (cleared after verified/expired).
    passcode: String,
    /// Server SPAKE2 state before join completes.
    spake2: Option<ServerSpake2>,
    /// Client share (raw bytes).
    client_share: Option<Vec<u8>>,
    /// Server share (raw bytes).
    server_share: Option<Vec<u8>>,
    /// Shared key Z (cleared after confirm keys derived).
    shared_key: Option<Spake2SharedKey>,
    /// Confirm keys (cleared after approval mac emitted / complete).
    confirm_keys: Option<PairConfirmKeys>,
    /// Transcript T_pair.
    t_pair: Option<[u8; 32]>,
    /// Failed confirm count.
    confirm_failures: u32,
    /// Verified client metadata (raw JSON bytes for MAC).
    client_metadata_bytes: Option<Vec<u8>>,
    /// Parsed client metadata.
    pub client_metadata: Option<ClientPairingMetadata>,
    /// Server metadata bytes used for s2c MAC (must not be re-serialized).
    server_metadata_bytes: Option<Vec<u8>>,
    /// Server confirm MAC to return on approved status.
    pub server_mac: Option<[u8; 32]>,
    /// When verified/approved.
    verified_at: Option<i64>,
    approved_at: Option<i64>,
    completed_at: Option<i64>,
}

impl ServerPairingSession {
    fn expire_if_needed(&mut self, now: i64) {
        if self.state.is_terminal() {
            return;
        }
        let age = now - self.created_at;
        if age > PAIRING_TOTAL_TTL_MS {
            self.force_expire();
            return;
        }
        match self.state {
            PairingState::Created if age > PASSCODE_TTL_MS => self.force_expire(),
            PairingState::Exchanged if age > PASSCODE_TTL_MS => self.force_expire(),
            PairingState::Verified => {
                if let Some(v) = self.verified_at {
                    if now - v > PAIRING_APPROVAL_TTL_MS {
                        self.force_expire();
                    }
                }
            }
            PairingState::Approved => {
                if let Some(a) = self.approved_at {
                    if now - a > PAIRING_APPROVAL_TTL_MS {
                        self.force_expire();
                    }
                }
            }
            _ => {}
        }
    }

    fn force_expire(&mut self) {
        self.state = PairingState::Expired;
        self.clear_secrets();
    }

    fn clear_secrets(&mut self) {
        self.passcode.zeroize();
        self.spake2 = None;
        self.shared_key = None;
        self.confirm_keys = None;
    }
}

/// Manages the single active pairing session on the server.
pub struct PairingManager {
    session: Option<ServerPairingSession>,
}

impl Default for PairingManager {
    fn default() -> Self {
        Self::new()
    }
}

impl PairingManager {
    /// Create an empty manager.
    pub fn new() -> Self {
        Self { session: None }
    }

    /// Create a new pairing session (invalidates any previous unfinished one).
    pub fn create_session(&mut self, identity: &ServerIdentity) -> Result<(&str, PairingId)> {
        let passcode = generate_passcode();
        let pairing_id = PairingId::generate();
        let spake2 = ServerSpake2::start(&passcode, identity.server_id())?;
        let server_share = spake2.share.clone();
        self.session = Some(ServerPairingSession {
            pairing_id: pairing_id.clone(),
            state: PairingState::Created,
            created_at: now_ms(),
            passcode: passcode.clone(),
            spake2: Some(spake2),
            client_share: None,
            server_share: Some(server_share),
            shared_key: None,
            confirm_keys: None,
            t_pair: None,
            confirm_failures: 0,
            client_metadata_bytes: None,
            client_metadata: None,
            server_metadata_bytes: None,
            server_mac: None,
            verified_at: None,
            approved_at: None,
            completed_at: None,
        });
        // Return passcode for local UI only — never log it.
        let session = self.session.as_ref().unwrap();
        Ok((session.passcode.as_str(), session.pairing_id.clone()))
    }

    /// Current passcode for local UI display, if any.
    pub fn current_passcode(&self) -> Option<&str> {
        self.session.as_ref().and_then(|s| {
            if matches!(s.state, PairingState::Created | PairingState::Exchanged) {
                Some(s.passcode.as_str())
            } else {
                None
            }
        })
    }

    /// Handle `POST /pairing/join`.
    pub fn join(&mut self, client_share_b64: &str) -> Result<(PairingId, String)> {
        let now = now_ms();
        let session = self
            .session
            .as_mut()
            .ok_or_else(|| Error::protocol(ErrorCode::Conflict, "no active pairing session"))?;
        session.expire_if_needed(now);
        if session.state == PairingState::Expired {
            return Err(Error::protocol(ErrorCode::Conflict, "pairing expired"));
        }

        let client_share = b64url_decode(client_share_b64)?;

        match session.state {
            PairingState::Created => {
                let spake2 = session
                    .spake2
                    .take()
                    .ok_or_else(|| Error::InvalidState("missing spake2".into()))?;
                let server_share = session
                    .server_share
                    .clone()
                    .ok_or_else(|| Error::InvalidState("missing server share".into()))?;
                let shared = spake2.finish(&client_share)?;
                let t_pair = pair_transcript(&session.pairing_id, &client_share, &server_share);
                let keys = derive_pairing_confirm_keys(shared.as_bytes(), &t_pair)?;
                session.client_share = Some(client_share);
                session.shared_key = None; // Z cleared after deriving confirm keys
                session.confirm_keys = Some(keys);
                session.t_pair = Some(t_pair);
                session.state = PairingState::Exchanged;
                Ok((
                    session.pairing_id.clone(),
                    b64url_encode(&server_share),
                ))
            }
            PairingState::Exchanged
            | PairingState::Verified
            | PairingState::Approved
            | PairingState::Completed => {
                // Idempotent retry with same share.
                let existing = session
                    .client_share
                    .as_ref()
                    .ok_or_else(|| Error::InvalidState("missing client share".into()))?;
                if existing.as_slice() != client_share.as_slice() {
                    return Err(Error::protocol(
                        ErrorCode::Conflict,
                        "pairing already joined with different share",
                    ));
                }
                let server_share = session
                    .server_share
                    .as_ref()
                    .ok_or_else(|| Error::InvalidState("missing server share".into()))?;
                Ok((
                    session.pairing_id.clone(),
                    b64url_encode(server_share),
                ))
            }
            _ => Err(Error::protocol(
                ErrorCode::Conflict,
                "pairing session not joinable",
            )),
        }
    }

    /// Handle `POST /pairing/confirm`.
    pub fn confirm(&mut self, pairing_id: &PairingId, metadata_b64: &str, mac_b64: &str) -> Result<()> {
        let now = now_ms();
        let session = self
            .session
            .as_mut()
            .ok_or_else(|| Error::protocol(ErrorCode::NotFound, "no pairing session"))?;
        session.expire_if_needed(now);
        if &session.pairing_id != pairing_id {
            return Err(Error::protocol(ErrorCode::NotFound, "unknown pairing_id"));
        }
        if session.state != PairingState::Exchanged {
            return Err(Error::protocol(
                ErrorCode::Conflict,
                "pairing not awaiting confirm",
            ));
        }

        let metadata_bytes = b64url_decode(metadata_b64)?;
        if metadata_bytes.len() > PAIRING_METADATA_MAX_BYTES {
            return Err(Error::protocol(
                ErrorCode::PayloadTooLarge,
                "metadata too large",
            ));
        }
        let mac = b64url_decode(mac_b64)?;

        let keys = session
            .confirm_keys
            .as_ref()
            .ok_or_else(|| Error::InvalidState("missing confirm keys".into()))?;
        let t_pair = session
            .t_pair
            .ok_or_else(|| Error::InvalidState("missing t_pair".into()))?;
        let (expected_c2s, _) = compute_pair_macs(keys, &t_pair, &metadata_bytes)?;

        if !verify_pair_mac(&expected_c2s, &mac) {
            session.confirm_failures += 1;
            if session.confirm_failures >= PASSCODE_MAX_FAILURES {
                session.force_expire();
            }
            return Err(Error::protocol(
                ErrorCode::PairingFailed,
                "pairing failed",
            ));
        }

        let meta: ClientPairingMetadata = serde_json::from_slice(&metadata_bytes)?;
        // Validate key_id matches public key.
        let pk = decode_public_key(&meta.public_key)?;
        let expected_kid = KeyId::from_public_key(&pk);
        if meta.key_id != expected_kid {
            return Err(Error::protocol(
                ErrorCode::PairingFailed,
                "pairing failed",
            ));
        }

        session.client_metadata_bytes = Some(metadata_bytes);
        session.client_metadata = Some(meta);
        session.verified_at = Some(now);
        session.state = PairingState::Verified;
        session.passcode.zeroize();
        Ok(())
    }

    /// Local admin approves the pending device.
    pub fn approve(&mut self, identity: &ServerIdentity) -> Result<PairingApproveResult> {
        let now = now_ms();
        let session = self
            .session
            .as_mut()
            .ok_or_else(|| Error::InvalidState("no pairing session".into()))?;
        session.expire_if_needed(now);
        if session.state != PairingState::Verified {
            return Err(Error::InvalidState("pairing not verified".into()));
        }
        let client = session
            .client_metadata
            .as_ref()
            .ok_or_else(|| Error::InvalidState("missing client metadata".into()))?
            .clone();

        let server_meta = ServerPairingMetadata {
            server_id: identity.server_id().clone(),
            server_name: identity.server_name().to_string(),
            protocol_version: PROTOCOL_VERSION,
            public_key: identity.public_key_b64(),
            key_fingerprint: identity.key_fingerprint(),
            tls_certificate_sha256: identity.tls_fingerprint(),
            capabilities: crate::constants::DEFAULT_CAPABILITIES
                .iter()
                .map(|s| (*s).to_string())
                .collect(),
        };
        let server_metadata_bytes = serde_json::to_vec(&server_meta)?;
        let keys = session
            .confirm_keys
            .as_ref()
            .ok_or_else(|| Error::InvalidState("missing confirm keys".into()))?;
        let t_pair = session
            .t_pair
            .ok_or_else(|| Error::InvalidState("missing t_pair".into()))?;
        let (_, mac_s2c) = compute_pair_macs(keys, &t_pair, &server_metadata_bytes)?;

        session.server_metadata_bytes = Some(server_metadata_bytes.clone());
        session.server_mac = Some(mac_s2c);
        session.approved_at = Some(now);
        session.state = PairingState::Approved;

        Ok(PairingApproveResult {
            client,
            server_metadata_b64: b64url_encode(&server_metadata_bytes),
            server_mac_b64: b64url_encode(&mac_s2c),
        })
    }

    /// Local admin rejects the pending device.
    pub fn reject(&mut self) -> Result<()> {
        let session = self
            .session
            .as_mut()
            .ok_or_else(|| Error::InvalidState("no pairing session".into()))?;
        if session.state != PairingState::Verified {
            return Err(Error::InvalidState("pairing not verified".into()));
        }
        session.state = PairingState::Rejected;
        session.clear_secrets();
        Ok(())
    }

    /// Cancel the active session.
    pub fn cancel(&mut self, pairing_id: Option<&PairingId>) -> Result<()> {
        let session = self
            .session
            .as_mut()
            .ok_or_else(|| Error::protocol(ErrorCode::NotFound, "no pairing session"))?;
        if let Some(pid) = pairing_id {
            if &session.pairing_id != pid {
                return Err(Error::protocol(ErrorCode::NotFound, "unknown pairing_id"));
            }
        }
        if session.state.is_terminal() && session.state != PairingState::Completed {
            return Ok(());
        }
        session.state = PairingState::Cancelled;
        session.clear_secrets();
        Ok(())
    }

    /// Status for the client poll.
    pub fn status(&mut self, pairing_id: &PairingId) -> Result<PairingStatusView> {
        let now = now_ms();
        let session = self
            .session
            .as_mut()
            .ok_or_else(|| Error::protocol(ErrorCode::NotFound, "no pairing session"))?;
        session.expire_if_needed(now);
        if &session.pairing_id != pairing_id {
            return Err(Error::protocol(ErrorCode::NotFound, "unknown pairing_id"));
        }

        let view = match session.state {
            PairingState::Approved => PairingStatusView::Approved {
                metadata_b64: b64url_encode(
                    session
                        .server_metadata_bytes
                        .as_ref()
                        .ok_or_else(|| Error::InvalidState("missing server metadata".into()))?,
                ),
                mac_b64: b64url_encode(
                    session
                        .server_mac
                        .as_ref()
                        .ok_or_else(|| Error::InvalidState("missing server mac".into()))?,
                ),
            },
            other => PairingStatusView::State {
                state: other.status_wire().to_string(),
            },
        };
        Ok(view)
    }

    /// Complete pairing and produce a device record.
    pub fn complete(&mut self, pairing_id: &PairingId) -> Result<DeviceRecord> {
        let now = now_ms();
        let session = self
            .session
            .as_mut()
            .ok_or_else(|| Error::protocol(ErrorCode::NotFound, "no pairing session"))?;
        session.expire_if_needed(now);
        if &session.pairing_id != pairing_id {
            return Err(Error::protocol(ErrorCode::NotFound, "unknown pairing_id"));
        }

        if session.state == PairingState::Completed {
            let meta = session
                .client_metadata
                .as_ref()
                .ok_or_else(|| Error::InvalidState("missing client metadata".into()))?;
            return Ok(device_record_from_meta(meta, session.completed_at.unwrap_or(now)));
        }
        if session.state != PairingState::Approved {
            return Err(Error::protocol(
                ErrorCode::Conflict,
                "pairing not approved",
            ));
        }

        let meta = session
            .client_metadata
            .as_ref()
            .ok_or_else(|| Error::InvalidState("missing client metadata".into()))?
            .clone();
        let record = device_record_from_meta(&meta, now);
        session.state = PairingState::Completed;
        session.completed_at = Some(now);
        session.clear_secrets();
        Ok(record)
    }

    /// Drop completed sessions older than retention.
    pub fn gc(&mut self) {
        let now = now_ms();
        if let Some(session) = &self.session {
            if session.state == PairingState::Completed {
                if let Some(done) = session.completed_at {
                    if now - done > PAIRING_COMPLETED_RETENTION_MS {
                        self.session = None;
                    }
                }
            } else if session.state.is_terminal() {
                // Keep rejected/expired briefly is optional; drop immediately.
                self.session = None;
            }
        }
    }

    /// Borrow the active session.
    pub fn session(&self) -> Option<&ServerPairingSession> {
        self.session.as_ref()
    }
}

fn device_record_from_meta(meta: &ClientPairingMetadata, now: i64) -> DeviceRecord {
    DeviceRecord {
        device_id: meta.device_id.clone(),
        device_name: meta.device_name.clone(),
        device_type: meta.device_type.clone(),
        public_key: meta.public_key.clone(),
        key_id: meta.key_id.clone(),
        paired_at: now,
        last_seen_at: now,
        last_sync_at: now,
        status: DeviceStatus::Active,
    }
}

/// Result returned to local UI after approval.
#[derive(Debug, Clone)]
pub struct PairingApproveResult {
    /// Pending client metadata.
    pub client: ClientPairingMetadata,
    /// Server metadata base64url (raw JSON bytes).
    pub server_metadata_b64: String,
    /// Server confirmation MAC base64url.
    pub server_mac_b64: String,
}

/// Client-visible pairing status.
#[derive(Debug, Clone)]
pub enum PairingStatusView {
    /// Non-approved state.
    State {
        /// Wire state string.
        state: String,
    },
    /// Approved with server metadata + MAC.
    Approved {
        /// Server metadata base64url.
        metadata_b64: String,
        /// Server MAC base64url.
        mac_b64: String,
    },
}

/// Client-side pairing orchestrator.
pub struct ClientPairing {
    identity: DeviceIdentity,
    server_id: crate::ids::ServerId,
    expected_key_fp: String,
    expected_tls_fp: String,
    spake2: Option<ClientSpake2>,
    pairing_id: Option<PairingId>,
    client_share: Option<Vec<u8>>,
    server_share: Option<Vec<u8>>,
    confirm_keys: Option<PairConfirmKeys>,
    t_pair: Option<[u8; 32]>,
    device_name: String,
    device_type: String,
}

impl ClientPairing {
    /// Begin client pairing after the user selects a server and enters the passcode.
    pub fn start(
        passcode: &str,
        server_id: crate::ids::ServerId,
        expected_key_fp: impl Into<String>,
        expected_tls_fp: impl Into<String>,
        device_name: impl Into<String>,
        device_type: impl Into<String>,
    ) -> Result<(Self, String)> {
        if !validate_passcode(passcode) {
            return Err(Error::protocol(
                ErrorCode::BadRequest,
                "invalid passcode format",
            ));
        }
        let identity = DeviceIdentity::generate();
        let spake2 = ClientSpake2::start(passcode, &server_id)?;
        let share_b64 = b64url_encode(&spake2.share);
        Ok((
            Self {
                identity,
                server_id,
                expected_key_fp: expected_key_fp.into(),
                expected_tls_fp: expected_tls_fp.into(),
                client_share: Some(spake2.share.clone()),
                spake2: Some(spake2),
                pairing_id: None,
                server_share: None,
                confirm_keys: None,
                t_pair: None,
                device_name: device_name.into(),
                device_type: device_type.into(),
            },
            share_b64,
        ))
    }

    /// Process join response and build confirm request.
    pub fn on_join_response(
        &mut self,
        pairing_id: PairingId,
        server_share_b64: &str,
    ) -> Result<(String, String)> {
        let server_share = b64url_decode(server_share_b64)?;
        let spake2 = self
            .spake2
            .take()
            .ok_or_else(|| Error::InvalidState("spake2 already finished".into()))?;
        let client_share = self
            .client_share
            .clone()
            .ok_or_else(|| Error::InvalidState("missing client share".into()))?;
        let shared = spake2.finish(&server_share)?;
        let t_pair = pair_transcript(&pairing_id, &client_share, &server_share);
        let keys = derive_pairing_confirm_keys(shared.as_bytes(), &t_pair)?;

        let meta = ClientPairingMetadata {
            device_id: self.identity.device_id().clone(),
            device_name: self.device_name.clone(),
            device_type: self.device_type.clone(),
            public_key: self.identity.public_key_b64(),
            key_id: self.identity.key_id(),
        };
        let metadata_bytes = serde_json::to_vec(&meta)?;
        let (mac_c2s, _) = compute_pair_macs(&keys, &t_pair, &metadata_bytes)?;

        self.pairing_id = Some(pairing_id);
        self.server_share = Some(server_share);
        self.confirm_keys = Some(keys);
        self.t_pair = Some(t_pair);

        Ok((b64url_encode(&metadata_bytes), b64url_encode(&mac_c2s)))
    }

    /// Validate approved status and build the local pairing record.
    pub fn on_approved(
        &mut self,
        metadata_b64: &str,
        mac_b64: &str,
        current_tls_fp: &str,
    ) -> Result<(PairingRecord, DeviceIdentity)> {
        let metadata_bytes = b64url_decode(metadata_b64)?;
        let mac = b64url_decode(mac_b64)?;
        let keys = self
            .confirm_keys
            .as_ref()
            .ok_or_else(|| Error::InvalidState("missing confirm keys".into()))?;
        let t_pair = self
            .t_pair
            .ok_or_else(|| Error::InvalidState("missing t_pair".into()))?;
        let (_, expected_s2c) = compute_pair_macs(keys, &t_pair, &metadata_bytes)?;
        if !verify_pair_mac(&expected_s2c, &mac) {
            return Err(Error::protocol(
                ErrorCode::PairingFailed,
                "server confirmation failed",
            ));
        }

        let meta: ServerPairingMetadata = serde_json::from_slice(&metadata_bytes)?;
        if meta.server_id != self.server_id {
            return Err(Error::protocol(
                ErrorCode::PairingFailed,
                "server_id mismatch",
            ));
        }
        if meta.protocol_version != PROTOCOL_VERSION {
            return Err(Error::protocol(
                ErrorCode::PairingFailed,
                "unsupported protocol version",
            ));
        }
        let pk = decode_public_key(&meta.public_key)?;
        let fp = sha256_hex(&pk);
        if fp != meta.key_fingerprint || fp != self.expected_key_fp {
            return Err(Error::protocol(
                ErrorCode::PairingFailed,
                "key fingerprint mismatch",
            ));
        }
        if meta.tls_certificate_sha256 != current_tls_fp
            || meta.tls_certificate_sha256 != self.expected_tls_fp
        {
            return Err(Error::protocol(
                ErrorCode::PairingFailed,
                "tls fingerprint mismatch",
            ));
        }

        let record = PairingRecord {
            server_id: meta.server_id,
            server_name: meta.server_name,
            server_public_key: meta.public_key,
            server_key_fingerprint: meta.key_fingerprint,
            tls_certificate_sha256: meta.tls_certificate_sha256,
            device_id: self.identity.device_id().clone(),
            key_id: self.identity.key_id(),
            paired_at: now_ms(),
            protocol_version: PROTOCOL_VERSION,
        };

        // Move identity out by reconstructing from exported bytes.
        let device_id = self.identity.device_id().clone();
        let secret = self.identity.secret_key_bytes();
        let identity = DeviceIdentity::from_parts(device_id, secret);
        self.confirm_keys = None;
        Ok((record, identity))
    }

    /// Pairing id after join.
    pub fn pairing_id(&self) -> Option<&PairingId> {
        self.pairing_id.as_ref()
    }

    /// Device id being paired.
    pub fn device_id(&self) -> &DeviceId {
        self.identity.device_id()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn full_pairing_flow() {
        let server = ServerIdentity::generate("Desk").unwrap();
        let mut mgr = PairingManager::new();
        let (passcode, _) = {
            let (pc, pid) = mgr.create_session(&server).unwrap();
            (pc.to_string(), pid)
        };

        let (mut client, client_share) = ClientPairing::start(
            &passcode,
            server.server_id().clone(),
            server.key_fingerprint(),
            server.tls_fingerprint(),
            "Phone",
            "harmonyos",
        )
        .unwrap();

        let (pairing_id, server_share) = mgr.join(&client_share).unwrap();
        let (meta_b64, mac_b64) = client.on_join_response(pairing_id.clone(), &server_share).unwrap();
        mgr.confirm(&pairing_id, &meta_b64, &mac_b64).unwrap();
        let approved = mgr.approve(&server).unwrap();
        let status = mgr.status(&pairing_id).unwrap();
        match status {
            PairingStatusView::Approved {
                metadata_b64,
                mac_b64,
            } => {
                let (record, _id) = client
                    .on_approved(&metadata_b64, &mac_b64, &server.tls_fingerprint())
                    .unwrap();
                assert_eq!(record.server_id, *server.server_id());
                assert_eq!(approved.client.device_id, record.device_id);
            }
            _ => panic!("expected approved"),
        }
        let device = mgr.complete(&pairing_id).unwrap();
        assert_eq!(device.status, DeviceStatus::Active);
        // Idempotent complete
        let device2 = mgr.complete(&pairing_id).unwrap();
        assert_eq!(device.device_id, device2.device_id);
    }
}
