import { expect, test } from "bun:test";
import { computeMonthlyReport } from "@/db/money";
import { addDays, cumulativeProfit, dailyProfit, daysInMonth, historyDays, monthlyProfit, projectMonth, stockAges, suggestions, weekday, weekdayArrivals, weeklyCash } from "@/db/insights";
import { rp } from "@/lib/format";
import type { CashCategory, CashEntry, Part, Ticket, Unit } from "@/db/types";

let n = 0;
const at = (key: string) => Date.parse(`${key}T04:00:00Z`);
const cash = (key: string, type: "in" | "out", category: CashCategory, amount: number, extra: Partial<CashEntry> = {}): CashEntry => ({ id: `c${n++}`, at: at(key), dayKey: key, type, category, amount, note: "", by: "u", byName: "U", locked: 0, voided: 0, ...extra });
const ticket = (created: string, extra: Partial<Ticket> = {}): Ticket => ({ id: `t${n++}`, noNota: "N", customerName: "A", phone: "", brand: "B", model: "M", keluhan: "", kelengkapan: [], estimasi: 0, biayaJasa: 0, dp: 0, status: "masuk", history: [], partsUsed: [], createdAt: at(created), updatedAt: at(created), createdBy: "u", ...extra });
const closed = (key: string, status: "diambil" | "batal", modal: number): Ticket => ticket(key, { status, history: [{ status, at: at(key), by: "u", byName: "U" }] as unknown as Ticket["history"], partsUsed: [{ partId: "p", nama: "LCD", qty: 2, harga: modal, modal }] as Ticket["partsUsed"] });

test("laba harian bila dijumlahkan selalu sama dengan laba laporan bulanan", () => {
  let seed = 7;
  const rnd = (max: number) => { seed = (seed * 48271) % 2147483647; return seed % max; };
  const kinds: ["in" | "out", CashCategory][] = [["in", "servis"], ["out", "servis"], ["in", "jual_unit"], ["out", "retur_unit"], ["in", "jual_aksesoris"], ["out", "operasional"], ["out", "prive"], ["out", "lainnya"], ["in", "lainnya"], ["out", "beli_unit"], ["out", "restok_part"], ["in", "modal_masuk"]];
  const entries: CashEntry[] = []; const tickets: Ticket[] = [];
  for (let i = 0; i < 600; i++) {
    const key = addDays("2026-10-01", rnd(92)); const [type, category] = kinds[rnd(kinds.length)];
    entries.push(cash(key, type, category, 1000 + rnd(900_000), { voided: rnd(9) === 0 ? 1 : 0, meta: { modal: rnd(500_000) } }));
    if (i % 4 === 0) tickets.push(closed(addDays("2026-10-01", rnd(92)), i % 8 ? "diambil" : "batal", rnd(200_000)));
  }
  const daily = dailyProfit(entries, tickets);
  for (const month of ["2026-10", "2026-11", "2026-12"]) {
    const laba = computeMonthlyReport(entries, tickets, month).laba;
    expect(cumulativeProfit(daily, month, "2027-01-05").at(-1)!.total).toBe(laba);
    expect(monthlyProfit(daily, "2026-12").find((m) => m.month === month)!.laba).toBe(laba);
  }
});

test("nota yang ditutup dekat tengah malam masuk hari WITA yang benar", () => {
  const late = closed("2026-12-10", "diambil", 5000);
  late.history[0].at = Date.parse("2026-12-10T16:30:00Z"); // 00.30 WITA tanggal 11
  expect(dailyProfit([], [late]).get("2026-12-11")).toBe(-10_000);
});

test("perkiraan memakai rata-rata per hari dan tidak ikut menghitung hari ini", () => {
  const today = "2026-12-23"; const entries: CashEntry[] = [];
  for (let i = 1; i <= 60; i++) { const key = addDays(today, -i); entries.push(cash(key, "in", "servis", weekday(key) === 5 ? 300_000 : 100_000)); }
  entries.push(cash(today, "in", "servis", 9_000_000));
  const daily = dailyProfit(entries, []);
  const p = projectMonth(daily, today, historyDays(entries, today))!;
  // 24–31 Desember: delapan hari dengan satu Sabtu (tanggal 26).
  expect(p.total - p.points[0].total).toBeCloseTo(7 * 100_000 + 300_000);
  expect(p.low).toBeCloseTo(p.total); expect(p.high).toBeCloseTo(p.total);
  expect(p.points.at(-1)!.day).toBe(31);
});

test("kisaran melebar bila laba harian naik turun", () => {
  const today = "2026-12-10"; const entries: CashEntry[] = [];
  for (let i = 1; i <= 60; i++) entries.push(cash(addDays(today, -i), "in", "servis", i % 14 < 7 ? 50_000 : 450_000));
  const p = projectMonth(dailyProfit(entries, []), today, 60)!;
  expect(p.low).toBeLessThan(p.total); expect(p.high).toBeGreaterThan(p.total);
  expect(p.points[5].high - p.points[5].low).toBeLessThan(p.high - p.low);
});

test("perkiraan disembunyikan sebelum delapan minggu dan pada hari terakhir", () => {
  expect(projectMonth(new Map(), "2026-12-23", 55)).toBeNull();
  expect(projectMonth(new Map(), "2026-12-31", 90)).toBeNull();
  expect(historyDays([cash("2026-12-20", "in", "servis", 1), cash("2026-01-01", "in", "servis", 1, { voided: 1 })], "2026-12-23")).toBe(3);
  expect(historyDays([], "2026-12-23")).toBe(0);
});

test("kas mingguan menjumlah seluruh bulan dan melewati transaksi batal", () => {
  const list = [cash("2026-12-01", "in", "servis", 10), cash("2026-12-07", "out", "prive", 4), cash("2026-12-08", "in", "servis", 5), cash("2026-12-23", "in", "servis", 7), cash("2026-12-23", "in", "servis", 99, { voided: 1 }), cash("2026-11-30", "in", "servis", 50)];
  expect(weeklyCash(list, "2026-12", "2026-12-23")).toEqual([{ from: 1, to: 7, masuk: 10, keluar: 4 }, { from: 8, to: 14, masuk: 5, keluar: 0 }, { from: 15, to: 21, masuk: 0, keluar: 0 }, { from: 22, to: 23, masuk: 7, keluar: 0 }]);
  expect(weeklyCash([], "2026-02", "2026-12-23").at(-1)).toEqual({ from: 22, to: 28, masuk: 0, keluar: 0 });
  expect(daysInMonth("2028-02")).toBe(29);
});

test("hari ramai dirata-rata dari delapan minggu", () => {
  const list = Array.from({ length: 8 }, (_, i) => ticket(addDays("2026-12-19", -7 * i))); // semua Sabtu
  expect(weekdayArrivals([...list, ticket("2026-12-23"), ticket("2026-01-03")], "2026-12-23")).toEqual([0, 0, 0, 0, 0, 1, 0]);
});

test("umur stok dan saran memakai batas 60 hari yang sama", () => {
  const now = at("2026-12-23"); const unit = (days: number, status: Unit["status"] = "stok") => ({ status, boughtAt: now - days * 86_400_000, hargaBeli: 1_000_000 }) as Unit;
  const units = [unit(0), unit(30), unit(31), unit(60), unit(61), unit(91), unit(200, "terjual")];
  expect(stockAges(units, now).map((g) => g.units)).toEqual([2, 2, 1, 1]);
  const s = suggestions({ units, parts: [{ id: "p", nama: "LCD A14", stok: 0, minStok: 2 } as Part], tickets: [ticket("2026-12-01", { piutang: 50_000 })], lainnyaOut: 1, busiest: "Sabtu", rp, now });
  expect(s.map((x) => x.title)).toEqual(["Tambah stok LCD A14", "Tinjau harga 2 HP lama", "Tagih 1 nota"]);
  expect(s[0].hint).toBe("Stoknya habis, dan Sabtu hari paling ramai");
  expect(suggestions({ units: [], parts: [], tickets: [], lainnyaOut: 0, rp })).toEqual([]);
});
