import { beforeEach, expect, test } from "bun:test";
import { db } from "@/db/db";
import { closeCash, decideCorrection, expectedCash, expectedCashToday, openPreviousDay, recordManualCash, requestCorrection } from "@/db/cash";
import { computeMonthlyReport } from "@/db/money";
import { adjustPart, restockPart, savePart, sellPart } from "@/db/parts";
import { correctPurchase, purchaseContext } from "@/db/purchases";
import { changeStatus, createGaransiClaim, createTicket, ticketTotal, removePart, updateTicketInfo, usePart } from "@/db/tickets";
import { undoServiceChange, withServiceUndo } from "@/db/undo";
import { buyUnit, returUnit, sellUnit } from "@/db/units";
import { dayKey, monthKey } from "@/lib/format";
import type { Part, Ticket, User } from "@/db/types";

const owner: User = { id: "v11-owner", name: "Owner", username: "owner", role: "owner", active: 1, pinHash: "", salt: "", createdAt: 1 };
const item: Omit<Part, "id"> = { nama: "LCD A14", brand: "Samsung", kategori: "sparepart", stok: 10, hargaModal: 100_000, hargaJual: 200_000, minStok: 1 };
const part = async (id: string) => (await db.parts.get(id))!;
const purchaseOf = async (amount: number) => (await db.cash.filter((row) => row.category === "restok_part" && row.amount === amount).first())!;
const intake = () => createTicket(owner, { customerName: "Budi", phone: "", brand: "Samsung", model: "A14", keluhan: "Mati", kelengkapan: [], estimasi: 0, dp: 0 }, [new Blob(["x"])]);
const fresh = async (t: Ticket) => (await db.tickets.get(t.id))!;
beforeEach(async () => { db.syncCapture = false; await db.open(); for (const table of db.tables) await table.clear(); await db.users.add(owner); });

test("a mistyped restock (15 instead of 5) can be repaired after a count adjustment and a price change", async () => {
  const id = await savePart(owner, item);
  await Bun.sleep(2); // Purchases in the same millisecond have no order and are refused.
  await restockPart(owner, id, 15, 500_000, "tunai");
  await adjustPart(owner, id, 15, "Disamakan dengan rak", 25);
  const wrong = await purchaseOf(500_000);
  await expect(purchaseContext(wrong.id)).rejects.toThrow("Penyesuaian kembali ke 25 pcs");
  await adjustPart(owner, id, 25, "Kembalikan", 15);
  const shown = await part(id); await savePart(owner, { ...shown, hargaJual: 250_000 }, id, { displayed: shown });
  await correctPurchase(owner, await purchaseContext(wrong.id), { qty: 5, totalCost: 500_000, kind: "record", method: "tunai", reason: "Salah ketik" });
  expect(await part(id)).toMatchObject({ stok: 15, hargaModal: 100_000, hargaJual: 250_000 });
});

test("sales before a purchase do not lock its correction, sales after it do", async () => {
  const id = await savePart(owner, item);
  await sellPart(owner, { partId: id, qty: 1, harga: 200_000, method: "tunai" });
  await Bun.sleep(2);
  await restockPart(owner, id, 2, 260_000, "tunai");
  const entry = await purchaseOf(260_000);
  await expect(purchaseContext(entry.id)).resolves.toBeDefined();
  await sellPart(owner, { partId: id, qty: 1, harga: 200_000, method: "tunai" });
  await expect(purchaseContext(entry.id)).rejects.toThrow("sudah dijual");
});

test("the same item cannot be added twice, while other brands and categories may share its name", async () => {
  const id = await savePart(owner, item);
  await expect(savePart(owner, { ...item, nama: "  lcd   a14 " })).rejects.toThrow("sudah ada di stok (10 pcs)");
  expect(await db.cash.count()).toBe(1);
  await savePart(owner, { ...item, brand: "Vivo" }); await savePart(owner, { ...item, kategori: "aksesoris" });
  // Duplicates recorded before this rule remain editable without renaming.
  await db.parts.add({ ...item, id: "old-twin" }); const twin = await part("old-twin");
  await savePart(owner, { ...twin, hargaJual: 1 }, "old-twin", { displayed: twin });
  const other = (await db.parts.where("nama").equals("LCD A14").and((row) => row.brand === "Vivo").first())!;
  await expect(savePart(owner, { ...other, brand: "Samsung" }, other.id, { displayed: other })).rejects.toThrow("sudah ada");
  expect((await part(id)).stok).toBe(10);
});

test("parts taken off a ticket return at the cost they left with", async () => {
  const id = await savePart(owner, { ...item, stok: 1 }); const ticket = await intake();
  await usePart(owner, ticket, id, 1); await restockPart(owner, id, 1, 200_000, "tunai");
  await removePart(owner, await fresh(ticket), 0);
  const row = await part(id);
  expect([row.stok, row.hargaModal, row.stok * row.hargaModal]).toEqual([2, 150_000, 300_000]);
});

test("cancelling a service returns parts only when staff say so, and Undo restores both sides", async () => {
  const id = await savePart(owner, item);
  const used = await intake(); await usePart(owner, used, id, 1);
  await changeStatus(owner, await fresh(used), "batal", { note: "Batal", returnParts: false });
  expect((await part(id)).stok).toBe(9); expect((await fresh(used)).partsUsed).toHaveLength(1);
  const intact = await intake(); await usePart(owner, intact, id, 2);
  const before = await fresh(intact);
  const { undo } = await withServiceUndo(owner, "Batal", () => changeStatus(owner, before, "batal", { note: "Batal", returnParts: true }));
  expect(await part(id)).toMatchObject({ stok: 9, hargaModal: 100_000 });
  expect(await fresh(intact)).toMatchObject({ status: "batal", partsUsed: [] });
  expect((await fresh(intact)).history.at(-1)?.note).toContain("2× LCD A14");
  // Only the consumed part is a cost.
  expect(computeMonthlyReport(await db.cash.toArray(), await db.tickets.toArray(), monthKey()).partModal).toBe(100_000);
  await undoServiceChange(owner, undo!.id);
  expect((await part(id)).stok).toBe(7); expect((await fresh(intact)).partsUsed).toHaveLength(1);
});

test("an unchanged cash correction is refused and 'Lainnya' stays visible outside profit", async () => {
  await recordManualCash(owner, { type: "out", category: "lainnya", amount: 75_000, note: "Beli galon" });
  const entry = (await db.cash.toArray())[0];
  await expect(requestCorrection(owner, entry.id, { amount: 75_000, note: "Beli galon", voided: 0 }, "x", entry)).rejects.toThrow("Belum ada yang diubah");
  expect(computeMonthlyReport(await db.cash.toArray(), [], monthKey())).toMatchObject({ lainnyaOut: 75_000, lainnyaIn: 0, laba: 0 });
});

test("closing after midnight closes yesterday and leaves the new day open", async () => {
  await recordManualCash(owner, { type: "in", category: "modal_masuk", amount: 500_000, note: "Kemarin" });
  const entry = (await db.cash.toArray())[0]; const at = Date.now() - 86_400_000; const yesterday = dayKey(new Date(at));
  await db.cash.update(entry.id, { at, dayKey: yesterday });
  await recordManualCash(owner, { type: "out", category: "operasional", amount: 20_000, note: "Lewat tengah malam" });
  expect(await openPreviousDay()).toBe(yesterday);
  expect([await expectedCash(yesterday), await expectedCashToday()]).toEqual([500_000, 480_000]);
  // Bun waits synchronously inside `expect().rejects`, which starves the cursor
  // that this check opens in fake-indexeddb; collect the error first.
  const refused = await closeCash(owner, 1, "x", 500_000, "2020-01-01").then(() => "", (error: Error) => error.message);
  expect(refused).toContain("tidak dapat ditutup");
  await closeCash(owner, 499_000, "Kurang seribu", 500_000, yesterday);
  expect((await db.cash.get(entry.id))?.locked).toBe(1);
  expect([await openPreviousDay(), await expectedCashToday()]).toEqual([undefined, 479_000]);
  await recordManualCash(owner, { type: "in", category: "lainnya", amount: 1_000, note: "Hari ini tetap terbuka" });
  await closeCash(owner, 480_000, "", 480_000);
  await expect(recordManualCash(owner, { type: "in", category: "lainnya", amount: 1, note: "x" })).rejects.toThrow("sudah ditutup");
});

test("refund corrections cannot exceed what the customer paid", async () => {
  const deposit = await createTicket(owner, { customerName: "Sari", phone: "", brand: "Vivo", model: "Y12", keluhan: "Mati", kelengkapan: [], estimasi: 0, dp: 100_000 }, [new Blob(["x"])]);
  await changeStatus(owner, deposit, "batal", { note: "Batal", refundDp: true });
  const dp = (await db.cash.where("refId").equals(deposit.id).and((row) => row.type === "in").first())!;
  await expect(requestCorrection(owner, dp.id, { amount: 50_000, note: dp.note, voided: 0 }, "Salah", dp)).rejects.toThrow("refund lebih besar");
  const phone = await buyUnit(owner, { brand: "Vivo", model: "Y12", varian: "", imei: "490154203237518", kondisi: "", hargaBeli: 500_000, hargaJual: 0, sellerName: "A", sellerPhone: "", garansiHari: 0 }, [new Blob(["x"])], new Blob(["x"]));
  await sellUnit(owner, phone, { soldPrice: 800_000, buyerName: "", buyerPhone: "", garansiHari: 0, method: "tunai" });
  await returUnit(owner, (await db.units.get(phone.id))!, { refund: 700_000, method: "tunai", alasan: "Rusak" });
  const refund = (await db.cash.filter((row) => row.category === "retur_unit").first())!;
  await expect(requestCorrection(owner, refund.id, { amount: 900_000, note: refund.note, voided: 0 }, "Salah", refund)).rejects.toThrow("melebihi harga jual");
  await requestCorrection(owner, refund.id, { amount: 800_000, note: refund.note, voided: 0 }, "Penuh", refund);
});

test("an outdated correction request can still be turned down", async () => {
  const ops: User = { ...owner, id: "v11-ops", name: "Ops", username: "ops", role: "headops" }; await db.users.add(ops);
  await recordManualCash(ops, { type: "out", category: "operasional", amount: 10_000, note: "Listrik" });
  const entry = (await db.cash.toArray())[0];
  await requestCorrection(ops, entry.id, { amount: 12_000, note: "Listrik", voided: 0 }, "Kurang", entry);
  await db.cash.update(entry.id, { amount: 11_000 });
  const request = (await db.corrections.toArray())[0];
  await expect(decideCorrection(owner, request.id, true)).rejects.toThrow("sudah berubah");
  await decideCorrection(owner, request.id, false);
  expect((await db.corrections.get(request.id))?.status).toBe("rejected");
  expect((await db.cash.get(entry.id))?.amount).toBe(11_000);
});

test("technicians cannot change a ticket after the customer collected it", async () => {
  const technician: User = { ...owner, id: "v11-tech", name: "Teknisi", username: "tech", role: "teknisi" }; await db.users.add(technician);
  const ticket = await intake(); await changeStatus(owner, ticket, "batal", { note: "Batal" });
  await expect(updateTicketInfo(technician, await fresh(ticket), { ...ticket, model: "B1" })).rejects.toThrow("sudah ditutup");
});

test("parts on a valid warranty claim are free for the customer but still cost the shop", async () => {
  const id = await savePart(owner, item);
  const finish = async (ticket: Ticket) => { for (const next of ["dicek", "konfirmasi", "dikerjakan", "selesai", "diambil"] as const) await changeStatus(owner, await fresh(ticket), next, next === "konfirmasi" ? { biayaJasa: 0 } : {}); };
  const collected = async (daysAgo: number) => {
    const ticket = await intake(); await finish(ticket);
    const row = await fresh(ticket); const at = Date.now() - daysAgo * 86_400_000;
    await db.tickets.update(ticket.id, { history: row.history.map((event) => ({ ...event, at })) });
    return fresh(ticket);
  };
  const claim = await createGaransiClaim(owner, await collected(7), "Kambuh");
  await usePart(owner, claim, id, 1);
  expect((await fresh(claim)).partsUsed[0]).toMatchObject({ harga: 0, modal: 100_000 });
  expect(ticketTotal(await fresh(claim))).toBe(0);
  // Waiting in the queue past the deadline does not end the customer's right.
  const waited = await createGaransiClaim(owner, await collected(5), "Kambuh");
  await db.tickets.update((await fresh(waited)).garansiDari!, { history: (await db.tickets.get(waited.garansiDari!))!.history.map((event) => ({ ...event, at: event.at - 20 * 86_400_000 })) });
  await db.tickets.update(waited.id, { createdAt: waited.createdAt - 20 * 86_400_000 });
  await usePart(owner, await fresh(waited), id, 1);
  expect((await fresh(waited)).partsUsed[0].harga).toBe(0);
  const late = await createGaransiClaim(owner, await collected(8), "Kambuh");
  await usePart(owner, late, id, 1);
  expect((await fresh(late)).partsUsed[0].harga).toBe(200_000);
  await finish(claim);
  expect((await part(id)).stok).toBe(7);
  expect((await db.cash.where("refId").equals(claim.id).count())).toBe(0);
  expect(computeMonthlyReport(await db.cash.toArray(), [await fresh(claim)], monthKey())).toMatchObject({ partModal: 100_000, laba: -100_000 });
});

test("four devices and roles trading at random always agree on stock, cash, debts and profit", async () => {
  const child = Bun.spawn([process.execPath, "tests/simulation/run.ts", "7", "7", "3", "10"], { cwd: process.cwd(), stdout: "pipe", stderr: "pipe" });
  const [code, output] = await Promise.all([child.exited, new Response(child.stdout).text()]);
  expect(code).toBe(0); expect(output).toContain("seed 7 OK");
}, 120_000);

test("the real sync engine and SQL settle stock changes from two devices without blocking other work", async () => {
  const child = Bun.spawn([process.execPath, "tests/fixtures/stock-sync-scenario.ts"], { cwd: process.cwd(), stdout: "pipe", stderr: "pipe" });
  const [code, output, errors] = await Promise.all([child.exited, new Response(child.stdout).text(), new Response(child.stderr).text()]);
  if (code !== 0) throw new Error(`${output}\n${errors.slice(-3000)}`);
  expect(output).toContain("stock-sync scenarios passed");
}, 60_000);
