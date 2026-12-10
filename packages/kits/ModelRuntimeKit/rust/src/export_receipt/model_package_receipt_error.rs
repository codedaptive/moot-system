/// Why a receipt could not be read. Swift twin: `ModelPackageReceiptError`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ModelPackageReceiptError {
    /// The receipt file is missing or could not be read.
    Unavailable(String),
    /// The receipt is not a regular file within the size bound, or its
    /// content is refused; the text names the fault.
    Invalid(String),
}
