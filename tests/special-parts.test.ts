import { afterAll, beforeAll, beforeEach, expect, test } from "bun:test";
import { readFile } from "node:fs/promises";
import { PGlite } from "@electric-sql/pglite";
import { db, uid } from "@/db/db";
import { closeCash, expectedCashToday, requestCorrection } from "@/db/cash";
import { computeMonthlyReport } from "@/db/money";
import { savePart } from "@/db/parts";
import { M } from "@/db/sync-mappers";
import { addSpecialPart, changeStatus, createGaransiClaim, createTicket, removePart, removeSpecialPart, submitServicePrice, ticketTotal, type SpecialPartInput } from "@/db/tickets";
import { undoServiceChange, withServiceUndo } from "@/db/undo";
import type { CashEntry, Part, Ticket, User } from "@/db/types";
import { monthKey } from "@/lib/format";

const user = (n: number, role: User["role"]): User => ({ id: `00000000-0000-4000-c000-00000000000${n}`, name: role, username: role, role, pinHash: "", salt: "", active: 1, createdAt: 1 });
const owner = user(1, "owner"), cashier = user(3, "kasir"), technician = user(4, "teknisi");
const lcd: SpecialPartInput = { nama: " LCD  A14 ", qty: 1, beli: 250_000, harga: 400_000, method: "tunai" };
const intake = (by = cashier, specials: SpecialPartInput[] = []) => createTicket(by, { customerName: "Budi", phone: "", brand: "Samsung", model: "A14", keluhan: "Layar", kelengkapan: [], estimasi: 0, dp: 0 }, [new Blob(["x"])], "tunai", undefined, undefined, undefined, specials);
const fresh = async (t: Ticket) => (await db.tickets.get(t.id))!;
const laba = async () => computeMonthlyReport(await db.cash.toArray(), await db.tickets.toArray(), monthKey()).laba;
const cash = () => db.cash.toArray();
async function finish(t: Ticket, jasa: number) {
  await changeStatus(owner, await fresh(t), "dicek"); await submitServicePrice(owner, await fresh(t), jasa, true); await changeStatus(owner, await fresh(t), "selesai");
  const due = ticketTotal(await fresh(t)); await changeStatus(owner, await fresh(t), "diambil", { bayar: due });
}
beforeEach(async () => { db.syncCapture = false; await db.open(); for (const table of db.tables) await table.clear(); await db.users.bulkAdd([owner, cashier, technician]); });

test("a purchase for one ticket leaves the till, skips stock and costs profit once, at collection", async () => {
  const t = await intake(); await addSpecialPart(cashier, t, lcd);
  const row = await fresh(t);
  expect(row.partsUsed).toMatchObject([{ partId: "", nama: "LCD A14", qty: 1, harga: 400_000, modal: 250_000, khusus: true }]);
  expect(await db.parts.count()).toBe(0);
  expect(await cash()).toMatchObject([{ type: "out", category: "restok_part", amount: 250_000, refType: "ticket", refId: t.id, meta: { khusus: row.partsUsed[0].id } }]);
  expect(await expectedCashToday()).toBe(-250_000); expect(await laba()).toBe(0);
  await finish(t, 50_000);
  expect(ticketTotal(await fresh(t))).toBe(450_000); expect(await laba()).toBe(200_000); expect(await expectedCashToday()).toBe(200_000);
});

test("purchases can be entered with the new ticket, by cashier and up, and Undo removes both", async () => {
  await expect(intake(technician, [lcd])).rejects.toThrow("hanya untuk Kasir");
  expect(await db.tickets.count()).toBe(0); expect(await db.cash.count()).toBe(0);
  const { value, undo } = await withServiceUndo(cashier, "Nota", () => intake(cashier, [lcd, { ...lcd, nama: "Lem", beli: 5_000, harga: 0, qty: 2, method: "qris" }]));
  expect((await fresh(value)).partsUsed).toHaveLength(2); expect((await cash()).map((c) => c.amount).sort()).toEqual([10_000, 250_000]);
  await undoServiceChange(cashier, undo!.id);
  expect(await db.tickets.count()).toBe(0); expect(await db.cash.count()).toBe(0);
});

test("technicians, closed tickets, closed cash and incomplete input are refused", async () => {
  const t = await intake();
  await expect(addSpecialPart(technician, t, lcd)).rejects.toThrow("akses");
  for (const bad of [{ nama: " " }, { qty: 0 }, { beli: 0 }, { harga: -1 }, { beli: 1.5 }]) await expect(addSpecialPart(cashier, t, { ...lcd, ...bad })).rejects.toThrow();
  await addSpecialPart(cashier, t, lcd); const used = (await fresh(t)).partsUsed[0];
  await expect(removePart(owner, await fresh(t), 0)).rejects.toThrow("masuk stok atau dikembalikan");
  await expect(removeSpecialPart(technician, t, used.id!, "stok")).rejects.toThrow("akses");
  await closeCash(owner, await expectedCashToday() + 250_000, "Modal laci", await expectedCashToday());
  await expect(addSpecialPart(cashier, t, lcd)).rejects.toThrow("sudah ditutup"); await expect(removeSpecialPart(cashier, t, used.id!, "kembali")).rejects.toThrow("sudah ditutup");
  expect((await fresh(t)).partsUsed).toHaveLength(1);
  await removeSpecialPart(cashier, t, used.id!, "stok"); expect((await db.parts.toArray())[0].stok).toBe(1);
});

test("removing it returns the money, or moves it to stock at the price paid", async () => {
  const id = await savePart(owner, { nama: "lcd a14", brand: "Samsung", kategori: "sparepart", stok: 1, hargaModal: 150_000, hargaJual: 350_000, minStok: 1 } as Omit<Part, "id">);
  const till = await expectedCashToday(); const t = await intake();
  await addSpecialPart(cashier, t, { ...lcd, qty: 2 }); await removeSpecialPart(cashier, t, (await fresh(t)).partsUsed[0].id!, "kembali", "tunai");
  expect(await expectedCashToday()).toBe(till); expect((await fresh(t)).partsUsed).toEqual([]);
  await addSpecialPart(cashier, t, lcd); await removeSpecialPart(cashier, t, (await fresh(t)).partsUsed[0].id!, "stok");
  expect(await db.parts.get(id)).toMatchObject({ stok: 2, hargaModal: 200_000, hargaJual: 350_000 });
  await addSpecialPart(cashier, t, { ...lcd, nama: "Baterai A14" }); await removeSpecialPart(cashier, t, (await fresh(t)).partsUsed[0].id!, "stok");
  expect(await db.parts.where("nama").equals("Baterai A14").first()).toMatchObject({ stok: 1, hargaModal: 250_000, hargaJual: 400_000, brand: "Samsung", kategori: "sparepart" });
  expect((await fresh(t)).history.map((h) => h.note).filter(Boolean)).toHaveLength(3);
});

test("cancelling asks for each bought part; only a wasted one costs the shop", async () => {
  const stock = await savePart(owner, { nama: "Lem", brand: "Universal", kategori: "sparepart", stok: 5, hargaModal: 1_000, hargaJual: 2_000, minStok: 1 } as Omit<Part, "id">);
  const { usePart } = await import("@/db/tickets"); const t = await intake();
  for (const nama of ["A", "B", "C"]) await addSpecialPart(cashier, t, { ...lcd, nama });
  await usePart(cashier, await fresh(t), stock, 1);
  const row = await fresh(t); const [a, b, c] = row.partsUsed.map((p) => p.id!);
  await expect(changeStatus(cashier, row, "batal", { note: "x", returnParts: true, khusus: { [a]: "stok" } })).rejects.toThrow("Pilih dulu B");
  expect((await fresh(t)).status).toBe("masuk"); expect(await db.parts.count()).toBe(1);
  await changeStatus(cashier, row, "batal", { note: "x", returnParts: true, khusus: { [a]: "stok", [b]: "kembali", [c]: "hangus" }, khususMethod: "transfer" });
  const done = await fresh(t);
  expect(done.partsUsed.map((p) => p.nama)).toEqual(["C"]); expect((await db.parts.get(stock))!.stok).toBe(5);
  expect((await cash()).filter((e) => e.meta?.khususRefund)).toMatchObject([{ type: "in", amount: 250_000, method: "transfer", meta: { khususRefund: b } }]);
  expect(await laba()).toBe(-250_000);
});

test("a warranty claim gets it free while the shop still bears the cost", async () => {
  const t = await intake(); await finish(t, 100_000); const claim = await createGaransiClaim(owner, await fresh(t), "Kambuh");
  await addSpecialPart(cashier, claim, lcd);
  expect((await fresh(claim)).partsUsed[0]).toMatchObject({ harga: 0, modal: 250_000 });
});

test("correcting the payment corrects the cost, and never after the part has left the ticket", async () => {
  const t = await intake(); await addSpecialPart(owner, t, { ...lcd, qty: 2 });
  const entry = (await cash())[0]; const change = (amount: number, voided: 0 | 1 = 0) => ({ amount, note: entry.note, voided });
  await expect(requestCorrection(owner, entry.id, change(300_001), "Salah")).rejects.toThrow("habis dibagi 2");
  await requestCorrection(owner, entry.id, change(300_000), "Salah"); expect((await fresh(t)).partsUsed[0].modal).toBe(150_000);
  await requestCorrection(owner, entry.id, change(300_000, 1), "Tidak jadi beli"); expect((await fresh(t)).partsUsed[0].modal).toBe(0);
  await requestCorrection(owner, entry.id, change(300_000), "Ternyata jadi"); await removeSpecialPart(owner, t, (await fresh(t)).partsUsed[0].id!, "kembali");
  await expect(requestCorrection(owner, entry.id, change(1_000), "Salah")).rejects.toThrow("sudah dikembalikan");
  const refund = (await cash()).find((e) => e.meta?.khususRefund)!;
  await expect(requestCorrection(owner, refund.id, change(1_000), "Salah")).rejects.toThrow("tidak dapat dikoreksi");
});

// ---- Server: a tampered or outdated device must not bypass any of the above.
const pg = new PGlite();
beforeAll(async () => {
  await pg.exec(`create role anon; create role authenticated; create role service_role bypassrls;
    create schema storage; create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]); create table storage.objects(id uuid,bucket_id text,name text); alter table storage.objects enable row level security;
    create schema auth; create table auth.users(id uuid primary key,email text); create table auth.sessions(id uuid primary key,user_id uuid);
    create function auth.uid() returns uuid language sql as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
    create function auth.jwt() returns jsonb language sql as $$select jsonb_build_object('session_id',current_setting('request.jwt.claim.sub',true))$$;`);
  await pg.exec(await readFile(new URL("../docs/supabase/schema.sql", import.meta.url), "utf8"));
  for (const u of [owner, cashier, technician]) {
    await pg.query("insert into auth.users values($1,$2)", [u.id, `${u.id}@lumen.local`]); await pg.query("insert into auth.sessions values($1,$1)", [u.id]);
    await pg.query("insert into users(id,auth_id,name,username,role) values($1,$1,$2,$3,$4)", [u.id, u.name, u.username, u.role]);
  }
}, 30000);
afterAll(() => pg.close());
type Table = "tickets" | "cash" | "parts" | "customers" | "corrections";
async function call<T>(by: User, sql: string, args: unknown[]): Promise<T> {
  return pg.transaction(async (tx) => { await tx.query("select set_config('request.jwt.claim.sub',$1,true)", [by.id]); await tx.exec("set local role authenticated"); return (await tx.query<{ r: T }>(sql, args)).rows[0].r; });
}
const push = (by: User, rows: [Table, Record<string, unknown> & { id: string }, number?][]) => call(by, "select apply_changes($1,$2::jsonb) r", [uid(), JSON.stringify(rows.map(([table, row, version = 0]) => ({ table: M[table].remote, key: row.id, expected_version: version, row: M[table].toRemote(row as never) })))]);
const pull = async (by: User, table: Table) => (await call<{ rows: Record<string, unknown>[] }>(by, "select sync_page($1,null,200) r", [M[table].remote])).rows;
/** The rows a device would send for the purchase, straight from the local app. */
async function bought(by = cashier) {
  const t = await intake(by); const customer = (await db.customers.get(t.customerId!))!;
  await push(by, [["customers", customer as never], ["tickets", t as never]]);
  await addSpecialPart(owner, t, lcd); const row = await fresh(t); const entry = { ...(await cash()).find((c) => c.refId === t.id)!, by: by.id, byName: by.name };
  return { row, entry };
}
const edit = (row: Ticket, patch: Partial<Ticket["partsUsed"][0]>): Ticket => ({ ...row, partsUsed: [{ ...row.partsUsed[0], ...patch }] });

test("the server takes a purchase only with its exact payment, and only from cashier and up", async () => {
  const { row, entry } = await bought(); const send = (r: Ticket, c?: CashEntry, by = cashier) => push(by, [["tickets", r as never, 1], ...(c ? [["cash", c as never] as [Table, never]] : [])]);
  await expect(send(row)).rejects.toThrow("pembayaran yang sesuai");
  await expect(send(row, { ...entry, amount: 200_000 })).rejects.toThrow("pembayaran yang sesuai");
  await expect(send(edit(row, { modal: 1 }), entry)).rejects.toThrow("pembayaran yang sesuai");
  await expect(send(edit(row, { khusus: undefined }), entry)).rejects.toThrow();
  await expect(send(edit(row, { partId: uid() }), entry)).rejects.toThrow("tidak valid");
  await expect(send(row, { ...entry, meta: {} })).rejects.toThrow();
  await expect(send({ ...row, partsUsed: [] }, entry)).rejects.toThrow("sesuai notanya");
  await expect(send(row, { ...entry, by: technician.id }, technician)).rejects.toThrow("Kasir/Owner");
  await expect(push(cashier, [["cash", { ...entry, meta: undefined } as never]])).rejects.toThrow("sesuai notanya");
  await send(row, entry);
  // The cashier keeps seeing what was paid; the technician does not.
  const cost = async (by: User) => (await pull(by, "tickets")).find((r) => r.id === row.id)!.parts_used as { modal: number }[];
  expect((await cost(cashier))[0].modal).toBe(250_000); expect((await cost(technician))[0].modal).toBe(0);
  expect((await pull(cashier, "cash")).map((r) => r.id)).toContain(entry.id); expect(await pull(technician, "cash")).toEqual([]);
  // A second ticket update cannot raise the cost or claim the payment again.
  await push(technician, [["tickets", edit(row, { modal: 9 }) as never, 2]]); expect((await cost(cashier))[0].modal).toBe(250_000);
  await expect(push(cashier, [["tickets", { ...row, partsUsed: [...row.partsUsed, { ...row.partsUsed[0], nama: "Lain" }] } as never, 3]])).rejects.toThrow("tidak valid");
});

test("the server lets it leave only into stock or against the full refund", async () => {
  const { row, entry } = await bought(); await push(cashier, [["tickets", row as never, 1], ["cash", entry as never]]);
  const used = row.partsUsed[0]; const gone: Ticket = { ...row, partsUsed: [] };
  const back: CashEntry = { ...entry, id: uid(), type: "in", meta: { khususRefund: used.id } };
  const part: Part = { id: uid(), nama: used.nama, brand: "Samsung", kategori: "sparepart", stok: 1, hargaModal: 1, hargaJual: 400_000, minStok: 0 };
  const moved: Ticket = { ...gone, history: [...gone.history, { status: gone.status, at: Date.now(), by: "kasir", masukStok: [{ id: used.id!, partId: part.id }] }] };
  await expect(push(cashier, [["tickets", gone as never, 2]])).rejects.toThrow("masuk stok atau uangnya");
  await expect(push(cashier, [["tickets", gone as never, 2], ["cash", { ...back, amount: 1_000 } as never]])).rejects.toThrow("masuk stok atau uangnya");
  await expect(push(cashier, [["tickets", moved as never, 2]])).rejects.toThrow("masuk stok atau uangnya");
  await expect(push(cashier, [["tickets", moved as never, 2], ["parts", { ...part, stok: 2 } as never]])).rejects.toThrow();
  await expect(push(cashier, [["parts", part as never]])).rejects.toThrow("Tidak boleh membuat item stok");
  await expect(push(cashier, [["tickets", moved as never, 2], ["parts", part as never], ["cash", back as never]])).rejects.toThrow();
  await expect(push(technician, [["tickets", moved as never, 2], ["parts", part as never]])).rejects.toThrow();
  await push(cashier, [["tickets", moved as never, 2], ["parts", part as never]]);
  // The device cannot choose the cost of what it puts on the shelf.
  expect((await pg.query<{ stok: number; harga_modal: number }>("select stok::int,harga_modal::int from parts where id=$1", [part.id])).rows[0]).toEqual({ stok: 1, harga_modal: 250_000 });
});

test("an approved payment correction needs its ticket and resets the cost there", async () => {
  const { row, entry } = await bought(owner); await push(owner, [["tickets", row as never, 1], ["cash", entry as never]]);
  const after = { amount: 300_000, note: entry.note, voided: 0 as const };
  const correction = { id: uid(), at: Date.now(), entity: "cash", entityId: entry.id, reason: "Salah", before: { amount: entry.amount, note: entry.note, voided: 0 }, after, requestedBy: owner.id, requestedByName: owner.name, status: "approved", decidedBy: owner.id, decidedByName: owner.name, decidedAt: Date.now() };
  const paid = { ...entry, amount: 300_000 };
  await expect(push(owner, [["corrections", correction as never], ["cash", paid as never, 1]])).rejects.toThrow("menyertakan notanya");
  await push(owner, [["corrections", correction as never], ["cash", paid as never, 1], ["tickets", edit(row, { modal: 5 }) as never, 2]]);
  expect((await pg.query<{ m: number }>("select (parts_used->0->>'modal')::int m from tickets where id=$1", [row.id])).rows[0].m).toBe(300_000);
});
