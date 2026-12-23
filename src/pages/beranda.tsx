import { canSeeMoney } from "@/auth/roles";
import { useUser } from "@/auth/session";
import { BackupReminder } from "@/components/backup-reminder";
import { BrandMark } from "@/components/brand";
import { rpShort, Track } from "@/components/charts";
import { Illustration } from "@/components/illustration";
import { PageBody } from "@/components/layout/app-shell";
import { TICKET_STATUS_LABEL } from "@/components/ui/status-tag";
import { sumCash } from "@/db/cash";
import { db } from "@/db/db";
import { readCorrectionsFor } from "@/db/access";
import { addMonths, cumulativeProfit, dailyProfit, historyDays, OLD_STOCK_DAYS, projectMonth, type ProfitPoint, type Projection } from "@/db/insights";
import type { Part, Ticket, TicketStatus } from "@/db/types";
import { cn } from "@/lib/cn";
import { dayKey, daysSince, monthLabel, rp } from "@/lib/format";
import { useLiveQuery } from "dexie-react-hooks";
import { ChevronRight, Search } from "lucide-react";
import { useMemo, useState, type ReactNode } from "react";
import { Link, useNavigate } from "react-router-dom";

/** Nota yang tidak diperbarui selama ini ditandai oranye. */
const STALE_DAYS = 3;
const SHELF: { status: TicketStatus; label: string; }[] = [
  { status: "masuk", label: "Baru masuk" },
  { status: "dicek", label: "Dicek" },
  { status: "konfirmasi", label: "Konfirmasi" },
  { status: "dikerjakan", label: "Dikerjakan" },
  { status: "selesai", label: "Siap diambil" },
];
const waiting = (t: Ticket) => Math.max(0, daysSince(t.updatedAt));

export function BerandaPage() {
  const user = useUser();
  const money = canSeeMoney(user.role);
  const today = dayKey();
  const todayCash = useLiveQuery(() => db.cash.where("dayKey").equals(today).toArray(), [today]);
  const recentCash = useLiveQuery(() => money ? db.cash.where("dayKey").aboveOrEqual(`${addMonths(today.slice(0, 7), -3)}-00`).toArray() : [], [money, today]);
  const firstCash = useLiveQuery(() => db.cash.orderBy("dayKey").filter((e) => !e.voided).first().then((e) => e ?? null), []);
  const tickets = useLiveQuery(() => db.tickets.toArray(), []);
  const units = useLiveQuery(() => db.units.where("status").equals("stok").toArray(), []);
  const parts = useLiveQuery(() => db.parts.toArray(), []);
  const pendingKoreksi = useLiveQuery(
    async () => (await readCorrectionsFor(user)).filter((row) => row.status === "pending").length,
    [user.id, user.role],
  );

  const profit = useMemo(() => {
    if (!money || !recentCash || !tickets || firstCash === undefined) return null;
    const daily = dailyProfit(recentCash, tickets);
    return { points: cumulativeProfit(daily, today.slice(0, 7), today), projection: projectMonth(daily, today, historyDays(firstCash ? [firstCash] : [], today)) };
  }, [money, recentCash, tickets, firstCash, today]);

  const { masuk, keluar } = sumCash(todayCash ?? []);
  const active = (tickets ?? []).filter((t) => t.status !== "diambil" && t.status !== "batal");
  const queue = [...active].sort((a, b) => a.updatedAt - b.updatedAt);
  const low = (parts ?? []).filter((p) => p.stok <= p.minStok).sort((a, b) => a.stok - b.stok || a.nama.localeCompare(b.nama));
  const old = (units ?? []).filter((u) => daysSince(u.boughtAt) > OLD_STOCK_DAYS);
  const debts = (tickets ?? []).filter((t) => (t.piutang ?? 0) > 0);
  const reminders = [
    (pendingKoreksi ?? 0) > 0 && { to: "/app/koreksi", title: `${pendingKoreksi} koreksi menunggu persetujuan`, hint: "Tinjau sebelum tutup kas" },
    money && debts.length > 0 && { to: "/app/servis?status=piutang", title: `${rp(debts.reduce((s, t) => s + (t.piutang ?? 0), 0))} belum dibayar`, hint: `${debts.length} nota sudah diambil pelanggan` },
    money && old.length > 0 && { to: "/app/laporan", title: `${old.length} HP lebih dari ${OLD_STOCK_DAYS} hari di stok`, hint: `${rp(old.reduce((s, u) => s + u.hargaBeli, 0))} modal tertahan` },
  ].filter((x) => !!x);
  const loaded = tickets !== undefined && units !== undefined && parts !== undefined && pendingKoreksi !== undefined;
  const date = new Date().toLocaleDateString("id-ID", { timeZone: "Asia/Makassar", weekday: "long", day: "numeric", month: "long" });

  return (
    <div className="mobile-root-page">
      <PageBody>
        <header className="relative flex items-center gap-3 lg:min-h-[92px] lg:gap-5">
          <BrandMark className="lg:hidden" />
          <div className="min-w-0">
            <p className="text-[13px] text-slate-500 lg:text-sm">Halo, {user.name.split(" ")[0]}</p>
            <h1 className="text-[21px] font-semibold leading-tight lg:text-[34px]">{date}</h1>
          </div>
          <Illustration name="maskot-sapa" className="relative z-[1] -mb-9 ml-auto h-[82px] w-auto lg:-mb-[46px] lg:ml-2 lg:mr-auto lg:h-[116px]" />
          <TicketSearch />
          <Link to="/app/menu" aria-label={`Menu akun ${user.name}`} className="clay-puff flex size-11 shrink-0 items-center justify-center rounded-2xl text-sm font-bold lg:hidden">{user.name.slice(0, 1).toUpperCase()}</Link>
        </header>

        <div className="grid grid-cols-2 gap-[14px] lg:grid-cols-12 lg:gap-[18px]">
          <section aria-labelledby="shelf-title" className="ui-card col-span-2 min-w-0 p-5 lg:col-span-8 lg:rounded-[40px] lg:p-[26px]">
            <div className="flex flex-wrap items-baseline justify-between gap-x-5 gap-y-1">
              <h2 id="shelf-title" className="text-[22px] font-semibold leading-tight lg:text-[26px]">{tickets === undefined ? "Memuat meja servis…" : active.length === 0 ? "Meja servis kosong" : `${active.length} HP di meja servis`}</h2>
              <p className="flex items-center gap-2 text-[13px] text-slate-500"><span aria-hidden className="clay-key h-4 w-[11px] rounded-[4px]" />Belum diperbarui {STALE_DAYS} hari atau lebih</p>
            </div>
            <ul className="mt-4 grid gap-2 lg:mt-5 lg:grid-cols-5 lg:gap-3">
              {SHELF.map(({ status, label }) => <Shelf key={status} status={status} label={label} tickets={active.filter((t) => t.status === status)} />)}
            </ul>
          </section>

          {money ? (
            <section aria-labelledby="cash-title" className="ui-card relative flex min-w-0 flex-col p-[18px] lg:col-span-4 lg:p-[26px]">
              <Illustration name="celengan-ayam" className="absolute -top-9 right-4 hidden h-[96px] w-auto lg:block" />
              <h2 id="cash-title" className="font-sans text-[15px] font-semibold">Kas hari ini</h2>
              <p className="mt-1 break-words font-display text-[clamp(17px,5.3vw,23px)] font-semibold leading-tight tabular-nums lg:text-[32px]">{todayCash === undefined ? "…" : <>{masuk < keluar && "−"}{rp(Math.abs(masuk - keluar))}</>}</p>
              <p className="mt-1 text-[13px] text-slate-500">Masuk dikurangi keluar</p>
              <div className="hidden flex-1 flex-col justify-end gap-3.5 pt-6 text-sm lg:flex">
                {([["Masuk", masuk, "var(--chart-up)"], ["Keluar", keluar, "var(--chart-down)"]] as const).map(([label, n, color]) => (
                  <div key={label}><div className="flex justify-between gap-3"><span>{label}</span><b className="font-semibold tabular-nums">{rp(n)}</b></div><Track className="mt-1.5" to={n / Math.max(masuk, keluar, 1)} color={color} /></div>
                ))}
              </div>
              <Link to="/app/kas" className="clay-puff mt-3 grid min-h-11 place-items-center rounded-[16px] text-sm font-semibold lg:mt-5 lg:min-h-[46px] lg:rounded-[18px]">Buka kas</Link>
            </section>
          ) : <StockCard units={units?.length} className="lg:col-span-4" illustration />}


          <section aria-labelledby="queue-title" className="ui-card order-1 col-span-2 min-w-0 px-5 pb-3 pt-5 lg:order-none lg:col-span-8 lg:px-[26px]">
            <div className="flex items-center justify-between gap-3">
              <h2 id="queue-title" className="text-[21px] font-semibold leading-tight">Paling lama menunggu</h2>
              <Link to="/app/servis?status=aktif" className="inline-flex min-h-11 shrink-0 items-center text-sm font-semibold underline underline-offset-4">Lihat semua</Link>
            </div>
            {tickets === undefined ? <p role="status" className="py-10 text-center text-sm text-slate-500">Memuat antrean servis…</p> : queue.length === 0 ? (
              <div className="flex flex-col items-center pb-6 text-center"><Illustration name="maskot-tidur" className="h-32 w-auto" /><p className="mt-3 font-semibold">Belum ada HP yang menunggu</p><p className="mt-1 text-sm text-slate-500">Buat nota saat pelanggan menitipkan HP.</p><Link to="/app/servis/baru" className="clay-key mt-4 inline-flex min-h-12 items-center rounded-[18px] px-5 text-sm font-semibold">Buat nota servis</Link></div>
            ) : <Queue tickets={queue.slice(0, 5)} />}
          </section>

          <div className="contents min-w-0 lg:col-span-4 lg:flex lg:flex-col lg:gap-[18px]">
          {money && <ProfitCard profit={profit} month={today.slice(0, 7)} className="lg:order-2 lg:flex-1" />}
          <section aria-labelledby="reminder-title" className="clay-sand col-span-2 flex min-w-0 flex-col rounded-[28px] p-5 lg:rounded-[32px] lg:px-6">
            <h2 id="reminder-title" className="text-[21px] font-semibold leading-tight">Perlu perhatian</h2>
            {!loaded ? <p role="status" className="py-4 text-sm text-slate-600">Memeriksa pengingat…</p> : reminders.length === 0 ? <p className="py-3 text-sm text-slate-600">Tidak ada yang perlu ditindaklanjuti sekarang.</p> : (
              <div className="mt-1">{reminders.map((r) => <Link key={r.to} to={r.to} className="flex min-h-14 items-center gap-3 border-b border-[#d8b68a] py-3 last:border-0"><span className="min-w-0 flex-1"><b className="block font-semibold">{r.title}</b><span className="mt-0.5 block text-[13px] text-slate-600">{r.hint}</span></span><ChevronRight className="size-4 shrink-0 text-slate-600" /></Link>)}</div>
            )}
          </section>
          </div>

          <LowParts parts={low} loaded={parts !== undefined} className={cn("order-2 col-span-2 lg:order-none", money ? "lg:col-span-8" : "lg:col-span-12")} />
          {money && <StockCard units={units?.length} modal={(units ?? []).reduce((s, u) => s + u.hargaBeli, 0)} className="order-3 col-span-2 lg:order-none lg:col-span-4" illustration />}
        </div>
        <BackupReminder hasData={(todayCash?.length ?? 0) > 0 || active.length > 0} />
      </PageBody>
    </div>
  );
}

function TicketSearch() {
  const [q, setQ] = useState("");
  const nav = useNavigate();
  return (
    <form role="search" className="clay-well hidden w-[330px] shrink-0 items-center gap-2.5 self-center rounded-3xl px-4 focus-within:ring-3 focus-within:ring-accent-500/50 lg:flex" onSubmit={(e) => { e.preventDefault(); if (q.trim()) nav(`/app/servis?status=semua&q=${encodeURIComponent(q.trim())}`); }}>
      <Search className="size-[18px] shrink-0 text-slate-500" />
      <input type="search" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Cari nota, nama, atau tipe HP" placeholder="Cari nota, nama, atau tipe HP" className="h-12 min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-slate-500" />
    </form>
  );
}

/** Satu keping mewakili satu HP. Lebih dari enam diringkas agar rak tetap rapi. */
function Shelf({ status, label, tickets }: { status: TicketStatus; label: string; tickets: Ticket[]; }) {
  const sorted = [...tickets].sort((a, b) => a.updatedAt - b.updatedAt);
  const shown = sorted.length > 6 ? sorted.slice(0, 5) : sorted;
  const stale = sorted.filter((t) => waiting(t) >= STALE_DAYS).length;
  return (
    <li>
      <Link to={`/app/servis?status=${status}`} aria-label={`${tickets.length} ${label}${stale ? `, ${stale} belum diperbarui ${STALE_DAYS} hari atau lebih` : ""}`} className="grid grid-cols-[92px_minmax(0,1fr)_22px] items-center gap-2.5 rounded-[26px] lg:flex lg:flex-col-reverse lg:items-stretch">
        <span className="text-sm lg:flex lg:items-baseline lg:justify-center lg:gap-1.5 lg:text-center"><b className="hidden font-display text-[22px] font-semibold leading-none tabular-nums lg:inline">{tickets.length}</b>{label}</span>
        <span className="clay-well flex h-[50px] items-center gap-1.5 overflow-hidden rounded-[18px] px-2.5 lg:h-[176px] lg:flex-wrap-reverse lg:content-start lg:justify-center lg:gap-2 lg:rounded-[26px] lg:px-1.5 lg:py-3.5">
          {shown.map((t) => (
            <span key={t.id} title={`${t.brand} ${t.model}, ${t.customerName}`} className={cn("flex h-9 w-[22px] shrink-0 justify-center rounded-lg pt-1.5 lg:h-[66px] lg:w-[29px] lg:rounded-[10px] lg:pt-2", waiting(t) >= STALE_DAYS ? "clay-key" : "clay-puff")}><span className="h-[3px] w-2 rounded-full bg-brand-950/40 lg:w-2.5" /></span>
          ))}
          {sorted.length > shown.length && <span className="flex h-9 shrink-0 items-center text-[13px] font-semibold lg:h-[66px] lg:w-[29px] lg:justify-center">+{sorted.length - shown.length}</span>}
        </span>
        <b className="text-right font-display text-xl font-semibold tabular-nums lg:hidden">{tickets.length}</b>
      </Link>
    </li>
  );
}

function Queue({ tickets }: { tickets: Ticket[]; }) {
  const wait = (t: Ticket): ReactNode => {
    const n = waiting(t);
    return <span className={cn("whitespace-nowrap", n >= STALE_DAYS && "font-bold text-accent-700")}>{n === 0 ? "Hari ini" : `${n} hari`}</span>;
  };
  return (
    <table className="w-full table-fixed text-left text-sm">
      <thead className="hidden text-[13px] text-slate-500 lg:table-header-group"><tr><th scope="col" className="w-[36%] py-2 font-medium">Perangkat</th><th scope="col" className="w-[27%] px-3 py-2 font-medium">Pelanggan</th><th scope="col" className="w-[20%] px-3 py-2 font-medium">Status</th><th scope="col" className="w-[17%] py-2 text-right font-medium">Menunggu</th></tr></thead>
      <tbody className="divide-y divide-slate-200">
        {tickets.map((t) => (
          <tr key={t.id} className="relative">
            <th scope="row" className="w-[68%] py-3 pr-2 font-semibold lg:w-auto"><Link to={`/app/servis/${t.id}`} className="block truncate after:absolute after:inset-0 hover:underline">{t.brand} {t.model}</Link><span className="mt-0.5 block truncate text-[13px] font-normal text-slate-500"><span className="lg:hidden">{t.customerName}, </span>{t.keluhan}</span></th>
            <td className="hidden truncate px-3 py-3 lg:table-cell">{t.customerName}</td>
            <td className="hidden px-3 py-3 lg:table-cell">{TICKET_STATUS_LABEL[t.status]}</td>
            <td className="py-3 text-right">{wait(t)}<span className="mt-0.5 block text-[13px] text-slate-500 lg:hidden">{TICKET_STATUS_LABEL[t.status]}</span></td>
          </tr>
        ))}
      </tbody>
    </table>
  );
}

function ProfitCard({ profit, month, className }: { profit: { points: ProfitPoint[]; projection: Projection | null; } | null; month: string; className?: string; }) {
  const total = profit?.points.at(-1)?.total ?? 0;
  return (
    <Link to="/app/laporan" className={cn("clay-dark flex min-w-0 flex-col gap-1.5 rounded-[26px] p-[18px] lg:justify-between lg:rounded-[28px] lg:p-6", className)}>
      <span className="text-[15px] font-semibold">Laba {monthLabel(month).split(" ")[0]}</span>
      <span className="break-words font-display text-[clamp(17px,5.3vw,23px)] font-semibold leading-tight tabular-nums lg:text-[32px]">{profit ? <>{total < 0 && "−"}{rp(Math.abs(total))}</> : "…"}</span>
      {profit && <Sparkline points={profit.points} projection={profit.projection} />}
      <span className="mt-auto text-[13px] text-brand-100">{profit?.projection ? `Perkiraan akhir bulan ${rpShort(profit.projection.total)}` : "Buka laporan lengkap"}</span>
    </Link>
  );
}

function Sparkline({ points, projection }: { points: ProfitPoint[]; projection: Projection | null; }) {
  const future = projection?.points ?? [];
  const all = [...points, ...future].map((p) => p.total);
  if (points.length < 2) return null;
  const days = Math.max(points.at(-1)!.day, future.at(-1)?.day ?? 0);
  const lo = Math.min(0, ...all), hi = Math.max(1, ...all);
  const path = (list: { day: number; total: number; }[]) => list.map((p, i) => `${i ? "L" : "M"}${(3 + ((p.day - 1) / (days - 1)) * 274).toFixed(1)} ${(47 - ((p.total - lo) / (hi - lo)) * 42).toFixed(1)}`).join(" ");
  return (
    <svg aria-hidden viewBox="0 0 280 52" preserveAspectRatio="none" className="h-[44px] w-full lg:h-[52px]" fill="none" stroke="var(--chart-up)" strokeWidth={4} strokeLinecap="round" strokeLinejoin="round">
      <path d={path(points)} vectorEffect="non-scaling-stroke" />
      {future.length > 1 && <path d={path(future)} strokeDasharray="1 8" vectorEffect="non-scaling-stroke" />}
    </svg>
  );
}

function StockCard({ units, modal, className, illustration }: { units?: number; modal?: number; className?: string; illustration?: boolean; }) {
  return (
    <Link to="/app/stok" className={cn("ui-card relative col-span-2 flex min-w-0 items-center justify-between gap-3 p-5 lg:flex-col lg:items-start lg:rounded-[28px] lg:p-6", className)}>
      <span className="font-semibold">HP siap jual<span className="mt-0.5 block text-[13px] font-normal text-slate-500 lg:hidden">{modal !== undefined ? `Modal ${rp(modal)}` : "Lihat stok"}</span></span>
      {illustration && <Illustration name="kotak-part" className="absolute bottom-4 right-5 hidden h-[118px] w-auto lg:block" />}
      <span className="font-display text-[38px] font-semibold leading-none tabular-nums lg:text-[54px]">{units ?? "…"}</span>
      <span className="hidden text-[13px] text-slate-500 lg:block">{modal !== undefined ? `Modal ${rp(modal)}` : "Lihat stok"}</span>
    </Link>
  );
}

function LowParts({ parts, loaded, className }: { parts: Part[]; loaded: boolean; className?: string; }) {
  return (
    <section aria-labelledby="parts-title" className={cn("ui-card min-w-0 p-5 lg:rounded-[28px] lg:p-6", className)}>
      <div className="flex items-start justify-between gap-3">
        <div><h2 id="parts-title" className="text-[19px] font-semibold leading-tight">{parts.length > 0 ? `${parts.length} barang hampir habis` : "Stok barang"}</h2><p className="mt-1 text-[13px] text-slate-500">{parts.length > 0 ? "Sisa dibanding batas minimum" : loaded ? "Semua barang masih di atas batas minimum." : "Memeriksa stok…"}</p></div>
        <Link to={parts.length ? "/app/stok?tab=part&stock=perlu-restok" : "/app/stok?tab=part"} className="-my-2 inline-flex min-h-11 shrink-0 items-center text-sm font-semibold underline underline-offset-4">Buka stok</Link>
      </div>
      {parts.length > 0 && <ul className="mt-3 space-y-3 text-sm">{parts.slice(0, 3).map((p) => (
        <li key={p.id} className="grid grid-cols-[minmax(0,1fr)_84px_64px] items-center gap-3"><span className="truncate">{p.nama}</span><Track className="h-[14px]" to={p.minStok > 0 ? p.stok / p.minStok : 0} color="var(--chart-up)" />{p.stok <= 0 ? <b className="text-right font-bold text-accent-700">Habis</b> : <span className="whitespace-nowrap text-right tabular-nums">{p.stok} dari {p.minStok}</span>}</li>
      ))}</ul>}
    </section>
  );
}
