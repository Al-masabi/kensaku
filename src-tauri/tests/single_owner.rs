//! The window and the Android background job in one process, at the same time.
//! One test only: the data directory is set for the whole process.

use kensaku_lib::config::KensakuConfig;
use kensaku_lib::indexer::content::ContentIndex;
use kensaku_lib::indexer::owner;
use std::sync::{Arc, Barrier};
use std::time::{Duration, Instant};

const FILES: usize = 400;

#[test]
fn window_and_background_job_share_one_index() {
    let root = std::env::temp_dir().join(format!("kensaku-owner-{}", std::process::id()));
    let docs = root.join("docs");
    std::fs::create_dir_all(&docs).unwrap();
    for n in 0..FILES {
        std::fs::write(
            docs.join(format!("note{n}.txt")),
            format!("saffron word{n}"),
        )
        .unwrap();
    }
    // SAFETY: no other thread is running yet.
    unsafe { std::env::set_var("KENSAKU_DATA_DIR", root.join("data")) };
    let config = KensakuConfig {
        watched_dirs: vec![docs.clone()],
        semantic_enabled: false,
        ocr_enabled: false,
        is_setup_complete: true,
        ..KensakuConfig::default()
    };

    // Both open the index and scan at the same moment.
    let barrier = Arc::new(Barrier::new(2));
    let sides: Vec<_> = (0..2)
        .map(|_| {
            let (barrier, config) = (Arc::clone(&barrier), config.clone());
            std::thread::spawn(move || {
                barrier.wait();
                let manager = owner::claim().open(config);
                let done = owner::reconcile(&manager, || false);
                (manager, done)
            })
        })
        .collect();
    let mut sides: Vec<_> = sides.into_iter().map(|side| side.join().unwrap()).collect();
    assert!(sides[0].1 && sides[1].1, "one side could not reconcile");
    let (manager, _) = sides.pop().unwrap();
    assert!(Arc::ptr_eq(&manager, &sides[0].0), "two index owners");
    let found = |word: &str| {
        let index = manager.content_index.read();
        index.as_ref().unwrap().search(word, 10, None).len()
    };
    assert_eq!(found("word399"), 1);
    assert_eq!(
        manager.content_index.read().as_ref().unwrap().num_docs(),
        FILES as u64
    );

    // The lock is real: opening the same index again is the reported failure.
    let second = ContentIndex::new(&KensakuConfig::index_dir()).err();
    assert!(second.is_some_and(|error| error.contains("LockBusy")));

    // After the first scan an unchanged tree is walked silently; the job must
    // still notice that it ended instead of holding the process.
    assert!(manager.config.read().first_scan_done);
    let begun = Instant::now();
    assert!(owner::reconcile(&manager, || begun.elapsed() > Duration::from_secs(60)));

    // A job that Android stops gives up, and the next one finishes the work.
    std::fs::write(docs.join("late.txt"), "cardamom").unwrap();
    owner::reconcile(&manager, || true);
    while manager.is_crawling() {
        std::thread::sleep(Duration::from_millis(20));
    }
    assert!(owner::reconcile(&manager, || false));
    assert_eq!(found("cardamom"), 1);
    let _ = std::fs::remove_dir_all(&root);
}
