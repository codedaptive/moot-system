use std::io::Read;
use std::path::Path;
use super::{ModelPackageReceiptError, MAXIMUM_BYTES};

/// The receipt's bytes at `path`: a regular file, not a symlink, at most
/// `MAXIMUM_BYTES`, read with that bound. On unix the file is opened once
/// without following a link or blocking on a FIFO, and the type and size
/// are checked on that open handle, so nothing can be swapped in between.
/// A missing file, and a read that fails, are `Unavailable`; a symlink,
/// another file type or an oversized file is `Invalid`. Swift twin: `ModelReceiptFile.readBytes(at:)`.
pub fn read_bytes(path: &Path) -> Result<Vec<u8>, ModelPackageReceiptError> {
    let missing = || ModelPackageReceiptError::Unavailable("export receipt is missing beside the model".into());
    let bounded = || ModelPackageReceiptError::Invalid(
        "export receipt is not a regular file within the size bound".into());
    #[cfg(unix)]
    let file = {
        use std::os::unix::fs::OpenOptionsExt;
        std::fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK).open(path)
            .map_err(|error| if error.raw_os_error() == Some(libc::ELOOP) { bounded() } else { missing() })?
    };
    #[cfg(not(unix))]
    let file = {
        if std::fs::symlink_metadata(path).map_err(|_| missing())?.file_type().is_symlink() { return Err(bounded()); }
        std::fs::File::open(path).map_err(|_| missing())?
    };
    let metadata = file.metadata().map_err(|_| missing())?;
    if !metadata.is_file() || metadata.len() > MAXIMUM_BYTES {
        return Err(bounded());
    }
    let mut bytes = Vec::new();
    file.take(MAXIMUM_BYTES + 1).read_to_end(&mut bytes)
        .map_err(|_| ModelPackageReceiptError::Unavailable("export receipt could not be read".into()))?;
    if bytes.len() as u64 > MAXIMUM_BYTES {
        return Err(bounded());
    }
    Ok(bytes)
}
