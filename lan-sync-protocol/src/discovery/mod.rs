//! mDNS discovery helpers (TXT parsing and candidate filtering).

use crate::constants::{DEFAULT_PORT, MDNS_SERVICE_TYPE, PROTOCOL_VERSION};
use crate::error::{Error, ErrorCode, Result};
use crate::ids::ServerId;
use crate::types::device::PairingRecord;
use serde::{Deserialize, Serialize};

/// mDNS service type constant.
pub fn service_type() -> &'static str {
    MDNS_SERVICE_TYPE
}

/// Parsed TXT records from a LAN Sync advertisement.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MdnsTxt {
    /// Protocol major version.
    pub v: u16,
    /// Server id.
    pub sid: ServerId,
    /// Product identifier.
    pub product: String,
    /// Capability list (comma-separated on the wire).
    pub caps: Vec<String>,
    /// Identity public key fingerprint (64 hex).
    pub fp: String,
    /// TLS certificate fingerprint (64 hex).
    pub tfp: String,
}

impl MdnsTxt {
    /// Encode to `key=value` TXT strings.
    pub fn to_txt_strings(&self) -> Vec<String> {
        vec![
            format!("v={}", self.v),
            format!("sid={}", self.sid.as_str()),
            format!("product={}", self.product),
            format!("caps={}", self.caps.join(",")),
            format!("fp={}", self.fp),
            format!("tfp={}", self.tfp),
        ]
    }

    /// Parse from `key=value` TXT strings.
    pub fn from_txt_strings(records: &[impl AsRef<str>]) -> Result<Self> {
        let mut v = None;
        let mut sid = None;
        let mut product = None;
        let mut caps = None;
        let mut fp = None;
        let mut tfp = None;
        for rec in records {
            let rec = rec.as_ref();
            let Some((k, val)) = rec.split_once('=') else {
                continue;
            };
            match k {
                "v" => {
                    v = Some(val.parse::<u16>().map_err(|_| {
                        Error::protocol(ErrorCode::BadRequest, "invalid txt v")
                    })?)
                }
                "sid" => sid = Some(ServerId::parse(val)?),
                "product" => product = Some(val.to_string()),
                "caps" => {
                    caps = Some(
                        val.split(',')
                            .filter(|s| !s.is_empty())
                            .map(|s| s.to_string())
                            .collect(),
                    )
                }
                "fp" => fp = Some(val.to_ascii_lowercase()),
                "tfp" => tfp = Some(val.to_ascii_lowercase()),
                _ => {}
            }
        }
        Ok(Self {
            v: v.ok_or_else(|| Error::protocol(ErrorCode::BadRequest, "missing txt v"))?,
            sid: sid.ok_or_else(|| Error::protocol(ErrorCode::BadRequest, "missing txt sid"))?,
            product: product
                .ok_or_else(|| Error::protocol(ErrorCode::BadRequest, "missing txt product"))?,
            caps: caps.unwrap_or_default(),
            fp: fp.ok_or_else(|| Error::protocol(ErrorCode::BadRequest, "missing txt fp"))?,
            tfp: tfp.ok_or_else(|| Error::protocol(ErrorCode::BadRequest, "missing txt tfp"))?,
        })
    }

    /// Build TXT for a server identity advertisement.
    pub fn for_server(
        server_id: &ServerId,
        product: impl Into<String>,
        fp: impl Into<String>,
        tfp: impl Into<String>,
        caps: &[&str],
    ) -> Self {
        Self {
            v: PROTOCOL_VERSION,
            sid: server_id.clone(),
            product: product.into(),
            caps: caps.iter().map(|s| (*s).to_string()).collect(),
            fp: fp.into(),
            tfp: tfp.into(),
        }
    }
}

/// Discovered server candidate before pairing / connection.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ServerCandidate {
    /// Instance / display name from mDNS.
    pub instance_name: String,
    /// Host addresses (IPv4 preferred first by the connection manager).
    pub addresses: Vec<String>,
    /// Port (default 18443).
    pub port: u16,
    /// Parsed TXT.
    pub txt: MdnsTxt,
}

impl ServerCandidate {
    /// Create a candidate with the default port.
    pub fn new(instance_name: impl Into<String>, addresses: Vec<String>, txt: MdnsTxt) -> Self {
        Self {
            instance_name: instance_name.into(),
            addresses,
            port: DEFAULT_PORT,
            txt,
        }
    }
}

/// Outcome of filtering a candidate against a local pairing record.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CandidateFilter {
    /// Candidate matches the paired server.
    Accept,
    /// Different server id — ignore when already paired.
    Ignore,
    /// Identity fingerprint changed.
    IdentityChanged,
    /// TLS fingerprint changed.
    TlsIdentityChanged,
}

/// Filter a discovered candidate for a paired client.
pub fn filter_paired(candidate: &ServerCandidate, pairing: &PairingRecord) -> CandidateFilter {
    if candidate.txt.sid != pairing.server_id {
        return CandidateFilter::Ignore;
    }
    if candidate.txt.fp != pairing.server_key_fingerprint {
        return CandidateFilter::IdentityChanged;
    }
    if candidate.txt.tfp != pairing.tls_certificate_sha256 {
        return CandidateFilter::TlsIdentityChanged;
    }
    CandidateFilter::Accept
}

/// Filter unpaired candidates by product and required capabilities.
pub fn filter_unpaired(
    candidates: &[ServerCandidate],
    product: &str,
    required_caps: &[&str],
) -> Vec<ServerCandidate> {
    candidates
        .iter()
        .filter(|c| c.txt.v == PROTOCOL_VERSION)
        .filter(|c| c.txt.product == product)
        .filter(|c| {
            required_caps
                .iter()
                .all(|req| c.txt.caps.iter().any(|c| c == req))
        })
        .cloned()
        .collect()
}

/// Public server info response (`GET /server/info`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ServerInfo {
    /// Protocol version.
    pub protocol_version: u16,
    /// Server id.
    pub server_id: ServerId,
    /// Display name.
    pub server_name: String,
    /// Product id.
    pub product: String,
    /// Identity public key (base64url).
    pub public_key: String,
    /// Identity fingerprint.
    pub public_key_fingerprint: String,
    /// TLS cert SHA-256 hex.
    pub tls_certificate_sha256: String,
    /// Capabilities.
    pub capabilities: Vec<String>,
}

/// Health response (`GET /server/health`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HealthInfo {
    /// Status string (`ok`).
    pub status: String,
    /// Protocol version.
    pub protocol_version: u16,
    /// Server time (ms).
    pub server_time: i64,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::DeviceId;
    use crate::ids::KeyId;

    #[test]
    fn txt_roundtrip() {
        let sid = ServerId::generate();
        let txt = MdnsTxt::for_server(
            &sid,
            "RiverSync",
            "a".repeat(64),
            "b".repeat(64),
            &["sync", "file"],
        );
        let encoded = txt.to_txt_strings();
        let parsed = MdnsTxt::from_txt_strings(&encoded).unwrap();
        assert_eq!(parsed, txt);
    }

    #[test]
    fn paired_filter() {
        let sid = ServerId::generate();
        let pairing = PairingRecord {
            server_id: sid.clone(),
            server_name: "S".into(),
            server_public_key: "x".into(),
            server_key_fingerprint: "a".repeat(64),
            tls_certificate_sha256: "b".repeat(64),
            device_id: DeviceId::generate(),
            key_id: KeyId::from_public_key(&[0u8; 32]),
            paired_at: 0,
            protocol_version: 1,
        };
        let txt = MdnsTxt::for_server(&sid, "RiverSync", "a".repeat(64), "b".repeat(64), &[]);
        let c = ServerCandidate::new("S", vec!["192.168.1.2".into()], txt);
        assert_eq!(filter_paired(&c, &pairing), CandidateFilter::Accept);
    }
}
