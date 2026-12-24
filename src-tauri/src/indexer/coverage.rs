//! What is in each watched folder, what the index has of it, and why the rest
//! is left out. Read by the Health page, so "only 7 files" can be explained.

use super::IndexerManager;
use super::ignore::is_active_ignored;
use super::walker::{SkipReason, prunes_for_roots, skip_reason};
use crate::config::KensakuConfig;
use std::collections::{BTreeMap, HashSet};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// Paths shown per reason.
const EXAMPLES: usize = 5;
/// The page waits for this; a huge tree is reported as incomplete instead.
const TIME_LIMIT: Duration = Duration::from_secs(8);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum LeftOut {
    /// The system refuses to list the folder, so its files cannot be counted.
    Unreadable,
    AppData,
    Hidden,
    ExcludedName,
    Sensitive,
    /// A `.gitignore`, `.cursorignore` or `.kensakuignore` rule.
    IgnoreFile,
    ExcludedType,
    /// No rule leaves it out: the next scan should add it.
    NotIndexedYet,
}

impl From<SkipReason> for LeftOut {
    fn from(reason: SkipReason) -> Self {
        match reason {
            SkipReason::AppData => Self::AppData,
            SkipReason::Hidden => Self::Hidden,
            SkipReason::ExcludedName => Self::ExcludedName,
            SkipReason::Sensitive => Self::Sensitive,
        }
    }
}

#[derive(Debug, serde::Serialize)]
pub struct LeftOutGroup {
    pub reason: LeftOut,
    pub files: usize,
    pub folders: usize,
    /// The topmost paths, relative to the watched folder.
    pub examples: Vec<String>,
}

#[derive(Debug, serde::Serialize)]
pub struct FolderReport {
    pub path: String,
    /// False when the folder is gone or cannot be listed.
    pub readable: bool,
    /// False when the time limit ended the count early.
    pub complete: bool,
    pub files: usize,
    /// The watched folder itself included, as in the index.
    pub folders: usize,
    pub left_out: Vec<LeftOutGroup>,
}

/// One report per watched folder.
pub fn report(manager: &IndexerManager) -> Vec<FolderReport> {
    let config = manager.config.read().clone();
    let deadline = Instant::now() + TIME_LIMIT;
    config
        .watched_dirs
        .iter()
        .map(|root| {
            folder_report(root, &config, deadline, &|path| {
                // Locked per lookup: listing the disk must not hold up a search.
                manager.metadata.read().get_index(path).is_some()
            })
        })
        .collect()
}

fn folder_report(
    root: &Path,
    config: &KensakuConfig,
    deadline: Instant,
    indexed: &dyn Fn(&Path) -> bool,
) -> FolderReport {
    let prunes = prunes_for_roots(&config.watched_dirs);
    let excluded: HashSet<String> = config
        .excluded_dirs
        .iter()
        .map(|name| name.to_lowercase())
        .collect();
    let mut groups: BTreeMap<LeftOut, LeftOutGroup> = BTreeMap::new();
    let mut leave_out = |reason: LeftOut, path: &Path, is_dir: bool, topmost: bool| {
        let group = groups.entry(reason).or_insert_with(|| LeftOutGroup {
            reason,
            files: 0,
            folders: 0,
            examples: Vec::new(),
        });
        if is_dir {
            group.folders += 1;
        } else {
            group.files += 1;
        }
        if topmost && group.examples.len() < EXAMPLES {
            let relative = path.strip_prefix(root).unwrap_or(path);
            group.examples.push(relative.to_string_lossy().into_owned());
        }
    };

    let readable = std::fs::read_dir(root).is_ok();
    let mut complete = true;
    let mut files = 0;
    let mut folders = usize::from(indexed(root));
    // Folder and the reason it is left out for, which its contents inherit.
    let mut stack: Vec<(PathBuf, Option<LeftOut>)> = vec![(root.to_path_buf(), None)];
    'walk: while let Some((dir, inherited)) = stack.pop() {
        let Ok(entries) = std::fs::read_dir(&dir) else {
            if dir != root {
                leave_out(LeftOut::Unreadable, &dir, true, true);
            }
            continue;
        };
        for entry in entries.flatten() {
            if Instant::now() >= deadline {
                complete = false;
                break 'walk;
            }
            let path = entry.path();
            // Links are not followed, like in the walk.
            let is_dir = entry.file_type().is_ok_and(|kind| kind.is_dir());
            let reason = inherited.or_else(|| {
                skip_reason(&path, &prunes, &excluded, config.skip_hidden)
                    .map(LeftOut::from)
                    .or_else(|| {
                        (!config.include_ignored && is_active_ignored(&path, is_dir))
                            .then_some(LeftOut::IgnoreFile)
                    })
            });
            if let Some(reason) = reason {
                leave_out(reason, &path, is_dir, inherited.is_none());
            } else if indexed(&path) {
                if is_dir {
                    folders += 1;
                } else {
                    files += 1;
                }
            } else {
                let excluded_type = !is_dir
                    && path.extension().is_some_and(|ext| {
                        config
                            .excluded_extensions
                            .iter()
                            .any(|other| ext.eq_ignore_ascii_case(other.as_str()))
                    });
                let reason = if excluded_type {
                    LeftOut::ExcludedType
                } else {
                    LeftOut::NotIndexedYet
                };
                leave_out(reason, &path, is_dir, true);
            }
            if is_dir {
                stack.push((path, reason));
            }
        }
    }
    FolderReport {
        path: root.to_string_lossy().into_owned(),
        readable,
        complete,
        files,
        folders,
        left_out: groups.into_values().collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::indexer::walker::walk_directories;

    #[test]
    fn every_file_is_indexed_or_has_a_reason() {
        let root = std::env::temp_dir().join(format!("kensaku-coverage-{}", std::process::id()));
        for file in [
            "a.txt",
            "sub/b.pdf",
            "sub/late.txt",
            ".thumbnails/1.jpg",
            ".thumbnails/deep/2.jpg",
            "build/c.txt",
            "keepass/d.txt",
            "sub/e.db",
        ] {
            let path = root.join(file);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, "x").unwrap();
        }
        let config = KensakuConfig {
            watched_dirs: vec![root.clone()],
            excluded_dirs: vec!["Build".into()],
            excluded_extensions: vec!["db".into()],
            skip_hidden: true,
            include_ignored: true,
            ..KensakuConfig::default()
        };
        // The index as the crawl builds it, but one file has not been seen.
        let index: HashSet<PathBuf> =
            walk_directories(&config.watched_dirs, &config.excluded_dirs, true, true)
                .into_iter()
                .filter(|entry| entry.extension != Some("db") && entry.name != "late.txt")
                .map(|entry| entry.path)
                .collect();
        let deadline = Instant::now() + Duration::from_secs(60);
        let report = folder_report(&root, &config, deadline, &|path| index.contains(path));
        assert!(report.readable && report.complete);
        assert_eq!((report.files, report.folders), (2, 2));
        let group = |reason| {
            let group = report.left_out.iter().find(|g| g.reason == reason).unwrap();
            (group.files, group.folders, group.examples.join(","))
        };
        assert_eq!(group(LeftOut::Hidden), (2, 2, ".thumbnails".to_string()));
        assert_eq!(group(LeftOut::ExcludedName), (1, 1, "build".to_string()));
        assert_eq!(group(LeftOut::Sensitive), (1, 1, "keepass".to_string()));
        let sub = |name: &str| Path::new("sub").join(name).to_string_lossy().into_owned();
        assert_eq!(group(LeftOut::ExcludedType), (1, 0, sub("e.db")));
        assert_eq!(group(LeftOut::NotIndexedYet), (1, 0, sub("late.txt")));

        let missing = folder_report(&root.join("gone"), &config, deadline, &|_| false);
        assert!(!missing.readable);
        let _ = std::fs::remove_dir_all(&root);
    }
}
