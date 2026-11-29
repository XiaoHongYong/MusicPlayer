//! Long-term Ed25519 identities and server TLS material.

use crate::constants::{PUBKEY_LEN, SIGNATURE_LEN};
use crate::error::{Error, Result};
use crate::ids::{DeviceId, KeyId, ServerId};
use crate::util::{b64url_decode, b64url_encode, sha256_hex};
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use rand::rngs::OsRng;
use zeroize::Zeroize;

/// Raw 32-byte verifying key.
pub type VerifyingKeyBytes = [u8; PUBKEY_LEN];

/// Client device identity keypair.
pub struct DeviceIdentity {
    device_id: DeviceId,
    signing_key: SigningKey,
}

impl Drop for DeviceIdentity {
    fn drop(&mut self) {
        let mut secret = self.signing_key.to_bytes();
        secret.zeroize();
    }
}

impl DeviceIdentity {
    /// Generate a fresh device identity for a new pairing.
    pub fn generate() -> Self {
        let signing_key = SigningKey::generate(&mut OsRng);
        Self {
            device_id: DeviceId::generate(),
            signing_key,
        }
    }

    /// Restore from stored secret key bytes and device id.
    pub fn from_parts(device_id: DeviceId, secret_key: [u8; 32]) -> Self {
        Self {
            device_id,
            signing_key: SigningKey::from_bytes(&secret_key),
        }
    }

    /// Device id associated with this identity.
    pub fn device_id(&self) -> &DeviceId {
        &self.device_id
    }

    /// Key id derived from the public key.
    pub fn key_id(&self) -> KeyId {
        KeyId::from_public_key(&self.verifying_key_bytes())
    }

    /// Public verifying key bytes.
    pub fn verifying_key_bytes(&self) -> VerifyingKeyBytes {
        self.signing_key.verifying_key().to_bytes()
    }

    /// Public key as base64url.
    pub fn public_key_b64(&self) -> String {
        b64url_encode(&self.verifying_key_bytes())
    }

    /// Export secret key bytes for secure storage.
    pub fn secret_key_bytes(&self) -> [u8; 32] {
        self.signing_key.to_bytes()
    }

    /// Sign a message with Ed25519.
    pub fn sign(&self, message: &[u8]) -> [u8; SIGNATURE_LEN] {
        self.signing_key.sign(message).to_bytes()
    }
}

/// Server long-term identity and self-signed TLS certificate.
pub struct ServerIdentity {
    server_id: ServerId,
    server_name: String,
    signing_key: SigningKey,
    /// PEM-encoded certificate.
    tls_cert_pem: String,
    /// PEM-encoded TLS private key.
    tls_key_pem: String,
    /// DER-encoded certificate for fingerprinting.
    tls_cert_der: Vec<u8>,
}

impl ServerIdentity {
    /// Generate a new server identity and 10-year self-signed TLS certificate.
    pub fn generate(server_name: impl Into<String>) -> Result<Self> {
        let server_name = server_name.into();
        let server_id = ServerId::generate();
        let signing_key = SigningKey::generate(&mut OsRng);
        let (tls_cert_pem, tls_key_pem, tls_cert_der) =
            Self::generate_tls_cert(&server_id, &server_name)?;
        Ok(Self {
            server_id,
            server_name,
            signing_key,
            tls_cert_pem,
            tls_key_pem,
            tls_cert_der,
        })
    }

    /// Restore from persisted components.
    pub fn from_parts(
        server_id: ServerId,
        server_name: String,
        secret_key: [u8; 32],
        tls_cert_pem: String,
        tls_key_pem: String,
        tls_cert_der: Vec<u8>,
    ) -> Self {
        Self {
            server_id,
            server_name,
            signing_key: SigningKey::from_bytes(&secret_key),
            tls_cert_pem,
            tls_key_pem,
            tls_cert_der,
        }
    }

    fn generate_tls_cert(server_id: &ServerId, server_name: &str) -> Result<(String, String, Vec<u8>)> {
        let mut params = rcgen::CertificateParams::new(vec![server_name.to_string()])?;
        params
            .distinguished_name
            .push(rcgen::DnType::CommonName, server_name);
        params.distinguished_name.push(
            rcgen::DnType::OrganizationalUnitName,
            format!("server_id={}", server_id.as_str()),
        );
        // 10 years
        let now = rcgen::date_time_ymd(2024, 1, 1);
        params.not_before = now;
        params.not_after = rcgen::date_time_ymd(2034, 1, 1);
        params.key_usages = vec![
            rcgen::KeyUsagePurpose::DigitalSignature,
            rcgen::KeyUsagePurpose::KeyEncipherment,
        ];
        params.extended_key_usages = vec![rcgen::ExtendedKeyUsagePurpose::ServerAuth];

        let key_pair = rcgen::KeyPair::generate()?;
        let cert = params.self_signed(&key_pair)?;
        Ok((
            cert.pem(),
            key_pair.serialize_pem(),
            cert.der().as_ref().to_vec(),
        ))
    }

    /// Server id.
    pub fn server_id(&self) -> &ServerId {
        &self.server_id
    }

    /// Display name.
    pub fn server_name(&self) -> &str {
        &self.server_name
    }

    /// Update display name (does not rotate keys/certs).
    pub fn set_server_name(&mut self, name: impl Into<String>) {
        self.server_name = name.into();
    }

    /// Identity public key bytes.
    pub fn verifying_key_bytes(&self) -> VerifyingKeyBytes {
        self.signing_key.verifying_key().to_bytes()
    }

    /// Identity public key base64url.
    pub fn public_key_b64(&self) -> String {
        b64url_encode(&self.verifying_key_bytes())
    }

    /// SHA-256 hex of the identity public key.
    pub fn key_fingerprint(&self) -> String {
        sha256_hex(&self.verifying_key_bytes())
    }

    /// SHA-256 hex of the TLS certificate DER.
    pub fn tls_fingerprint(&self) -> String {
        sha256_hex(&self.tls_cert_der)
    }

    /// TLS certificate PEM.
    pub fn tls_cert_pem(&self) -> &str {
        &self.tls_cert_pem
    }

    /// TLS private key PEM.
    pub fn tls_key_pem(&self) -> &str {
        &self.tls_key_pem
    }

    /// TLS certificate DER bytes.
    pub fn tls_cert_der(&self) -> &[u8] {
        &self.tls_cert_der
    }

    /// Export identity secret key for secure storage.
    pub fn secret_key_bytes(&self) -> [u8; 32] {
        self.signing_key.to_bytes()
    }

    /// Sign a message with the identity key.
    pub fn sign(&self, message: &[u8]) -> [u8; SIGNATURE_LEN] {
        self.signing_key.sign(message).to_bytes()
    }
}

/// Verify an Ed25519 signature against a raw public key.
pub fn verify_signature(
    public_key: &VerifyingKeyBytes,
    message: &[u8],
    signature: &[u8; SIGNATURE_LEN],
) -> Result<()> {
    let vk = VerifyingKey::from_bytes(public_key)
        .map_err(|e| Error::Crypto(format!("invalid verifying key: {e}")))?;
    let sig = Signature::from_bytes(signature);
    vk.verify(message, &sig)
        .map_err(|_| Error::Crypto("signature verification failed".into()))
}

/// Decode a base64url Ed25519 public key.
pub fn decode_public_key(b64: &str) -> Result<VerifyingKeyBytes> {
    let bytes = b64url_decode(b64)?;
    if bytes.len() != PUBKEY_LEN {
        return Err(Error::Encoding("public key must be 32 bytes".into()));
    }
    let mut out = [0u8; PUBKEY_LEN];
    out.copy_from_slice(&bytes);
    Ok(out)
}

/// Decode a base64url Ed25519 signature.
pub fn decode_signature(b64: &str) -> Result<[u8; SIGNATURE_LEN]> {
    let bytes = b64url_decode(b64)?;
    if bytes.len() != SIGNATURE_LEN {
        return Err(Error::Encoding("signature must be 64 bytes".into()));
    }
    let mut out = [0u8; SIGNATURE_LEN];
    out.copy_from_slice(&bytes);
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn device_sign_verify() {
        let id = DeviceIdentity::generate();
        let msg = b"hello";
        let sig = id.sign(msg);
        let pk = id.verifying_key_bytes();
        verify_signature(&pk, msg, &sig).unwrap();
        assert!(id.key_id().as_str().starts_with("dk-"));
    }

    #[test]
    fn server_identity_fingerprints() {
        let id = ServerIdentity::generate("Test Server").unwrap();
        assert_eq!(id.key_fingerprint().len(), 64);
        assert_eq!(id.tls_fingerprint().len(), 64);
        assert!(id.tls_cert_pem().contains("BEGIN CERTIFICATE"));
    }
}
