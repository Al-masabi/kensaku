//! Real PDF, DOCX and text files in Arabic and English are found by the words
//! inside them: file -> extractor -> index -> search.

use kensaku_lib::indexer::content::{ContentIndex, read_text_content};
use kensaku_lib::indexer::extract::extract_document;
use std::path::{Path, PathBuf};

/// Word or phrase, and the only file that contains it. None is in a file name.
const EXPECTED: &[(&str, &str)] = &[
    ("النخيل", "browser-amiri.pdf"),
    ("المصروفات", "browser-amiri.pdf"),
    ("2025", "browser-amiri.pdf"),
    ("القحطاني", "phone-naskh.pdf"),
    ("الأول", "phone-naskh.pdf"),
    ("مدينة طرابلس", "phone-naskh.pdf"),
    ("الياسمين", "receipt-python.pdf"),
    ("سلام", "receipt-python.pdf"),
    ("الأنصاري", "receipt-python.pdf"),
    ("reimbursement", "handbook.pdf"),
    ("الزهراني", "rasala.docx"),
    ("greenhouse", "minutes.docx"),
    ("البستنة", "mulahazat.txt"),
    ("tarpaulin", "shopping.txt"),
];

fn fixtures() -> Vec<PathBuf> {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/documents");
    let mut files: Vec<PathBuf> = std::fs::read_dir(dir)
        .expect("fixtures")
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|ext| ext != "md"))
        .collect();
    files.sort();
    files
}

fn text_of(path: &Path) -> String {
    if path.extension().is_some_and(|ext| ext == "txt") {
        read_text_content(path, 1_000_000).expect("text file")
    } else {
        extract_document(path, 1_000_000)
            .unwrap_or_else(|| panic!("no text from {}", path.display()))
            .text
    }
}

#[test]
fn documents_are_found_by_the_words_inside_them() {
    let dir = std::env::temp_dir().join(format!("kensaku-documents-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let index = ContentIndex::new(&dir).expect("index");
    let mut texts = String::new();
    for path in fixtures() {
        let name = path.file_name().unwrap().to_string_lossy().to_string();
        let text = text_of(&path);
        texts.push_str(&format!("--- {name}\n{text}\n"));
        let extension = path
            .extension()
            .map(|ext| ext.to_string_lossy().to_string());
        index
            .add_or_update(&path, &name, &text, 1, 1, extension.as_deref())
            .expect("indexed");
    }
    index.commit().expect("commit");

    let mut wrong = Vec::new();
    for (query, file) in EXPECTED {
        let found: Vec<String> = index
            .search(query, 10, None)
            .into_iter()
            .map(|hit| {
                Path::new(&hit.path)
                    .file_name()
                    .unwrap()
                    .to_string_lossy()
                    .to_string()
            })
            .collect();
        if found != [*file] {
            wrong.push(format!("{query}: expected {file}, found {found:?}"));
        }
    }
    drop(index);
    let _ = std::fs::remove_dir_all(&dir);
    assert!(wrong.is_empty(), "{}\n{texts}", wrong.join("\n"));
}
