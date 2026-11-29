//! Protocol identifiers and validation helpers.

use crate::error::{Error, ErrorCode, Result};
use crate::util::{hex_encode, random_hex};
use serde::{Deserialize, Serialize};
use std::fmt;
use std::str::FromStr;
use uuid::Uuid;

macro_rules! hex_id {
    ($(#[$meta:meta])* $name:ident, $len:expr, $label:expr) => {
        $(#[$meta])*
        #[derive(Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
        #[serde(transparent)]
        pub struct $name(String);

        impl $name {
            /// Expected hex character count.
            pub const HEX_LEN: usize = $len;

            /// Create from validated lowercase hex.
            pub fn parse(s: impl AsRef<str>) -> Result<Self> {
                let s = s.as_ref();
                if s.len() != Self::HEX_LEN || !s.chars().all(|c| c.is_ascii_hexdigit()) {
                    return Err(Error::protocol(
                        ErrorCode::BadRequest,
                        format!("invalid {}: expected {} hex chars", $label, Self::HEX_LEN),
                    ));
                }
                Ok(Self(s.to_ascii_lowercase()))
            }

            /// Generate a cryptographically random identifier.
            pub fn generate() -> Self {
                Self(random_hex(Self::HEX_LEN / 2))
            }

            /// Borrow the hex string.
            pub fn as_str(&self) -> &str {
                &self.0
            }
        }

        impl fmt::Display for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str(&self.0)
            }
        }

        impl fmt::Debug for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                write!(f, "{}({})", stringify!($name), &self.0)
            }
        }

        impl AsRef<str> for $name {
            fn as_ref(&self) -> &str {
                &self.0
            }
        }

        impl FromStr for $name {
            type Err = Error;
            fn from_str(s: &str) -> Result<Self> {
                Self::parse(s)
            }
        }
    };
}

hex_id!(
    /// 128-bit server identifier (32 hex chars).
    ServerId,
    32,
    "server_id"
);

hex_id!(
    /// 128-bit device identifier (32 hex chars).
    DeviceId,
    32,
    "device_id"
);

macro_rules! prefixed_id {
    ($(#[$meta:meta])* $name:ident, $prefix:expr, $hex_len:expr, $label:expr) => {
        $(#[$meta])*
        #[derive(Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
        #[serde(transparent)]
        pub struct $name(String);

        impl $name {
            /// Wire prefix including trailing separator content already in `$prefix`.
            pub const PREFIX: &'static str = $prefix;
            /// Hex characters after the prefix.
            pub const HEX_LEN: usize = $hex_len;

            /// Parse a prefixed identifier.
            pub fn parse(s: impl AsRef<str>) -> Result<Self> {
                let s = s.as_ref();
                let expected_len = Self::PREFIX.len() + Self::HEX_LEN;
                if !s.starts_with(Self::PREFIX) || s.len() != expected_len {
                    return Err(Error::protocol(
                        ErrorCode::BadRequest,
                        format!("invalid {}", $label),
                    ));
                }
                let hex = &s[Self::PREFIX.len()..];
                if !hex.chars().all(|c| c.is_ascii_hexdigit()) {
                    return Err(Error::protocol(
                        ErrorCode::BadRequest,
                        format!("invalid {}", $label),
                    ));
                }
                Ok(Self(format!(
                    "{}{}",
                    Self::PREFIX,
                    hex.to_ascii_lowercase()
                )))
            }

            /// Generate a new random prefixed id.
            pub fn generate() -> Self {
                Self(format!("{}{}", Self::PREFIX, random_hex(Self::HEX_LEN / 2)))
            }

            /// Borrow the full string.
            pub fn as_str(&self) -> &str {
                &self.0
            }
        }

        impl fmt::Display for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str(&self.0)
            }
        }

        impl fmt::Debug for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                write!(f, "{}({})", stringify!($name), &self.0)
            }
        }

        impl AsRef<str> for $name {
            fn as_ref(&self) -> &str {
                &self.0
            }
        }

        impl FromStr for $name {
            type Err = Error;
            fn from_str(s: &str) -> Result<Self> {
                Self::parse(s)
            }
        }
    };
}

prefixed_id!(
    /// Session id: `sess-` + 32 hex.
    SessionId,
    "sess-",
    32,
    "session_id"
);

prefixed_id!(
    /// Pairing id: `pair-` + 32 hex.
    PairingId,
    "pair-",
    32,
    "pairing_id"
);

prefixed_id!(
    /// Snapshot id: `snap-` + 32 hex.
    SnapshotId,
    "snap-",
    32,
    "snapshot_id"
);

prefixed_id!(
    /// Transfer id: `xfer-` + 32 hex.
    TransferId,
    "xfer-",
    32,
    "transfer_id"
);

/// Device key id: `dk-` + first 16 hex of SHA-256(pubkey).
#[derive(Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct KeyId(String);

impl KeyId {
    /// Prefix used on the wire.
    pub const PREFIX: &'static str = "dk-";

    /// Derive from a 32-byte Ed25519 public key.
    pub fn from_public_key(public_key: &[u8; 32]) -> Self {
        use sha2::{Digest, Sha256};
        let digest = Sha256::digest(public_key);
        let hex = hex_encode(&digest[..8]);
        Self(format!("{}{}", Self::PREFIX, hex))
    }

    /// Parse a key id string.
    pub fn parse(s: impl AsRef<str>) -> Result<Self> {
        let s = s.as_ref();
        if !s.starts_with(Self::PREFIX) || s.len() != Self::PREFIX.len() + 16 {
            return Err(Error::protocol(
                ErrorCode::BadRequest,
                "invalid key_id",
            ));
        }
        let hex = &s[Self::PREFIX.len()..];
        if !hex.chars().all(|c| c.is_ascii_hexdigit()) {
            return Err(Error::protocol(
                ErrorCode::BadRequest,
                "invalid key_id",
            ));
        }
        Ok(Self(format!(
            "{}{}",
            Self::PREFIX,
            hex.to_ascii_lowercase()
        )))
    }

    /// Borrow the string.
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for KeyId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl fmt::Debug for KeyId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "KeyId({})", &self.0)
    }
}

impl AsRef<str> for KeyId {
    fn as_ref(&self) -> &str {
        &self.0
    }
}

impl FromStr for KeyId {
    type Err = Error;
    fn from_str(s: &str) -> Result<Self> {
        Self::parse(s)
    }
}

/// Change operation id (UUIDv4).
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct OperationId(Uuid);

impl OperationId {
    /// Generate a new random UUIDv4 operation id.
    pub fn generate() -> Self {
        Self(Uuid::new_v4())
    }

    /// Parse from a UUID string.
    pub fn parse(s: impl AsRef<str>) -> Result<Self> {
        Ok(Self(Uuid::parse_str(s.as_ref())?))
    }

    /// Borrow the UUID.
    pub fn as_uuid(&self) -> &Uuid {
        &self.0
    }
}

impl fmt::Display for OperationId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl FromStr for OperationId {
    type Err = Error;
    fn from_str(s: &str) -> Result<Self> {
        Self::parse(s)
    }
}

/// Origin identifier: `device:<id>` or `server:<id>`.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct OriginId(String);

impl OriginId {
    /// Build a device origin.
    pub fn device(device_id: &DeviceId) -> Self {
        Self(format!("device:{}", device_id.as_str()))
    }

    /// Build a server origin.
    pub fn server(server_id: &ServerId) -> Self {
        Self(format!("server:{}", server_id.as_str()))
    }

    /// Parse an origin string.
    pub fn parse(s: impl AsRef<str>) -> Result<Self> {
        let s = s.as_ref();
        if let Some(rest) = s.strip_prefix("device:") {
            let _ = DeviceId::parse(rest)?;
            return Ok(Self(s.to_string()));
        }
        if let Some(rest) = s.strip_prefix("server:") {
            let _ = ServerId::parse(rest)?;
            return Ok(Self(s.to_string()));
        }
        Err(Error::protocol(
            ErrorCode::BadRequest,
            "invalid origin_id",
        ))
    }

    /// Borrow the string.
    pub fn as_str(&self) -> &str {
        &self.0
    }

    /// True when this origin belongs to the given device.
    pub fn is_device(&self, device_id: &DeviceId) -> bool {
        self.0 == format!("device:{}", device_id.as_str())
    }
}

impl fmt::Display for OriginId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn server_id_roundtrip() {
        let id = ServerId::generate();
        assert_eq!(id.as_str().len(), 32);
        assert_eq!(ServerId::parse(id.as_str()).unwrap(), id);
    }

    #[test]
    fn key_id_from_pubkey() {
        let pk = [0u8; 32];
        let kid = KeyId::from_public_key(&pk);
        assert!(kid.as_str().starts_with("dk-"));
        assert_eq!(kid.as_str().len(), 19);
        assert_eq!(KeyId::parse(kid.as_str()).unwrap(), kid);
    }

    #[test]
    fn origin_ids() {
        let d = DeviceId::generate();
        let o = OriginId::device(&d);
        assert!(o.is_device(&d));
        assert_eq!(OriginId::parse(o.as_str()).unwrap(), o);
    }
}
