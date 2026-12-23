import { useEffect, useRef, useState, type KeyboardEvent, type PointerEvent, type ReactNode } from "react";
import type { ProfitPoint, Projection } from "@/db/insights";
import { cn } from "@/lib/cn";
import { rp } from "@/lib/format";

/** Rp12,4 jt / Rp850 rb: untuk label grafik, bukan untuk angka yang harus tepat. */
export function rpShort(n: number, long = false): string {
  const abs = Math.abs(n);
  const f = (v: number, digits: number) => v.toLocaleString("id-ID", { maximumFractionDigits: digits });
  const text = abs >= 999_500_000 ? `${f(abs / 1e9, 1)} ${long ? "miliar" : "M"}` : abs >= 999_500 ? `${f(abs / 1e6, 1)} ${long ? "juta" : "jt"}` : abs >= 1000 ? `${f(abs / 1000, 0)} ${long ? "ribu" : "rb"}` : f(abs, 0);
  return `${n < 0 ? "−" : ""}Rp${text}`;
}
const bare = (n: number) => rpShort(n).replace("Rp", "");
/** Angka jutaan tanpa satuan; satuannya ditulis sekali di keterangan grafik. */
export const inMillions = (n: number) => (n / 1e6).toLocaleString("id-ID", { maximumFractionDigits: 1 }).replace("-", "−");

export function Legend({ items }: { items: { color: string; label: string; line?: "solid" | "dotted"; }[]; }) {
  return (
    <ul className="flex flex-wrap gap-x-5 gap-y-1.5 text-[13px]">
      {items.map(({ color, label, line }) => (
        <li key={label} className="flex items-center gap-2">
          <span aria-hidden className={line ? "w-5" : "size-3 rounded-[4px]"} style={line ? { borderTop: `3px ${line} ${color}` } : { background: color }} />
          {label}
        </li>
      ))}
    </ul>
  );
}

/** Batang di dalam cekungan. `from`–`to` dalam skala 0–1. */
export function Track({ from = 0, to, color, className }: { from?: number; to: number; color: string; className?: string; }) {
  const start = Math.max(0, Math.min(1, from));
  const width = Math.max(0, Math.min(1, to) - start);
  return (
    <div aria-hidden className={cn("clay-well h-[18px] rounded-[9px] p-[3px]", className)}>
      <div className="relative h-full">
        {width > 0 && <div className="absolute inset-y-0 rounded-[5px]" style={{ left: `${start * 100}%`, width: `${width * 100}%`, minWidth: 4, background: color }} />}
      </div>
    </div>
  );
}

export interface Bar { value: number; color: string; label?: string; name?: string; }
/** Kolom tegak. Nilai negatif turun dari garis nol. */
export function Columns({ items, height = 170, width = 22, format = bare }: {
  items: { label: string; bars: Bar[]; forecast?: number; }[]; height?: number; width?: number; format?: (n: number) => string;
}) {
  const values = items.flatMap((i) => [...i.bars.map((b) => b.value), i.forecast ?? 0]);
  const max = Math.max(0, ...values);
  const min = Math.min(0, ...values);
  const unit = (height - 24 - (min < 0 ? 22 : 0)) / (max - min || 1);
  const below = -min * unit + (min < 0 ? 22 : 0);
  return (
    <ul className="flex">
      {items.map((item) => (
        <li key={item.label} className="min-w-0 flex-1 text-center">
          <div className="relative flex justify-center gap-1" style={{ height }}>
            <span aria-hidden className="absolute inset-x-0 h-px" style={{ bottom: below, background: "var(--chart-axis)" }} />
            {item.bars.map((bar, i) => {
              const h = Math.abs(bar.value) * unit;
              const top = bar.value >= 0;
              const extra = item.forecast !== undefined && item.forecast > bar.value && top ? (item.forecast - bar.value) * unit : 0;
              const text = bar.label ?? format(extra ? item.forecast! : bar.value);
              return (
                <div key={bar.name ?? i} className="relative" style={{ width }} title={`${item.label}${bar.name ? `, ${bar.name}` : ""}: ${format(bar.value)}${extra ? ` (perkiraan ${format(item.forecast!)})` : ""}`}>
                  <span className="absolute left-1/2 -translate-x-1/2 whitespace-nowrap text-[12px] leading-5 tabular-nums" style={top ? { bottom: below + h + extra + 1 } : { bottom: below - h - 21 }}>
                    <span className="sr-only">{bar.name} </span>{text}
                  </span>
                  {extra > 0 && <span aria-hidden className="absolute inset-x-0 rounded-t-md border-2 border-b-0 border-dashed" style={{ bottom: below + h + 2, height: Math.max(extra - 2, 3), borderColor: bar.color }} />}
                  <span aria-hidden className={cn("absolute inset-x-0", top ? !extra && "rounded-t-md" : "rounded-b-md")} style={{ height: h, background: bar.color, ...(top ? { bottom: below } : { bottom: below - h }) }} />
                </div>
              );
            })}
          </div>
          <span className="mt-1.5 block px-0.5 text-[12px] leading-tight text-slate-500">{item.label}</span>
        </li>
      ))}
    </ul>
  );
}

function niceStep(range: number): number {
  const raw = range / 4 || 1;
  const power = 10 ** Math.floor(Math.log10(raw));
  return [1, 2, 2.5, 5, 10].map((n) => n * power).find((n) => n >= raw)!;
}

/** Laba terkumpul per tanggal, dibanding bulan lalu, dengan perkiraan akhir bulan. */
export function ProfitChart({ current, previous, projection, days, names, height = 290 }: {
  current: ProfitPoint[]; previous: ProfitPoint[]; projection: Projection | null; days: number; names: { current: string; previous: string; }; height?: number;
}) {
  const box = useRef<HTMLDivElement>(null);
  const [width, setWidth] = useState(0);
  const [picked, setPicked] = useState<number | null>(null);
  useEffect(() => {
    const el = box.current;
    if (!el) return;
    const observer = new ResizeObserver(([entry]) => setWidth(Math.round(entry.contentRect.width)));
    observer.observe(el);
    return () => observer.disconnect();
  }, []);

  const all = [0, ...current.map((p) => p.total), ...previous.map((p) => p.total), ...(projection?.points.flatMap((p) => [p.low, p.high]) ?? [])];
  const step = niceStep(Math.max(...all) - Math.min(...all));
  const lo = Math.floor(Math.min(...all) / step) * step;
  const hi = Math.max(Math.ceil(Math.max(...all) / step) * step, lo + step);
  const left = 46, right = 12, top = 12, bottom = 30;
  const x = (day: number) => left + ((day - 1) / (days - 1)) * (width - left - right);
  const y = (n: number) => top + ((hi - n) / (hi - lo)) * (height - top - bottom);
  const line = (points: { day: number; total: number; }[]) => points.map((p, i) => `${i ? "L" : "M"}${x(p.day).toFixed(1)} ${y(p.total).toFixed(1)}`).join(" ");
  const ticks = Array.from({ length: Math.round((hi - lo) / step) + 1 }, (_, i) => lo + i * step);
  const last = current.at(-1);
  const end = projection?.points.at(-1);
  const marks = [1, 8, 15, 22, days].filter((d) => !projection || d === 1 || d === days || Math.abs(d - (last?.day ?? 0)) > 3);

  const choose = (event: PointerEvent<SVGSVGElement>) => {
    const rect = event.currentTarget.getBoundingClientRect();
    const day = Math.round(((event.clientX - rect.left - left) / (width - left - right)) * (days - 1)) + 1;
    setPicked(Math.max(1, Math.min(days, day)));
  };
  const move = (event: KeyboardEvent) => {
    const from = picked ?? last?.day ?? 1;
    const next = { ArrowLeft: from - 1, ArrowRight: from + 1, Home: 1, End: days }[event.key];
    if (event.key === "Escape") setPicked(null);
    if (next === undefined) return;
    event.preventDefault();
    setPicked(Math.max(1, Math.min(days, next)));
  };
  const actual = picked === null ? undefined : current.find((p) => p.day === picked);
  const guess = picked === null || actual ? undefined : projection?.points.find((p) => p.day === picked);
  const before = picked === null ? undefined : previous.find((p) => p.day === picked);
  const dot = actual?.total ?? guess?.total;

  return (
    <div ref={box} className="relative" style={{ minHeight: height }}>
      {width > 0 && (
        <svg width={width} height={height} tabIndex={0} role="img" aria-label={`Laba terkumpul ${names.current} dibanding ${names.previous}. Gunakan panah kiri dan kanan untuk membaca tiap tanggal.`} className="block touch-pan-y rounded-2xl outline-offset-4 focus-visible:outline-2 focus-visible:outline-accent-600" onPointerMove={choose} onPointerDown={choose} onPointerLeave={(e) => { if (e.pointerType === "mouse") setPicked(null); }} onKeyDown={move} onBlur={() => setPicked(null)}>
          {ticks.map((n) => (
            <g key={n}>
              <line x1={left} x2={width - right} y1={y(n)} y2={y(n)} stroke={Math.abs(n) < step / 100 ? "var(--chart-axis)" : "var(--chart-grid)"} />
              <text x={left - 8} y={y(n) + 4} textAnchor="end" fontSize={12} fill="var(--color-slate-500)">{bare(n)}</text>
            </g>
          ))}
          {marks.map((d) => <text key={d} x={x(d)} y={height - 8} textAnchor={d === 1 ? "start" : d === days ? "end" : "middle"} fontSize={12} fill="var(--color-slate-500)">{d}</text>)}
          {projection && last && last.day > 3 && last.day < days - 2 && <text x={x(last.day)} y={height - 8} textAnchor="middle" fontSize={12} fontWeight={600} fill="var(--color-slate-900)">Hari ini, {last.day}</text>}
          {previous.length > 0 && <path d={line(previous)} fill="none" stroke="var(--chart-down)" strokeWidth={2} strokeLinejoin="round" strokeLinecap="round" />}
          {projection && <path d={`${line(projection.points.map((p) => ({ day: p.day, total: p.high })))} ${line([...projection.points].reverse().map((p) => ({ day: p.day, total: p.low }))).replace("M", "L")} Z`} fill="var(--chart-up)" fillOpacity={0.24} />}
          {current.length > 1 && <path d={`${line(current)} L${x(last!.day)} ${y(0)} L${x(1)} ${y(0)} Z`} fill="var(--chart-up)" fillOpacity={0.16} />}
          {projection && <path d={line(projection.points)} fill="none" stroke="var(--chart-up)" strokeWidth={3} strokeDasharray="1 8" strokeLinecap="round" />}
          <path d={line(current)} fill="none" stroke="var(--chart-up)" strokeWidth={4} strokeLinejoin="round" strokeLinecap="round" />
          {last && <circle cx={x(last.day)} cy={y(last.total)} r={6} fill="var(--chart-up)" stroke="var(--color-white)" strokeWidth={3} />}
          {end && <circle cx={x(end.day)} cy={y(end.total)} r={5} fill="var(--color-white)" stroke="var(--chart-up)" strokeWidth={3} />}
          {picked !== null && <line x1={x(picked)} x2={x(picked)} y1={top} y2={height - bottom} stroke="var(--color-slate-900)" />}
          {picked !== null && dot !== undefined && <circle cx={x(picked)} cy={y(dot)} r={6} fill="var(--color-slate-900)" stroke="var(--color-white)" strokeWidth={3} />}
        </svg>
      )}
      {picked !== null && (
        <div role="status" className="clay-puff pointer-events-none absolute top-1 whitespace-nowrap rounded-2xl px-4 py-3 text-[13px] leading-relaxed" style={x(picked) > width / 2 ? { right: width - x(picked) + 12 } : { left: x(picked) + 12 }}>
          <p className="font-semibold">Tanggal {picked}{guess ? " (perkiraan)" : ""}</p>
          {actual && <p>{names.current} {rp(actual.total)}</p>}
          {guess && <p>{rpShort(guess.low)} sampai {rpShort(guess.high)}</p>}
          <p className="text-slate-500">{names.previous} {before ? rp(before.total) : "tidak ada tanggal ini"}</p>
        </div>
      )}
    </div>
  );
}

export function ChartCard({ title, hint, children, className }: { title: string; hint?: ReactNode; children: ReactNode; className?: string; }) {
  return (
    <section className={cn("ui-card flex min-w-0 flex-col p-5 lg:p-6", className)}>
      <h2 className="text-xl font-semibold leading-tight">{title}</h2>
      {hint && <div className="mt-1.5 text-[13px] text-slate-500">{hint}</div>}
      <div className="mt-4 flex flex-1 flex-col justify-end">{children}</div>
    </section>
  );
}
