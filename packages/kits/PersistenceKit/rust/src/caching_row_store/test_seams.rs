//! `CachingRowStore` test seams: hot-tier membership and the invalidation generation.

use super::{CachingRowStore, TemporalCacheKey};
use crate::types::{RowHandle, RowKey};
use substrate_types::AsOfCoordinate;

/// Test seams (`cfg(test)` only).
#[cfg(test)]
impl CachingRowStore {
    /// True when a present-read entry for `(table, key)` is in the hot tier.
    /// Reads the entry map only, so the LRU order is not touched.
    pub(crate) fn is_cached(&self, table: &str, key: RowKey) -> bool {
        let cache_key = TemporalCacheKey::new(RowHandle::new(table, key), AsOfCoordinate::Present);
        self.state.lock().unwrap().entries.contains_key(&cache_key)
    }

    /// The invalidation generation (`CacheState::generation`).
    pub(crate) fn generation(&self) -> u64 {
        self.state.lock().unwrap().generation
    }
}
