Files whose content the search must find, each with words no other file has.

- `browser-amiri.pdf`, `phone-naskh.pdf`, `handbook.pdf`: saved by Chromium
  ("Save as PDF"). It stores Arabic letters in painted order, and draws the
  Naskh font as strokes and dots with the letters in `/ActualText`.
- `receipt-python.pdf`: ReportLab with `arabic-reshaper` and `python-bidi`, the
  usual way Python programs write Arabic: contextual letter shapes, painted
  order, nothing in the file that says so.
- `rasala.docx`, `minutes.docx`: written by the `docx` npm package.

The PDFs embed subsets of Amiri and Noto Naskh Arabic (SIL Open Font License).
`ci/android/emulator-index.sh` uses the same files on the phone.
