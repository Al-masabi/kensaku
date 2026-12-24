//! One process, one index owner.
//!
//! On Android the window and the WorkManager job run in the same process and
//! start in any order. The Tantivy writer lock is exclusive, so a second
//! [`IndexerManager`] fails with `LockBusy`; both therefore share this one.

use super::{IndexerManager, now_unix_secs};
use crate::config::KensakuConfig;
use parking_lot::{Mutex, MutexGuard};
use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

static OWNER: Mutex<Option<Arc<IndexerManager>>> = Mutex::new(None);

/// The right to open the index. While it is held nobody else can, so files
/// under the data directory may be cleaned up before [`Claim::open`].
pub struct Claim(MutexGuard<'static, Option<Arc<IndexerManager>>>);

/// Waits until nobody else is opening the index.
pub fn claim() -> Claim {
    Claim(OWNER.lock())
}

impl Claim {
    /// The manager this process already has, if any.
    pub fn current(&self) -> Option<Arc<IndexerManager>> {
        self.0.clone()
    }

    /// The manager of this process, opened with `config` if there is none yet.
    pub fn open(mut self, config: KensakuConfig) -> Arc<IndexerManager> {
        Arc::clone(
            self.0
                .get_or_insert_with(|| Arc::new(IndexerManager::new(config))),
        )
    }
}

/// Brings the index up to date and waits for it. A scan that is already running
/// is joined rather than repeated. False means it should be tried again.
///
/// When `stopped` returns true, a scan started here is cancelled, unless a
/// window has opened since and needs it.
pub fn reconcile(manager: &IndexerManager, mut stopped: impl FnMut() -> bool) -> bool {
    let writable = manager
        .content_index
        .read()
        .as_ref()
        .is_some_and(|index| index.is_writable());
    if !writable {
        return false;
    }
    let from = now_unix_secs();
    let started = manager.start_indexing();
    // Not `status.is_indexing`: after the first scan an unchanged tree is
    // walked silently and never sets it.
    while manager.is_crawling() {
        if stopped() {
            if started && manager.app_handle.read().is_none() {
                manager.request_cancel();
            }
            return false;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    // A scan that panicked ends without recording a reconcile.
    !started || manager.last_reconcile_unix_secs.load(Ordering::Relaxed) >= from
}
