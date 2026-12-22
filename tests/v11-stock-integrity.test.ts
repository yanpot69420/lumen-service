import { beforeEach, expect, test } from "bun:test";
import { db } from "@/db/db";
import { recordManualCash, requestCorrection } from "@/db/cash";
import { computeMonthlyReport } from "@/db/money";
import { adjustPart, restockPart, savePart, sellPart } from "@/db/parts";
import { correctPurchase, purchaseContext } from "@/db/purchases";
import { changeStatus, createTicket, removePart, usePart } from "@/db/tickets";
import { undoServiceChange, withServiceUndo } from "@/db/undo";
import { monthKey } from "@/lib/format";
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

test("the real sync engine and SQL settle stock changes from two devices without blocking other work", async () => {
  const child = Bun.spawn([process.execPath, "tests/fixtures/stock-sync-scenario.ts"], { cwd: process.cwd(), stdout: "pipe", stderr: "pipe" });
  const [code, output, errors] = await Promise.all([child.exited, new Response(child.stdout).text(), new Response(child.stderr).text()]);
  if (code !== 0) throw new Error(`${output}\n${errors.slice(-3000)}`);
  expect(output).toContain("stock-sync scenarios passed");
}, 60_000);
