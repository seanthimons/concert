"""Build merged_cells.xlsx and date1904.xlsx in tests/testthat/fixtures (synthetic data).

writexl cannot merge cells or use the 1904 date system, so this needs openpyxl:
    uv run --with openpyxl python data-raw/merged_cells_fixture.py
"""

from pathlib import Path

from openpyxl import Workbook
from openpyxl.utils.datetime import CALENDAR_MAC_1904

HEADER = [
    ["Group", "Chemical", "CASRN", "Result", None, "Units"],
    [None, None, None, "Min", "Max", None],
]
HEADER_MERGES = [(0, 0, 1, 0), (0, 1, 1, 1), (0, 2, 1, 2), (0, 3, 0, 4), (0, 5, 1, 5)]


def add(book, title, rows, merges=(), row=1, col=1):
    """Write rows with their top-left cell at (row, col); merges are 0-based r1, c1, r2, c2."""
    sheet = book.create_sheet(title)
    for i, values in enumerate(rows):
        for j, value in enumerate(values):
            if value is not None:
                sheet.cell(row + i, col + j, value)
    for r1, c1, r2, c2 in merges:
        sheet.merge_cells(start_row=row + r1, start_column=col + c1, end_row=row + r2, end_column=col + c2)
    return sheet


book = Workbook()
book.remove(book.active)
add(book, "Archive", [["Superseded"], ["Do not use"]]).sheet_state = "hidden"

# Same headers and layout, different chemicals; tables start at B4 and C3
body_merges = [(2, 0, 3, 0), (2, 5, 3, 5)]
add(
    book,
    "Site A",
    HEADER + [["Metals", "Lead", "7439-92-1", 1, 2, "ug/L"], [None, "Zinc", "7440-66-6", 3, 4, None]],
    HEADER_MERGES + body_merges,
    row=4,
    col=2,
)
add(
    book,
    "Site B",
    HEADER + [["VOC", "Benzene", "71-43-2", 5, 6, "mg/L"], [None, "Toluene", "108-88-3", 7, 8, None]],
    HEADER_MERGES + body_merges,
    row=3,
    col=3,
)

# Title across the table, metadata beside a label, a name merged across Name
# and CASRN, a merge that runs past the last record, and a footnote
add(
    book,
    "Report",
    [
        ["Annual monitoring report", None, None, None, None],
        ["Laboratory", "Example Lab", None, None, None],
        ["Chemical", "CASRN", "Value", "Units", "Site"],
        ["Lead", "7439-92-1", 1, "ug/L", "North"],
        ["Unlisted mixture", None, 2, "ug/L", None],
        [None, None, 3, "ug/L", "South"],
        ["Zinc", "7440-66-6", 4, "ug/L", "East"],
        [None, None, None, None, None],
        ["Values below the reporting limit are not shown.", None, None, None, None],
        [None, None, None, None, None],
    ],
    [(0, 0, 0, 4), (1, 1, 1, 2), (4, 0, 5, 1), (6, 4, 7, 4), (8, 0, 9, 4)],
)

# A merged label with nothing beneath it: both columns hold results
add(
    book,
    "One tier",
    [["Chemical", "CASRN", "Result", None], ["Lead", "7439-92-1", 1, 2], ["Zinc", "7440-66-6", 3, 4]],
    [(0, 2, 0, 3)],
)

# Blank cells that are not merged
add(
    book,
    "Sparse",
    [
        ["Note", "Chemical", "CASRN", "Value"],
        ["recheck", "Lead", "7439-92-1", 1],
        [None, "Zinc", "7440-66-6", 2],
        [None, "Benzene", "71-43-2", 3],
    ],
)

out = Path(__file__).parents[1] / "tests" / "testthat" / "fixtures" / "merged_cells.xlsx"
out.parent.mkdir(exist_ok=True)
book.active = 1
book.save(out)

# Dates counted from 1904, one of them before it
book = Workbook()
book.epoch = CALENDAR_MAC_1904
for i, value in enumerate(["casrn", 26177, -1461], start=1):
    cell = book.active.cell(row=i, column=1, value=value)
    if i > 1:
        cell.number_format = "yyyy-mm-dd"
book.save(out.with_name("date1904.xlsx"))
