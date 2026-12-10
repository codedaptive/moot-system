// StreamId: a job's stream, refused at write when not a valid identifier.

use serde::{Deserialize, Serialize};

/// and names the drain lease file. Every backend refuses, at write, an empty
/// and job id together longer than
/// [`MAX_CLAIM_IDENTIFIER_UTF8_BYTES`](crate::MAX_CLAIM_IDENTIFIER_UTF8_BYTES)
/// UTF-8 bytes (`identifier::validate_job_identifiers`).
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct StreamId(pub String);
