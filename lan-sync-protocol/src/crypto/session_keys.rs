//! Session key derivation and confirmation MACs (§4.2).

use crate::constants::{hkdf_info, AUTH_NONCE_LEN, KEY_LEN, PUBKEY_LEN};
use crate::error::{Error, Result};
use crate::ids::{DeviceId, KeyId, ServerId, SessionId};
use crate::util::{ct_eq, lp, sha256};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use sha2::Sha256;
use zeroize::{Zeroize, ZeroizeOnDrop};

type HmacSha256 = Hmac<Sha256>;

/// Derived directional session secrets.
#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct SessionKeys {
    /// Client → server encryption key.
    pub c2s_key: [u8; KEY_LEN],
    /// Server → client encryption key.
    pub s2c_key: [u8; KEY_LEN],
    /// Client → server confirm key (cleared after handshake).
    pub confirm_c2s: [u8; KEY_LEN],
    /// Server → client confirm key (cleared after handshake).
    pub confirm_s2c: [u8; KEY_LEN],
}

/// Session confirmation MACs.
#[derive(Debug, Clone)]
pub struct SessionMacs {
    /// Client confirmation MAC.
    pub mac_c2s: [u8; KEY_LEN],
    /// Server confirmation MAC.
    pub mac_s2c: [u8; KEY_LEN],
}

/// Build the auth transcript `T` from §4.2.
pub fn auth_transcript(
    server_id: &ServerId,
    device_id: &DeviceId,
    key_id: &KeyId,
    session_id: &SessionId,
    client_ephemeral: &[u8; PUBKEY_LEN],
    server_ephemeral: &[u8; PUBKEY_LEN],
    client_nonce: &[u8; AUTH_NONCE_LEN],
    server_nonce: &[u8; AUTH_NONCE_LEN],
    protocol_version: u16,
) -> Vec<u8> {
    let mut t = Vec::with_capacity(256);
    t.extend_from_slice(crate::constants::AUTH_TRANSCRIPT_LABEL);
    t.push(0x00);
    t.extend_from_slice(&lp(server_id.as_str().as_bytes()));
    t.extend_from_slice(&lp(device_id.as_str().as_bytes()));
    t.extend_from_slice(&lp(key_id.as_str().as_bytes()));
    t.extend_from_slice(&lp(session_id.as_str().as_bytes()));
    t.extend_from_slice(client_ephemeral);
    t.extend_from_slice(server_ephemeral);
    t.extend_from_slice(client_nonce);
    t.extend_from_slice(server_nonce);
    t.extend_from_slice(&protocol_version.to_be_bytes());
    t
}

/// Derive session keys from X25519 shared secret `Z` and transcript `T`.
pub fn derive_session_keys(z: &[u8; 32], transcript: &[u8]) -> Result<SessionKeys> {
    let salt = sha256(transcript);
    let hk = Hkdf::<Sha256>::new(Some(&salt), z);
    Ok(SessionKeys {
        c2s_key: expand(&hk, hkdf_info::SESSION_C2S)?,
        s2c_key: expand(&hk, hkdf_info::SESSION_S2C)?,
        confirm_c2s: expand(&hk, hkdf_info::SESSION_CONFIRM_C2S)?,
        confirm_s2c: expand(&hk, hkdf_info::SESSION_CONFIRM_S2C)?,
    })
}

fn expand(hk: &Hkdf<Sha256>, info: &[u8]) -> Result<[u8; KEY_LEN]> {
    let mut out = [0u8; KEY_LEN];
    hk.expand(info, &mut out)
        .map_err(|_| Error::Crypto("hkdf expand failed".into()))?;
    Ok(out)
}

/// Compute mutual confirmation MACs for the session handshake.
pub fn compute_session_macs(keys: &SessionKeys, transcript: &[u8]) -> Result<SessionMacs> {
    let t_hash = sha256(transcript);
    Ok(SessionMacs {
        mac_c2s: hmac_confirm(&keys.confirm_c2s, &t_hash)?,
        mac_s2c: hmac_confirm(&keys.confirm_s2c, &t_hash)?,
    })
}

fn hmac_confirm(key: &[u8; KEY_LEN], t_hash: &[u8; 32]) -> Result<[u8; KEY_LEN]> {
    let mut mac = HmacSha256::new_from_slice(key)
        .map_err(|_| Error::Crypto("hmac key invalid".into()))?;
    mac.update(b"confirm");
    mac.update(t_hash);
    let result = mac.finalize().into_bytes();
    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&result);
    Ok(out)
}

/// Constant-time MAC comparison.
pub fn verify_mac(expected: &[u8; KEY_LEN], actual: &[u8]) -> bool {
    ct_eq(expected, actual)
}

/// Perform X25519 Diffie-Hellman.
pub fn x25519_shared(
    private: &x25519_dalek::StaticSecret,
    peer_public: &[u8; PUBKEY_LEN],
) -> [u8; 32] {
    let peer = x25519_dalek::PublicKey::from(*peer_public);
    private.diffie_hellman(&peer).to_bytes()
}

/// Generate an ephemeral X25519 keypair.
pub fn generate_x25519() -> (x25519_dalek::StaticSecret, [u8; PUBKEY_LEN]) {
    let secret = x25519_dalek::StaticSecret::random_from_rng(rand::rngs::OsRng);
    let public = x25519_dalek::PublicKey::from(&secret);
    (secret, *public.as_bytes())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::constants::PROTOCOL_VERSION;

    #[test]
    fn both_sides_derive_same_keys() {
        let (c_sec, c_pub) = generate_x25519();
        let (s_sec, s_pub) = generate_x25519();
        let z_c = x25519_shared(&c_sec, &s_pub);
        let z_s = x25519_shared(&s_sec, &c_pub);
        assert_eq!(z_c, z_s);

        let t = auth_transcript(
            &ServerId::generate(),
            &DeviceId::generate(),
            &KeyId::from_public_key(&[1u8; 32]),
            &SessionId::generate(),
            &c_pub,
            &s_pub,
            &[2u8; 32],
            &[3u8; 32],
            PROTOCOL_VERSION,
        );
        let kc = derive_session_keys(&z_c, &t).unwrap();
        let ks = derive_session_keys(&z_s, &t).unwrap();
        assert_eq!(kc.c2s_key, ks.c2s_key);
        assert_eq!(kc.s2c_key, ks.s2c_key);
        let mc = compute_session_macs(&kc, &t).unwrap();
        let ms = compute_session_macs(&ks, &t).unwrap();
        assert_eq!(mc.mac_c2s, ms.mac_c2s);
        assert_eq!(mc.mac_s2c, ms.mac_s2c);
    }
}
