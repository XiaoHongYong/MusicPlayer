//! SPAKE2-P256 wrapper using pakery (RFC 9382).

use crate::constants::{hkdf_info, SPAKE2_ID_PROVER, SPAKE2_ID_VERIFIER_PREFIX};
use crate::error::{Error, Result};
use crate::ids::ServerId;
use hkdf::Hkdf;
use pakery_core::crypto::{CpaceGroup, Hash};
use pakery_crypto::{P256Group, Sha256Hash, Spake2P256};
use pakery_spake2::{PartyA, PartyAState, PartyB, PartyBState};
use rand_core::UnwrapErr;
use sha2::Sha256;
use zeroize::{Zeroize, ZeroizeOnDrop};

/// SPAKE2 shared session key material (`Z` in the protocol).
#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct Spake2SharedKey(Vec<u8>);

impl Spake2SharedKey {
    /// Borrow key bytes.
    pub fn as_bytes(&self) -> &[u8] {
        &self.0
    }
}

fn password_scalar(passcode: &str) -> Result<<P256Group as CpaceGroup>::Scalar> {
    // Expand the ASCII passcode into 64 wide bytes, then reduce mod n.
    let hk = Hkdf::<Sha256>::new(None, passcode.as_bytes());
    let mut wide = [0u8; 64];
    hk.expand(hkdf_info::SPAKE2_W, &mut wide)
        .map_err(|_| Error::Crypto("spake2 password expand failed".into()))?;
    P256Group::scalar_from_wide_bytes(&wide)
        .map_err(|e| Error::Crypto(format!("spake2 scalar derive: {e}")))
}

fn verifier_id(server_id: &ServerId) -> Vec<u8> {
    format!("{SPAKE2_ID_VERIFIER_PREFIX}{}", server_id.as_str()).into_bytes()
}

fn rng() -> UnwrapErr<getrandom::SysRng> {
    UnwrapErr(getrandom::SysRng)
}

/// Client (prover / Party A) SPAKE2 state.
pub struct ClientSpake2 {
    state: PartyAState<Spake2P256>,
    /// Outgoing share bytes.
    pub share: Vec<u8>,
}

impl ClientSpake2 {
    /// Start SPAKE2 as the client after the user enters the passcode.
    pub fn start(passcode: &str, server_id: &ServerId) -> Result<Self> {
        let w = password_scalar(passcode)?;
        let id_b = verifier_id(server_id);
        let (share, state) = PartyA::<Spake2P256>::start(
            &w,
            SPAKE2_ID_PROVER,
            &id_b,
            &[],
            &mut rng(),
        )
        .map_err(|e| Error::Crypto(format!("spake2 client start: {e}")))?;
        Ok(Self { state, share })
    }

    /// Finish after receiving the server share; returns protocol shared key `Z`.
    pub fn finish(self, server_share: &[u8]) -> Result<Spake2SharedKey> {
        let output = self
            .state
            .finish(server_share)
            .map_err(|e| Error::Crypto(format!("spake2 client finish: {e}")))?;
        // Use Ke (session_key) as Z; LAN Sync applies its own confirmation MACs.
        let key = output.into_session_key();
        Ok(Spake2SharedKey(key.as_bytes().to_vec()))
    }
}

/// Server (verifier / Party B) SPAKE2 state.
pub struct ServerSpake2 {
    state: PartyBState<Spake2P256>,
    /// Outgoing share bytes.
    pub share: Vec<u8>,
}

impl ServerSpake2 {
    /// Start SPAKE2 as the server when creating a pairing session.
    pub fn start(passcode: &str, server_id: &ServerId) -> Result<Self> {
        let w = password_scalar(passcode)?;
        let id_b = verifier_id(server_id);
        let (share, state) = PartyB::<Spake2P256>::start(
            &w,
            SPAKE2_ID_PROVER,
            &id_b,
            &[],
            &mut rng(),
        )
        .map_err(|e| Error::Crypto(format!("spake2 server start: {e}")))?;
        Ok(Self { state, share })
    }

    /// Finish after receiving the client share; returns protocol shared key `Z`.
    pub fn finish(self, client_share: &[u8]) -> Result<Spake2SharedKey> {
        let output = self
            .state
            .finish(client_share)
            .map_err(|e| Error::Crypto(format!("spake2 server finish: {e}")))?;
        let key = output.into_session_key();
        Ok(Spake2SharedKey(key.as_bytes().to_vec()))
    }
}

// Silence unused import warning for Hash trait used via associated constants in docs/tests.
#[allow(dead_code)]
fn _hash_output_size() -> usize {
    Sha256Hash::OUTPUT_SIZE
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::ServerId;

    #[test]
    fn client_server_agree() {
        let server_id = ServerId::generate();
        let passcode = "042891";
        let client = ClientSpake2::start(passcode, &server_id).unwrap();
        let server = ServerSpake2::start(passcode, &server_id).unwrap();
        let client_share = client.share.clone();
        let server_share = server.share.clone();
        let z_c = client.finish(&server_share).unwrap();
        let z_s = server.finish(&client_share).unwrap();
        assert_eq!(z_c.as_bytes(), z_s.as_bytes());
    }

    #[test]
    fn wrong_passcode_diverges() {
        let server_id = ServerId::generate();
        let client = ClientSpake2::start("111111", &server_id).unwrap();
        let server = ServerSpake2::start("222222", &server_id).unwrap();
        let client_share = client.share.clone();
        let server_share = server.share.clone();
        // Finish may succeed cryptographically but keys must differ.
        let z_c = client.finish(&server_share);
        let z_s = server.finish(&client_share);
        match (z_c, z_s) {
            (Ok(a), Ok(b)) => assert_ne!(a.as_bytes(), b.as_bytes()),
            _ => {} // identity-point rejection is also acceptable
        }
    }
}
