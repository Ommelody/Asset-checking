# Asset checking

ระบบตรวจนับครุภัณฑ์ด้วย QR Code (PWA) เก็บข้อมูลบน Supabase และส่งสำเนาผลตรวจลง Google Sheet

```
แอป (มือถือ/คอม)  ⇄  Supabase  →  Google Sheet (AJ:AM ทุก 5 นาที)
                         ↑
                  ทะเบียนครุภัณฑ์จาก Google Sheet (ทุกเช้า)
```

## ติดตั้ง

1. **ฐานข้อมูล** เปิด Supabase → SQL Editor วางไฟล์ `supabase/01_setup.sql` ทั้งไฟล์แล้วกด Run
2. **PIN และ sync key** ใช้คำสั่งใน `supabase/02_pin_and_key.sql` ทีละคำสั่ง ตั้ง PIN ของทีม แล้วคัดลอก sync key ไว้
3. **Google Sheet** เปิด Sheet เดิม → ส่วนขยาย → Apps Script → เพิ่มไฟล์สคริปต์ใหม่ วาง `google-sheet/AssetCheckingSync.gs`
   ใส่ sync key ที่บรรทัด `AC_SYNC_KEY` → บันทึก → เลือก `acInstall` → Run (ส่งทะเบียนทั้งหมดขึ้น Supabase และตั้งเวลาซิงค์)
4. **เปิดเว็บ** GitHub → Settings → Pages → Deploy from a branch → `main` / `(root)`

## เรื่องที่ควรรู้

- ผลที่บันทึกจากแอปเป็นตัวจริง ถ้าแก้ AJ:AM ใน Sheet เองหลังจากนั้น ค่านั้นจะไม่ถูกส่งกลับขึ้นแอป
- แก้ชื่อ หมายเหตุ ที่ตั้งเดิม หรือเพิ่มครุภัณฑ์ใหม่ ให้ทำใน Sheet แล้วรอรอบเช้า หรือกดเมนู **Asset checking → ส่งทะเบียนครุภัณฑ์ขึ้นระบบ**
- แถวที่ลบออกจาก Sheet จะยังอยู่ในแอป
- ออฟไลน์ใช้งานต่อได้ ผลจะค้างในเครื่องและส่งเองเมื่อมีสัญญาณ ถ้าสองคนตรวจชิ้นเดียวกัน ระบบเก็บผลที่ตรวจทีหลัง
- เปลี่ยน PIN ด้วยคำสั่ง `set_pin` เดิม ทุกเครื่องจะต้องเข้าใหม่
- ดูประวัติว่าใครตรวจอะไรเมื่อไร: `select * from asset_checking.check_log order by id desc;`
- repo นี้ไม่มีข้อมูลครุภัณฑ์อยู่ในไฟล์ อย่าใส่ PIN หรือ sync key ลงใน repo
- รูปครุภัณฑ์อยู่ใน `images/` ตั้งชื่อตามรหัสกลุ่ม เช่น `PCH-14.jpg`
