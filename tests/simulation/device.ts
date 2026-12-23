// One shop device: the real local database, business functions and sync engine,
// driven by commands on stdin. Several run at once against one SQL server.
import "../setup";
import { mock } from "bun:test";
import type { CashMethod, Part, Ticket, Unit, User } from "@/db/types";

const [url, name, seedText] = process.argv.slice(2);
let clock = 0;
const RealDate = Date;
class ShopDate extends RealDate {
  constructor(...args: unknown[]) { if (args.length) super(...(args as [number])); else super(RealDate.now() + clock); }
  static now() { return RealDate.now() + clock; }
}
globalThis.Date = ShopDate as DateConstructor;
let seed = Number(seedText);
const random = () => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648; };
const int = (min: number, max: number) => min + Math.floor(random() * (max - min + 1));
const pick = <T,>(rows: readonly T[]): T | undefined => rows[Math.floor(random() * rows.length)];
const chance = (p: number) => random() < p;

let account = "";
let offline = true;
const down = { data: null, error: { message: "fetch failed", code: "" } };
mock.module("@/db/supabase", () => ({ isCloud: true, supabase: {
  auth: { getSession: async () => ({ data: { session: { user: { id: account, email: `${account}@lumen.local` } } } }) },
  storage: { from: () => ({ upload: async () => offline ? { error: { message: "fetch failed" } } : { error: null }, download: async () => offline ? down : { data: new Blob(["x"], { type: "image/jpeg" }), error: null } }) },
  rpc: async (fn: string, args: unknown) => offline ? down : (await fetch(`${url}/${fn}`, { method: "POST", headers: { actor: account }, body: JSON.stringify(args) })).json(),
} }));
Object.defineProperty(globalThis, "navigator", { value: { onLine: true }, configurable: true });
Object.defineProperty(globalThis, "window", { value: Object.assign(new EventTarget(), { setTimeout }), configurable: true });
const store = new Map<string, string>();
Object.defineProperty(globalThis, "localStorage", { value: { getItem: (k: string) => store.get(k) ?? null, setItem: (k: string, v: string) => store.set(k, v), removeItem: (k: string) => store.delete(k) }, configurable: true });

const { db } = await import("@/db/db");
const parts = await import("@/db/parts");
const units = await import("@/db/units");
const tickets = await import("@/db/tickets");
const cash = await import("@/db/cash");
const purchases = await import("@/db/purchases");
const customers = await import("@/db/customers");
const { withServiceUndo, undoServiceChange } = await import("@/db/undo");
const sync = await import("@/db/sync");
const { computeMonthlyReport } = await import("@/db/money");
const { validateBackup } = await import("@/lib/backup-schema");
const { can } = await import("@/auth/roles");
await db.open();

let me: User;
const photo = () => new Blob(["x"], { type: "image/jpeg" });
const method = (): CashMethod => pick(["tunai", "tunai", "qris", "transfer"] as const)!;
function imei() {
  const digits = Array.from({ length: 14 }, () => int(0, 9));
  const sum = digits.reduce((total, digit, i) => { const v = i % 2 ? digit * 2 : digit; return total + (v > 9 ? v - 9 : v); }, 0);
  return [...digits, (10 - sum % 10) % 10].join("");
}
const open = async () => (await db.tickets.toArray()).filter((t) => !["diambil", "batal"].includes(t.status));
const stocked = async () => (await db.parts.toArray()).filter((p) => p.stok > 0);
let serial = 0;
const BRANDS = ["Samsung", "Vivo", "Oppo"];
const special = () => ({ nama: pick(["LCD khusus", "Baterai khusus", "Fleksibel"])!, qty: int(1, 2), beli: int(5, 300) * 1000 + int(0, 9), harga: chance(0.1) ? 0 : int(50, 600) * 1000, method: method() });

/** Each action mirrors one button in the app; null means nothing to act on. */
const actions: Record<string, () => Promise<unknown>> = {
  newPart: async () => parts.savePart(me, { nama: `Part ${name}-${++serial}`, brand: pick(BRANDS), kategori: chance(0.7) ? "sparepart" : "aksesoris", stok: int(0, 8), hargaModal: int(1, 300) * 1000 + int(0, 9), hargaJual: int(100, 600) * 1000, minStok: int(0, 3) }, undefined, { initialPaymentMethod: method() }),
  editPart: async () => { const p = pick(await db.parts.toArray()); return p && parts.savePart(me, { ...p, hargaJual: int(100, 600) * 1000, minStok: int(0, 4) }, p.id, { displayed: p }); },
  restock: async () => { const p = pick(await db.parts.toArray()); return p && parts.restockPart(me, p.id, int(1, 9), int(1, 900) * 1000 + int(0, 9), method()); },
  sellPart: async () => { const p = pick(await stocked()); return p && parts.sellPart(me, { partId: p.id, qty: int(1, Math.min(3, p.stok)), harga: int(50, 700) * 1000, method: method() }); },
  opname: async () => { const p = pick(await db.parts.toArray()); return p && parts.adjustPart(me, p.id, Math.max(0, p.stok + int(-2, 2)), "Opname", p.stok); },
  correctPurchase: async () => {
    const entry = pick((await db.cash.toArray()).filter((c) => c.category === "restok_part" && c.type === "out" && !c.voided).slice(-6));
    if (!entry) return;
    const context = await purchases.purchaseContext(entry.id);
    const refund = chance(0.4);
    return purchases.correctPurchase(me, context, { qty: refund ? context.snapshot.qty : int(1, 9), totalCost: refund ? Math.floor(context.snapshot.totalCost / 2) : int(1, 900) * 1000, kind: refund ? "refund" : "record", method: method(), reason: "Salah input" });
  },
  buyUnit: async () => units.buyUnit(me, { brand: pick(BRANDS)!, model: "X", varian: "", imei: imei(), kondisi: "Baik", hargaBeli: int(500, 3000) * 1000, hargaJual: int(600, 4000) * 1000, sellerName: "Penjual", sellerPhone: "0811111111", garansiHari: 7 }, [photo()], photo(), method()),
  sellUnit: async () => { const u = pick((await db.units.toArray()).filter((x) => x.status === "stok")); return u && units.sellUnit(me, u, { soldPrice: int(600, 4000) * 1000, buyerName: "Pembeli", buyerPhone: "", garansiHari: 7, method: method() }); },
  returnUnit: async () => { const u = pick((await db.units.toArray()).filter((x) => x.status === "terjual")); return u && units.returUnit(me, u, { refund: chance(0.2) ? 0 : Math.floor((u.soldPrice ?? 0) * pick([1, 1, 0.8])!), method: method(), alasan: "Rusak" }); },
  priceUnit: async () => { const u = pick((await db.units.toArray()).filter((x) => x.status === "stok")); return u && units.setUnitPrice(me, u.id, int(600, 4000) * 1000); },
  intake: async () => tickets.createTicket(me, { customerName: pick(["Budi", "Sari", "Tono", `Tamu ${name}${++serial}`])!, phone: chance(0.4) ? "" : `081200000${int(1, 3)}`, brand: pick(BRANDS)!, model: "A1", keluhan: "Layar", kelengkapan: ["Unit saja"], estimasi: chance(0.3) ? int(50, 300) * 1000 : 0, dp: can(me.role, "sell") && chance(0.4) ? int(10, 200) * 1000 : 0 }, [photo()], method(), undefined, undefined, undefined, can(me.role, "buyPart") && chance(0.3) ? [special(), ...(chance(0.3) ? [special()] : [])] : []),
  progress: async () => {
    const t = pick(await open()); if (!t) return;
    if (t.status === "dicek") return tickets.submitServicePrice(me, t, chance(0.1) ? 0 : int(20, 500) * 1000, chance(0.5));
    const next = tickets.NEXT_ACTIONS[t.status][0].to;
    if (next === "diambil") { const due = tickets.ticketSisa(t); return tickets.changeStatus(me, t, next, { bayar: chance(0.7) ? due : Math.floor(due * random()), method: method() }); }
    return tickets.changeStatus(me, t, next);
  },
  finish: async () => { const t = pick((await db.tickets.toArray()).filter((x) => x.status === "selesai")); return t && tickets.changeStatus(me, t, "diambil", { bayar: tickets.ticketSisa(t), method: method() }); },
  usePart: async () => { const t = pick(await open()), p = pick(await stocked()); return t && p && tickets.usePart(me, t, p.id, int(1, Math.min(2, p.stok))); },
  removePart: async () => { const t = pick((await open()).filter((x) => x.partsUsed.some((p) => !p.khusus))); return t && tickets.removePart(me, t, t.partsUsed.indexOf(pick(t.partsUsed.filter((p) => !p.khusus))!)); },
  buyPart: async () => { const t = pick(await open()); return t && tickets.addSpecialPart(me, t, special()); },
  releasePart: async () => { const t = pick((await open()).filter((x) => x.partsUsed.some((p) => p.khusus))); return t && tickets.removeSpecialPart(me, t, pick(t.partsUsed.filter((p) => p.khusus))!.id!, chance(0.5) ? "stok" : "kembali", method()); },
  undoBuyPart: async () => { const t = pick(await open()); if (!t) return; const { undo } = await withServiceUndo(me, "Beli", () => tickets.addSpecialPart(me, t, special())); return undo && undoServiceChange(me, undo.id); },
  correctSpecial: async () => { const e = pick((await db.cash.toArray()).filter((c) => c.meta?.khusus && !c.locked)); return e && cash.requestCorrection(me, e.id, { amount: chance(0.3) ? e.amount + 1 : int(1, 200) * 2000, note: e.note, voided: chance(0.15) ? 1 : 0 }, "Salah harga beli", e); },
  revise: async () => { const t = pick((await open()).filter((x) => ["konfirmasi", "dikerjakan", "selesai"].includes(x.status))); return t && tickets.reviseJasa(me, t, int(0, 600) * 1000, "Nego"); },
  cancel: async () => { const t = pick(await open()); return t && tickets.changeStatus(me, t, "batal", { note: "Batal", refundDp: chance(0.6), method: method(), returnParts: chance(0.6), khusus: Object.fromEntries(t.partsUsed.filter((p) => p.khusus).map((p) => [p.id!, pick(["stok", "kembali", "hangus"] as const)!])), khususMethod: method() }); },
  payDebt: async () => { const t = pick((await db.tickets.toArray()).filter((x) => (x.piutang ?? 0) > 0)); return t && tickets.payPiutang(me, t, chance(0.6) ? t.piutang! : int(1, t.piutang!), method()); },
  claim: async () => { const t = pick((await db.tickets.toArray()).filter((x) => x.status === "diambil" && !x.garansiDari)); return t && tickets.createGaransiClaim(me, t, "Kambuh"); },
  editInfo: async () => { const t = pick(await db.tickets.toArray()); return t && tickets.updateTicketInfo(me, t, { customerName: t.customerName, phone: t.phone, brand: t.brand, model: `A${int(1, 99)}`, keluhan: t.keluhan, kelengkapan: t.kelengkapan }); },
  undo: async () => {
    const t = pick((await open()).filter((x) => ["masuk", "konfirmasi", "dikerjakan"].includes(x.status))); if (!t) return;
    const { undo } = await withServiceUndo(me, "Status", () => tickets.changeStatus(me, t, tickets.NEXT_ACTIONS[t.status][0].to));
    return undo && undoServiceChange(me, undo.id);
  },
  manualCash: async () => { const type = pick(["in", "out"] as const)!; return cash.recordManualCash(me, { type, category: pick(type === "in" ? ["modal_masuk", "lainnya"] as const : ["operasional", "prive", "lainnya"] as const)!, amount: int(5, 500) * 1000, note: "Manual", method: method() }); },
  correctCash: async () => {
    const e = pick((await db.cash.toArray()).filter((c) => !c.locked).slice(-15)); if (!e) return;
    const voided = chance(0.35) ? 1 as const : 0 as const;
    return cash.requestCorrection(me, e.id, { amount: voided ? e.amount : Math.max(0, e.amount + int(-50, 50) * 1000), note: e.note, voided }, "Salah", e);
  },
  decide: async () => { const c = pick((await db.corrections.toArray()).filter((x) => x.status === "pending")); return c && cash.decideCorrection(me, c.id, chance(0.7)); },
  customer: async () => customers.saveCustomer(me, { name: `Langganan ${name}${++serial}`, phone: `0813${int(1000000, 9999999)}`, notes: "", isRegular: true }),
};
const NEEDS: Record<string, Parameters<typeof can>[1]> = { buyPart: "buyPart", releasePart: "buyPart", undoBuyPart: "buyPart", correctSpecial: "correction", newPart: "stock", editPart: "stock", restock: "stock", opname: "stock", correctPurchase: "stock", sellPart: "sell", sellUnit: "sell", finish: "sell", cancel: "sell", payDebt: "sell", buyUnit: "purchase", returnUnit: "purchase", priceUnit: "purchase", manualCash: "cash", correctCash: "correction", decide: "approve", customer: "customers" };

async function release() { // A real operator waits out the eight-second Undo window.
  await db.outbox.toCollection().modify((row) => { delete row.notBefore; });
}
const commands: Record<string, (arg: never) => Promise<unknown>> = {
  async login(user: User) { sync.stopSync(); await db.transaction("rw", db.users, () => db.users.put(user)); me = user; account = user.id; if (!offline) await sync.pullCore(user.id); sync.startSync(user.id); return true; },
  async offline(value: boolean) { offline = value; return true; },
  async clock(value: number) { clock = value; return true; },
  async run({ count, skip }: { count: number; skip: string[] }) {
    const names = Object.keys(actions).filter((key) => !skip.includes(key) && (!NEEDS[key] || can(me.role, NEEDS[key])));
    const log: [string, string][] = [];
    for (let i = 0; i < count; i++) {
      const action = pick(names)!;
      try { await actions[action](); log.push([action, "ok"]); }
      catch (error) { log.push([action, (error as Error).message]); }
    }
    await release();
    return log;
  },
  async sync() { await release(); await sync.syncNow(); const s = sync.getSyncStatus(); return { state: s.state, error: s.error, pending: await db.outbox.count(), rejected: s.rejected, blocked: s.blockedAccounts }; },
  async resolve(item: { batchId: string; kind: string }) {
    const detail = (await db.outbox.where("batchId").equals(item.batchId).toArray()).filter((r) => r.table === "audit").map((r) => String(r.payload?.summary));
    if (item.kind === "count") { try { await sync.confirmRejectedCount(item.batchId); return { how: "count", detail }; } catch { /* fall through to cancelling */ } }
    return { how: "discard", dropped: await sync.discardRejected(me, item.batchId, "Simulasi"), detail };
  },
  /** `late` closes yesterday after midnight, while today is already open. */
  async close(late: boolean) {
    const day = late ? await cash.openPreviousDay() : undefined;
    if (late && !day) throw new Error("Hari sebelumnya tidak ditemukan");
    const expected = await cash.expectedCash(day);
    await cash.closeCash(me, Math.max(0, expected + (chance(0.3) ? 1000 : 0)), "Tutup", expected, day);
    return expected;
  },
  async backup() { const { exportBackup } = await import("@/db/backup"); const data = validateBackup(await exportBackup()); return { tickets: data.tickets.length, cash: data.cash.length, photos: data.photos?.length }; },
  async dump() {
    const out: Record<string, unknown[]> = {};
    for (const table of ["customers", "parts", "units", "tickets", "cash", "dayCloses", "corrections"]) out[table] = await db.table(table).toArray();
    return { ...out, outbox: await db.outbox.count(), expected: await cash.expectedCashToday() };
  },
  async report(months: string[]) { const [c, t] = [await db.cash.toArray(), await db.tickets.toArray()]; return months.map((m) => computeMonthlyReport(c, t, m)); },
  async exit() { process.exit(0); },
};
console.log(JSON.stringify({ ready: name }));
for await (const line of console) {
  const { id, cmd, arg } = JSON.parse(line);
  try { console.log(JSON.stringify({ id, result: await commands[cmd](arg as never) ?? null })); }
  catch (error) { console.log(JSON.stringify({ id, error: (error as Error).message })); }
}
export type { Part, Ticket, Unit };
