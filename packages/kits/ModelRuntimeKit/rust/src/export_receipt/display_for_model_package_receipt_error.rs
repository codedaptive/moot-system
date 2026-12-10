use std::fmt;
use super::ModelPackageReceiptError;

/// The message alone, as Swift's `ModelPackageReceiptError.description`.
impl fmt::Display for ModelPackageReceiptError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unavailable(message) | Self::Invalid(message) => f.write_str(message),
        }
    }
}
