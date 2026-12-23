import { useMemo, useState } from "react";
import { useLiveQuery } from "dexie-react-hooks";
import { Link } from "react-router-dom";
import { db } from "@/db/db";
import { computeMonthlyReport, METHOD_LABEL } from "@/db/money";
import {
  addMonths, cumulativeProfit, dailyProfit, daysInMonth, historyDays, monthlyProfit, OLD_STOCK_DAYS, PROJECTION_DAYS,
  projectMonth, stockAges, suggestions, weekdayArrivals, weeklyCash,
} from "@/db/insights";
import { useUser } from "@/auth/session";
import { canSeeMoney } from "@/auth/roles";
import { dayKey, daysSince, fmtDate, monthKey, monthLabel, rp } from "@/lib/format";
import { cn } from "@/lib/cn";
import { ChartCard, Columns, Legend, ProfitChart, inMillions, rpShort, Track } from "@/components/charts";
import { Illustration } from "@/components/illustration";
import { PageBody, PageHeader } from "@/components/layout/app-shell";
import { Input } from "@/components/ui/field";
import { Row } from "@/components/ui/misc";
import type { CashMethod } from "@/db/types";

const METHODS: CashMethod[] = ["tunai", "qris", "transfer"];
const DAYS = ["Sen", "Sel", "Rab", "Kam", "Jum", "Sab", "Min"];
const DAY_NAMES = ["Senin", "Selasa", "Rabu", "Kamis", "Jumat", "Sabtu", "Minggu"];
const UP = "var(--chart-up)", DOWN = "var(--chart-down)", TOTAL = "var(--chart-total)", SOFT = "var(--chart-soft)";
const monthName = (month: string) => monthLabel(month).split(" ")[0];

export function LaporanPage() {
  const user = useUser();
  if (!canSeeMoney(user.role)) {
    return (
      <>
        <PageHeader title="Laporan" />
        <PageBody>
          <p className="ui-card p-6 text-center text-sm text-slate-500">
            Laporan laba hanya bisa dilihat Owner / Head Operasional.
          </p>
        </PageBody>
      </>
    );
  }
  return <Report />;
}

function Report() {
  const [month, setMonth] = useState(monthKey());
  const [table, setTable] = useState(false);
  const today = dayKey();
  const from = `${addMonths(month < today.slice(0, 7) ? month : today.slice(0, 7), -6)}-00`;
  const cash = useLiveQuery(() => db.cash.where("dayKey").aboveOrEqual(from).toArray(), [from]);
  const firstCash = useLiveQuery(() => db.cash.orderBy("dayKey").filter((e) => !e.voided).first().then((e) => e ?? null), []);
  const units = useLiveQuery(() => db.units.toArray(), []);
  const tickets = useLiveQuery(() => db.tickets.toArray(), []);
  const parts = useLiveQuery(() => db.parts.toArray(), []);

  const data = useMemo(() => {
    if (!cash || !units || !tickets || !parts || firstCash === undefined) return null;
    const running = month === today.slice(0, 7);
    const previousMonth = addMonths(month, -1);
    const daily = dailyProfit(cash, tickets);
    const current = cumulativeProfit(daily, month, today);
    const previous = cumulativeProfit(daily, previousMonth, today);
    const history = historyDays(firstCash ? [firstCash] : [], today);
    const projection = running ? projectMonth(daily, today, history) : null;
    const r = computeMonthlyReport(cash, tickets, month);
    const arrivals = weekdayArrivals(tickets, today);
    const peak = Math.max(...arrivals);
    const busiest = peak > 0 && arrivals.filter((n) => n === peak).length === 1 ? DAY_NAMES[arrivals.indexOf(peak)] : undefined;
    return {
      running, previousMonth, current, previous, history, projection, r, arrivals, peak, busiest,
      weeks: weeklyCash(cash, month, today),
      months: monthlyProfit(daily, month),
      ages: stockAges(units),
      tips: suggestions({ parts, units, tickets, lainnyaOut: r.lainnyaOut, busiest, rp }),
      inStock: units.filter((u) => u.status === "stok").sort((a, b) => a.boughtAt - b.boughtAt),
      servisCount: tickets.filter((t) => !t.garansiDari && monthKey(new Date(t.createdAt)) === month).length,
      debtCount: tickets.filter((t) => (t.piutang ?? 0) > 0).length,
    };
  }, [cash, units, tickets, parts, firstCash, month, today]);

  const picker = (
    <Input type="month" aria-label="Bulan laporan" value={month} max={monthKey()} onChange={(e) => setMonth(e.target.value || monthKey())} className="w-[11.5rem] sm:w-48" />
  );
  if (!data) return <><PageHeader title="Laporan" action={picker} /><PageBody><p role="status" className="ui-card p-8 text-center text-sm text-slate-500">Menyiapkan laporan…</p></PageBody></>;

  const { r, projection, current, previous } = data;
  const name = monthName(month), prevName = monthName(data.previousMonth);
  const sameDay = previous.find((p) => p.day === (current.at(-1)?.day ?? 0)) ?? previous.at(-1);
  const hasPrevious = previous.some((p) => p.total !== 0);
  const change = r.laba - (data.running ? sameDay?.total ?? 0 : previous.at(-1)?.total ?? 0);
  const compareAt = data.running ? Math.min(current.length, previous.length) : previous.length;
  const oldModal = data.ages.filter((g) => g.old).reduce((s, g) => s + g.modal, 0);
  const oldCount = data.ages.filter((g) => g.old).reduce((s, g) => s + g.units, 0);
  const maxModal = Math.max(1, ...data.ages.map((g) => g.modal));
  const cashIn = METHODS.reduce((s, m) => s + r.perMethod[m].masuk, 0);
  const cashOut = METHODS.reduce((s, m) => s + r.perMethod[m].keluar, 0);

  return (
    <>
      <PageHeader title="Laporan" action={picker} />
      <PageBody>
        <div className="grid gap-[18px] lg:grid-cols-12">
          <section className="ui-card min-w-0 p-5 lg:col-span-8 lg:rounded-[40px] lg:p-7">
            <div className="flex flex-wrap items-start justify-between gap-3">
              <div className="min-w-0 flex-1 basis-64">
                <h2 className="text-[26px] font-semibold leading-tight lg:text-[28px]">
                  {projection ? <>Laba {name} menuju {rpShort(projection.total, true)}</> : <>Laba {monthLabel(month)} {r.laba < 0 && "−"}{rp(Math.abs(r.laba))}</>}
                </h2>
                <p className="mt-1.5 text-sm text-slate-500">
                  {projection
                    ? <>Terkumpul {r.laba < 0 && "−"}{rp(Math.abs(r.laba))} sampai hari ini. Akhir bulan kemungkinan {rpShort(projection.low, true)} sampai {rpShort(projection.high, true)}.</>
                    : data.running && data.history < PROJECTION_DAYS
                      ? <>Perkiraan akhir bulan muncul setelah 8 minggu catatan kas. Sekarang sudah {data.history} hari.</>
                      : <>Laba bersih sebelum gaji dan bagi hasil.</>}
                </p>
              </div>
              <div role="group" aria-label="Bentuk tampilan" className="clay-well flex rounded-[20px] p-[5px]">
                {[false, true].map((value) => (
                  <button key={String(value)} type="button" aria-pressed={table === value} onClick={() => setTable(value)} className={cn("min-h-10 rounded-[15px] px-4 text-sm font-semibold", table === value && "clay-puff")}>{value ? "Tabel" : "Grafik"}</button>
                ))}
              </div>
            </div>
            {!hasPrevious && current.every((p) => p.total === 0) ? (
              <div className="flex flex-col items-center py-8 text-center"><Illustration name="maskot-tidur" className="h-32 w-auto" /><p className="mt-3 font-semibold">Belum ada laba untuk digambar</p><p className="mt-1 max-w-sm text-sm text-slate-500">Grafik terisi dari nota yang dibayar, penjualan, dan biaya di buku kas.</p></div>
            ) : table ? <ProfitTable data={data} names={{ current: name, previous: prevName }} days={daysInMonth(month)} /> : (
              <div className="mt-4">
                <Legend items={[{ color: UP, label: name, line: "solid" }, ...(projection ? [{ color: UP, label: "Perkiraan", line: "dotted" as const }] : []), ...(hasPrevious ? [{ color: DOWN, label: prevName, line: "solid" as const }] : [])]} />
                <div className="mt-2"><ProfitChart current={current} previous={hasPrevious ? previous : []} projection={projection} days={Math.max(daysInMonth(month), hasPrevious ? previous.length : 0)} names={{ current: name, previous: prevName }} /></div>
              </div>
            )}
          </section>

          <div className="flex min-w-0 flex-col gap-[18px] lg:col-span-4">
            <section className="clay-dark relative min-h-[158px] overflow-hidden rounded-[28px] p-5 lg:px-6">
              <Illustration name="grafik" className="absolute bottom-3 right-3 h-[124px] w-auto" />
              <h2 className="font-sans text-[15px] font-semibold">Dibanding {data.running ? `${compareAt} ${prevName}` : prevName}</h2>
              {hasPrevious ? <>
                <p className="mt-1.5 max-w-[62%] break-words font-display text-[30px] font-semibold leading-[1.08] tabular-nums">{change === 0 ? "Sama" : <>{change > 0 ? "Naik" : "Turun"}<br />{rp(Math.abs(change))}</>}</p>
                <p className="mt-1.5 max-w-[60%] text-[13px] text-brand-100">Waktu itu {rp((data.running ? sameDay?.total : previous.at(-1)?.total) ?? 0)}</p>
              </> : <p className="mt-2 max-w-[56%] text-sm text-brand-100">Belum ada catatan laba {prevName} untuk dibandingkan.</p>}
            </section>
            <section className="clay-sand flex-1 rounded-[32px] p-5 pb-3 lg:px-6">
              <h2 className="text-xl font-semibold">Saran saat ini</h2>
              {data.tips.length === 0 ? <p className="py-3 text-sm text-slate-600">Tidak ada yang mendesak. Stok, HP lama, dan tagihan aman.</p> : data.tips.map((tip) => (
                <Link key={tip.title} to={tip.to} className="block border-b border-[#d8b68a] py-3 last:border-0"><b className="font-semibold">{tip.title}</b><span className="mt-0.5 block text-[13px] text-slate-600">{tip.hint}</span></Link>
              ))}
            </section>
          </div>

          <ChartCard title="Dari mana laba berasal" className="lg:col-span-7" hint={<Legend items={[{ color: UP, label: "Menambah laba" }, { color: DOWN, label: "Mengurangi laba" }]} />}>
            <Waterfall r={r} />
          </ChartCard>

          <ChartCard title="Uang masuk dan keluar" className="lg:col-span-5" hint={<div className="flex flex-wrap justify-between gap-x-4 gap-y-1"><Legend items={[{ color: UP, label: `Masuk ${rpShort(cashIn)}` }, { color: DOWN, label: `Keluar ${rpShort(cashOut)}` }]} /><span>juta rupiah</span></div>}>
            <Columns height={200} format={inMillions} items={data.weeks.map((w) => ({ label: `${w.from}–${w.to} ${name.slice(0, 3)}`, bars: [{ value: w.masuk, color: UP, name: "Masuk" }, { value: w.keluar, color: DOWN, name: "Keluar" }] }))} />
          </ChartCard>

          <ChartCard title={data.busiest ? `${data.busiest} paling ramai` : "Hari ramai"} className="lg:col-span-4" hint="Rata-rata nota servis baru per hari, 8 minggu terakhir">
            {data.peak > 0
              ? <Columns width={20} format={(n) => n.toLocaleString("id-ID", { maximumFractionDigits: 1 })} items={data.arrivals.map((n, i) => ({ label: DAYS[i], bars: [{ value: n, color: n === data.peak ? UP : SOFT }] }))} />
              : <p className="py-8 text-center text-sm text-slate-500">Grafik terisi mulai besok setelah ada nota servis baru.</p>}
          </ChartCard>

          <ChartCard title="Laba 6 bulan" className="lg:col-span-4" hint={projection ? "Juta rupiah. Bagian putus-putus adalah perkiraan." : "Juta rupiah, laba bersih tiap bulan"}>
            <Columns width={24} format={inMillions} items={data.months.map((m) => ({ label: monthName(m.month).slice(0, 3), forecast: m.month === month && projection ? projection.total : undefined, bars: [{ value: m.laba, color: m.month === month ? UP : SOFT }] }))} />
          </ChartCard>

          <ChartCard title="Cara pelanggan membayar" className="lg:col-span-4" hint={`Uang masuk ${rp(cashIn)}`}>
            <div className="flex flex-1 flex-col justify-between gap-5">
              <ul className="space-y-3.5 text-sm">
                {METHODS.map((m) => (
                  <li key={m} className="grid grid-cols-[4.2rem_minmax(0,1fr)_auto] items-center gap-3">
                    <span>{METHOD_LABEL[m]}</span>
                    <Track to={cashIn ? r.perMethod[m].masuk / cashIn : 0} color={UP} />
                    <span className="text-right tabular-nums">{rp(r.perMethod[m].masuk)}<span className="block text-[12px] text-slate-500">keluar {rp(r.perMethod[m].keluar)}</span></span>
                  </li>
                ))}
              </ul>
              <div className="clay-well rounded-[18px] px-4 py-3 text-sm">
                <p className="font-semibold">{r.garansiCount} klaim garansi, {data.servisCount} servis baru</p>
                <p className="mt-0.5 text-[13px] text-slate-500">{r.piutangTotal > 0 ? `${rp(r.piutangTotal)} belum dibayar dari ${data.debtCount} nota` : "Tidak ada tagihan yang belum dibayar"}</p>
              </div>
            </div>
          </ChartCard>

          <section className="ui-card grid min-w-0 gap-x-12 gap-y-6 p-5 lg:col-span-12 lg:grid-cols-2 lg:rounded-[36px] lg:p-7">
            <div className="min-w-0">
              <h2 className="text-xl font-semibold leading-tight">{oldCount > 0 ? `${rpShort(oldModal, true)} modal tertahan di HP lama` : "Umur stok HP"}</h2>
              <p className="mt-1.5 text-[13px] text-slate-500">Modal {rp(data.inStock.reduce((s, u) => s + u.hargaBeli, 0))} dalam {data.inStock.length} HP, menurut lama tersimpan</p>
              <ul className="mt-4 space-y-3.5 text-sm">
                {data.ages.map((g) => (
                  <li key={g.label} className="grid grid-cols-[5.4rem_minmax(0,1fr)_7.6rem] items-center gap-3">
                    <span>{g.label}</span><Track to={g.modal / maxModal} color={g.old ? UP : DOWN} /><span className="text-right text-[13px] tabular-nums">{g.units} HP, {rpShort(g.modal)}</span>
                  </li>
                ))}
              </ul>
            </div>
            <div className="min-w-0">
              {data.inStock.length === 0 ? <p className="py-6 text-sm text-slate-500">Tidak ada HP di stok.</p> : (
                <table className="w-full table-fixed text-left text-sm">
                  <thead><tr className="text-[13px] text-slate-500"><th scope="col" className="w-[44%] pb-2 font-medium">HP paling lama</th><th scope="col" className="w-[24%] pb-2 font-medium">Tersimpan</th><th scope="col" className="w-[32%] pb-2 text-right font-medium">Modal</th></tr></thead>
                  <tbody className="divide-y divide-slate-200">
                    {data.inStock.slice(0, 4).map((u) => {
                      const age = daysSince(u.boughtAt);
                      return (
                        <tr key={u.id}>
                          <th scope="row" className="py-2.5 pr-2 font-semibold"><Link to={`/app/stok/unit/${u.id}`} className="block truncate hover:underline">{u.brand} {u.model}</Link><span className="block truncate text-[12px] font-normal text-slate-500">Dibeli {fmtDate(u.boughtAt)}</span></th>
                          <td className={cn("py-2.5", age > OLD_STOCK_DAYS && "font-semibold text-accent-700")}>{age} hari</td>
                          <td className="py-2.5 text-right tabular-nums">{rp(u.hargaBeli)}</td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              )}
              {data.inStock.length > 4 && <Link to="/app/stok" className="mt-2 inline-flex min-h-11 items-center text-sm font-semibold underline underline-offset-4">Lihat semua HP di stok</Link>}
            </div>
          </section>
        </div>
      </PageBody>
    </>
  );
}

function Waterfall({ r }: { r: ReturnType<typeof computeMonthlyReport>; }) {
  let at = 0;
  const steps = ([
    ["Pendapatan servis", r.servisIn],
    ["Modal sparepart", -r.partModal],
    [`Untung jual HP (${r.unitSoldCount})`, r.unitMargin],
    ["Untung aksesoris", r.aksesorisMargin],
    ["Biaya operasional", -r.operasional],
  ] as const).map(([label, n]) => { const from = at; at += n; return { label, n, from, to: at }; });
  const lo = Math.min(0, ...steps.map((s) => s.to));
  const hi = Math.max(1, ...steps.map((s) => s.to));
  const pos = (n: number) => (n - lo) / (hi - lo);
  return (
    <div className="text-sm">
      <ul className="space-y-3">
        {steps.map((s) => (
          <li key={s.label} className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-4 gap-y-1 sm:grid-cols-[10.5rem_minmax(0,1fr)_7.6rem]">
            <span>{s.label}</span>
            <Track className="col-span-2 row-start-2 sm:col-span-1 sm:row-start-auto" from={pos(Math.min(s.from, s.to))} to={pos(Math.max(s.from, s.to))} color={s.n < 0 ? DOWN : UP} />
            <span className="text-right tabular-nums">{s.n < 0 ? "−" : ""}{rp(Math.abs(s.n))}</span>
          </li>
        ))}
        <li className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-4 gap-y-1 font-bold sm:grid-cols-[10.5rem_minmax(0,1fr)_7.6rem]">
          <span>Laba bersih</span>
          <Track className="col-span-2 row-start-2 sm:col-span-1 sm:row-start-auto" from={pos(Math.min(0, r.laba))} to={pos(Math.max(0, r.laba))} color={TOTAL} />
          <span className="text-right tabular-nums">{r.laba < 0 ? "−" : ""}{rp(Math.abs(r.laba))}</span>
        </li>
      </ul>
      {(r.returCount > 0 || r.prive > 0 || r.lainnyaIn > 0 || r.lainnyaOut > 0) && (
        <div className="mt-4 border-t border-slate-200 pt-2">
          {r.returCount > 0 && <Row label={`Retur ${r.returCount} HP, sudah mengurangi untung jual HP`}>{rp(r.returTotal)}</Row>}
          {r.prive > 0 && <Row label="Prive, di luar laba">{rp(r.prive)}</Row>}
          {r.lainnyaIn > 0 && <Row label="Kas masuk “Lainnya”, di luar laba">{rp(r.lainnyaIn)}</Row>}
          {r.lainnyaOut > 0 && <Row label="Kas keluar “Lainnya”, di luar laba">{rp(r.lainnyaOut)}</Row>}
          {r.lainnyaOut > 0 && <p className="mt-2 rounded-2xl bg-accent-100 p-3 text-[13px] leading-relaxed text-accent-900">Periksa kas keluar “Lainnya” sebelum bagi hasil. Jika ada yang sebenarnya biaya toko, laba di atas terlalu tinggi.</p>}
        </div>
      )}
      <p className="mt-3 text-[13px] text-slate-500">Laba bersih dihitung sebelum gaji dan bagi hasil.</p>
    </div>
  );
}

function ProfitTable({ data, names, days }: { data: { current: { day: number; total: number; }[]; previous: { day: number; total: number; }[]; projection: ReturnType<typeof projectMonth>; }; names: { current: string; previous: string; }; days: number; }) {
  const { current, previous, projection } = data;
  const last = current.at(-1)?.day ?? 0;
  const rows = [...new Set([7, 14, 21, 28, last])].filter((d) => d > 0 && d <= last).sort((a, b) => a - b);
  const total = (points: { day: number; total: number; }[], day: number) => { const p = points.find((x) => x.day === day); return p ? rp(p.total) : "Tidak ada"; };
  return (
    <table className="mt-5 w-full table-fixed text-left text-sm">
      <thead><tr className="text-[13px] text-slate-500"><th scope="col" className="w-[36%] pb-2 font-medium">Sampai tanggal</th><th scope="col" className="pb-2 text-right font-medium">{names.current}</th><th scope="col" className="pb-2 text-right font-medium">{names.previous}</th></tr></thead>
      <tbody className="divide-y divide-slate-200 tabular-nums">
        {rows.map((d) => <tr key={d}><th scope="row" className="py-2.5 font-medium">{d}</th><td className="py-2.5 text-right">{total(current, d)}</td><td className="py-2.5 text-right">{total(previous, d)}</td></tr>)}
        {projection && <tr><th scope="row" className="py-2.5 font-medium">{days} (perkiraan)</th><td className="py-2.5 text-right">{rpShort(projection.low)} sampai {rpShort(projection.high)}</td><td className="py-2.5 text-right">{previous.length ? rp(previous.at(-1)!.total) : "Tidak ada"}</td></tr>}
      </tbody>
    </table>
  );
}
