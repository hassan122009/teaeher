# يبني ملف استيراد تجريبي: python3 -I make_import_xlsx.py out.xlsx كود1 كود2
import sys
from openpyxl import Workbook
out, code_a, code_b = sys.argv[1], sys.argv[2], sys.argv[3]
wb = Workbook(); ws = wb.active; ws.title = 'الطلاب'
ws.append(['الاسم', 'رقم الأب', 'رقم الطالب', 'الكود', 'المجموعة', 'ملاحظات', 'السنتر'])
ws.append(['أحمد علي حسن', '01012345678', None, None, 'مجموعة 1', 'x', None])             # 2 جاهز، كارت تلقائي، مجموعة بالاسم
ws.append(['منى سعيد إبراهيم', 1012345679, None, code_a, None, None, None])             # 3 جاهز، رقم بلا صفر بادئ، كود محدد
ws.append([None, '01011112222', None, None, None, None, None])                           # 4 اسم ناقص
ws.append(['سلمى عادل', '0123', None, None, None, None, None])                           # 5 رقم غير صالح
ws.append(['كود مكرر أ', '01022223333', None, code_b, None, None, None])                # 6 جاهز بكود محدد
ws.append(['كود مكرر ب', '01022224444', None, code_b, None, None, None])                # 7 كود مكرر داخل الملف
ws.append(['كود قصير', '01033334444', None, '12', None, None, None])                     # 8 كود غير صالح
ws.append(['بأرقام هندية', '٠١٠٥٥٥٥٦٦٦٦', None, None, 'مجموعة 1', None, None])          # 9 جاهز، أرقام عربية-هندية
ws.append(['سنتر مجهول', '01066667777', None, None, None, None, 'سنتر لا وجود له'])     # 10 سنتر غير معروف
ws.append(['مثال — احذف هذا الصف', '01000000000', None, None, None, None, None])       # 11 صف المثال يُتجاهل
ws.append([None] * 7)                                                                      # 12 فارغ
wb.save(out)
