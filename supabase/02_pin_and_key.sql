-- รันทีละคำสั่ง (ลากคลุมบรรทัดนั้นแล้วกด Run) อย่าบันทึก PIN จริงกลับลง GitHub

-- 1) ตั้ง PIN ของทีม อย่างน้อย 6 ตัว (เปลี่ยน PIN ภายหลังก็ใช้คำสั่งนี้ ทุกเครื่องจะต้องเข้าใหม่)
select asset_checking.set_pin('ใส่ PIN ตรงนี้');

-- 2) สร้าง sync key สำหรับ Google Sheet แล้วคัดลอกผลลัพธ์ไปใส่ใน Apps Script
--    (แสดงครั้งเดียว รันซ้ำจะได้ key ใหม่และ key เดิมใช้ไม่ได้)
select asset_checking.new_sync_key();
