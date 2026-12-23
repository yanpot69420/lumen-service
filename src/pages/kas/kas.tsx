import { canSeeMoney } from "@/auth/roles";
import { useUser } from "@/auth/session";
import { CashDescription } from "@/components/cash-description";
import { Illustration } from "@/components/illustration";
import { PageBody, PageHeader } from "@/components/layout/app-shell";
import { MethodPicker, MethodTag } from "@/components/method-picker";
import { PurchaseCorrection } from "@/components/purchase-correction";
import { Button } from "@/components/ui/button";
import { Field, Input, RpInput, Select, Textarea } from "@/components/ui/field";
import { EmptyState, Row } from "@/components/ui/misc";
import { Sheet } from "@/components/ui/sheet";
import { useToast } from "@/components/ui/toast";
import { CASH_CATEGORY_LABEL, cashLabel, closeCash, expectedCash, expectedCashToday, methodOf, openPreviousDay, recordManualCash, requestCorrection, sumCash } from "@/db/cash";
import { db } from "@/db/db";
import type { CashCategory, CashEntry, CashMethod } from "@/db/types";
import { cn } from "@/lib/cn";
import { dayKey, fmtDate, fmtTime, rp } from "@/lib/format";
import { useLiveQuery } from "dexie-react-hooks";
import { ArrowDownLeft, ArrowUpRight, Lock, Pencil, Plus, Wallet } from "lucide-react";
import { useEffect, useState } from "react";

const MANUAL_IN: CashCategory[] = ["modal_masuk", "lainnya"];
const MANUAL_OUT: CashCategory[] = ["operasional", "prive", "lainnya"];
// Laba dipakai untuk bagi hasil, jadi pengaruh tiap kategori harus jelas saat memilih.
const MANUAL_HINT: Record<string, string> = {
  "out:operasional": "Mengurangi laba. Untuk semua biaya toko: listrik, sewa, gaji, alat, transport, konsumsi.",
  "out:prive": "Tidak mengurangi laba. Untuk uang yang diambil pemilik.",
  "out:lainnya": "Tidak mengurangi laba. Hanya untuk uang yang bukan biaya: setor ke bank, talangan, atau uang yang dipinjamkan. Jika ini biaya toko, pilih Operasional.",
  "in:modal_masuk": "Tidak menambah laba. Untuk tambahan modal dari pemilik.",
  "in:lainnya": "Tidak menambah laba. Untuk uang yang bukan hasil penjualan: tarik dari bank, pengembalian talangan, atau pinjaman.",
};

export function KasPage() {
  const user = useUser();
  const toast = useToast();
  const today = dayKey();
  const [day, setDay] = useState(today);
  const entries = useLiveQuery(
    () => db.cash.where("dayKey").equals(day).reverse().sortBy("at"),
    [day],
  );
  const close = useLiveQuery(() => db.dayCloses.get(day), [day]);
  const parts = useLiveQuery(() => db.parts.toArray(), []);
  const partsById = new Map(parts?.map((part) => [part.id, part]));
  const pendingCorrections = useLiveQuery(() => db.corrections.where("status").equals("pending").toArray(), []);
  const pendingIds = new Set(pendingCorrections?.map((row) => row.entityId));
  // Dexie melacak tabel yang dibaca di dalam query — otomatis segar saat
  // ada koreksi nominal sekalipun jumlah entri tidak berubah.
  const expected = useLiveQuery(() => expectedCashToday(), []);

  const [addOpen, setAddOpen] = useState(false);
  const [closeOpen, setCloseOpen] = useState(false);
  const [korEntry, setKorEntry] = useState<CashEntry | null>(null);
  const [purchaseEntry, setPurchaseEntry] = useState<CashEntry | null>(null);

  if (!canSeeMoney(user.role)) return <PageBody>Halaman Kas khusus Owner / Head Operasional.</PageBody>;
  const { masuk, keluar } = sumCash(entries ?? []);
  const isToday = day === today;

  return (
    <>
      <PageHeader
        title="Kas"
        subtitle="Pantau arus uang dan rekonsiliasi kas harian."
        action={
          <Button variant="accent" size="sm" onClick={() => setAddOpen(true)}>
            <Plus /> Catat<span className="hidden lg:inline">transaksi</span>
          </Button>
        }
      />
      <PageBody>
        <div className="lg:flex lg:items-center lg:justify-between lg:gap-4">
        <div className="hidden lg:block"><h2 className="text-lg font-semibold text-brand-950">Ringkasan harian</h2><p className="mt-1 text-sm text-slate-500">{isToday ? "Aktivitas hari ini" : fmtDate(new Date(`${day}T12:00:00+08:00`).getTime())} · {entries?.length ?? 0} transaksi tercatat</p></div>
        <Input
          type="date"
          aria-label="Tanggal pencatatan kas"
          value={day}
          max={today}
          onChange={(e) => setDay(e.target.value || today)}
          className="w-full lg:h-11 lg:w-48 lg:rounded-xl lg:bg-white"
        />
        </div>
        <section className="space-y-3 lg:hidden" aria-label="Ringkasan kas">
          <div className="relative rounded-[26px] bg-brand-950 p-5 text-white"><Illustration name="celengan-ayam" className="absolute -top-8 right-4 h-[76px] w-auto" />
            <div className="flex items-center gap-2 text-xs text-white/80"><Wallet className="size-4 text-accent-400" /> {isToday ? "Tunai di laci" : "Arus kas bersih"}</div>
            <p className="mt-3 break-words text-[30px] font-semibold leading-tight tracking-[-0.04em] tabular-nums">{rp(isToday ? (expected ?? 0) : masuk - keluar)}</p>
            <p className="mt-2 text-xs leading-relaxed text-white/80">{isToday ? "Perkiraan uang tunai. QRIS dan transfer terpisah." : `Pemasukan dikurangi pengeluaran pada ${fmtDate(new Date(`${day}T12:00:00+08:00`).getTime())}.`}</p>
          </div>
          <div className="grid grid-cols-2 gap-3">
            <div className="rounded-[22px] border border-slate-200 bg-white p-4"><p className="flex items-center gap-2 text-xs text-slate-500"><ArrowDownLeft className="size-4 text-brand-600" /> Masuk</p><p className="mt-2 break-words text-lg font-bold tracking-tight text-brand-700 tabular-nums">{rp(masuk)}</p></div>
            <div className="rounded-[22px] border border-slate-200 bg-white p-4"><p className="flex items-center gap-2 text-xs text-slate-500"><ArrowUpRight className="size-4 text-slate-500" /> Keluar</p><p className="mt-2 break-words text-lg font-bold tracking-tight text-slate-700 tabular-nums">{rp(keluar)}</p></div>
          </div>
        </section>
        <section className="hidden grid-cols-3 gap-4 lg:grid" aria-label="Ringkasan kas desktop">
          <div className="relative rounded-[22px] bg-brand-950 p-6 text-white"><Illustration name="celengan-ayam" className="absolute -top-7 right-4 h-[84px] w-auto" /><p className="flex items-center gap-2 text-sm text-white/80"><Wallet className="size-4 text-accent-400" />{isToday ? "Tunai di laci" : "Arus kas bersih"}</p><p className="mt-3 break-words text-3xl font-semibold tracking-tight tabular-nums">{rp(isToday ? (expected ?? 0) : masuk - keluar)}</p><p className="mt-2 text-xs leading-relaxed text-white/80">{isToday ? "Perkiraan tunai, di luar QRIS dan transfer." : "Pemasukan dikurangi pengeluaran tanggal ini."}</p></div>
          <div className="rounded-[22px] border border-slate-200 bg-white p-6"><p className="flex items-center gap-2 text-sm text-slate-500"><ArrowDownLeft className="size-4 text-brand-600" /> Uang masuk</p><p className="mt-3 break-words text-3xl font-semibold tracking-tight text-brand-700 tabular-nums">{rp(masuk)}</p><p className="mt-2 text-xs text-slate-400">Seluruh metode pembayaran</p></div>
          <div className="rounded-[22px] border border-slate-200 bg-white p-6"><p className="flex items-center gap-2 text-sm text-slate-500"><ArrowUpRight className="size-4 text-slate-500" /> Uang keluar</p><p className="mt-3 break-words text-3xl font-semibold tracking-tight text-slate-700 tabular-nums">{rp(keluar)}</p><p className="mt-2 text-xs text-slate-400">Seluruh metode pembayaran</p></div>
        </section>

        {close ? (
          <div className="rounded-2xl border border-brand-200 bg-brand-50 p-4 text-sm lg:grid lg:grid-cols-[minmax(0,1fr)_260px] lg:gap-x-8 lg:rounded-[22px] lg:px-6 lg:py-5">
            <div className="lg:row-span-3">
            <div className="mb-1 flex items-center gap-2 font-semibold text-brand-800">
              <Lock className="size-4" /> Kas {fmtDate(close.closedAt)} sudah ditutup
            </div>
            <p className="mt-1 hidden text-xs leading-relaxed text-brand-700 lg:block">Ditutup oleh {close.closedByName}{close.note && ` — ${close.note}`}</p>
            </div>
            <Row label="Seharusnya">{rp(close.expected)}</Row>
            <Row label="Uang fisik dihitung">{rp(close.counted)}</Row>
            <Row label="Selisih" strong>
              <span className={close.selisih === 0 ? "text-brand-600" : "text-red-600"}>
                {close.selisih >= 0 ? "+" : ""}
                {rp(close.selisih)}
              </span>
            </Row>
            <p className="mt-1 text-xs text-brand-700 lg:hidden">
              Ditutup oleh {close.closedByName}
              {close.note && ` — ${close.note}`}
            </p>
          </div>
        ) : (
          isToday && (
            <div className="lg:flex lg:items-center lg:justify-between lg:gap-6 lg:rounded-[22px] lg:border lg:border-slate-200 lg:bg-white lg:px-6 lg:py-5"><div className="hidden lg:block"><h3 className="text-sm font-semibold text-brand-950">Kas hari ini masih terbuka</h3><p className="mt-1 text-xs text-slate-500">Cocokkan uang fisik di laci, lalu tutup kas setelah operasional selesai.</p></div><Button variant="outline" size="lg" className="w-full lg:h-11 lg:w-auto lg:shrink-0 lg:rounded-xl" onClick={() => setCloseOpen(true)}>
              <Lock /> Tutup Kas Hari Ini
            </Button></div>
          )
        )}

        {entries?.length === 0 && (
          <EmptyState
            icon={<Wallet />}
            title="Belum ada transaksi di tanggal ini"
            hint="Transaksi servis & jual-beli tercatat otomatis di sini."
          />
        )}
        <div className="flex items-end justify-between px-1 lg:hidden"><div><p className="text-xs font-bold text-slate-400">Catatan harian</p><h2 className="mt-1 text-base font-bold tracking-tight">Aktivitas kas</h2></div><span className="text-xs text-slate-500">{entries?.length ?? 0} transaksi</span></div>
        <div className="space-y-3 lg:space-y-0 lg:overflow-hidden lg:rounded-[22px] lg:border lg:border-slate-200 lg:bg-white">
          <div className="hidden items-center justify-between border-b border-slate-100 px-6 py-5 lg:flex"><div><h2 className="text-base font-semibold text-brand-950">Jurnal transaksi</h2><p className="mt-1 text-xs text-slate-500">Pencatatan otomatis dan manual pada tanggal yang dipilih.</p></div><span className="rounded-full bg-brand-50 px-3 py-1.5 text-xs font-medium text-brand-700">{entries?.length ?? 0} transaksi</span></div>
          <div aria-hidden className="hidden grid-cols-[40px_minmax(0,1fr)_100px_140px_36px] gap-4 border-b border-slate-100 bg-slate-50/70 px-6 py-3 text-xs font-semibold text-slate-400 lg:grid"><span className="col-span-2">Transaksi</span><span>Metode</span><span className="text-right">Nominal</span><span /></div>
          {entries?.map((e) => (
            <div
              key={e.id}
              className={cn(
                "flex items-start gap-3 rounded-[22px] border border-slate-200 bg-white p-4 lg:grid lg:grid-cols-[40px_minmax(0,1fr)_100px_140px_36px] lg:items-center lg:gap-4 lg:rounded-none lg:border-0 lg:border-b lg:border-slate-100 lg:px-6 lg:py-5 lg:last:border-b-0",
                e.voided === 1 && "opacity-50",
              )}
            >
              <div
                className={cn(
                  "flex size-9 shrink-0 items-center justify-center rounded-full",
                  e.type === "in"
                    ? "bg-brand-100 text-brand-600"
                    : "bg-slate-100 text-slate-600",
                )}
              >
                {e.type === "in" ? (
                  <ArrowDownLeft className="size-4" />
                ) : (
                  <ArrowUpRight className="size-4" />
                )}
              </div>
              <div className="min-w-0 flex-1">
                <CashDescription entry={e} part={e.refType === "part" ? partsById.get(e.refId ?? "") : undefined} />
                <p className="mt-1 flex flex-wrap items-center gap-x-1.5 gap-y-1 text-xs leading-relaxed text-slate-400 lg:text-xs">
                  {fmtTime(e.at)} · {cashLabel(e)} · {e.byName}
                  <span className="lg:hidden"><MethodTag method={methodOf(e)} /></span>
                  {e.voided === 1 && " · DIBATALKAN"}
                </p>
                {pendingIds.has(e.id) && <p className="mt-2 text-xs font-medium text-accent-800">{e.category === "restok_part" && !e.meta?.khusus ? "Ada pengajuan koreksi lama yang belum diterapkan" : "Koreksi menunggu persetujuan"}</p>}
                <p className={cn("mt-3 text-base font-bold tabular-nums lg:hidden", e.type === "in" ? "text-brand-700" : "text-slate-600", e.voided === 1 && "line-through")}>{e.type === "in" ? "+" : "−"}{rp(e.amount)}</p>
              </div>
              <div className="hidden lg:block"><MethodTag method={methodOf(e)} /></div>
              <p
                className={cn(
                  "hidden text-right text-sm font-semibold tabular-nums lg:block",
                  e.type === "in" ? "text-brand-600" : "text-slate-600",
                  e.voided === 1 && "line-through",
                )}
              >
                {e.type === "in" ? "+" : "−"}
                {rp(e.amount)}
              </p>
              {e.locked === 1 || (e.category === "jual_aksesoris" && e.voided === 1) ? (
                <Lock className="size-3.5 shrink-0 text-slate-300 lg:justify-self-center" />
              ) : (
                <button
                  onClick={() => {
                    if (e.meta?.purchaseRefundFor) toast("Pengembalian supplier yang sudah dicatat memerlukan rekonsiliasi jika nominalnya salah.", "info");
                    else if (e.meta?.khususRefund) toast("Pengembalian ini mengikuti harga beli sparepart di notanya, jadi tidak dapat dikoreksi sendiri.", "info");
                    else if (e.category === "restok_part" && e.type === "out" && e.refType === "part") setPurchaseEntry(e);
                    else setKorEntry(e);
                  }}
                  className="flex size-11 shrink-0 items-center justify-center rounded-xl bg-slate-50 text-slate-400 hover:bg-brand-50 hover:text-brand-600 lg:size-9 lg:rounded-lg"
                  aria-label="Ajukan koreksi"
                >
                  <Pencil className="size-4" />
                </button>
              )}
            </div>
          ))}
        </div>
        <p className="text-center text-xs text-slate-400">
          Transaksi tidak bisa dihapus — koreksi lewat tombol ✎ dan tercatat di jurnal.
        </p>
      </PageBody>

      <AddCashSheet open={addOpen} onClose={() => setAddOpen(false)} />
      <TutupKasSheet
        open={closeOpen}
        onClose={() => setCloseOpen(false)}
      />
      <KoreksiSheet entry={korEntry} onClose={() => setKorEntry(null)} />
      {purchaseEntry && <PurchaseCorrection entry={purchaseEntry} onClose={() => setPurchaseEntry(null)} />}
    </>
  );
}

function AddCashSheet({ open, onClose }: { open: boolean; onClose: () => void; }) {
  const user = useUser();
  const toast = useToast();
  const [type, setType] = useState<"in" | "out">("out");
  const [category, setCategory] = useState<CashCategory>("operasional");
  const [amount, setAmount] = useState(0);
  const [note, setNote] = useState("");
  const [method, setMethod] = useState<CashMethod>("tunai");
  const [busy, setBusy] = useState(false);
  const cats = type === "in" ? MANUAL_IN : MANUAL_OUT;

  return (
    <Sheet open={open} onClose={onClose} title="Catat Kas Manual">
      <div className="space-y-4">
        <div className="grid grid-cols-2 rounded-xl bg-slate-200/70 p-1 text-sm font-medium">
          {(
            [
              ["out", "Uang Keluar"],
              ["in", "Uang Masuk"],
            ] as const
          ).map(([k, label]) => (
            <button
              key={k}
              onClick={() => {
                setType(k);
                setCategory(k === "in" ? "modal_masuk" : "operasional");
              }}
              className={cn(
                "rounded-lg py-2",
                type === k ? "bg-white shadow-sm" : "text-slate-500",
              )}
            >
              {label}
            </button>
          ))}
        </div>
        <Field label="Kategori">
          <Select value={category} onChange={(e) => setCategory(e.target.value as CashCategory)}>
            {cats.map((c) => (
              <option key={c} value={c}>
                {CASH_CATEGORY_LABEL[c]}
              </option>
            ))}
          </Select>
          <p className="mt-2 text-xs leading-relaxed text-slate-500">{MANUAL_HINT[`${type}:${category}`]}</p>
        </Field>
        <Field label="Nominal" required>
          <RpInput value={amount} onChange={setAmount} />
        </Field>
        <Field label="Metode">
          <MethodPicker value={method} onChange={setMethod} />
        </Field>
        <Field label="Keterangan" required>
          <Textarea
            value={note}
            onChange={(e) => setNote(e.target.value)}
            placeholder="Bayar listrik, beli alat, prive owner…"
          />
        </Field>
        <Button
          size="lg"
          className="w-full"
          disabled={amount <= 0 || !note.trim() || busy}
          onClick={async () => {
            setBusy(true);
            try {
              await recordManualCash(user, { type, category, amount, method, note: note.trim() });
              toast("Tercatat");
              setAmount(0);
              setNote("");
              onClose();
            } finally {
              setBusy(false);
            }
          }}
        >
          Simpan
        </Button>
      </div>
    </Sheet>
  );
}

function TutupKasSheet({
  open,
  onClose,
}: {
  open: boolean;
  onClose: () => void;
}) {
  const user = useUser();
  const toast = useToast();
  const today = dayKey();
  const [counted, setCounted] = useState(0);
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [chosen, setChosen] = useState<string>();
  const info = useLiveQuery(async () => {
    const previous = await openPreviousDay();
    const todayCount = await db.cash.where("dayKey").equals(today).count();
    // Toko yang tutup lewat tengah malam hampir selalu menutup kas kemarin.
    const target = chosen ?? (previous && todayCount === 0 ? previous : today);
    const pending = (await db.corrections.where("status").equals("pending").toArray()).map((row) => row.entityId);
    const waiting = (await db.cash.bulkGet(pending)).filter((row) => row?.dayKey === target).length;
    return { previous, target, waiting, expected: await expectedCash(target === today ? undefined : target) };
  }, [today, chosen]);
  useEffect(() => { if (open) { setCounted(0); setNote(""); setConfirming(false); setChosen(undefined); } }, [open]);
  const target = info?.target ?? today;
  const expected = info?.expected ?? 0;
  const selisih = counted - expected;
  const targetLabel = target === today ? "hari ini" : fmtDate(Date.parse(`${target}T12:00:00+08:00`));

  return (
    <Sheet open={open} onClose={onClose} title={target === today ? "Tutup Kas Hari Ini" : `Tutup Kas ${targetLabel}`} busy={busy}>
      <div className="space-y-4">
        {info?.previous && <fieldset className="space-y-2 rounded-xl bg-accent-50 p-4 text-sm">
          <legend className="sr-only">Tanggal kas yang ditutup</legend>
          <p className="font-semibold">Kas {fmtDate(Date.parse(`${info.previous}T12:00:00+08:00`))} belum ditutup. Tutup kas untuk:</p>
          {[info.previous, today].map((key) => <label key={key} className="flex items-center gap-2"><input type="radio" name="close-day" checked={target === key} onChange={() => { setChosen(key); setConfirming(false); }} />{key === today ? "Hari ini (transaksi hari ini terkunci)" : fmtDate(Date.parse(`${key}T12:00:00+08:00`))}</label>)}
        </fieldset>}
        <div className="rounded-xl bg-slate-50 p-4 text-sm">
          <Row label="Tunai seharusnya (sistem)" strong>
            {rp(expected)}
          </Row>
          <p className="mt-1 text-xs text-slate-400">
            Hanya pembayaran tunai — QRIS/transfer tidak masuk laci.{target !== today && " Uang tunai yang diterima hari ini jangan ikut dihitung."}
          </p>
        </div>
        <Field label="Uang fisik di laci (hasil hitung)" required>
          <RpInput value={counted} onChange={(value) => { setCounted(value); setConfirming(false); }} />
        </Field>
        <div
          className={cn(
            "rounded-xl p-4 text-sm font-semibold",
            selisih === 0
              ? "bg-brand-50 text-brand-700"
              : "bg-red-50 text-red-700",
          )}
        >
          Selisih: {selisih >= 0 ? "+" : ""}
          {rp(selisih)}
          {selisih === 0 && " — pas ✔"}
        </div>
        {selisih !== 0 && (
          <Field label="Penjelasan selisih" required>
            <Textarea value={note} onChange={(e) => setNote(e.target.value)} />
          </Field>
        )}
        {!!info?.waiting && <p role="alert" className="rounded-xl bg-red-50 p-3 text-sm text-red-700">{info.waiting} koreksi kas {targetLabel} masih menunggu Owner. Setelah kas ditutup, koreksi itu hanya dapat ditolak.</p>}
        {confirming && <p role="alert" className="rounded-xl bg-red-50 p-3 text-sm text-red-700">{target === today ? "Setelah ini penjualan, servis berbayar, restok, dan kas manual tidak dapat dicatat sampai besok." : `Transaksi ${targetLabel} terkunci. Transaksi hari ini tetap dapat dicatat.`} Penutupan kas tidak dapat dibatalkan.</p>}
        <Button
          size="lg"
          variant={confirming ? "destructive" : undefined}
          className="w-full"
          disabled={!info || busy || (selisih !== 0 && !note.trim())}
          onClick={async () => {
            if (!confirming) { setConfirming(true); return; }
            setBusy(true);
            try {
              await closeCash(user, counted, note.trim(), expected, target);
              toast(`Kas ${targetLabel} ditutup`);
              onClose();
            } finally {
              setBusy(false);
            }
          }}
        >
          {confirming ? `Ya, tutup kas ${targetLabel}` : "Tutup Kas"}
        </Button>
        <p className="text-xs text-slate-400">
          Setelah ditutup, transaksi tanggal itu terkunci. Periksa koreksi yang tertunda sebelum menutup kas; rekonsiliasi berikutnya dicatat pada periode yang masih terbuka.
        </p>
      </div>
    </Sheet>
  );
}

function KoreksiSheet({
  entry,
  onClose,
}: {
  entry: CashEntry | null;
  onClose: () => void;
}) {
  const user = useUser();
  const toast = useToast();
  const [amount, setAmount] = useState(0);
  const [note, setNote] = useState("");
  const [reason, setReason] = useState("");
  const [voidIt, setVoidIt] = useState(false);
  const [busy, setBusy] = useState(false);
  const currentPart = useLiveQuery(() => entry?.refType === "part" && entry.refId ? db.parts.get(entry.refId) : undefined, [entry?.refType, entry?.refId]);

  // Reset form tiap ganti entry
  const [lastId, setLastId] = useState<string | null>(null);
  if (!entry && lastId !== null) setLastId(null);
  if (entry && entry.id !== lastId) {
    setLastId(entry.id);
    setAmount(entry.amount);
    setNote(entry.note);
    setReason("");
    // Mengoreksi transaksi batal tidak boleh diam-diam mengaktifkannya kembali.
    setVoidIt(entry.voided === 1);
  }

  if (!entry) return null;
  const isOwner = user.role === "owner";
  const canVoid = !["beli_unit", "jual_unit", "retur_unit"].includes(entry.category);

  return (
    <Sheet open={!!entry} onClose={onClose} title="Ajukan Koreksi" busy={busy}>
      <div className="space-y-4">
        <div className="rounded-xl bg-slate-50 p-4 text-sm">
          <Row label="Transaksi"><CashDescription entry={entry} part={currentPart} /></Row>
          <Row label="Nominal sekarang" strong>{rp(entry.amount)}</Row>
        </div>
        {canVoid ? <label className="flex items-center gap-2 text-sm">
          <input
            type="checkbox"
            checked={voidIt}
            onChange={(e) => setVoidIt(e.target.checked)}
            className="size-4 rounded"
          />
          {entry.voided === 1 ? "Transaksi ini dibatalkan (hilangkan centang untuk mengaktifkan kembali)" : "Batalkan transaksi ini (void)"}
        </label> : <p className="rounded-xl bg-slate-50 p-3 text-xs leading-relaxed text-slate-600">{entry.category === "jual_unit" ? "Untuk membatalkan penjualan HP, gunakan Retur Unit pada detail unit." : entry.category === "beli_unit" ? "Pembatalan pembelian HP memerlukan rekonsiliasi bersama stok unit. Form ini hanya mengoreksi nominal atau keterangan." : "Jurnal retur dipertahankan karena barang sudah kembali ke stok. Nominal atau keterangan dapat dikoreksi."}</p>}
        {canVoid && entry.category === "jual_aksesoris" && voidIt && <p className="rounded-xl bg-accent-50 p-3 text-xs leading-relaxed text-accent-900">Pembatalan akan mengembalikan jumlah dan modal barang ke stok bersama koreksi kas. Penjualan yang sudah dibatalkan tidak dapat diaktifkan ulang; buat penjualan baru bila diperlukan.</p>}
        {!voidIt && (
          <>
            <Field label="Nominal seharusnya">
              <RpInput value={amount} onChange={setAmount} />
            </Field>
            <Field label="Keterangan baru">
              <Input value={note} onChange={(e) => setNote(e.target.value)} />
            </Field>
          </>
        )}
        <Field label="Alasan koreksi" required>
          <Textarea
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            placeholder="Salah ketik nominal / transaksi dobel…"
          />
        </Field>
        <Button
          size="lg"
          className="w-full"
          disabled={!reason.trim() || busy || (voidIt ? entry.voided === 1 : entry.voided === 0 && amount === entry.amount && note.trim() === entry.note.trim())}
          onClick={async () => {
            setBusy(true);
            try {
              await requestCorrection(user, entry.id, { amount: voidIt ? entry.amount : amount, note: note.trim(), voided: voidIt ? 1 : 0 }, reason.trim(), entry);
              toast(
                isOwner
                  ? "Koreksi diterapkan & tercatat"
                  : "Koreksi diajukan — menunggu persetujuan Owner",
              );
              onClose();
            } finally {
              setBusy(false);
            }
          }}
        >
          {isOwner ? "Terapkan Koreksi" : "Ajukan ke Owner"}
        </Button>
      </div>
    </Sheet>
  );
}
