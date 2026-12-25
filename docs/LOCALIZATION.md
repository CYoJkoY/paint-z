# Editing translations

[`src/native/messages.csv`](../src/native/messages.csv) is the source of truth
for the native GUI. Edit it in any UTF-8 text editor, or use a spreadsheet
editor that exports comma-separated UTF-8. Do not edit the generated files.

- The header starts with `key,en` and must contain at least 13 distinct
  language columns, including English. Use language tags such as `fr`,
  `zh-CN`, or `pt-BR`; the locale code is also the generated filename stem.
- Each row has the same number of fields as the header. The key must be
  unique, start with a lowercase ASCII letter, and contain only lowercase
  ASCII letters, digits, and underscores. Keep existing keys stable.
- English cells are required. Leave a non-English cell empty to use English
  for that key. Keep product names, shortcuts, and file extensions intact;
  keep text for buttons and the tool wheel short.
- Put fields that contain a comma, double quote, or real line break in
  double quotes. Inside a quoted field, write `""` for a literal `"`.
  The characters `\n` in the CSV are literal, not a line break. LF and CRLF
  record endings and an optional UTF-8 BOM are accepted. Use multiline text
  in dialog labels; keep toolbar, wheel, and status labels on one line.

For example, in the `key` and `en` columns of a row:

```csv
example_notice,"First line, with a comma.
Second line, with ""quotes""."
```

Run `zig build translations` to validate the CSV and regenerate
`zig-out/bin/translations/<locale>.translation`. A normal `zig build` or
`zig build gui` does this automatically. The generator reports malformed CSV
by record number, counting a quoted multiline field as part of the same record.

Each `.translation` is UTF-8 JSON with a `locale` tag and a `messages` map. The
build writes one file per language, including `en.translation`; the running GUI
uses its built-in English strings rather than opening that file. An English
session reads no packs. Other sessions read at most one pack, with a 16 MiB
size limit, and never open the source CSV. Regional tags first try an exact
match, then a less specific tag; Traditional Chinese variants can use `zh-TW`,
generic Chinese uses `zh-CN`, and generic Portuguese uses `pt-BR`.
