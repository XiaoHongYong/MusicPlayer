//! Pairing session state machine (§3.3).

use serde::{Deserialize, Serialize};

/// Pairing session states.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PairingState {
    /// Server created the session; waiting for join.
    Created,
    /// SPAKE2 shares exchanged.
    Exchanged,
    /// Client confirm MAC verified; waiting for local approval.
    Verified,
    /// Local admin approved the device.
    Approved,
    /// Pairing completed and device record written.
    Completed,
    /// Local admin rejected the device.
    Rejected,
    /// Session timed out.
    Expired,
    /// Session cancelled.
    Cancelled,
}

impl PairingState {
    /// Whether the session is terminal.
    pub fn is_terminal(self) -> bool {
        matches!(
            self,
            Self::Completed | Self::Rejected | Self::Expired | Self::Cancelled
        )
    }

    /// Wire status string returned by `/pairing/status`.
    pub fn status_wire(self) -> &'static str {
        match self {
            Self::Created | Self::Exchanged => "pending",
            Self::Verified => "pending_approval",
            Self::Approved => "approved",
            Self::Completed => "completed",
            Self::Rejected => "rejected",
            Self::Expired => "expired",
            Self::Cancelled => "cancelled",
        }
    }
}
