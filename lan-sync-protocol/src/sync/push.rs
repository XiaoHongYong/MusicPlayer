//! Push handling helpers.

use crate::ids::OperationId;
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// Accepted push entry.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PushAccepted {
    /// Client operation id.
    pub operation_id: OperationId,
    /// Assigned server sequence.
    pub server_sequence: u64,
    /// `applied` or `merged`.
    pub result: String,
    /// New operation id when merged.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub merged_operation_id: Option<OperationId>,
}

/// Conflict entry returned to the client.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PushConflict {
    /// Client operation id.
    pub operation_id: OperationId,
    /// Collection.
    pub collection: String,
    /// Entity id.
    pub entity_id: String,
    /// Business code.
    pub code: String,
    /// Message.
    pub message: String,
    /// Current business value.
    pub current: Value,
}

/// Rejected entry.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PushRejected {
    /// Client operation id.
    pub operation_id: OperationId,
    /// Error code.
    pub code: String,
    /// Message.
    pub message: String,
}

/// Full push response.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PushOutcome {
    /// Accepted changes.
    pub accepted: Vec<PushAccepted>,
    /// Conflicts.
    pub conflicts: Vec<PushConflict>,
    /// Rejections.
    pub rejected: Vec<PushRejected>,
}
