//! Page text for right-to-left scripts.
//!
//! `lopdf` joins glyphs in the order they are painted, which is left to right.
//! For Arabic and Hebrew that is backwards: "سلام" comes out as "مالس" and no
//! search can match it. Browsers also draw some Arabic fonts as separate
//! strokes and dots and keep the letters in `/ActualText`, which `lopdf` skips.
//!
//! This reads such a page glyph by glyph and puts every line in reading order.
//! It is only used for pages that contain right-to-left text.

use lopdf::content::Content;
use lopdf::{DEFAULT_MAX_DECOMPRESSED_SIZE, Dictionary, Document, Encoding, Object};
use std::collections::BTreeMap;
use unicode_normalization::UnicodeNormalization;

/// Right-to-left letters and marks. Arabic digits are left out: numbers run
/// left to right inside right-to-left text.
fn is_rtl(c: char) -> bool {
    matches!(c as u32, 0x0590..=0x08FF | 0xFB1D..=0xFDFF | 0xFE70..=0xFEFC)
        && !matches!(c as u32, 0x0660..=0x0669 | 0x06F0..=0x06F9)
}

pub fn has_rtl(text: &str) -> bool {
    text.chars().any(is_rtl)
}

struct PageFont<'a> {
    encoding: Encoding<'a>,
    /// Bytes per glyph code.
    code_len: usize,
}

impl PageFont<'_> {
    /// The text of each glyph. A ligature is one glyph with several letters
    /// that are already in reading order, so it must not be taken apart.
    fn glyphs(&self, bytes: &[u8]) -> Vec<String> {
        let Ok(whole) = self.encoding.bytes_to_string(bytes) else {
            return Vec::new();
        };
        let glyphs: Vec<String> = bytes
            .chunks(self.code_len)
            .map(|code| self.encoding.bytes_to_string(code).unwrap_or_default())
            .collect();
        if glyphs.concat() == whole {
            glyphs
        } else {
            // Another code length than assumed.
            whole.chars().map(String::from).collect()
        }
    }
}

enum Mark {
    /// The glyphs inside are drawings of a text that was already added.
    ActualText,
    /// The file itself says the glyphs inside run backwards.
    Reversed,
    Other,
}

#[derive(Default)]
struct Line {
    glyphs: Vec<String>,
    reversed: bool,
}

#[derive(Default)]
struct Page {
    lines: Vec<Line>,
    line: Line,
    marks: Vec<Mark>,
}

impl Page {
    fn push(&mut self, glyph: String) {
        if self.marks.iter().any(|m| matches!(m, Mark::ActualText)) {
            return;
        }
        self.line.reversed |= self.marks.iter().any(|m| matches!(m, Mark::Reversed));
        self.line.glyphs.push(glyph);
    }

    fn end_line(&mut self) {
        let line = std::mem::take(&mut self.line);
        if !line.glyphs.is_empty() {
            self.lines.push(line);
        }
    }

    /// Same spacing rules as `lopdf`.
    fn show(&mut self, font: &PageFont, operands: &[Object]) {
        for operand in operands {
            match operand {
                Object::String(bytes, _) => {
                    for glyph in font.glyphs(bytes) {
                        self.push(glyph);
                    }
                }
                Object::Array(items) => {
                    self.show(font, items);
                    self.push(" ".to_string());
                }
                Object::Integer(offset) if *offset < -100 => self.push(" ".to_string()),
                _ => {}
            }
        }
    }

    fn begin_marked(&mut self, tag: Option<&Object>, properties: Option<&Object>) {
        let actual = match properties {
            Some(Object::Dictionary(dict)) => actual_text(dict),
            _ => None,
        };
        let mark = if let Some(text) = actual {
            self.push(text);
            Mark::ActualText
        } else if matches!(tag, Some(Object::Name(name)) if name.as_slice() == b"ReversedChars") {
            Mark::Reversed
        } else {
            Mark::Other
        };
        self.marks.push(mark);
    }
}

fn actual_text(properties: &Dictionary) -> Option<String> {
    let Ok(Object::String(bytes, _)) = properties.get(b"ActualText") else {
        return None;
    };
    Some(match bytes.strip_prefix(&[0xFE, 0xFF]) {
        Some(utf16) => {
            let units: Vec<u16> = utf16
                .as_chunks::<2>()
                .0
                .iter()
                .map(|pair| u16::from_be_bytes(*pair))
                .collect();
            String::from_utf16_lossy(&units)
        }
        None => bytes.iter().map(|&b| b as char).collect(),
    })
}

/// The text of one page in reading order, or `None` when it cannot be read.
pub fn page_text(doc: &Document, page_num: u32) -> Option<String> {
    let page_id = *doc.get_pages().get(&page_num)?;
    let fonts: BTreeMap<Vec<u8>, PageFont> = doc
        .get_page_fonts(page_id)
        .ok()?
        .into_iter()
        .filter_map(|(name, font)| {
            let encoding = font
                .get_font_encoding_with_limit(doc, DEFAULT_MAX_DECOMPRESSED_SIZE)
                .ok()?;
            let composite = matches!(
                font.get_deref(b"Subtype", doc),
                Ok(Object::Name(subtype)) if subtype.as_slice() == b"Type0"
            );
            let code_len = if composite { 2 } else { 1 };
            Some((name, PageFont { encoding, code_len }))
        })
        .collect();
    let data = doc
        .get_page_content_with_limit(page_id, DEFAULT_MAX_DECOMPRESSED_SIZE)
        .ok()?;
    let content = Content::decode(&data).ok()?;

    let mut page = Page::default();
    let mut font: Option<&PageFont> = None;
    for operation in &content.operations {
        let operands = operation.operands.as_slice();
        match operation.operator.as_str() {
            "Tf" => {
                font = match operands.first() {
                    Some(Object::Name(name)) => fonts.get(name),
                    _ => None,
                }
            }
            "Tj" | "TJ" => {
                if let Some(font) = font {
                    page.show(font, operands);
                }
            }
            "'" => {
                page.end_line();
                if let Some(font) = font {
                    page.show(font, operands);
                }
            }
            "\"" => {
                page.end_line();
                if let (Some(font), Some(text)) = (font, operands.get(2)) {
                    page.show(font, std::slice::from_ref(text));
                }
            }
            "T*" | "ET" => page.end_line(),
            "BMC" => page.begin_marked(operands.first(), None),
            "BDC" => page.begin_marked(operands.first(), operands.get(1)),
            "EMC" => {
                page.marks.pop();
            }
            _ => {}
        }
    }
    page.end_line();

    let visual = painted_order(&page.lines);
    let lines: Vec<String> = page
        .lines
        .into_iter()
        .map(|line| {
            let visual = visual || line.reversed;
            reading_order(line.glyphs, visual)
        })
        .collect();
    Some(lines.join("\n"))
}

/// Whether the unmarked lines of a page hold their glyphs in painted order.
///
/// They normally do. A few files store reading order instead (invisible text
/// over a scan, for example), so count the words that show it: "ال" starts a
/// word, and "ة", "ى" and the Hebrew final letters end one.
fn painted_order(lines: &[Line]) -> bool {
    const ONLY_LAST: [char; 7] = ['ة', 'ى', 'ך', 'ם', 'ן', 'ף', 'ץ'];
    let (mut painted, mut reading) = (0usize, 0usize);
    for line in lines.iter().filter(|line| !line.reversed) {
        let text = plain_letters(&line.glyphs.concat());
        for word in text.split(|c| !is_rtl(c)) {
            if word.chars().count() < 4 {
                continue;
            }
            reading += usize::from(word.starts_with("ال"));
            reading += usize::from(word.ends_with(ONLY_LAST));
            painted += usize::from(word.ends_with("لا"));
            painted += usize::from(word.starts_with(ONLY_LAST));
        }
    }
    painted >= reading
}

fn reading_order(mut glyphs: Vec<String>, visual: bool) -> String {
    if visual && glyphs.iter().any(|glyph| has_rtl(glyph)) {
        glyphs.reverse();
        // Latin words and numbers were in the right order; turn them back.
        let is_ltr = |glyph: &String| !has_rtl(glyph) && glyph.chars().any(|c| c.is_alphanumeric());
        let mut start = 0;
        while start < glyphs.len() {
            if !is_ltr(&glyphs[start]) {
                start += 1;
                continue;
            }
            let mut end = start;
            for (offset, glyph) in glyphs[start..].iter().enumerate() {
                if has_rtl(glyph) {
                    break;
                }
                if is_ltr(glyph) {
                    end = start + offset;
                }
            }
            glyphs[start..=end].reverse();
            start = end + 1;
        }
    }
    plain_letters(&glyphs.concat())
}

/// Replaces the contextual letter shapes some files use ("ﺳ") with the letters
/// people type ("س").
fn plain_letters(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        if matches!(c as u32, 0xFB1D..=0xFDFF | 0xFE70..=0xFEFC) {
            // A mark on its own decomposes to a space and the mark.
            out.extend(std::iter::once(c).nfkc().filter(|c| *c != ' '));
        } else {
            out.push(c);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn glyphs(text: &str) -> Vec<String> {
        text.chars().map(String::from).collect()
    }

    fn painted(text: &str) -> Vec<String> {
        let mut glyphs = glyphs(text);
        glyphs.reverse();
        glyphs
    }

    #[test]
    fn painted_arabic_is_put_in_reading_order() {
        assert_eq!(
            reading_order(painted("تقرير الميزانية"), true),
            "تقرير الميزانية"
        );
    }

    #[test]
    fn numbers_and_latin_words_inside_arabic_keep_their_order() {
        // On the page: 2026 (left), then the Arabic word (right).
        let mut line = glyphs("v1.5 2026 ");
        line.extend(painted("تقرير"));
        assert_eq!(reading_order(line, true), "تقرير v1.5 2026");
    }

    #[test]
    fn a_ligature_glyph_stays_in_one_piece() {
        let line = vec!["م".into(), "لا".into(), "س".into()];
        assert_eq!(reading_order(line, true), "سلام");
        let shaped = vec!["\u{FEE1}".into(), "\u{FEFC}".into(), "\u{FEB3}".into()];
        assert_eq!(reading_order(shaped, true), "سلام");
    }

    #[test]
    fn lines_without_arabic_are_left_alone() {
        assert_eq!(reading_order(glyphs("page 12"), true), "page 12");
    }

    #[test]
    fn text_stored_in_reading_order_is_recognized() {
        let line = |glyphs| Line {
            glyphs,
            reversed: false,
        };
        let text = "تقرير الميزانية السنوية لشركة النخيل";
        assert!(!painted_order(&[line(glyphs(text))]));
        assert!(painted_order(&[line(painted(text))]));
    }
}
