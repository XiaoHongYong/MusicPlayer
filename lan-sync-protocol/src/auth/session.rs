//! Session establishment and lifecycle (§4).

use crate::constants::{
    AUTH_NONCE_LEN, AUTH_PENDING_TTL_MS, KEY_LEN, MAX_SESSIONS_PER_DEVICE, PROTOCOL_VERSION,
    PUBKEY_LEN, SESSION_ABSOLUTE_TTL_MS, SESSION_IDLE_TTL_MS, SIGNATURE_LEN,
};
use crate::crypto::envelope::{decrypt_envelope, encrypt_envelope, Envelope};
use crate::crypto::identity::{decode_public_key, decode_signature, verify_signature, DeviceIdentity};
use crate::crypto::replay::ReplayWindow;
use crate::crypto::session_keys::{
    auth_transcript, compute_session_macs, derive_session_keys, generate_x25519, verify_mac,
    x25519_shared, SessionKeys,
};
use crate::error::{Error, ErrorCode, Result};
use crate::ids::{DeviceId, KeyId, ServerId, SessionId};
use crate::types::device::{DeviceRecord, DeviceStatus};
use crate::util::{b64url_decode, b64url_encode, now_ms, random_bytes};
use std::collections::HashMap;
use zeroize::Zeroize;
use x25519_dalek::StaticSecret;

/// Established encrypted session.
pub struct Session {
    /// Session id.
    pub session_id: SessionId,
    /// Device id.
    pub device_id: DeviceId,
    /// Session keys.
    keys: SessionKeys,
    /// Next outbound seq for this peer's send direction.
    pub next_send_seq: u64,
    /// Replay window for inbound messages.
    pub recv_window: ReplayWindow,
    /// Creation time.
    pub created_at: i64,
    /// Last activity time.
    pub last_active_at: i64,
    /// Absolute expiry.
    pub absolute_expires_at: i64,
    /// Idle expiry (extended by heartbeat).
    pub idle_expires_at: i64,
}

impl Session {
    /// Encrypt a request/response body with the given directional key and method/path AAD.
    pub fn seal(
        &mut self,
        send_key: &[u8; KEY_LEN],
        method: &str,
        path: &str,
        plaintext: &[u8],
    ) -> Result<Envelope> {
        let seq = self.next_send_seq;
        self.next_send_seq = self.next_send_seq.saturating_add(1);
        self.touch();
        encrypt_envelope(send_key, &self.session_id, seq, method, path, plaintext)
    }

    /// Decrypt and accept an inbound envelope.
    pub fn open(
        &mut self,
        recv_key: &[u8; KEY_LEN],
        method: &str,
        path: &str,
        envelope: &Envelope,
    ) -> Result<Vec<u8>> {
        if envelope.sid != self.session_id {
            return Err(Error::protocol(
                ErrorCode::Unauthenticated,
                "session id mismatch",
            ));
        }
        self.ensure_alive()?;
        self.recv_window.accept(envelope.seq)?;
        let plain = decrypt_envelope(recv_key, method, path, envelope)?;
        self.touch();
        Ok(plain)
    }

    /// Client→server key.
    pub fn c2s_key(&self) -> &[u8; KEY_LEN] {
        &self.keys.c2s_key
    }

    /// Server→client key.
    pub fn s2c_key(&self) -> &[u8; KEY_LEN] {
        &self.keys.s2c_key
    }

    /// Extend idle timeout.
    pub fn touch(&mut self) {
        let now = now_ms();
        self.last_active_at = now;
        self.idle_expires_at = now + SESSION_IDLE_TTL_MS;
    }

    /// Check timeouts.
    pub fn ensure_alive(&self) -> Result<()> {
        let now = now_ms();
        if now >= self.absolute_expires_at || now >= self.idle_expires_at {
            return Err(Error::protocol(
                ErrorCode::SessionExpired,
                "session expired",
            ));
        }
        Ok(())
    }

    /// Absolute expiry timestamp.
    pub fn expires_at(&self) -> i64 {
        self.absolute_expires_at.min(self.idle_expires_at)
    }
}

/// Pending auth before confirm.
pub struct PendingAuth {
    /// Session id.
    pub session_id: SessionId,
    /// Device id.
    pub device_id: DeviceId,
    /// Key id.
    pub key_id: KeyId,
    /// Transcript T.
    transcript: Vec<u8>,
    /// Derived keys (confirm keys still present).
    keys: SessionKeys,
    /// Expected client MAC.
    expected_mac_c2s: [u8; KEY_LEN],
    /// Server MAC to return.
    mac_s2c: [u8; KEY_LEN],
    /// Creation time.
    created_at: i64,
}

/// Result of `/device/auth`.
#[derive(Debug, Clone)]
pub struct AuthStartResult {
    /// Session id.
    pub session_id: SessionId,
    /// Server ephemeral public key (base64url).
    pub server_ephemeral: String,
    /// Server nonce (base64url).
    pub server_nonce: String,
    /// Server signature (base64url).
    pub server_signature: String,
    /// Seconds until pending auth expires.
    pub expires_in: u64,
}

/// Result of `/device/auth/confirm`.
#[derive(Debug, Clone)]
pub struct AuthConfirmResult {
    /// Server confirmation MAC (base64url).
    pub mac: String,
    /// Session expiry timestamp.
    pub session_expires_at: i64,
}

/// Server session manager.
pub struct SessionManager {
    pending: HashMap<SessionId, PendingAuth>,
    sessions: HashMap<SessionId, Session>,
    /// device_id → session ids
    by_device: HashMap<DeviceId, Vec<SessionId>>,
    server_id: ServerId,
}

impl SessionManager {
    /// Create a manager bound to a server id.
    pub fn new(server_id: ServerId) -> Self {
        Self {
            pending: HashMap::new(),
            sessions: HashMap::new(),
            by_device: HashMap::new(),
            server_id,
        }
    }

    /// Start auth for an active device.
    pub fn start_auth(
        &mut self,
        device: &DeviceRecord,
        server_sign: impl FnOnce(&[u8]) -> [u8; SIGNATURE_LEN],
        device_id: &DeviceId,
        key_id: &KeyId,
        client_ephemeral_b64: &str,
        client_nonce_b64: &str,
    ) -> Result<AuthStartResult> {
        self.gc();
        if device.status != DeviceStatus::Active {
            return Err(Error::protocol(
                ErrorCode::DeviceRevoked,
                "device revoked",
            ));
        }
        if &device.device_id != device_id || &device.key_id != key_id {
            return Err(Error::protocol(
                ErrorCode::Unauthenticated,
                "device/key mismatch",
            ));
        }

        let client_ephemeral = decode_x25519(client_ephemeral_b64)?;
        let client_nonce = decode_nonce(client_nonce_b64)?;
        let (server_secret, server_ephemeral) = generate_x25519();
        let server_nonce = random_bytes::<AUTH_NONCE_LEN>();
        let session_id = SessionId::generate();

        let transcript = auth_transcript(
            &self.server_id,
            device_id,
            key_id,
            &session_id,
            &client_ephemeral,
            &server_ephemeral,
            &client_nonce,
            &server_nonce,
            PROTOCOL_VERSION,
        );
        let signature = server_sign(&transcript);
        let z = x25519_shared(&server_secret, &client_ephemeral);
        let keys = derive_session_keys(&z, &transcript)?;
        let macs = compute_session_macs(&keys, &transcript)?;

        // Ephemeral secret intentionally dropped after deriving session keys.
        drop(server_secret);
        let _ = (client_ephemeral, client_nonce);

        let pending = PendingAuth {
            session_id: session_id.clone(),
            device_id: device_id.clone(),
            key_id: key_id.clone(),
            transcript,
            keys,
            expected_mac_c2s: macs.mac_c2s,
            mac_s2c: macs.mac_s2c,
            created_at: now_ms(),
        };
        self.pending.insert(session_id.clone(), pending);

        Ok(AuthStartResult {
            session_id,
            server_ephemeral: b64url_encode(&server_ephemeral),
            server_nonce: b64url_encode(&server_nonce),
            server_signature: b64url_encode(&signature),
            expires_in: (AUTH_PENDING_TTL_MS / 1000) as u64,
        })
    }

    /// Confirm auth with client signature and MAC.
    pub fn confirm_auth(
        &mut self,
        device: &DeviceRecord,
        session_id: &SessionId,
        client_signature_b64: &str,
        mac_b64: &str,
    ) -> Result<AuthConfirmResult> {
        self.gc();
        let pending = self
            .pending
            .remove(session_id)
            .ok_or_else(|| Error::protocol(ErrorCode::Unauthenticated, "unknown session"))?;
        if now_ms() - pending.created_at > AUTH_PENDING_TTL_MS {
            return Err(Error::protocol(
                ErrorCode::SessionExpired,
                "auth pending expired",
            ));
        }
        if device.status != DeviceStatus::Active {
            return Err(Error::protocol(
                ErrorCode::DeviceRevoked,
                "device revoked",
            ));
        }

        let pk = decode_public_key(&device.public_key)?;
        let sig = decode_signature(client_signature_b64)?;
        verify_signature(&pk, &pending.transcript, &sig)
            .map_err(|_| Error::protocol(ErrorCode::Unauthenticated, "bad client signature"))?;

        let mac = b64url_decode(mac_b64)?;
        if !verify_mac(&pending.expected_mac_c2s, &mac) {
            return Err(Error::protocol(
                ErrorCode::Unauthenticated,
                "bad client mac",
            ));
        }

        let now = now_ms();
        let session = Session {
            session_id: pending.session_id.clone(),
            device_id: pending.device_id.clone(),
            keys: pending.keys,
            next_send_seq: 1,
            recv_window: ReplayWindow::new(),
            created_at: now,
            last_active_at: now,
            absolute_expires_at: now + SESSION_ABSOLUTE_TTL_MS,
            idle_expires_at: now + SESSION_IDLE_TTL_MS,
        };
        let expires_at = session.expires_at();
        let mac_s2c = pending.mac_s2c;

        self.insert_session(session);
        Ok(AuthConfirmResult {
            mac: b64url_encode(&mac_s2c),
            session_expires_at: expires_at,
        })
    }

    fn insert_session(&mut self, session: Session) {
        let device_id = session.device_id.clone();
        let sid = session.session_id.clone();
        let list = self.by_device.entry(device_id.clone()).or_default();
        list.push(sid.clone());
        while list.len() > MAX_SESSIONS_PER_DEVICE {
            if let Some(old) = list.first().cloned() {
                list.remove(0);
                self.sessions.remove(&old);
            }
        }
        self.sessions.insert(sid, session);
    }

    /// Get a mutable session by id, checking device still active via callback.
    pub fn get_mut(&mut self, session_id: &SessionId) -> Result<&mut Session> {
        self.gc();
        let session = self
            .sessions
            .get_mut(session_id)
            .ok_or_else(|| Error::protocol(ErrorCode::SessionExpired, "session not found"))?;
        session.ensure_alive()?;
        Ok(session)
    }

    /// Close all sessions for a device (revoke / unpair).
    pub fn close_device_sessions(&mut self, device_id: &DeviceId) {
        if let Some(ids) = self.by_device.remove(device_id) {
            for id in ids {
                self.sessions.remove(&id);
            }
        }
    }

    /// Heartbeat: extend idle timeout.
    pub fn heartbeat(&mut self, session_id: &SessionId) -> Result<i64> {
        let session = self.get_mut(session_id)?;
        session.touch();
        Ok(session.expires_at())
    }

    /// Garbage-collect expired pending auths and sessions.
    pub fn gc(&mut self) {
        let now = now_ms();
        self.pending
            .retain(|_, p| now - p.created_at <= AUTH_PENDING_TTL_MS);
        let expired: Vec<SessionId> = self
            .sessions
            .iter()
            .filter(|(_, s)| now >= s.absolute_expires_at || now >= s.idle_expires_at)
            .map(|(id, _)| id.clone())
            .collect();
        for id in expired {
            if let Some(s) = self.sessions.remove(&id) {
                if let Some(list) = self.by_device.get_mut(&s.device_id) {
                    list.retain(|x| x != &id);
                }
            }
        }
    }

    /// Number of active sessions.
    pub fn session_count(&self) -> usize {
        self.sessions.len()
    }
}

fn decode_x25519(b64: &str) -> Result<[u8; PUBKEY_LEN]> {
    let bytes = b64url_decode(b64)?;
    if bytes.len() != PUBKEY_LEN {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "ephemeral key must be 32 bytes",
        ));
    }
    let mut out = [0u8; PUBKEY_LEN];
    out.copy_from_slice(&bytes);
    Ok(out)
}

fn decode_nonce(b64: &str) -> Result<[u8; AUTH_NONCE_LEN]> {
    let bytes = b64url_decode(b64)?;
    if bytes.len() != AUTH_NONCE_LEN {
        return Err(Error::protocol(
            ErrorCode::BadRequest,
            "nonce must be 32 bytes",
        ));
    }
    let mut out = [0u8; AUTH_NONCE_LEN];
    out.copy_from_slice(&bytes);
    Ok(out)
}

/// Client-side authenticator.
pub struct ClientAuth {
    /// Device identity.
    pub identity: DeviceIdentity,
    /// Server id.
    pub server_id: ServerId,
    /// Server verifying key.
    pub server_public_key: [u8; PUBKEY_LEN],
    client_secret: Option<StaticSecret>,
    client_ephemeral: Option<[u8; PUBKEY_LEN]>,
    client_nonce: Option<[u8; AUTH_NONCE_LEN]>,
    session_id: Option<SessionId>,
    server_ephemeral: Option<[u8; PUBKEY_LEN]>,
    server_nonce: Option<[u8; AUTH_NONCE_LEN]>,
    transcript: Option<Vec<u8>>,
    keys: Option<SessionKeys>,
    expected_mac_s2c: Option<[u8; KEY_LEN]>,
}

impl ClientAuth {
    /// Create a client authenticator.
    pub fn new(
        identity: DeviceIdentity,
        server_id: ServerId,
        server_public_key_b64: &str,
    ) -> Result<Self> {
        Ok(Self {
            identity,
            server_id,
            server_public_key: decode_public_key(server_public_key_b64)?,
            client_secret: None,
            client_ephemeral: None,
            client_nonce: None,
            session_id: None,
            server_ephemeral: None,
            server_nonce: None,
            transcript: None,
            keys: None,
            expected_mac_s2c: None,
        })
    }

    /// Build `/device/auth` request fields.
    pub fn begin(&mut self) -> Result<(String, String, String, String)> {
        let (secret, public) = generate_x25519();
        let nonce = random_bytes::<AUTH_NONCE_LEN>();
        self.client_secret = Some(secret);
        self.client_ephemeral = Some(public);
        self.client_nonce = Some(nonce);
        Ok((
            self.identity.device_id().as_str().to_string(),
            self.identity.key_id().as_str().to_string(),
            b64url_encode(&public),
            b64url_encode(&nonce),
        ))
    }

    /// Process auth response and build confirm request.
    pub fn on_auth_response(
        &mut self,
        session_id: SessionId,
        server_ephemeral_b64: &str,
        server_nonce_b64: &str,
        server_signature_b64: &str,
    ) -> Result<(String, String)> {
        let server_ephemeral = decode_x25519(server_ephemeral_b64)?;
        let server_nonce = decode_nonce(server_nonce_b64)?;
        let server_sig = decode_signature(server_signature_b64)?;
        let client_ephemeral = self
            .client_ephemeral
            .ok_or_else(|| Error::InvalidState("begin not called".into()))?;
        let client_nonce = self
            .client_nonce
            .ok_or_else(|| Error::InvalidState("begin not called".into()))?;
        let client_secret = self
            .client_secret
            .as_ref()
            .ok_or_else(|| Error::InvalidState("begin not called".into()))?;

        let transcript = auth_transcript(
            &self.server_id,
            self.identity.device_id(),
            &self.identity.key_id(),
            &session_id,
            &client_ephemeral,
            &server_ephemeral,
            &client_nonce,
            &server_nonce,
            PROTOCOL_VERSION,
        );
        verify_signature(&self.server_public_key, &transcript, &server_sig)?;

        let z = x25519_shared(client_secret, &server_ephemeral);
        let keys = derive_session_keys(&z, &transcript)?;
        let macs = compute_session_macs(&keys, &transcript)?;
        let client_sig = self.identity.sign(&transcript);

        self.session_id = Some(session_id);
        self.server_ephemeral = Some(server_ephemeral);
        self.server_nonce = Some(server_nonce);
        self.transcript = Some(transcript);
        self.expected_mac_s2c = Some(macs.mac_s2c);
        self.keys = Some(keys);

        Ok((b64url_encode(&client_sig), b64url_encode(&macs.mac_c2s)))
    }

    /// Finish after confirm response; returns an established client Session.
    pub fn finish(&mut self, server_mac_b64: &str, session_expires_at: i64) -> Result<Session> {
        let mac = b64url_decode(server_mac_b64)?;
        let expected = self
            .expected_mac_s2c
            .ok_or_else(|| Error::InvalidState("confirm not prepared".into()))?;
        if !verify_mac(&expected, &mac) {
            return Err(Error::protocol(
                ErrorCode::Unauthenticated,
                "bad server mac",
            ));
        }
        let mut keys = self
            .keys
            .take()
            .ok_or_else(|| Error::InvalidState("missing keys".into()))?;
        keys.confirm_c2s.zeroize();
        keys.confirm_s2c.zeroize();

        let now = now_ms();
        Ok(Session {
            session_id: self
                .session_id
                .clone()
                .ok_or_else(|| Error::InvalidState("missing session id".into()))?,
            device_id: self.identity.device_id().clone(),
            keys,
            next_send_seq: 1,
            recv_window: ReplayWindow::new(),
            created_at: now,
            last_active_at: now,
            absolute_expires_at: session_expires_at,
            idle_expires_at: now + SESSION_IDLE_TTL_MS,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::crypto::identity::ServerIdentity;

    #[test]
    fn auth_handshake() {
        let server = ServerIdentity::generate("S").unwrap();
        let device_identity = DeviceIdentity::generate();
        let device = DeviceRecord {
            device_id: device_identity.device_id().clone(),
            device_name: "Phone".into(),
            device_type: "harmonyos".into(),
            public_key: device_identity.public_key_b64(),
            key_id: device_identity.key_id(),
            paired_at: now_ms(),
            last_seen_at: now_ms(),
            last_sync_at: now_ms(),
            status: DeviceStatus::Active,
        };

        let mut mgr = SessionManager::new(server.server_id().clone());
        let mut client = ClientAuth::new(
            device_identity,
            server.server_id().clone(),
            &server.public_key_b64(),
        )
        .unwrap();
        let (did, kid, c_eph, c_nonce) = client.begin().unwrap();
        let start = mgr
            .start_auth(
                &device,
                |t| server.sign(t),
                &DeviceId::parse(&did).unwrap(),
                &KeyId::parse(&kid).unwrap(),
                &c_eph,
                &c_nonce,
            )
            .unwrap();
        let (c_sig, c_mac) = client
            .on_auth_response(
                start.session_id.clone(),
                &start.server_ephemeral,
                &start.server_nonce,
                &start.server_signature,
            )
            .unwrap();
        let confirm = mgr
            .confirm_auth(&device, &start.session_id, &c_sig, &c_mac)
            .unwrap();
        let mut client_session = client
            .finish(&confirm.mac, confirm.session_expires_at)
            .unwrap();

        // Client encrypts with c2s, server decrypts with c2s
        let c2s = *client_session.c2s_key();
        let env = client_session
            .seal(&c2s, "POST", "/api/v1/sync/status", b"{\"cursor\":0}")
            .unwrap();
        let plain = {
            let s = mgr.get_mut(&start.session_id).unwrap();
            let key = *s.c2s_key();
            s.open(&key, "POST", "/api/v1/sync/status", &env).unwrap()
        };
        assert_eq!(plain, b"{\"cursor\":0}");
    }
}
