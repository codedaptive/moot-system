// PROBE_COLUMNS: the columns has_checkpoint projects.

/// The columns `has_checkpoint` reads: the fence ([`is_checkpoint`](fn@super::is_checkpoint)) needs the
pub(super) const PROBE_COLUMNS: &[&str] = &["stream_id", "status"];
