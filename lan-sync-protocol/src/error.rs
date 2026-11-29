//! Protocol and library errors.

use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Result alias for this crate.
pub type Result<T> = std::result::Result<T, Error>;

/// Wire-level error codes from the protocol specification §5.5.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    /// Malformed JSON or field validation failure.
    BadRequest,
    /// Device or session does not exist.
    Unauthenticated,
    /// Session timed out or was closed.
    SessionExpired,
    /// Device authorization was revoked.
    DeviceRevoked,
    /// Operation is not allowed.
    Forbidden,
    /// Pairing passcode or confirmation MAC failed.
    PairingFailed,
    /// Resource not found.
    NotFound,
    /// Resource state conflict.
    Conflict,
    /// Replay window rejected the message.
    ReplayDetected,
    /// Client cursor is behind retained change log.
    ResetRequired,
    /// Payload exceeds size limits.
    PayloadTooLarge,
    /// Rate limit or auth lockout triggered.
    RateLimited,
    /// Unexpected server failure.
    Internal,
}

impl ErrorCode {
    /// HTTP status code associated with this error.
    pub fn http_status(self) -> u16 {
        match self {
            Self::BadRequest => 400,
            Self::Unauthenticated | Self::SessionExpired => 401,
            Self::DeviceRevoked | Self::Forbidden | Self::PairingFailed => 403,
            Self::NotFound => 404,
            Self::Conflict | Self::ReplayDetected | Self::ResetRequired => 409,
            Self::PayloadTooLarge => 413,
            Self::RateLimited => 429,
            Self::Internal => 500,
        }
    }

    /// Stable string code used on the wire.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::BadRequest => "bad_request",
            Self::Unauthenticated => "unauthenticated",
            Self::SessionExpired => "session_expired",
            Self::DeviceRevoked => "device_revoked",
            Self::Forbidden => "forbidden",
            Self::PairingFailed => "pairing_failed",
            Self::NotFound => "not_found",
            Self::Conflict => "conflict",
            Self::ReplayDetected => "replay_detected",
            Self::ResetRequired => "reset_required",
            Self::PayloadTooLarge => "payload_too_large",
            Self::RateLimited => "rate_limited",
            Self::Internal => "internal",
        }
    }
}

impl std::fmt::Display for ErrorCode {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

/// JSON error body wrapper.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ErrorBody {
    /// Nested error object.
    pub error: ErrorDetail,
}

/// Nested error detail.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ErrorDetail {
    /// Wire error code.
    pub code: String,
    /// Human-readable message (must not contain secrets).
    pub message: String,
}

impl ErrorBody {
    /// Build an error body from a protocol code and message.
    pub fn new(code: ErrorCode, message: impl Into<String>) -> Self {
        Self {
            error: ErrorDetail {
                code: code.as_str().to_string(),
                message: message.into(),
            },
        }
    }
}

/// Library error type.
#[derive(Debug, Error)]
pub enum Error {
    /// Protocol-level failure with a wire code.
    #[error("{code}: {message}")]
    Protocol {
        /// Wire error code.
        code: ErrorCode,
        /// Safe message.
        message: String,
    },

    /// Cryptographic operation failed.
    #[error("crypto error: {0}")]
    Crypto(String),

    /// Encoding / decoding failed.
    #[error("encoding error: {0}")]
    Encoding(String),

    /// Invalid argument or state transition.
    #[error("invalid state: {0}")]
    InvalidState(String),

    /// Persistence backend failure.
    #[error("storage error: {0}")]
    Storage(String),

    /// Business interface failure.
    #[error("node interface error: {0}")]
    Node(String),

    /// JSON serialization failure.
    #[error(transparent)]
    Serde(#[from] serde_json::Error),

    /// UUID parse failure.
    #[error(transparent)]
    Uuid(#[from] uuid::Error),
}

impl Error {
    /// Construct a protocol error.
    pub fn protocol(code: ErrorCode, message: impl Into<String>) -> Self {
        Self::Protocol {
            code,
            message: message.into(),
        }
    }

    /// Wire error code when available.
    pub fn code(&self) -> Option<ErrorCode> {
        match self {
            Self::Protocol { code, .. } => Some(*code),
            _ => None,
        }
    }

    /// Convert into an HTTP error body when possible.
    pub fn to_body(&self) -> ErrorBody {
        match self {
            Self::Protocol { code, message } => ErrorBody::new(*code, message.clone()),
            other => ErrorBody::new(ErrorCode::Internal, other.to_string()),
        }
    }
}

impl From<aes_gcm::Error> for Error {
    fn from(_: aes_gcm::Error) -> Self {
        Self::Crypto("aes-gcm authentication failed".into())
    }
}

impl From<ed25519_dalek::SignatureError> for Error {
    fn from(err: ed25519_dalek::SignatureError) -> Self {
        Self::Crypto(format!("ed25519 signature error: {err}"))
    }
}

impl From<rcgen::Error> for Error {
    fn from(err: rcgen::Error) -> Self {
        Self::Crypto(format!("certificate generation failed: {err}"))
    }
}
