# يقرأ ملف xlsx ويطبع JSON: الأوراق، اتجاه RTL، الصفوف، أنواع خلايا الصف الأول، وأي خلايا صيغ
import sys, json
from openpyxl import load_workbook
wb = load_workbook(sys.argv[1])
out = {'sheets': []}
for ws in wb.worksheets:
    rows = [[c.value for c in r] for r in ws.iter_rows()]
    types = [[c.data_type for c in r] for r in ws.iter_rows(min_row=2, max_row=2)]
    forms = [c.coordinate for r in ws.iter_rows() for c in r if c.data_type == 'f']
    out['sheets'].append({'title': ws.title, 'rtl': bool(ws.sheet_view.rightToLeft), 'rows': rows, 'types': types[0] if types else [], 'formulas': forms})
print(json.dumps(out, ensure_ascii=False, default=str))
