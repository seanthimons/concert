"""Build merged_cells_demo.xlsx, casrn_dates_demo.csv and casrn_list.txt in data/uat, for testing by hand.

uv run --with openpyxl python data-raw/merged_cells_demo.py
"""

import csv
from datetime import datetime
from pathlib import Path

from openpyxl import Workbook
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import get_column_letter as L

N = None
thin = Side(style="thin", color="999999")
box = Border(left=thin, right=thin, top=thin, bottom=thin)
wb = Workbook()
wb.remove(wb.active)


def add(name, rows, merges=(), head=(), hidden=False):
    ws = wb.create_sheet(name)
    for r in rows:
        ws.append(r)
    w = max(map(len, rows))
    for i, r in enumerate(rows, 1):
        for j in range(1, w + 1):
            c = ws.cell(i, j)
            c.alignment = Alignment(horizontal="center" if i in head else None, vertical="center", wrap_text=True)
            if any(v is not None for v in r[1:]):
                c.border = box
            if i in head:
                c.font = Font(bold=True)
                c.fill = PatternFill("solid", fgColor="DDE6F0")
    for m in merges:
        ws.merge_cells(m)
    for j in range(1, w + 1):
        ws.column_dimensions[L(j)].width = 17
    if hidden:
        ws.sheet_state = "hidden"


add("Lookup", [["code", "meaning"], ["FW", "Fresh water"], ["SW", "Salt water"]], head=[1], hidden=True)
add(
    "Monitoring",
    [
        ["Synthetic Water Monitoring Report"] + [N] * 8,
        ["Prepared for testing; all values are invented"] + [N] * 8,
        [N] * 9,
        ["Site", "Substance", N, "Results", N, N, N, "Units", "Remark"],
        [N, "Chemical", "CASRN", "Surface", N, "Ground", N, N, N],
        [N, N, N, "Min", "Max", "Min", "Max", N, N],
        ["River A", "Lead", "7439-92-1", 1.1, 2.5, 0.4, 0.9, "ug/L", "recheck"],
        [N, "Zinc", "7440-66-6", 10, 22, 5, 8, N, N],
        [N, "Benzene", "71-43-2", 0.2, 0.5, 0.1, 0.3, "mg/L", N],
        ["Lake B", "Toluene", "108-88-3", 3, 7, 1, 2, N, N],
        [N, "Arsenic", "7440-38-2", 0.6, 1.4, N, 1.0, "ug/L", "low flow"],
        [N, "Mixed metals (no CASRN)", N, 4, 9, 2, 6, N, N],
    ],
    [
        "A1:I1",
        "A2:I2",
        "A4:A6",
        "B4:C4",
        "B5:B6",
        "C5:C6",
        "D4:G4",
        "D5:E5",
        "F5:G5",
        "H4:H6",
        "I4:I6",
        "A7:A9",
        "H7:H8",
        "H9:H10",
        "A10:A12",
        "H11:H12",
        "B12:C12",
    ],
    head=[4, 5, 6],
)
add(
    "Monitoring expected",
    [
        [
            "site",
            "substance_chemical",
            "substance_casrn",
            "results_surface_min",
            "results_surface_max",
            "results_ground_min",
            "results_ground_max",
            "units",
            "remark",
        ],
        ["River A", "Lead", "7439-92-1", 1.1, 2.5, 0.4, 0.9, "ug/L", "recheck"],
        ["River A", "Zinc", "7440-66-6", 10, 22, 5, 8, "ug/L", N],
        ["River A", "Benzene", "71-43-2", 0.2, 0.5, 0.1, 0.3, "mg/L", N],
        ["Lake B", "Toluene", "108-88-3", 3, 7, 1, 2, "mg/L", N],
        ["Lake B", "Arsenic", "7440-38-2", 0.6, 1.4, N, 1.0, "ug/L", "low flow"],
        ["Lake B", "Mixed metals (no CASRN)", N, 4, 9, 2, 6, "ug/L", N],
    ],
    head=[1],
)
add(
    "Toxicity",
    [
        ["Chemical", "CASRN", "Species", "NOAEL", N, "LOAEL", N, "Reference"],
        [N, N, N, "Male", "Female", "Male", "Female", N],
        ["Cadmium", "7440-43-9", "Rat", 1, 2, 5, 6, "Study 1"],
        [N, N, "Mouse", 3, 4, 7, 8, N],
        ["Benzene", "71-43-2", "Rat", 10, 12, 20, 24, "Study 2"],
        [N, N, N, 11, 13, 21, 25, "Study 3"],
    ],
    ["A1:A2", "B1:B2", "C1:C2", "D1:E1", "F1:G1", "H1:H2", "A3:A4", "B3:B4", "H3:H4", "A5:A6", "B5:B6"],
    head=[1, 2],
)
add(
    "Toxicity expected",
    [
        ["chemical", "casrn", "species", "noael_male", "noael_female", "loael_male", "loael_female", "reference"],
        ["Cadmium", "7440-43-9", "Rat", 1, 2, 5, 6, "Study 1"],
        ["Cadmium", "7440-43-9", "Mouse", 3, 4, 7, 8, "Study 1"],
        ["Benzene", "71-43-2", "Rat", 10, 12, 20, 24, "Study 2"],
        ["Benzene", "71-43-2", N, 11, 13, 21, 25, "Study 3"],
    ],
    head=[1],
)

# Real CASRNs that look like a year, month and day, then ones that should not convert
DATES = [
    ("Dichloromethane", "75-09-2"),
    ("Vinyl chloride", "75-01-4"),
    ("Acetonitrile", "75-05-8"),
    ("Acrylamide", "79-06-1"),
    ("Trichloroethylene", "79-01-6"),
    ("Nicotine", "54-11-5"),
    ("Caffeine", "58-08-2"),
    ("Dexamethasone", "50-02-2"),
    ("Cyanide", "57-12-5"),
    ("2,4,6-Trichlorophenol", "88-06-2"),
    ("Picloram", "1918-02-1"),
    ("Captafol", "2425-06-1"),
]
SAFE = [
    ("Formaldehyde", "50-00-0"),
    ("Benzene", "71-43-2"),
    ("Vinyl acetate", "108-05-4"),
    ("Methyl tert-butyl ether", "1634-04-4"),
    ("Atrazine", "1912-24-9"),
    ("Lead", "7439-92-1"),
]


def check(cas):
    digits = cas.replace("-", "")
    assert sum(i * int(d) for i, d in enumerate(reversed(digits[:-1]), 1)) % 10 == int(digits[-1]), cas


for _, cas in DATES + SAFE:
    check(cas)


def as_date(cas):
    y, m, d = map(int, cas.split("-"))
    return datetime(y + 1900 if y < 100 else y, m, d)


last = 2 + len(DATES)
end = last + len(SAFE)


def casrn_sheet(name, labels, values):
    rows = [["Group", "Chemical", "CASRN"] + [N] * len(labels[1:]), [N, N] + labels]
    for i, (chemical, cas) in enumerate(DATES + SAFE):
        rows.append(
            [("Looks like a date" if i < len(DATES) else "Should stay text") if i in (0, len(DATES)) else N, chemical]
            + values(cas, i < len(DATES))
        )
    add(name, rows, ["A1:A2", "B1:B2", f"C1:{L(2 + len(labels))}1", f"A3:A{last}", f"A{last + 1}:A{end}"], head=[1, 2])
    for r in range(3, end + 1):
        wb[name].cell(r, 3).number_format = "@"
    return wb[name]


casrn_sheet("CASRN typing test", ["Expected", "Typed", "Pasted"], lambda cas, date: [cas, N, N])
ws = casrn_sheet("CASRN as dates", ["Expected", "Stored"], lambda cas, date: [cas, as_date(cas) if date else cas])
for r in range(3, last + 1):
    ws.cell(r, 4).number_format = "m/d/yyyy"
add(
    "How to test",
    [
        ["Step", "What to do"],
        [1, "Fill in the three blank rows at the bottom of this sheet."],
        [2, "On 'CASRN typing test', type each Expected value into Typed. Do not format the cells first."],
        [3, "Open casrn_list.txt in Notepad, copy everything, and paste it into the first Pasted cell."],
        [
            4,
            "Save this workbook. Then double-click casrn_dates_demo.csv to open it in Excel, and save it twice: as xlsx and as csv, under new names.",
        ],
        [
            5,
            "Upload the three saved files to concert, choosing 'CASRN typing test' in the sheet picker for this workbook.",
        ],
        ["Excel version", N],
        ["Windows region format", N],
        ["Short date format", N],
    ],
    head=[1],
)
wb["How to test"].column_dimensions["A"].width = 24
wb["How to test"].column_dimensions["B"].width = 80
wb.active = wb["How to test"]
out = Path(__file__).parents[1] / "data" / "uat"
wb.save(out / "merged_cells_demo.xlsx")
# "c" keeps Excel from converting the expected values
with open(out / "casrn_dates_demo.csv", "w", newline="") as f:
    csv.writer(f).writerows([["Chemical", "Expected", "CASRN"]] + [[a, "c" + b, b] for a, b in DATES + SAFE])
(out / "casrn_list.txt").write_text("\n".join(b for _, b in DATES + SAFE) + "\n", newline="\r\n")
