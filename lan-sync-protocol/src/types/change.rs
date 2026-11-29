//! Change and entity types.

use crate::ids::{OperationId, OriginId};
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// Change operation kind.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ChangeOp {
    /// Insert or update an entity.
    Upsert,
    /// Delete an entity.
    Delete,
}

/// Locally submitted change before server sequencing.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LocalChange {
    /// Client-generated UUIDv4.
    pub operation_id: OperationId,
    /// Collection name.
    pub collection: String,
    /// Business entity id.
    pub entity_id: String,
    /// Operation kind.
    pub op: ChangeOp,
    /// Payload object, or `null` for delete.
    pub payload: Option<Value>,
    /// Local node wall clock for display only.
    pub node_time: i64,
}

/// Sequenced change stored in the server change log / pulled by clients.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Change {
    /// Global server sequence number.
    pub server_sequence: u64,
    /// Originating operation id.
    pub operation_id: OperationId,
    /// Collection name.
    pub collection: String,
    /// Business entity id.
    pub entity_id: String,
    /// Operation kind.
    pub op: ChangeOp,
    /// Origin device or server.
    pub origin_id: OriginId,
    /// Payload object, or `null` for delete.
    pub payload: Option<Value>,
    /// Server wall clock when accepted.
    pub server_time: i64,
}

/// Push request change (no origin / server fields).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PushChange {
    /// Client-generated UUIDv4.
    pub operation_id: OperationId,
    /// Collection name.
    pub collection: String,
    /// Business entity id.
    pub entity_id: String,
    /// Operation kind.
    pub op: ChangeOp,
    /// Payload object, or `null` for delete.
    pub payload: Option<Value>,
    /// Local node wall clock for display only.
    pub node_time: i64,
}

impl From<LocalChange> for PushChange {
    fn from(c: LocalChange) -> Self {
        Self {
            operation_id: c.operation_id,
            collection: c.collection,
            entity_id: c.entity_id,
            op: c.op,
            payload: c.payload,
            node_time: c.node_time,
        }
    }
}

/// Snapshot / content entity.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Entity {
    /// Collection name.
    pub collection: String,
    /// Business entity id.
    pub entity_id: String,
    /// Opaque business payload.
    pub payload: Value,
    /// Business-updated timestamp.
    pub updated_at: i64,
}
