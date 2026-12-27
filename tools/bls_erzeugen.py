import pathlib, sys, zipfile
import xml.etree.ElementTree as ET

# Aufruf: bls_erzeugen.py BLS_4_0_Daten_2025_DE.xlsx
NS = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
TSV = pathlib.Path(__file__).resolve().parent.parent / "crates/domain/data/bls.tsv"

def rows(path):
    with zipfile.ZipFile(path) as xlsx:
        shared = ["".join(t.text or "" for t in si.iter(NS + "t"))
                  for si in ET.fromstring(xlsx.read("xl/sharedStrings.xml"))]
        with xlsx.open("xl/worksheets/sheet1.xml") as sheet:
            for _, row in ET.iterparse(sheet):
                if row.tag != NS + "row":
                    continue
                cells = {}
                for c in row:
                    v = c.find(NS + "v")
                    if v is not None:
                        col = c.get("r").rstrip("0123456789")
                        cells[col] = shared[int(v.text)] if c.get("t") == "s" else v.text
                yield cells
                row.clear()

table = rows(sys.argv[1])
head = {title: col for col, title in next(table).items()}
key_col = head["BLS Code"]
name_col = head["Lebensmittelbezeichnung"]
kcal_col = head["ENERCC Energie (Kilokalorien) [kcal/100g]"]
macro_cols = [head[title] for title in (
    "PROT625 Protein (Nx6,25) [g/100g]", "FAT Fett [g/100g]", "CHO Kohlenhydrate, verfügbar [g/100g]")]

def macro(cell):
    if cell == "-":
        return cell
    return "TR" if cell == "TR" or cell.startswith("<LO") else f"{float(cell):g}"

foods, skipped = [], []
for cells in table:
    key, name = cells[key_col], " ".join(cells[name_col].split())
    kcal = cells.get(kcal_col, "").strip()
    try:
        kcal = f"{float(kcal):g}"
    except ValueError:
        skipped.append((key, name, kcal))
        continue
    foods.append((key, name, kcal, *(macro(cells[col].strip()) for col in macro_cols)))

TSV.parent.mkdir(exist_ok=True)
TSV.write_text("".join("\t".join(f) + "\n" for f in sorted(foods)), encoding="utf-8", newline="\n")

print(f"{len(foods)} Zeilen, {len(skipped)} ohne kcal-Wert weggelassen")
for key, name, kcal in skipped:
    print(f"  {key} {name} {kcal!r}")
for label, column in zip(("Eiweiß", "Fett", "Kohlenhydrate"), list(zip(*foods))[3:]):
    print(f"{label}: {column.count('TR')} mal Spuren, {column.count('-')} ohne Wert")
