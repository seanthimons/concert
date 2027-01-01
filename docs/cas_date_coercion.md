# CASRNs that spreadsheets turn into dates

Spreadsheet applications can read a CASRN such as `75-09-2` as a date.
`read_excel_robust()` returns date cells as ISO dates and
`repair_cas_date_coercion()` rebuilds the CASRN when the result passes the
CASRN checksum. Anything else is flagged, set to `NA`, and reported with advice
to re-export the column as Text.

## Tested

LibreOffice Calc 26.2, headless, on Linux. The input was a CSV of 297
checksum-valid CASRN-shaped values: 27 first parts from 10 to 51207, each with
11 middle parts (01, 02, 05, 09 to 13, 28, 31, 64). It was imported with "detect
special numbers" on, saved as xlsx, and that xlsx was exported to CSV. Both
files were then read with `safely_read_file()`.

| Import locale | `10-01-5` becomes | Values changed | Repaired from xlsx | Repaired from CSV |
|---|---|---|---|---|
| en-US, en-GB, de-DE, ja-JP, zh-CN | `2010-01-05` | 168 | 168 | 168 |
| sv-SE, fr-CA | 5 January 2010, exported to CSV as `01/05/2010` | 168 | 168 | 70, other 98 flagged |
| fr-FR | 10 January 2005, exported to CSV as `01/10/2005` | 169 | 167, other 2 flagged | 116, other 53 flagged |

No value was changed to a different valid CASRN, and none of the changed values
went unflagged. The shapes seen:

| Shape read | Example | Source value | Handling |
|---|---|---|---|
| Year-month-day | `2010-01-05`, `0103-02-06`, `19303-11-08` | `10-01-5`, `103-02-6`, `19303-11-8` | Repaired |
| Date cell before 1900 (negative serial in xlsx) | `-656304` | `103-02-6` | Read as `0103-02-06`, then repaired |
| Day-month-year date cell (fr-FR) | `2005-01-10` | `10-01-5` | Repaired, unless month-day-year also gives a valid CASRN |
| Slash date | `01/10/2005` | `10-01-5` | Flagged only, the order depends on the locale |

Google Sheets shapes (`0103-02-06`, `10-13-2009`) were added earlier for #35 and
were not retested here.

## Not tested

- Microsoft Excel, desktop or web, in any locale
- Google Sheets in locales other than the one behind #35
- Values typed or pasted into a cell instead of imported from CSV

Add a shape to `repair_cas_date_coercion()` only after seeing it in a file from
the application, with a test and a row in the table above.
