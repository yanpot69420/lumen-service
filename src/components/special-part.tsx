import { MethodPicker } from "@/components/method-picker";
import { Field, Input, QtyInput, RpInput } from "@/components/ui/field";
import type { SpecialPartInput } from "@/db/tickets";
import type { Part } from "@/db/types";
import { rp } from "@/lib/format";

export type SpecialPartForm = Omit<SpecialPartInput, "qty"> & { qty: number | null; };
export const EMPTY_SPECIAL: SpecialPartForm = { nama: "", qty: 1, beli: 0, harga: 0, method: "tunai" };

/** Draft lama atau rusak tidak boleh membawa isian yang salah bentuk. */
export function readSpecialForms(value: unknown): SpecialPartForm[] {
  if (!Array.isArray(value)) return [];
  const count = (n: unknown) => typeof n === "number" && Number.isSafeInteger(n) && n >= 0 ? n : 0;
  return value.filter((x) => x && typeof x === "object").map((x) => ({
    nama: typeof x.nama === "string" ? x.nama : "", qty: count(x.qty) || null, beli: count(x.beli), harga: count(x.harga),
    method: ["qris", "transfer"].includes(x.method) ? x.method : "tunai",
  }));
}
/** Isian siap simpan, atau undefined bila belum lengkap. */
export function completeSpecial(form: SpecialPartForm): SpecialPartInput | undefined {
  return form.nama.trim() && form.qty && form.beli > 0 ? { ...form, nama: form.nama.trim(), qty: form.qty } : undefined;
}
const plain = (text: string) => text.trim().replace(/\s+/g, " ").toLowerCase();

export function SpecialPartFields({ value, onChange, free, parts, onUseStock, disabled }: {
  value: SpecialPartForm; onChange: (next: SpecialPartForm) => void;
  /** Klaim yang masih bergaransi: pelanggan tidak ditagih. */
  free?: boolean;
  parts?: Part[]; onUseStock?: (part: Part) => void; disabled?: boolean;
}) {
  const set = (patch: Partial<SpecialPartForm>) => onChange({ ...value, ...patch });
  const stocked = plain(value.nama) ? parts?.find((part) => part.stok > 0 && plain(part.nama) === plain(value.nama)) : undefined;
  const qty = value.qty ?? 0;
  return (
    <fieldset disabled={disabled} className="min-w-0 space-y-4">
      <div className="grid grid-cols-[minmax(0,1fr)_5.5rem] gap-3">
        <Field label="Nama sparepart" required><Input value={value.nama} maxLength={120} placeholder="Contoh: LCD Samsung A14" onChange={(e) => set({ nama: e.target.value })} /></Field>
        <Field label="Jumlah" required><QtyInput value={value.qty} onChange={(n) => set({ qty: n })} /></Field>
      </div>
      {stocked && <div className="flex flex-wrap items-center justify-between gap-2 rounded-2xl bg-accent-100 px-4 py-3 text-sm text-accent-900"><span>{stocked.nama} masih ada {stocked.stok} pcs di stok.{!onUseStock && " Untuk memakainya, simpan nota dulu lalu tambahkan dari detail nota."}</span>{onUseStock && <button type="button" className="min-h-9 font-semibold underline underline-offset-4" onClick={() => onUseStock(stocked)}>Pakai dari stok</button>}</div>}
      <div className="grid gap-3 min-[420px]:grid-cols-2">
        <Field label="Harga beli per pcs" required><RpInput value={value.beli} placeholder="0" onChange={(n) => set({ beli: n })} /></Field>
        {free
          ? <div className="self-end rounded-2xl bg-slate-50 px-4 py-3 text-sm">Gratis untuk pelanggan (garansi)</div>
          : <Field label="Harga ke pelanggan per pcs"><RpInput value={value.harga} placeholder="0" onChange={(n) => set({ harga: n })} /></Field>}
      </div>
      <div><p className="mb-1.5 text-sm font-medium">Dibayar dengan</p><MethodPicker value={value.method} onChange={(method) => set({ method })} /></div>
      {qty > 0 && value.beli > 0 && (
        <p className="rounded-2xl bg-slate-50 px-4 py-3 text-sm leading-relaxed">
          Kas keluar <b>{rp(value.beli * qty)}</b>{!free && <>, biaya nota +<b>{rp(value.harga * qty)}</b></>}.
          {!free && value.harga < value.beli && <span className="block font-medium text-accent-700">{value.harga === 0 ? "Pelanggan tidak ditagih untuk barang ini." : "Harga ke pelanggan lebih rendah dari harga beli."}</span>}
        </p>
      )}
    </fieldset>
  );
}
