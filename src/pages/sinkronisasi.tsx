import { useUser } from "@/auth/session";
import { PageBody, PageHeader } from "@/components/layout/app-shell";
import { Button } from "@/components/ui/button";
import { Modal } from "@/components/ui/dialog";
import { Field, Textarea } from "@/components/ui/field";
import { useToast } from "@/components/ui/toast";
import { canSeeMoney } from "@/auth/roles";
import { EmptyState } from "@/components/ui/misc";
import { db } from "@/db/db";
import { isCloud } from "@/db/supabase";
import { confirmRejectedCount, discardRejected, serverStock, syncNow, useSyncStatus, type RejectedSync } from "@/db/sync";
import { batchActor, dependentBatches, planSyncQueue } from "@/db/sync-queue";
import { fmtDateTime } from "@/lib/format";
import { useLiveQuery } from "dexie-react-hooks";
import { AlertTriangle, CheckCircle2, Cloud, RefreshCw } from "lucide-react";
import { useEffect, useState } from "react";
import { Link } from "react-router-dom";

interface QueuedTransaction { id: string; name: string; at: number; title: string; detail: string; count?: { partId: string; name: string; counted: number; }; }

function explain(message: string) {
  if (/^Konflik pada parts/.test(message)) return "Stok atau data barang ini sudah diubah dari perangkat lain.";
  if (/^Konflik pada/.test(message)) return "Data ini sudah diubah dari perangkat lain.";
  if (/^Harga part berbeda/.test(message)) return "Harga jual sparepart ini sudah diubah. Batalkan transaksi ini, lalu tambahkan lagi sparepart dengan harga terbaru.";
  if (/^Kas tanggal ini sudah ditutup/.test(message)) return "Kas tanggal transaksi ini sudah ditutup sebelum transaksinya terkirim. Batalkan, lalu catat ulang pada hari kas yang masih terbuka.";
  return message;
}

export function SinkronisasiPage() {
  const user = useUser();
  const status = useSyncStatus();
  const queue = useLiveQuery(async () => {
    const [entries, users] = await Promise.all([db.outbox.orderBy("seq").toArray(), db.users.toArray()]);
    const names = new Map(users.map((staff) => [staff.id, staff.name]));
    const groups = new Map<string, typeof entries>();
    for (const entry of entries) {
      const key = entry.batchId ?? `legacy:${entry.seq}`;
      const rows = groups.get(key) ?? [];
      rows.push(entry); groups.set(key, rows);
    }
    const plan = planSyncQueue(entries, user.id, names, undefined, new Set(status.rejected.map((item) => item.batchId)));
    return { plan, transactions: [...groups.entries()].map(([id, rows]) => {
      const actor = batchActor(rows);
      const tables = new Set(rows.map((row) => row.table));
      const title = tables.has("dayCloses") ? "Penutupan kas" : tables.has("corrections") ? "Koreksi transaksi" : tables.has("tickets") ? "Pencatatan servis" : tables.has("units") ? "Pencatatan unit HP" : tables.has("parts") ? "Pencatatan stok" : tables.has("cash") ? "Pencatatan kas" : tables.has("photos") ? "Penyimpanan foto" : "Perubahan data toko";
      return { id, actor, name: actor ? names.get(actor) ?? "Staf sebelumnya" : "Akun belum teridentifikasi", at: rows[0].at, title,
        detail: rows.filter((row) => row.table === "audit" && row.payload).map((row) => String(row.payload!.summary)).join(" · "),
        count: rows.filter((row) => row.table === "audit" && row.payload?.action === "opname").map((row) => {
          const part = rows.find((item) => item.table === "parts" && item.key === row.payload!.entityId)?.payload;
          return { partId: String(row.payload!.entityId), name: String(part?.nama ?? "Barang"), counted: Number(part?.stok ?? 0) };
        })[0] };
    }), dependents: Object.fromEntries(status.rejected.map((item) => [item.batchId, dependentBatches(entries, item.batchId)])) };
  }, [user.id, user.role, status.rejected]);
  const [target, setTarget] = useState<{ item: RejectedSync; mode: "count" | "discard"; } | null>(null);
  const rejectedIds = new Set(status.rejected.map((item) => item.batchId));
  if (!isCloud) return <><PageHeader title="Sinkronisasi" /><PageBody><p className="rounded-2xl bg-white p-5 text-sm">Aplikasi memakai penyimpanan lokal. Unduh backup berkala di <Link className="underline" to="/app/pengaturan">Pengaturan</Link>.</p></PageBody></>;
  return <>
    <PageHeader title="Pusat Sinkronisasi" subtitle="Periksa perubahan yang belum terkirim dari perangkat ini." />
    <PageBody>
      <section className="space-y-4 rounded-2xl border border-slate-200 bg-white p-5">
        <div className="flex flex-wrap items-start justify-between gap-4"><div className="min-w-0"><p className="text-sm font-semibold">{queue === undefined ? "Memuat antrean…" : `${queue.transactions.length} transaksi belum terkirim`}</p><p className="mt-1 text-xs text-slate-500">Terakhir berhasil diperbarui: {status.lastSync ? fmtDateTime(status.lastSync) : "belum ada pada sesi ini"}</p></div><Button disabled={status.state === "syncing"} onClick={() => { void syncNow(); }}><RefreshCw className={status.state === "syncing" ? "animate-spin" : ""} />{status.state === "syncing" ? "Menyinkronkan…" : "Coba sinkronkan"}</Button></div>
        <p className="text-sm leading-relaxed text-slate-600">Perubahan yang belum terkirim tetap tersimpan di perangkat ini. Jangan mengisi ulang transaksi yang sama atau menghapus data browser untuk membersihkan antrean.</p>
        {status.state === "offline" && <p role="status" className="text-sm text-accent-800">Perangkat sedang offline. Sambungkan internet untuk melanjutkan pengiriman.</p>}
        {status.error && <p role="alert" className="rounded-xl bg-accent-50 p-3 text-sm text-accent-900 [overflow-wrap:anywhere]">{status.error}</p>}
        <Link className="inline-flex min-h-11 items-center text-sm font-medium underline" to="/app/pengaturan">Simpan backup perangkat</Link>
      </section>
      {status.rejected.map((item) => {
        const transaction = queue?.transactions.find((row) => row.id === item.batchId);
        if (!transaction) return null;
        return <section key={item.batchId} className="space-y-3 rounded-2xl border border-red-200 bg-white p-5">
          <div className="flex items-start gap-3"><AlertTriangle className="mt-0.5 size-5 shrink-0 text-red-600" /><div className="min-w-0 flex-1"><h2 className="text-sm font-semibold">{transaction.title} ditolak server</h2><p className="mt-1 text-xs text-slate-500">{transaction.name} · {fmtDateTime(transaction.at)}</p></div></div>
          {transaction.detail && <p className="rounded-xl bg-slate-50 p-3 text-sm [overflow-wrap:anywhere]">{transaction.detail}</p>}
          <p className="text-sm text-slate-600 [overflow-wrap:anywhere]">{explain(item.message)} Transaksi lain yang tidak berkaitan tetap terkirim.</p>
          {canSeeMoney(user.role) ? <div className="flex flex-wrap gap-2">
            {item.kind === "count" && transaction.count && <Button onClick={() => setTarget({ item, mode: "count" })}>Periksa hitungan stok</Button>}
            <Button variant="outline" onClick={() => setTarget({ item, mode: "discard" })}>Batalkan transaksi ini</Button>
          </div> : <p className="text-xs text-slate-500">Minta Owner atau Head Operasional masuk di perangkat ini untuk menyelesaikannya.</p>}
        </section>;
      })}
      {target && <ResolveModal key={`${target.item.batchId}:${target.mode}`} mode={target.mode} batchId={target.item.batchId}
        transactions={queue?.transactions.filter((row) => (queue.dependents[target.item.batchId] ?? [target.item.batchId]).includes(row.id)) ?? []} onClose={() => setTarget(null)} />}
      {!!queue?.plan.blockedAccounts.some((account) => account.reason !== "rejected") && <section className="space-y-3 rounded-2xl border border-accent-200 bg-accent-50 p-5"><h2 className="text-sm font-semibold">Antrean yang memerlukan perhatian</h2>{queue.plan.blockedAccounts.filter((account) => account.reason !== "rejected").map((account, index) => <div key={`${account.userId}:${account.reason}:${index}`} className="text-sm [overflow-wrap:anywhere]"><p className="font-medium">{account.name} · {account.count} catatan</p><p className="mt-1 text-xs leading-relaxed text-slate-600">{account.reason === "account" ? "Masuk kembali sebagai staf pembuat untuk mengirim perubahan ini." : account.reason === "dependency" ? "Menunggu transaksi sebelumnya yang berkaitan selesai dikirim." : "Akun pembuat belum dapat dipastikan. Simpan backup dan minta pemeriksaan administrator."}</p></div>)}</section>}
      {queue?.transactions.length === 0 && <EmptyState icon={<CheckCircle2 />} title={status.state === "idle" ? "Antrean sudah terkirim" : "Tidak ada transaksi tertunda"} hint={status.state === "error" ? "Pengambilan pembaruan server belum berhasil. Periksa pesan di atas." : "Data yang muncul di sini khusus perangkat ini."} />}
      {!!queue?.transactions.some((row) => !rejectedIds.has(row.id)) && <section className="space-y-3" aria-label="Transaksi tertunda">{queue.transactions.filter((row) => !rejectedIds.has(row.id)).map((transaction) => <div key={transaction.id} className="flex items-start gap-3 rounded-2xl border border-slate-200 bg-white p-4"><Cloud className="mt-1 size-4 shrink-0 text-slate-400" /><div className="min-w-0 flex-1"><p className="text-sm font-semibold">{transaction.title}</p>{transaction.detail && <p className="mt-1 line-clamp-2 text-xs text-slate-600 [overflow-wrap:anywhere]">{transaction.detail}</p>}<p className="mt-1 text-xs text-slate-500 [overflow-wrap:anywhere]">{transaction.name} · {fmtDateTime(transaction.at)}</p><p className="mt-2 text-xs text-slate-500">{transaction.actor === user.id ? "Disimpan oleh akun Anda" : "Memerlukan akun pembuat"}</p></div></div>)}</section>}
    </PageBody>
  </>;
}

function ResolveModal({ mode, batchId, transactions, onClose }: { mode: "count" | "discard"; batchId: string; transactions: QueuedTransaction[]; onClose: () => void; }) {
  const user = useUser();
  const toast = useToast();
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [stock, setStock] = useState<number>();
  const [error, setError] = useState("");
  const count = transactions.find((row) => row.id === batchId)?.count;
  useEffect(() => {
    if (mode !== "count" || !count) return;
    let cancelled = false;
    void serverStock(count.partId).then((value) => { if (!cancelled) { if (value === undefined) setError("Barang tidak ditemukan di server."); else setStock(value); } })
      .catch((reason: unknown) => { if (!cancelled) setError(reason instanceof Error ? reason.message : "Stok server belum dapat diperiksa."); });
    return () => { cancelled = true; };
  }, [mode, count?.partId]);
  async function act(work: () => Promise<unknown>, done: string) {
    if (busy) return;
    setBusy(true);
    try { await work(); toast(done); onClose(); }
    catch (reason) { toast(reason instanceof Error ? reason.message : "Belum berhasil. Coba lagi.", "error"); }
    finally { setBusy(false); }
  }
  if (mode === "count") return <Modal open title="Pastikan hitungan stok" onClose={onClose} busy={busy}>
    <div className="space-y-4">
      <p className="text-sm font-semibold [overflow-wrap:anywhere]">{count?.name}</p>
      {error ? <p role="alert" className="text-sm text-red-600">{error}</p> : stock === undefined ? <p role="status" className="text-sm text-slate-500">Memeriksa stok terbaru…</p> : <>
        <p className="rounded-xl bg-slate-50 p-3 text-sm">Stok terbaru di server <b>{stock} pcs</b>. Hitungan fisik Anda <b>{count?.counted} pcs</b>.</p>
        <p className="text-sm leading-relaxed text-slate-600">Ada penjualan, pemakaian, atau restok dari perangkat lain setelah Anda membuka form. Hitung ulang barang di rak. Jika jumlahnya memang {count?.counted} pcs, simpan. Jika tidak, batalkan transaksi ini lalu lakukan Penyesuaian baru.</p>
        <Button className="w-full" disabled={busy} onClick={() => void act(() => confirmRejectedCount(batchId), "Hitungan stok diterapkan")}>Ya, di rak ada {count?.counted} pcs</Button>
      </>}
    </div>
  </Modal>;
  return <Modal open title="Batalkan transaksi yang ditolak" onClose={onClose} busy={busy}>
    <div className="space-y-4">
      <p className="text-sm leading-relaxed text-slate-600">{transactions.length > 1 ? `${transactions.length} transaksi berikut` : "Transaksi berikut"} dihapus dari perangkat ini dan tidak dikirim. Stok, kas, dan nota kembali mengikuti data server.</p>
      <ul className="space-y-2">{transactions.map((row) => <li key={row.id} className="rounded-xl bg-slate-50 p-3 text-sm [overflow-wrap:anywhere]"><b>{row.title}</b>{row.detail && ` — ${row.detail}`}<span className="mt-1 block text-xs text-slate-500">{row.name} · {fmtDateTime(row.at)}</span></li>)}</ul>
      <p className="rounded-xl bg-accent-50 p-3 text-xs leading-relaxed text-accent-900">Jika uang atau barangnya memang sudah berpindah, catat ulang transaksi itu setelah pembatalan. Pembatalan ini tidak dapat diurungkan dan tercatat di Audit Log.</p>
      <Field label="Alasan" required><Textarea value={reason} onChange={(event) => setReason(event.target.value)} placeholder="Contoh: barang sudah dijual dari HP lain" /></Field>
      <Button variant="destructive" className="w-full" disabled={!reason.trim() || busy} onClick={() => void act(() => discardRejected(user, batchId, reason), "Transaksi dibatalkan")}>Batalkan {transactions.length > 1 ? `${transactions.length} transaksi` : "transaksi"}</Button>
    </div>
  </Modal>;
}
