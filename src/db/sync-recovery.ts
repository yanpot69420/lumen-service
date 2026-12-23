import { db, markRemoteWrite, type OutboxEntry } from "./db";
import { logAudit } from "./audit";
import { averageCost } from "./parts";
import { businessTables } from "./operations";
import { dependentBatches } from "./sync-queue";
import { customerNameKey } from "./customers";
import type { AuditEntry, CashEntry, Customer, Part, PartUsed, Ticket, User } from "./types";

/** "count" membutuhkan keputusan staf: hasil hitung fisik adalah jumlah mutlak,
 * jadi aplikasi tidak boleh menebak apakah penjualan lain sudah termasuk. */
export type RebaseResult = "done" | "count" | "impossible";

const CATALOG = ["nama", "brand", "kategori", "hargaJual", "minStok"] as const;
const identity = (part: PartUsed) => part.id ?? JSON.stringify([part.partId, part.nama, part.qty, part.harga]);

function returnedParts(rows: OutboxEntry[], partId: string): PartUsed[] {
  return rows.filter((row) => row.table === "tickets" && row.before && row.payload).flatMap((row) => {
    const kept = new Set((row.payload as unknown as Ticket).partsUsed.map(identity));
    // Barang khusus yang masuk stok menyebut tujuannya di riwayat nota.
    const moved = new Set((row.payload as unknown as Ticket).history.flatMap((event) => event.masukStok ?? []).filter((x) => x.partId === partId).map((x) => x.id));
    return (row.before as unknown as Ticket).partsUsed.filter((part) => (part.khusus ? moved.has(part.id!) : part.partId === partId) && !kept.has(identity(part)));
  });
}

/** Hitung ulang transaksi stok yang ditolak karena stok server sudah berubah.
 * Jual, pakai, retur, dan restok adalah selisih, sehingga hasilnya sama di
 * atas stok terbaru. Semua antrean berikutnya untuk barang itu ikut digeser.
 * Kegagalan apa pun membatalkan seluruh perubahan ini. */
export async function rebaseStockBatch(batchId: string, serverParts: Part[], allowCount = false): Promise<RebaseResult> {
  class Stop extends Error { constructor(readonly result: RebaseResult) { super(result); } }
  try {
    await db.transaction("rw", [db.outbox, db.parts, db.cash, db.audit], async () => {
      markRemoteWrite();
      const rejected = await db.outbox.where("batchId").equals(batchId).toArray();
      const keys = [...new Set(rejected.filter((row) => row.table === "parts").map((row) => row.key))];
      let stale = false;
      for (const key of keys) {
        const server = serverParts.find((part) => part.id === key);
        const chain = (await db.outbox.where("table").equals("parts").toArray()).filter((row) => row.key === key).sort((a, b) => a.seq! - b.seq!);
        const first = chain[0]?.before as unknown as Part | null | undefined;
        if (!server || !first || chain[0].batchId !== batchId) throw new Stop("impossible");
        if (first._version === server._version && first.stok === server.stok && first.hargaModal === server.hargaModal) continue;
        stale = true;
        let current = server;
        for (const entry of chain) {
          const before = entry.before as unknown as Part | null;
          const after = entry.payload as unknown as Part | null;
          if (!before || !after) throw new Stop("impossible");
          const rows = await db.outbox.where("batchId").equals(entry.batchId!).toArray();
          if (rows.some((row) => row.table === "corrections")) throw new Stop("impossible");
          const audits = rows.filter((row) => row.table === "audit" && !row.before && row.payload);
          const isCount = audits.some((row) => row.payload!.action === "opname" && row.payload!.entityId === key);
          if (isCount && !allowCount) throw new Stop("count");
          const isNewCash = (row: OutboxEntry, category: string) => row.table === "cash" && !row.before && row.payload?.category === category && row.payload.refId === key;
          const purchase = rows.find((row) => isNewCash(row, "restok_part") && row.payload!.type === "out");
          const sale = rows.find((row) => isNewCash(row, "jual_aksesoris"));
          const returned = returnedParts(rows, key);
          const next: Part = { ...current };
          for (const field of CATALOG) {
            if (before[field] === after[field]) continue;
            if (current[field] !== before[field]) throw new Stop("impossible");
            Object.assign(next, { [field]: after[field] });
          }
          const delta = after.stok - before.stok;
          next.stok = isCount ? after.stok : current.stok + delta;
          if (next.stok < 0) throw new Stop("impossible");
          if (purchase) next.hargaModal = averageCost(current, delta, Number(purchase.payload!.amount));
          else if (returned.length) next.hargaModal = averageCost(current, delta, returned.reduce((sum, part) => sum + part.modal * part.qty, 0));
          else if (after.hargaModal !== before.hargaModal) throw new Stop("impossible");
          await db.outbox.update(entry.seq!, { before: { ...current }, payload: { ...next } });
          if (purchase) await patchCashMeta(purchase.key, { purchase: { qty: delta, stockBefore: current.stok, costBefore: current.hargaModal, stockAfter: next.stok, costAfter: next.hargaModal, totalCost: Number(purchase.payload!.amount), partVersion: (server._version ?? 0) + chain.indexOf(entry) + 1 } });
          if (sale) await patchCashMeta(sale.key, { modal: current.hargaModal * (sale.payload as unknown as CashEntry).meta!.qty! });
          for (const row of audits.filter((row) => row.payload!.entityId === key)) {
            const summary = `${row.payload!.summary} [disesuaikan ke stok server: ${current.stok} → ${next.stok}]`;
            await db.outbox.update(row.seq!, { payload: { ...row.payload, summary } });
            await db.audit.update(row.key, { summary });
          }
          current = next;
        }
        await db.parts.put(current);
      }
      if (!stale) throw new Stop("impossible");
    });
    return "done";
  } catch (error) {
    if (error instanceof Stop) return error.result;
    throw error;
  }
}

/** Baris kas yang sama dapat muncul lagi di antrean berikutnya (tutup kas). */
async function patchCashMeta(key: string, patch: NonNullable<CashEntry["meta"]>) {
  const local = await db.cash.get(key);
  if (local) await db.cash.update(key, { meta: { ...local.meta, ...patch } });
  for (const row of (await db.outbox.where("table").equals("cash").toArray()).filter((row) => row.key === key)) {
    const apply = (value: OutboxEntry["payload"]) => value ? { ...value, meta: { ...(value.meta as object | undefined), ...patch } } : value;
    await db.outbox.update(row.seq!, { before: apply(row.before), payload: apply(row.payload) });
  }
}

/** Dua perangkat dapat mendaftarkan pelanggan yang sama saat offline. Pakai
 * profil yang sudah ada di server agar nota dan fotonya tidak ikut ditolak. */
export async function adoptExistingCustomers(batchId: string, serverCustomers: Customer[]): Promise<boolean> {
  return db.transaction("rw", [db.outbox, db.customers, db.tickets], async () => {
    markRemoteWrite();
    let adopted = false;
    for (const entry of (await db.outbox.where("batchId").equals(batchId).toArray()).filter((row) => row.table === "customers" && !row.before && row.payload)) {
      const mine = entry.payload as unknown as Customer;
      const existing = serverCustomers.find((row) => row.id !== mine.id && row.phoneNormalized === mine.phoneNormalized && customerNameKey(row.name) === customerNameKey(mine.name));
      const queued = await db.outbox.toArray();
      // Notes already edited on the duplicate need a person to compare them.
      if (!existing || queued.some((row) => row.table === "customers" && row.key === mine.id && row.seq !== entry.seq)) return false;
      const repoint = (row: OutboxEntry["payload"]) => row?.customerId === mine.id ? { ...row, customerId: existing.id } : row;
      for (const row of queued.filter((row) => row.table === "tickets")) await db.outbox.update(row.seq!, { before: repoint(row.before), payload: repoint(row.payload) });
      await db.tickets.where("customerId").equals(mine.id).modify({ customerId: existing.id });
      await db.outbox.delete(entry.seq!);
      await db.customers.delete(mine.id);
      await db.customers.put(existing);
      adopted = true;
    }
    return adopted;
  });
}

/** Batalkan transaksi yang ditolak server beserta antrean yang bergantung
 * padanya. Data lokal kembali ke keadaan sebelum transaksi itu; pull berikutnya
 * mengisi versi server. Yang dibatalkan tetap tercatat di audit. */
export async function discardQueuedBatch(user: User, batchId: string, reason: string): Promise<number> {
  if (!reason.trim()) throw new Error("Alasan pembatalan wajib diisi");
  return db.transaction("rw", [...businessTables(), db.undoReceipts], async () => {
    const actor = await db.users.get(user.id);
    if (!actor?.active || !["owner", "headops"].includes(actor.role)) throw new Error("Pembatalan antrean khusus Owner/Head Operasional");
    const entries = await db.outbox.orderBy("seq").toArray();
    const ids = new Set(dependentBatches(entries, batchId));
    const dropped = entries.filter((entry) => ids.has(entry.batchId!));
    if (!dropped.length) throw new Error("Transaksi ini sudah tidak ada di antrean");
    markRemoteWrite();
    for (const entry of [...dropped].reverse()) {
      if (entry.before) await db.table(entry.table).put({ ...entry.before });
      else await db.table(entry.table).delete(entry.key);
    }
    await db.outbox.bulkDelete(dropped.map((entry) => entry.seq!));
    markRemoteWrite(false);
    const summaries = dropped.filter((entry) => entry.table === "audit" && entry.payload).map((entry) => (entry.payload as unknown as AuditEntry).summary);
    await logAudit(actor, "batal-antrean", "sistem", batchId, `${ids.size} transaksi belum terkirim dibatalkan. Alasan: ${reason.trim()}. Isi: ${summaries.join("; ")}`.slice(0, 1900));
    return ids.size;
  });
}
