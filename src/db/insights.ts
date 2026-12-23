// Angka untuk grafik laporan. Fungsi murni, tanpa Dexie/DOM, agar bisa diuji.
import { closedAt } from "./money";
import type { CashEntry, Part, Ticket, Unit } from "./types";
import { dayKey } from "@/lib/format";

/** Rata-rata harian memakai delapan minggu penuh, sehingga tiap hari terwakili sama. */
export const PROJECTION_DAYS = 56;
export const OLD_STOCK_DAYS = 60;
const DAY = 86_400_000;
/** Kisaran sekitar 80% bila laba harian menyebar wajar. */
const RANGE_Z = 1.28;

const utc = (key: string) => {
  const [y, m, d] = key.split("-").map(Number);
  return Date.UTC(y, m - 1, d);
};
const keyOf = (t: number) => new Date(t).toISOString().slice(0, 10);
export const addDays = (key: string, n: number) => keyOf(utc(key) + n * DAY);
/** 0 = Senin … 6 = Minggu. */
export const weekday = (key: string) => (new Date(utc(key)).getUTCDay() + 6) % 7;
export const daysInMonth = (month: string) => {
  const [y, m] = month.split("-").map(Number);
  return new Date(Date.UTC(y, m, 0)).getUTCDate();
};
export const addMonths = (month: string, n: number) => {
  const [y, m] = month.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1 + n, 1)).toISOString().slice(0, 7);
};
const dayOf = (month: string, day: number) => `${month}-${String(day).padStart(2, "0")}`;

/** Laba per hari dengan aturan yang sama persis dengan computeMonthlyReport. */
export function dailyProfit(cash: CashEntry[], tickets: Ticket[]): Map<string, number> {
  const out = new Map<string, number>();
  const add = (key: string, n: number) => { out.set(key, (out.get(key) ?? 0) + n); };
  for (const e of cash) {
    if (e.voided) continue;
    const modal = e.meta?.modal ?? 0;
    if (e.category === "servis") add(e.dayKey, e.type === "in" ? e.amount : -e.amount);
    else if (e.category === "jual_unit" && e.type === "in") add(e.dayKey, e.amount - modal);
    else if (e.category === "retur_unit" && e.type === "out") add(e.dayKey, modal - e.amount);
    else if (e.category === "jual_aksesoris" && e.type === "in") add(e.dayKey, e.amount - modal);
    else if (e.category === "operasional" && e.type === "out") add(e.dayKey, -e.amount);
  }
  for (const t of tickets) {
    const at = closedAt(t);
    const modal = t.partsUsed.reduce((s, p) => s + p.modal * p.qty, 0);
    if (at !== undefined && modal) add(dayKey(new Date(at)), -modal);
  }
  return out;
}

export interface ProfitPoint { day: number; total: number; }
export interface Projection {
  /** Mulai dari hari ini (nilai nyata) sampai akhir bulan. */
  points: { day: number; total: number; low: number; high: number; }[];
  total: number;
  low: number;
  high: number;
}

/** Laba terkumpul per tanggal; berhenti di hari ini untuk bulan berjalan. */
export function cumulativeProfit(daily: Map<string, number>, month: string, today = dayKey()): ProfitPoint[] {
  const last = month === today.slice(0, 7) ? Number(today.slice(8)) : month < today.slice(0, 7) ? daysInMonth(month) : 0;
  let total = 0;
  return Array.from({ length: last }, (_, i) => {
    total += daily.get(dayOf(month, i + 1)) ?? 0;
    return { day: i + 1, total };
  });
}

/** Catatan tertua yang ikut menentukan apakah perkiraan boleh ditampilkan. */
export function historyDays(cash: CashEntry[], today = dayKey()): number {
  let first = today;
  for (const e of cash) if (!e.voided && e.dayKey < first) first = e.dayKey;
  return Math.round((utc(today) - utc(first)) / DAY);
}

/**
 * Laba sampai hari ini + rata-rata laba tiap hari (Senin, Selasa, …) dari delapan
 * minggu sebelum hari ini. Hari ini belum selesai, jadi tidak ikut dirata-rata.
 */
export function projectMonth(daily: Map<string, number>, today: string, history: number): Projection | null {
  const month = today.slice(0, 7);
  const now = Number(today.slice(8));
  if (history < PROJECTION_DAYS || now >= daysInMonth(month)) return null;
  const by: number[][] = Array.from({ length: 7 }, () => []);
  for (let i = 1; i <= PROJECTION_DAYS; i++) {
    const key = addDays(today, -i);
    by[weekday(key)].push(daily.get(key) ?? 0);
  }
  const mean = by.map((v) => v.reduce((s, n) => s + n, 0) / v.length);
  const variance = by.map((v, i) => v.reduce((s, n) => s + (n - mean[i]) ** 2, 0) / (v.length - 1));
  const current = cumulativeProfit(daily, month, today).at(-1)?.total ?? 0;
  const points = [{ day: now, total: current, low: current, high: current }];
  let total = current;
  let spread = 0;
  for (let day = now + 1; day <= daysInMonth(month); day++) {
    const w = weekday(dayOf(month, day));
    total += mean[w];
    spread += variance[w];
    const range = RANGE_Z * Math.sqrt(spread);
    points.push({ day, total, low: total - range, high: total + range });
  }
  const end = points[points.length - 1];
  return { points, total: end.total, low: end.low, high: end.high };
}

export interface WeekCash { from: number; to: number; masuk: number; keluar: number; }
/** Tanggal 1–7, 8–14, 15–21, 22–28, 29–akhir. Minggu yang belum mulai tidak ditampilkan. */
export function weeklyCash(cash: CashEntry[], month: string, today = dayKey()): WeekCash[] {
  const last = month === today.slice(0, 7) ? Number(today.slice(8)) : daysInMonth(month);
  const weeks: WeekCash[] = [];
  for (let from = 1; from <= last; from += 7) weeks.push({ from, to: Math.min(from + 6, last), masuk: 0, keluar: 0 });
  for (const e of cash) {
    if (e.voided || !e.dayKey.startsWith(month)) continue;
    const week = weeks[Math.floor((Number(e.dayKey.slice(8)) - 1) / 7)];
    if (week) week[e.type === "in" ? "masuk" : "keluar"] += e.amount;
  }
  return weeks;
}

/** Rata-rata nota servis baru per hari, Senin–Minggu, dari delapan minggu terakhir. */
export function weekdayArrivals(tickets: Ticket[], today = dayKey()): number[] {
  const from = addDays(today, -PROJECTION_DAYS);
  const count = Array.from({ length: 7 }, () => 0);
  for (const t of tickets) {
    const key = dayKey(new Date(t.createdAt));
    if (key >= from && key < today) count[weekday(key)]++;
  }
  return count.map((n) => n / (PROJECTION_DAYS / 7));
}

export function monthlyProfit(daily: Map<string, number>, month: string, count = 6): { month: string; laba: number; }[] {
  const totals = new Map<string, number>();
  for (const [key, n] of daily) totals.set(key.slice(0, 7), (totals.get(key.slice(0, 7)) ?? 0) + n);
  return Array.from({ length: count }, (_, i) => {
    const m = addMonths(month, i - count + 1);
    return { month: m, laba: totals.get(m) ?? 0 };
  });
}

export interface AgeGroup { label: string; units: number; modal: number; old: boolean; }
export function stockAges(units: Unit[], now = Date.now()): AgeGroup[] {
  const groups: (AgeGroup & { max: number; })[] = [
    { label: "0–30 hari", max: 30, units: 0, modal: 0, old: false },
    { label: "31–60 hari", max: OLD_STOCK_DAYS, units: 0, modal: 0, old: false },
    { label: "61–90 hari", max: 90, units: 0, modal: 0, old: true },
    { label: "Di atas 90", max: Infinity, units: 0, modal: 0, old: true },
  ];
  for (const u of units) {
    if (u.status !== "stok") continue;
    const age = Math.floor((now - u.boughtAt) / DAY);
    const g = groups.find((x) => age <= x.max)!;
    g.units++;
    g.modal += u.hargaBeli;
  }
  return groups.map(({ max: _max, ...g }) => g);
}

export interface Suggestion { title: string; hint: string; to: string; }
/** Tindakan dari keadaan toko saat ini, paling mendesak lebih dulu. Maksimal tiga. */
export function suggestions(input: {
  parts: Part[]; units: Unit[]; tickets: Ticket[]; lainnyaOut: number; busiest?: string; rp: (n: number) => string; now?: number;
}): Suggestion[] {
  const { parts, units, tickets, rp } = input;
  const now = input.now ?? Date.now();
  const out: Suggestion[] = [];
  const low = parts.filter((p) => p.stok <= p.minStok).sort((a, b) => a.stok - b.stok || a.nama.localeCompare(b.nama));
  if (low.length) {
    const first = low[0];
    out.push({
      title: low.length === 1 ? `Tambah stok ${first.nama}` : `Tambah stok ${low.length} barang`,
      hint: `${low.length === 1 ? (first.stok <= 0 ? "Stoknya habis" : `Tersisa ${first.stok} pcs`) : `${first.nama} ${first.stok <= 0 ? "sudah habis" : `tersisa ${first.stok} pcs`}`}${input.busiest ? `, dan ${input.busiest} hari paling ramai` : ""}`,
      to: "/app/stok?tab=part&stock=perlu-restok",
    });
  }
  const old = units.filter((u) => u.status === "stok" && Math.floor((now - u.boughtAt) / DAY) > OLD_STOCK_DAYS);
  if (old.length) out.push({
    title: `Tinjau harga ${old.length} HP lama`,
    hint: `Tersimpan lebih dari ${OLD_STOCK_DAYS} hari, modal ${rp(old.reduce((s, u) => s + u.hargaBeli, 0))}`,
    to: "/app/stok",
  });
  const debts = tickets.filter((t) => (t.piutang ?? 0) > 0);
  if (debts.length) out.push({
    title: `Tagih ${debts.length} nota`,
    hint: `Sisa pembayaran ${rp(debts.reduce((s, t) => s + (t.piutang ?? 0), 0))}`,
    to: "/app/servis?status=piutang",
  });
  if (input.lainnyaOut > 0) out.push({
    title: "Periksa kas keluar “Lainnya”",
    hint: `${rp(input.lainnyaOut)} belum mengurangi laba`,
    to: "/app/kas",
  });
  return out.slice(0, 3);
}

