// FilesystemBackend: the maildir queue backend (QUEUEKIT_SPEC I-2, I-3, B-1 to B-7, C-7).

use std::path::PathBuf;

use crate::completion_clock::CompletionClock;

pub struct FilesystemBackend {
    pub(super) root: PathBuf,
    pub(super) hlc: CompletionClock,
}
