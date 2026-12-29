/***********************************************************************
 *  Asset checking — เชื่อม Google Sheet กับ Supabase
 *  - ทะเบียนครุภัณฑ์:  Sheet → Supabase  (ทุกเช้า หรือกดเมนู)
 *  - ผลตรวจนับ:       Supabase → Sheet  (ทุก 5 นาที ลงคอลัมน์ AJ, AK, AL, AM)
 *
 *  ติดตั้ง: เพิ่มเป็นไฟล์ใหม่ใน Apps Script ของ Sheet เดิม (ไม่ต้องลบ Code.gs เดิม)
 *  1) บันทึก → เลือกฟังก์ชัน acInstall → กด Run
 *  2) ครั้งแรกจะแสดงคำสั่ง SQL หนึ่งคำสั่ง ให้คัดลอกไปรันใน Supabase SQL Editor
 *  3) กลับมากด Run acInstall อีกครั้ง
 *  (สคริปต์สร้างและเก็บ sync key เอง ไม่ต้องกรอก)
 ***********************************************************************/

var AC_URL   = 'https://rduvaovnnrifdgrfeumr.supabase.co';
var AC_ANON  = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJkdXZhb3ZubnJpZmRncmZldW1yIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODEwMDc4NDEsImV4cCI6MjA5NjU4Mzg0MX0.rJSn9XZC-_QCsUUI0wtoXwA-qLSzbPRoICUkS8Ar39o';
var AC_SHEET = 'ALL';
var AC_BAD_KEY = 'sync key ยังไม่ตรงกับฐานข้อมูล ให้รัน acInstall';
// คอลัมน์ในชีต (A=1)
var AC_COL = { code: 2, name: 3, srcFloor: 19, srcDept: 20, note: 27, origLoc: 28, placeLoc: 33,
               status: 36, floor: 37, dept: 38, room: 39, workType: 41 };

/** รันครั้งเดียวหลังใส่ key: ตั้งเวลาทำงาน เพิ่มเมนู และส่งทะเบียนชุดแรก */
function acInstall() {
  try {
    acCall_('ac_sheet_changes', { p_after: 0, p_limit: 1 });   // ตรวจ key ก่อน
  } catch (e) {
    if (e.message !== AC_BAD_KEY) throw e;
    console.log('เหลืออีกขั้นเดียว: คัดลอกคำสั่งด้านล่างทั้งหมดไปรันใน Supabase SQL Editor (โปรเจค '
      + AC_URL.replace(/^https:\/\/|\..*$/g, '') + ') แล้วกลับมารัน acInstall อีกครั้ง');
    console.log(acKeySql_());
    return;
  }
  var mine = ['acMenu', 'acPullResults', 'acPushRegister'];
  ScriptApp.getProjectTriggers().forEach(function (t) {
    if (mine.indexOf(t.getHandlerFunction()) >= 0) ScriptApp.deleteTrigger(t);
  });
  ScriptApp.newTrigger('acMenu').forSpreadsheet(SpreadsheetApp.getActive()).onOpen().create();
  ScriptApp.newTrigger('acPullResults').timeBased().everyMinutes(5).create();
  ScriptApp.newTrigger('acPushRegister').timeBased().everyDays(1).atHour(5).create();
  acPushRegister();
}

function acMenu() {
  SpreadsheetApp.getUi().createMenu('Asset checking')
    .addItem('ส่งทะเบียนครุภัณฑ์ขึ้นระบบ', 'acPushRegister')
    .addItem('ดึงผลตรวจล่าสุดลงชีต', 'acPullResults')
    .addToUi();
}

/** Sheet → Supabase: เพิ่มรายการใหม่และแก้รายละเอียด ผลที่ตรวจจากแอปแล้วจะไม่ถูกทับ */
function acPushRegister() {
  var sh = acSheet_(), n = sh.getLastRow() - 1;
  if (n < 1) throw new Error('ไม่มีข้อมูลในชีต ' + AC_SHEET);
  var v = sh.getRange(2, 1, n, AC_COL.workType).getDisplayValues();
  var order = ['name', 'note', 'origLoc', 'placeLoc', 'workType', 'srcFloor', 'srcDept', 'status', 'floor', 'dept', 'room'];
  var rows = [];
  for (var i = 0; i < n; i++) {
    var code = acClean_(v[i][AC_COL.code - 1]);
    if (!code) continue;
    rows.push([code, i + 2].concat(order.map(function (k) { return acClean_(v[i][AC_COL[k] - 1]); })));
  }
  var changed = 0, total = 0;
  for (var s = 0; s < rows.length; s += 1000) {
    var r = acCall_('ac_sheet_import', { p_rows: rows.slice(s, s + 1000) });
    changed += r.changed; total = r.total;
  }
  acToast_('ส่งทะเบียนแล้ว เพิ่ม/แก้ไข ' + changed + ' รายการ รวมในระบบ ' + total + ' รายการ');
}

/** Supabase → Sheet: เขียนเฉพาะผลที่เปลี่ยนตั้งแต่รอบก่อน */
function acPullResults() {
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(10000)) return;
  try {
    var props = PropertiesService.getScriptProperties();
    var start = Date.now(), after = Number(props.getProperty('AC_CURSOR') || 0);
    var sh = null, index = null, written = 0, missing = [], more = true;
    while (more && Date.now() - start < 240000) {
      var r = acCall_('ac_sheet_changes', { p_after: after, p_limit: 200 });
      if (r.rows.length && !index) { sh = acSheet_(); index = acIndex_(sh); }
      r.rows.forEach(function (x) {
        var row = index[String(x[0]).trim().toUpperCase()];
        if (!row) { missing.push(x[0]); return; }
        sh.getRange(row, AC_COL.status, 1, 4).setValues([[x[1], x[2], x[3], x[4]]]);
        written++;
      });
      SpreadsheetApp.flush();
      after = r.last; more = r.more;
      props.setProperty('AC_CURSOR', String(after));
    }
    if (missing.length) console.warn('ไม่พบรหัสในชีต: ' + missing.join(', '));
    if (written) acToast_('เขียนผลตรวจลงชีต ' + written + ' รายการ');
  } finally { lock.releaseLock(); }
}

/** sync key สร้างครั้งแรกอัตโนมัติ เก็บใน Script Properties ของชีตนี้ */
function acKey_() {
  var props = PropertiesService.getScriptProperties(), k = props.getProperty('AC_KEY');
  if (!k) {
    k = (Utilities.getUuid() + Utilities.getUuid()).replace(/-/g, '');
    props.setProperty('AC_KEY', k);
  }
  return k;
}

/** คำสั่ง SQL ที่ลงทะเบียน key นี้กับฐานข้อมูล (มีเฉพาะค่าแฮช ไม่ใช่ตัว key) */
function acKeySql_() {
  var hash = Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, acKey_(), Utilities.Charset.UTF_8)
    .map(function (b) { return ('0' + (b & 255).toString(16)).slice(-2); }).join('');
  return "insert into asset_checking.config (name, value) values ('sync_key_hash', '" + hash + "') "
    + "on conflict (name) do update set value = excluded.value returning 'ลงทะเบียน key แล้ว' as result;";
}

function acSheet_() {
  var sh = SpreadsheetApp.getActive().getSheetByName(AC_SHEET);
  if (!sh) throw new Error('ไม่พบชีตชื่อ ' + AC_SHEET);
  return sh;
}

function acIndex_(sh) {
  var codes = sh.getRange(2, AC_COL.code, sh.getLastRow() - 1, 1).getDisplayValues(), m = {};
  for (var i = 0; i < codes.length; i++) {
    var k = String(codes[i][0]).trim().toUpperCase();
    if (k && !m[k]) m[k] = i + 2;
  }
  return m;
}

function acClean_(v) {
  var s = String(v == null ? '' : v).trim();
  return /^#(NAME\?|REF!|VALUE!|N\/A|DIV\/0!|NULL!|NUM!|ERROR!|CALC!|SPILL!)$/i.test(s) ? '' : s;
}

function acCall_(fn, args) {
  args.p_key = acKey_();
  var res = UrlFetchApp.fetch(AC_URL + '/rest/v1/rpc/' + fn, {
    method: 'post', contentType: 'application/json', muteHttpExceptions: true,
    headers: { apikey: AC_ANON, Authorization: 'Bearer ' + AC_ANON }, payload: JSON.stringify(args)
  });
  if (res.getResponseCode() !== 200) throw new Error('Supabase ตอบกลับ ' + res.getResponseCode() + ': ' + res.getContentText().slice(0, 300));
  var data = JSON.parse(res.getContentText());
  if (!data.ok) throw new Error(data.error === 'auth' ? AC_BAD_KEY : data.error);
  return data;
}

function acToast_(msg) {
  console.log(msg);
  try { SpreadsheetApp.getActive().toast(msg, 'Asset checking', 6); } catch (e) {}
}
