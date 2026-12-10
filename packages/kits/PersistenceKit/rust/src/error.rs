//! Storage errors: the `StorageError` enum and `StorageResult`, and the two identifier checks.

mod storage_error;
mod storage_error_display;
mod validate_projected_columns;
mod validate_sql_identifier;

pub use storage_error::StorageError;
pub use validate_projected_columns::validate_projected_columns;
pub use validate_sql_identifier::validate_sql_identifier;

pub type StorageResult<T> = Result<T, StorageError>;
