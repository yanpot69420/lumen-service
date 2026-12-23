import "../setup";
import { mock } from "bun:test";
import { strict as assert } from "node:assert";
import { readFile } from "node:fs/promises";
import { PGlite } from "@electric-sql/pglite";
import type { Part, Ticket, User } from "@/db/types";

// The real sync engine talks to the real SQL. "Perangkat lain" writes through
// the same RPC, so every conflict below is one the shop can actually meet.
const pg = new PGlite();
const user = (n: number, role: User["role"]): User => ({ id: `00000000-0000-4000-c000-00000000000${n}`, name: role, username: role, role, pinHash: "", salt: "", active: 1, createdAt: 1 });
const owner = user(1, "owner"), ops = user(2, "headops"), cashier = user(3, "kasir");
const staff = [owner, ops, cashier];
const sessionId = (id: string) => id.replace("c000", "d000");
let account = ops.id;
let offline = false;

type Result = { data: unknown; error: { message: string; code?: string } | null };
async function rpc(actor: string, name: string, args: Record<string, unknown>): Promise<Result> {
  if (offline) return { data: null, error: { message: "fetch failed", code: "" } };
  try {
    const data = await pg.transaction(async (tx) => {
      await tx.query("select set_config('request.jwt.claim.sub',$1,true),set_config('request.jwt.claim.session_id',$2,true)", [actor, sessionId(actor)]);
      await tx.exec("set local role authenticated");
      const call = name === "apply_changes"
        ? tx.query<{ r: unknown }>("select apply_changes($1,$2::jsonb) r", [args.p_batch_id, JSON.stringify(args.p_changes)])
        : tx.query<{ r: unknown }>("select sync_page($1,$2,$3) r", [args.p_table, args.p_after, args.p_limit]);
      return (await call).rows[0].r;
    });
    return { data, error: null };
  } catch (error) { return { data: null, error: { message: (error as Error).message, code: (error as { code?: string }).code } }; }
}
mock.module("@/db/supabase", () => ({ isCloud: true, supabase: {
  auth: { getSession: async () => ({ data: { session: { user: { id: account, email: `${account}@lumen.local` } } } }) },
  storage: { from: () => ({ upload: async () => ({ error: null }), download: async () => ({ data: new Blob(["x"]), error: null }) }) },
  rpc: (name: string, args: Record<string, unknown>) => rpc(account, name, args),
} }));
Object.defineProperty(globalThis, "navigator", { value: { onLine: true }, configurable: true });
const store = new Map<string, string>();
Object.defineProperty(globalThis, "localStorage", { value: { getItem: (k: string) => store.get(k) ?? null, setItem: (k: string, v: string) => store.set(k, v), removeItem: (k: string) => store.delete(k) }, configurable: true });

await pg.exec(`create role anon; create role authenticated; create role service_role bypassrls;
  create schema storage; create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]); create table storage.objects(id uuid,bucket_id text,name text); alter table storage.objects enable row level security;
  create schema auth; create table auth.users(id uuid primary key,email text); create table auth.sessions(id uuid primary key,user_id uuid);
  create function auth.uid() returns uuid language sql as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
  create function auth.jwt() returns jsonb language sql as $$select jsonb_build_object('session_id',current_setting('request.jwt.claim.session_id',true))$$;`);
await pg.exec(await readFile(new URL("../../docs/supabase/schema.sql", import.meta.url), "utf8"));
for (const actor of staff) {
  await pg.query("insert into auth.users values($1,$2)", [actor.id, `${actor.id}@lumen.local`]);
  await pg.query("insert into auth.sessions values($1,$2)", [sessionId(actor.id), actor.id]);
  await pg.query("insert into users(id,auth_id,name,username,role) values($1,$1,$2,$3,$4)", [actor.id, actor.name, actor.username, actor.role]);
}

// PGlite detects a browser through window, so define it only after startup.
Object.defineProperty(globalThis, "window", { value: new EventTarget(), configurable: true });
const { db } = await import("@/db/db");
const { adjustPart, restockPart, savePart, sellPart } = await import("@/db/parts");
const { correctPurchase, purchaseContext } = await import("@/db/purchases");
const { closeCash, expectedCashToday, requestCorrection } = await import("@/db/cash");
const { changeStatus, createGaransiClaim, createTicket, payPiutang, removePart, usePart } = await import("@/db/tickets");
const { confirmRejectedCount, discardRejected, getSyncStatus, pullCore, startSync, stopSync, syncNow } = await import("@/db/sync");
await db.open();
const item = (nama: string, stok = 10): Omit<Part, "id"> => ({ nama, brand: "Samsung", kategori: "sparepart", stok, hargaModal: 100_000, hargaJual: 200_000, minStok: 1 });
const local = async (id: string) => (await db.parts.get(id))!;
const server = async (id: string) => (await pg.query<{ stok: number; harga_modal: number; revision: number }>("select stok::int,harga_modal::int,revision::int from parts where id=$1", [id])).rows[0];
async function same(id: string, stok: number, modal: number, why: string) {
  const l = await local(id), s = await server(id);
  assert.deepEqual([l.stok, l.hargaModal, l._version], [stok, modal, s.revision], `perangkat: ${why}`);
  assert.deepEqual([s.stok, s.harga_modal], [stok, modal], `server: ${why}`);
}
async function clean(why: string) { await syncNow(); assert.equal(getSyncStatus().error, undefined, why); assert.equal(await db.outbox.count(), 0, why); assert.equal(getSyncStatus().state, "idle", why); }
/** Another device sells directly against the server's current stock. */
async function otherDeviceSells(id: string, qty: number) {
  const row = (await pg.query<{ p: Record<string, unknown> }>("select to_jsonb(p) p from parts p where id=$1", [id])).rows[0].p;
  const at = new Date();
  const sale = crypto.randomUUID();
  const result = await rpc(owner.id, "apply_changes", { p_batch_id: crypto.randomUUID(), p_changes: [
    { table: "parts", key: id, expected_version: row.revision, row: { ...row, stok: Number(row.stok) - qty } },
    { table: "cash_entries", key: sale, expected_version: 0, row: { id: sale, at: at.toISOString(), day_key: new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Makassar" }).format(at), type: "in", category: "jual_aksesoris", method: "qris", amount: 200_000 * qty, note: "Jual", ref_type: "part", ref_id: id, meta: { qty, modal: 0 }, by_user: owner.id, by_name: "owner", locked: false, voided: false } },
  ] });
  assert.equal(result.error, null, result.error?.message);
}

async function otherDeviceEdits(ticketId: string) {
  const row = (await pg.query<{ t: Record<string, unknown> }>("select to_jsonb(t) t from tickets t where id=$1", [ticketId])).rows[0].t;
  const result = await rpc(owner.id, "apply_changes", { p_batch_id: crypto.randomUUID(), p_changes: [{ table: "tickets", key: ticketId, expected_version: row.revision, row: { ...row, model: "A99" } }] });
  assert.equal(result.error, null, result.error?.message);
}

startSync(ops.id);
await syncNow();
const lcd = await savePart(ops, item("LCD A14"));
await clean("barang baru terkirim");

// 1. Restok saat perangkat lain sudah menjual barang yang sama.
await otherDeviceSells(lcd, 1);
await restockPart(ops, lcd, 5, 600_000, "transfer");
const other = await savePart(ops, item("Baterai A14", 2));
await clean("restok digabung dengan penjualan perangkat lain");
await same(lcd, 14, Math.round((9 * 100_000 + 600_000) / 14), "9 + 5 pcs dengan modal rata-rata baru");
const purchase = (await db.cash.where("refId").equals(lcd).and((row) => row.amount === 600_000).first())!;
assert.deepEqual([purchase.meta?.purchase?.stockBefore, purchase.meta?.purchase?.stockAfter], [9, 14]);
await purchaseContext(purchase.id);

// 2. Beberapa transaksi beruntun pada barang yang sama ikut digeser.
await otherDeviceSells(lcd, 2);
await sellPart(ops, { partId: lcd, qty: 1, harga: 200_000, method: "tunai" });
await restockPart(ops, lcd, 3, 300_000, "tunai");
await clean("penjualan dan restok beruntun digabung");
assert.equal((await server(lcd)).stok, 14);
assert.deepEqual([(await local(lcd)).stok, (await local(lcd)).hargaModal], [14, (await server(lcd)).harga_modal]);

// 3. Hasil hitung fisik tidak ditebak, tetapi tidak menahan transaksi lain.
await otherDeviceSells(lcd, 1);
await adjustPart(ops, lcd, 12, "Opname", 14);
await sellPart(ops, { partId: other, qty: 1, harga: 200_000, method: "tunai" });
await syncNow();
assert.equal((await server(other)).stok, 1, "barang lain tetap terkirim walau ada transaksi yang ditolak");
let rejected = getSyncStatus().rejected;
assert.deepEqual(rejected.map((row) => row.kind), ["count"]);
assert.equal(getSyncStatus().state, "error");
assert.equal((await local(lcd)).stok, 12, "hitungan staf tidak ditimpa pull");
await assert.rejects(discardRejected(cashier, rejected[0].batchId, "coba"), /khusus Owner/);
await confirmRejectedCount(rejected[0].batchId);
await clean("hitungan fisik dipastikan staf");
assert.equal((await server(lcd)).stok, 12);

// 4. Stok server habis: transaksi dibatalkan bersama yang bergantung padanya.
await otherDeviceSells(other, 1);
const cashBefore = (await db.cash.toArray()).filter((row) => row.refId === other).length;
await sellPart(ops, { partId: other, qty: 1, harga: 200_000, method: "tunai" });
await restockPart(ops, other, 4, 400_000, "tunai");
await syncNow();
rejected = getSyncStatus().rejected;
assert.deepEqual(rejected.map((row) => row.kind), ["other"], "stok tidak boleh menjadi minus");
assert.equal(await discardRejected(ops, rejected[0].batchId, "Barang sudah dijual di perangkat lain"), 2);
await clean("antrean bersih setelah dibatalkan");
assert.equal((await local(other)).stok, 0);
assert.equal((await db.cash.toArray()).filter((row) => row.refId === other).length, cashBefore + 1, "hanya penjualan perangkat lain yang tersisa");
assert.equal((await pg.query("select 1 from audit_log where action='batal-antrean' and summary like '%Barang sudah dijual%'")).rows.length, 1);

// 5. Putus koneksi bukan penolakan; antrean utuh dan terkirim saat tersambung.
offline = true;
await sellPart(ops, { partId: lcd, qty: 1, harga: 200_000, method: "tunai" });
await syncNow();
assert.deepEqual(getSyncStatus().rejected, []);
assert.ok(await db.outbox.count() > 0);
offline = false;
await clean("terkirim setelah tersambung");

// 6. Harga jual diubah setelah salah restok, lalu pembelian tetap dapat dikoreksi.
const charger = await savePart(ops, item("Charger A14"));
await Bun.sleep(2);
await restockPart(ops, charger, 15, 500_000, "tunai");
await clean("restok salah ketik");
const typo = await local(charger);
await savePart(ops, { ...typo, hargaJual: 250_000 }, charger, { displayed: typo });
await adjustPart(ops, charger, 15, "Disamakan dengan rak");
await clean("harga dan stok diubah");
const wrong = (await db.cash.where("refId").equals(charger).and((row) => row.amount === 500_000).first())!;
await assert.rejects(purchaseContext(wrong.id), /Penyesuaian kembali ke 25 pcs/);
await adjustPart(ops, charger, 25, "Kembalikan untuk koreksi");
await clean("stok dikembalikan");
await correctPurchase(ops, await purchaseContext(wrong.id), { qty: 5, totalCost: 500_000, kind: "record", method: "tunai", reason: "Salah ketik 15" });
await clean("koreksi pembelian diterima server");
await same(charger, 15, 100_000, "jumlah dan modal benar kembali");
await sellPart(ops, { partId: charger, qty: 1, harga: 250_000, method: "tunai" });
await clean("terjual");
await assert.rejects(purchaseContext(wrong.id), /sudah dijual/);

// 7. Sparepart yang tidak jadi dipakai kembali dengan modal asalnya.
const ic = await savePart(ops, item("IC A14", 2));
const input = { customerName: "Budi", phone: "", brand: "Samsung", model: "A14", keluhan: "Mati", kelengkapan: [], estimasi: 0, dp: 0 };
const fresh = async (t: Ticket) => (await db.tickets.get(t.id))!;
const source = await createTicket(ops, input, [new Blob(["x"])]);
await usePart(ops, source, ic, 2);
await restockPart(ops, ic, 2, 400_000, "tunai");
await removePart(ops, await fresh(source), 0);
await clean("part dilepas dari nota");
await same(ic, 4, 150_000, "2 × 100.000 + 2 × 200.000");
await usePart(ops, await fresh(source), ic, 1);
await restockPart(ops, ic, 1, 250_000, "tunai");
await clean("part dipakai lagi");
const cost = (await server(ic)).harga_modal;
await changeStatus(ops, await fresh(source), "batal", { note: "Tidak jadi", returnParts: true });
await clean("servis batal, part kembali");
await same(ic, 5, Math.round((4 * cost + 150_000) / 5), "part kembali saat servis batal");
assert.deepEqual((await fresh(source)).partsUsed, []);

// 8. Dua restok lalu tutup kas sebelum sempat terkirim.
await restockPart(ops, ic, 1, 100_000, "tunai");
await restockPart(ops, ic, 1, 120_000, "tunai");
const expected = await expectedCashToday();
await closeCash(ops, Math.max(0, expected), expected < 0 ? "Kas awal belum dicatat" : "", expected);
await clean("tutup kas diterima walau restok belum terkirim lebih dulu");

// 9. HO memakai perangkat bekas Kasir: modal samaran 0 tidak boleh terkirim.
stopSync(); account = cashier.id; startSync(cashier.id);
await syncNow();
assert.equal((await local(ic)).hargaModal, 0, "Kasir tidak menerima modal");
stopSync(); account = ops.id;
await pullCore(ops.id);
assert.equal((await local(ic)).hargaModal, (await server(ic)).harga_modal, "modal asli dimuat sebelum HO bekerja");
startSync(ops.id);
await clean("akun HO kembali");

// 9b. Nota bersparepart dengan piutang: Kasir melihat modal samaran 0, namun
// tetap harus dapat menerima pelunasannya. Kas hari ini sudah ditutup (8), jadi
// transaksi dibuat pada hari berikutnya.
const today = Date.now; Date.now = () => today() + 86_400_000;
const RealDate = Date;
globalThis.Date = class extends RealDate { constructor(...args: unknown[]) { if (args.length) super(...(args as [number])); else super(RealDate.now()); } } as DateConstructor;
const debt = await createTicket(ops, { ...input, customerName: "Sari", phone: "081200000001" }, [new Blob(["x"])]);
await usePart(ops, debt, ic, 1);
for (const next of ["dicek", "konfirmasi", "dikerjakan", "selesai"] as const) await changeStatus(ops, await fresh(debt), next, next === "konfirmasi" ? { biayaJasa: 50_000 } : {});
await changeStatus(ops, await fresh(debt), "diambil", { bayar: 100_000 });
await clean("nota berpiutang");
stopSync(); account = cashier.id; startSync(cashier.id);
await syncNow();
assert.equal((await fresh(debt)).partsUsed[0].modal, 0, "modal part disamarkan untuk Kasir");
await payPiutang(cashier, await fresh(debt), (await fresh(debt)).piutang!, "tunai");
await clean("Kasir melunasi piutang nota bersparepart");
assert.equal((await fresh(debt)).piutang, 0);

// 9b-2. Kas dapat terunduh sebelum notanya. Mengoreksinya sendirian akan membuat
// piutang nota tidak ikut berubah: ditolak di perangkat dan di server.
const settled = (await db.cash.where("refId").equals(debt.id).toArray()).find((row) => row.meta?.paymentKind === "piutang")!;
const hidden = await fresh(debt);
db.syncCapture = false; await db.tickets.delete(debt.id);
await assert.rejects(requestCorrection(cashier, settled.id, { amount: 1_000, note: settled.note, voided: 0 }, "Salah"), /belum selesai diunduh/);
await db.tickets.put(hidden); db.syncCapture = true;
const stored = (await pg.query<{ c: Record<string, unknown> }>("select to_jsonb(c) c from cash_entries c where id=$1", [settled.id])).rows[0].c;
const correctionId = crypto.randomUUID();
const alone = await rpc(owner.id, "apply_changes", { p_batch_id: crypto.randomUUID(), p_changes: [
  { table: "cash_entries", key: settled.id, expected_version: stored.revision, row: { ...stored, amount: 1_000 } },
  { table: "corrections", key: correctionId, expected_version: 0, row: { id: correctionId, at: new Date().toISOString(), entity: "cash", entity_id: settled.id, reason: "Salah", before_data: { amount: stored.amount, note: stored.note, voided: 0 }, after_data: { amount: 1_000, note: stored.note, voided: 0 }, requested_by: owner.id, requested_by_name: "owner", status: "approved", decided_by: owner.id, decided_by_name: "owner", decided_at: new Date().toISOString() } },
] });
assert.match(alone.error?.message ?? "", /menyertakan notanya/);

// 9b-3. Part klaim garansi: server menerima harga 0 hanya selama garansi berlaku.
const claim = await createGaransiClaim(cashier, await fresh(debt), "Kambuh");
await usePart(cashier, claim, ic, 1);
await clean("part garansi gratis diterima server");
assert.equal((await pg.query<{ h: number }>("select (parts_used->0->>'harga')::int h from tickets where id=$1", [claim.id])).rows[0].h, 0);
const covers = async (days: number) => (await pg.query<{ v: boolean }>("select private.warranty_covers(jsonb_build_object('garansi_dari',$1::text,'created_at',to_timestamp($2::float8/1000))) v", [debt.id, (await fresh(debt)).history.at(-1)!.at + days * 86_400_000])).rows[0].v;
assert.deepEqual([await covers(0), await covers(7.99), await covers(8)], [true, true, false]);
const forged = await createTicket(cashier, { ...input, customerName: "Biasa", phone: "" }, [new Blob(["x"])]);
await usePart(cashier, forged, ic, 1);
await db.outbox.where("table").equals("tickets").and((row) => row.key === forged.id).modify((row) => { for (const item of (row.payload?.partsUsed ?? []) as { harga: number }[]) item.harga = 0; });
await syncNow();
assert.match(getSyncStatus().rejected[0]?.message ?? "", /Harga part berbeda/, "nota biasa tidak boleh memakai harga garansi");
const wrongPrice = getSyncStatus().rejected[0].batchId;
stopSync(); account = ops.id; await pullCore(ops.id); startSync(ops.id); await syncNow();
await discardRejected(ops, wrongPrice, "Uji harga"); await clean("harga palsu dibatalkan");
stopSync(); account = cashier.id; startSync(cashier.id); await syncNow();

// 9c. Kasir harus tahu kas ditutup, tanpa mengetahui isi laci.
stopSync(); account = ops.id; await pullCore(ops.id); startSync(ops.id); await syncNow();
const drawer = await expectedCashToday();
await closeCash(ops, Math.max(0, drawer), "Tutup", drawer);
await clean("tutup kas hari kedua");
stopSync(); account = cashier.id; startSync(cashier.id); await syncNow();
assert.deepEqual((await db.dayCloses.toArray()).map((row) => [row.expected, row.counted, row.note]), [[0, 0, ""], [0, 0, ""]]);
await assert.rejects(sellPart(cashier, { partId: ic, qty: 1, harga: 200_000, method: "tunai" }), /sudah ditutup/);
assert.equal(await db.outbox.count(), 0);

// 9d. Pelanggan yang sama didaftarkan dari dua perangkat saat offline.
const elsewhere = crypto.randomUUID();
const registered = await rpc(owner.id, "apply_changes", { p_batch_id: crypto.randomUUID(), p_changes: [{ table: "customers", key: elsewhere, expected_version: 0, row: { id: elsewhere, name: "Tono", phone: "081200000009", phone_normalized: "6281200000009", notes: "Langganan", is_regular: true, created_at: new Date().toISOString(), updated_at: new Date().toISOString(), created_by: owner.id } }] });
assert.equal(registered.error, null, registered.error?.message);
const twin = await createTicket(cashier, { ...input, customerName: "tono", phone: "0812-0000-0009" }, [new Blob(["x"])]);
await clean("nota memakai pelanggan yang sudah ada");
assert.equal((await fresh(twin)).customerId, elsewhere);
assert.equal((await db.customers.where("phoneNormalized").equals("6281200000009").toArray()).length, 1);

// 9e. Transaksi Kasir yang ditolak diselesaikan Owner di perangkat yang sama.
await otherDeviceEdits(twin.id);
await changeStatus(cashier, await fresh(twin), "dicek");
await syncNow();
assert.equal(getSyncStatus().rejected.length, 1);
const refused = getSyncStatus().rejected[0].batchId;
stopSync(); account = owner.id; await pullCore(owner.id); startSync(owner.id); await syncNow();
assert.deepEqual(getSyncStatus().rejected.map((row) => row.batchId), [refused], "penolakan akun lain tetap terlihat Owner");
await discardRejected(owner, refused, "Sudah diubah dari perangkat lain");
await clean("Owner menyelesaikan antrean Kasir");
assert.equal((await fresh(twin)).model, "A99");
stopSync(); account = ops.id; await pullCore(ops.id); startSync(ops.id); await clean("HO kembali");

// 10. Pull tanpa perubahan tidak menulis ulang data.
let writes = 0;
const count = () => { writes++; };
db.parts.hook("updating", count); db.parts.hook("creating", count);
await syncNow();
assert.equal(writes, 0, "data yang sama tidak ditulis ulang setiap 30 detik");
stopSync(); db.close(); await pg.close();
console.log("stock-sync scenarios passed");
