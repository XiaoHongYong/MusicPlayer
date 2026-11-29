//! Pairing confirmation key derivation (§3.4).

use crate::constants::{hkdf_info, KEY_LEN};
use crate::error::{Error, Result};
use crate::ids::PairingId;
use crate::util::{ct_eq, lp, sha256};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use sha2::Sha256;
use zeroize::{Zeroize, ZeroizeOnDrop};

type HmacSha256 = Hmac<Sha256>;

/// Pairing confirmation keys (cleared after use).
#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct PairConfirmKeys {
    /// Client → server confirm key.
    pub confirm_c2s: [u8; KEY_LEN],
    /// Server → client confirm key.
    pub confirm_s2c: [u8; KEY_LEN],
}

/// Build `T_pair` transcript.
pub fn pair_transcript(
    pairing_id: &PairingId,
    client_share: &[u8],
    server_share: &[u8],
) -> [u8; 32] {
    let mut buf = Vec::with_capacity(128 + client_share.len() + server_share.len());
    buf.extend_from_slice(crate::constants::PAIR_TRANSCRIPT_LABEL);
    buf.push(0x00);
    buf.extend_from_slice(&lp(pairing_id.as_str().as_bytes()));
    buf.extend_from_slice(&lp(client_share));
    buf.extend_from_slice(&lp(server_share));
    sha256(&buf)
}

/// Derive confirm keys from SPAKE2 shared secret `Z` and `T_pair`.
pub fn derive_pairing_confirm_keys(z: &[u8], t_pair: &[u8; 32]) -> Result<PairConfirmKeys> {
    let hk = Hkdf::<Sha256>::new(Some(t_pair), z);
    let mut confirm_c2s = [0u8; KEY_LEN];
    let mut confirm_s2c = [0u8; KEY_LEN];
    hk.expand(hkdf_info::PAIR_CONFIRM_C2S, &mut confirm_c2s)
        .map_err(|_| Error::Crypto("hkdf expand failed".into()))?;
    hk.expand(hkdf_info::PAIR_CONFIRM_S2C, &mut confirm_s2c)
        .map_err(|_| Error::Crypto("hkdf expand failed".into()))?;
    Ok(PairConfirmKeys {
        confirm_c2s,
        confirm_s2c,
    })
}

/// Compute client and server confirmation MACs over raw metadata bytes.
pub fn compute_pair_macs(
    keys: &PairConfirmKeys,
    t_pair: &[u8; 32],
    metadata_bytes: &[u8],
) -> Result<([u8; KEY_LEN], [u8; KEY_LEN])> {
    let mac_c2s = hmac_pair(&keys.confirm_c2s, b"client-confirm", t_pair, metadata_bytes)?;
    let mac_s2c = hmac_pair(&keys.confirm_s2c, b"server-confirm", t_pair, metadata_bytes)?;
    Ok((mac_c2s, mac_s2c))
}

fn hmac_pair(
    key: &[u8; KEY_LEN],
    label: &[u8],
    t_pair: &[u8; 32],
    metadata_bytes: &[u8],
) -> Result<[u8; KEY_LEN]> {
    let mut mac = HmacSha256::new_from_slice(key)
        .map_err(|_| Error::Crypto("hmac key invalid".into()))?;
    mac.update(label);
    mac.update(t_pair);
    mac.update(metadata_bytes);
    let result = mac.finalize().into_bytes();
    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&result);
    Ok(out)
}

/// Constant-time MAC verification.
pub fn verify_pair_mac(expected: &[u8; KEY_LEN], actual: &[u8]) -> bool {
    ct_eq(expected, actual)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pair_macs_deterministic() {
        let z = [5u8; 32];
        let pid = PairingId::generate();
        let t = pair_transcript(&pid, b"client", b"server");
        let keys = derive_pairing_confirm_keys(&z, &t).unwrap();
        let meta = br#"{"device_id":"x"}"#;
        let (a1, b1) = compute_pair_macs(&keys, &t, meta).unwrap();
        let (a2, b2) = compute_pair_macs(&keys, &t, meta).unwrap();
        assert_eq!(a1, a2);
        assert_eq!(b1, b2);
        assert_ne!(a1, b1);
    }
}
