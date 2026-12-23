import { BrandMark } from "@/components/brand";
import { Illustration } from "@/components/illustration";
import { FirstPhoto } from "@/components/photos";
import { publicProfile, usePublicCatalog, type PublicProduct } from "@/db/public";
import { getSetting } from "@/db/settings";
import { isCloud } from "@/db/supabase";
import { rp } from "@/lib/format";
import { waLink } from "@/lib/wa";
import { BRAND_NAME, storeDisplayName } from "@/lib/brand";
import {
  ArrowDown,
  ArrowRight,
  ArrowUpRight,
  Check,
  ChevronDown,
  ClipboardCheck,
  Clock,
  MapPin,
  MessageCircle,
  Search,
  ShieldCheck,
  Smartphone,
  Wrench,
} from "lucide-react";
import { useEffect, useState } from "react";
import { Link, useNavigate } from "react-router-dom";

export function useStoreProfile() {
  const [s, setS] = useState({
    name: BRAND_NAME,
    tagline: "",
    address: "",
    phone: "",
    hours: "",
    error: "",
  });
  useEffect(() => {
    let cancelled = false;
    void (async () => {
      const p = isCloud ? await publicProfile() : Object.fromEntries(
        await Promise.all(["storeName", "storeTagline", "storeAddress", "storePhone", "storeHours"].map(async (key) => [key, await getSetting(key)])),
      );
      if (!cancelled) setS({
        name: storeDisplayName(p.storeName),
        tagline: p.storeTagline || "",
        address: p.storeAddress || "",
        phone: p.storePhone || "",
        hours: p.storeHours || "",
        error: "",
      });
    })().catch((error) => {
      if (!cancelled) setS((current) => ({ ...current, error: error instanceof Error ? error.message : "Profil toko belum dapat dimuat." }));
    });
    return () => { cancelled = true; };
  }, []);
  return s;
}

export function PublicNav({ active }: { active: "home" | "katalog" | "cek"; }) {
  const links = [
    { key: "home", to: "/", label: "Beranda" },
    { key: "katalog", to: "/katalog", label: "Katalog HP" },
    { key: "cek", to: "/cek", label: "Cek servis" },
  ] as const;
  return (
    <header className="sticky top-0 z-30 bg-slate-50/90 px-4 pt-3 backdrop-blur-md sm:px-8">
      <div className="clay mx-auto flex max-w-[1136px] flex-wrap items-center justify-between gap-x-6 rounded-[28px] px-4 sm:px-5">
        <Link to="/" aria-label={`${BRAND_NAME} — beranda`} className="flex min-h-[72px] items-center gap-2.5">
          <BrandMark className="size-9 rounded-xl text-lg" />
          <span className="font-display text-lg font-semibold text-brand-950">{BRAND_NAME}</span>
        </Link>
        <Link to="/app/login" className="inline-flex min-h-11 items-center gap-1.5 text-xs font-medium text-slate-500 hover:text-brand-950 md:order-3">Area staf <ArrowUpRight className="size-3.5" /></Link>
        <nav aria-label="Navigasi publik" className="order-3 -mx-1 mb-3 grid w-[calc(100%+0.5rem)] grid-cols-3 gap-1 rounded-2xl p-1 text-xs md:order-2 md:mb-0 md:flex md:w-auto md:border-0 md:bg-transparent md:p-0 md:text-[13px]">
          {links.map(({ key, to, label }) => (
            <Link key={key} to={to} aria-current={active === key ? "page" : undefined} className={`inline-flex min-h-11 items-center justify-center gap-2 rounded-xl px-3 font-medium transition-colors md:px-4 ${active === key ? "clay-well font-semibold" : "text-slate-600 hover:bg-brand-100 hover:text-brand-950"}`}>
              {key === "cek" && <Search className="size-3.5" />}{label}
            </Link>
          ))}
        </nav>
      </div>
    </header>
  );
}

export function PublicFooter() {
  return (
    <footer className="bg-brand-950 text-white">
      <div className="mx-auto max-w-[1200px] px-5 pb-6 pt-10 sm:px-8 sm:pt-12">
        <div className="flex flex-col justify-between gap-7 border-b border-white/10 pb-8 sm:flex-row sm:items-start">
          <div>
            <Link to="/" className="inline-flex items-center gap-2.5"><BrandMark className="size-9 rounded-xl" /><span className="text-base font-semibold tracking-tight">{BRAND_NAME}</span></Link>
            <p className="mt-4 max-w-xs text-sm leading-relaxed text-white/80">Teman untuk urusan servis dan pilihan HP Anda.</p>
          </div>
          <nav aria-label="Tautan footer" className="flex flex-wrap gap-x-6 gap-y-1 text-xs text-white/75">
            <Link className="inline-flex min-h-11 items-center hover:text-accent-400" to="/katalog">Katalog HP</Link>
            <Link className="inline-flex min-h-11 items-center hover:text-accent-400" to="/cek">Cek servis</Link>
            <Link className="inline-flex min-h-11 items-center gap-1 hover:text-accent-400" to="/app/login">Area staf <ArrowUpRight className="size-3.5" /></Link>
          </nav>
        </div>
        <div className="flex flex-col justify-between gap-2 pt-6 text-xs text-white/80 sm:flex-row">
          <p>© {new Date().getFullYear()} {BRAND_NAME}.</p>
          <p>Servis HP dan jual beli HP second</p>
        </div>
      </div>
    </footer>
  );
}

const services = [
  { icon: Wrench, title: "Bantu HP kembali prima.", label: "Servis HP", desc: "Layar, baterai, kendala sistem, hingga perangkat mati. Ceritakan keluhannya, kami bantu periksa.", link: "Konsultasikan keluhan" },
  { icon: Smartphone, title: "HP berikutnya, pilihan Anda.", label: "Jual beli HP second", desc: "Temukan pilihan unit, lihat kondisi dan harganya. Ingin menjual HP? Tanyakan juga kepada kami.", link: "Jelajahi katalog HP" },
  { icon: ClipboardCheck, title: "Progres yang mudah diikuti.", label: "Pantau servis", desc: "Simpan nomor nota Anda. Cek perkembangan servis dengan nomor nota dan empat digit terakhir WhatsApp.", link: "Cek status servis" },
];

export function LandingPage() {
  const store = useStoreProfile();
  const navigate = useNavigate();
  const [nota, setNota] = useState("");
  const [suffix, setSuffix] = useState("");
  const { units, error: catalogError } = usePublicCatalog();
  const featured = units?.slice(0, 4);
  const chatHref = store.phone ? waLink(store.phone, `Halo ${store.name}, saya ingin bertanya tentang servis HP.`) : undefined;

  return (
    <div className="public-site min-h-dvh bg-slate-50 text-brand-950">
      <PublicNav active="home" />
      <main>
        {store.error && <div role="alert" className="mx-5 mt-5 max-w-[1136px] rounded-2xl border border-accent-200 bg-accent-50 px-5 py-3 text-sm text-accent-900 sm:mx-8 xl:mx-auto">Informasi konter belum dapat dimuat. Silakan coba kembali beberapa saat lagi.</div>}

        <section aria-labelledby="hero-title" className="relative isolate overflow-hidden">
          <div className="relative mx-auto max-w-[1200px] px-4 pb-6 pt-4 sm:px-8 lg:pb-10 lg:pt-6">
            <div className="grid gap-[18px] lg:grid-cols-12">
              <div className="clay grid items-center gap-6 rounded-[36px] p-6 sm:p-9 lg:col-span-8 lg:grid-cols-[1.2fr_1fr] lg:gap-2 lg:rounded-[48px]">
                <div>
                  <h1 id="hero-title" className="text-balance text-[clamp(2.3rem,3.7vw,3rem)] font-semibold leading-[1.05]">Titip HP di konter, pantau servisnya dari rumah</h1>
                  <p className="mt-4 max-w-[40ch] text-base leading-7 text-slate-600 sm:text-lg sm:leading-8">{(store.tagline || "Servis HP dan jual beli HP second").replace(/[.\s]*$/, ".")} Ceritakan keluhannya, kami bantu periksa.</p>
                  <div className="mt-6 flex flex-col gap-3 min-[400px]:flex-row min-[400px]:flex-wrap">
                    {chatHref ? <a href={chatHref} target="_blank" rel="noreferrer" className="clay-key inline-flex min-h-[54px] items-center justify-center gap-2 rounded-[22px] px-6 font-bold hover:bg-accent-400"><MessageCircle className="size-[18px]" /> Chat WhatsApp</a> : <a href="#kontak" className="clay-key inline-flex min-h-[54px] items-center justify-center gap-2 rounded-[22px] px-6 font-bold hover:bg-accent-400"><MapPin className="size-[18px]" /> Alamat dan jam buka</a>}
                    <Link to="/katalog" className="clay-puff inline-flex min-h-[54px] items-center justify-center gap-2 rounded-[22px] px-6 font-semibold">Lihat HP second</Link>
                  </div>
                </div>
                <Illustration name="teknisi" alt="Teknisi memperbaiki HP di meja servis" className="mx-auto h-auto w-full max-w-[440px]" />
              </div>
              <form className="clay-mauve flex flex-col rounded-[36px] p-6 sm:p-7 lg:col-span-4" onSubmit={(event) => { event.preventDefault(); navigate("/cek", { state: { nota: nota.trim().toUpperCase(), suffix } }); }}>
                <h2 className="text-[26px] font-semibold leading-tight">Cek servis Anda</h2>
                <p className="mt-2 text-slate-600">Siapkan nota dan nomor WhatsApp yang dicatat saat titip HP.</p>
                <label className="mt-5 block text-sm font-semibold">Nomor nota servis<input required value={nota} onChange={(event) => setNota(event.target.value)} autoComplete="off" autoCapitalize="characters" placeholder="Tertulis di bagian atas nota" className="ui-input mt-2 h-[54px] w-full rounded-[18px] px-4 text-base font-normal outline-none placeholder:text-slate-500" /></label>
                <label className="mt-4 block text-sm font-semibold">4 digit terakhir nomor WhatsApp<input required value={suffix} onChange={(event) => setSuffix(event.target.value.replace(/\D/g, "").slice(0, 4))} inputMode="numeric" pattern="[0-9]{4}" title="Isi 4 angka" autoComplete="off" placeholder="Contoh 4821" className="ui-input mt-2 h-[54px] w-full rounded-[18px] px-4 text-base font-normal outline-none placeholder:text-slate-500" /></label>
                <button type="submit" className="clay-key mt-6 min-h-[54px] rounded-[22px] px-6 font-bold hover:bg-accent-400 lg:mt-auto">Cek servis</button>
              </form>
            </div>
          </div>
        </section>

        <section id="layanan" aria-labelledby="services-title" className="py-8 sm:py-10 lg:py-12">
          <div className="mx-auto max-w-[1200px] px-5 sm:px-8">
            <div className="flex flex-col justify-between gap-4 sm:flex-row sm:items-end">
              <div><h2 id="services-title" className="max-w-lg text-3xl font-semibold leading-tight sm:text-[36px]">Yang bisa kami bantu</h2></div>
              <p className="max-w-xs text-sm leading-7 text-slate-500">Pilih kebutuhan Anda, lalu lanjutkan dengan langkah yang mudah.</p>
            </div>
            <div className="mt-8 grid gap-4 md:grid-cols-3 lg:mt-10 lg:gap-5">
              {services.map(({ icon: Icon, label, title, desc, link }, index) => (
                <article key={label} className="group flex flex-col rounded-[24px] border border-slate-200 bg-white p-6 transition-colors hover:border-brand-300 lg:p-7">
                  <div className="flex items-center justify-between"><span className="inline-flex size-12 items-center justify-center rounded-2xl bg-brand-100 text-brand-800"><Icon className="size-[22px]" /></span></div>
                  <h3 className="mt-6 max-w-[230px] text-xl font-semibold leading-snug tracking-tight">{title}</h3>
                  <p className="mb-5 mt-3 text-[13px] leading-7 text-slate-500">{desc}</p>
                  {index === 0 ? <a href={chatHref || "#kontak"} target={chatHref ? "_blank" : undefined} rel={chatHref ? "noreferrer" : undefined} className="mt-auto inline-flex min-h-11 items-center justify-between gap-3 border-t border-slate-100 pt-4 text-xs font-semibold text-brand-800">{link}<ArrowUpRight className="size-4 transition-transform group-hover:-translate-y-0.5 group-hover:translate-x-0.5" /></a> : <Link to={index === 1 ? "/katalog" : "/cek"} className="mt-auto inline-flex min-h-11 items-center justify-between gap-3 border-t border-slate-100 pt-4 text-xs font-semibold text-brand-800">{link}<ArrowUpRight className="size-4 transition-transform group-hover:-translate-y-0.5 group-hover:translate-x-0.5" /></Link>}
                </article>
              ))}
            </div>
          </div>
        </section>

        <section aria-labelledby="status-title" className="mx-auto max-w-[1200px] px-5 py-8 sm:px-8 sm:py-10 lg:py-12">
          <div className="relative isolate overflow-hidden clay-dark rounded-[36px] p-6 text-white sm:p-9 lg:grid lg:grid-cols-[1fr_1fr] lg:gap-14 lg:p-12">
            <div>
              <h2 id="status-title" className="text-3xl font-semibold leading-tight sm:text-[36px]">Tiga langkah untuk cek servis</h2>
              <p className="mt-4 max-w-sm text-sm leading-7 text-white/80">Lihat perkembangan servis langsung dari HP Anda. Siapkan nota dan nomor WhatsApp yang dicatat saat penerimaan.</p>
              <Link to="/cek" className="mt-6 inline-flex min-h-12 items-center justify-center gap-3 rounded-2xl bg-accent-500 px-5 text-sm font-semibold text-brand-950 hover:bg-accent-400">Cek status sekarang <ArrowRight className="size-4" /></Link>
            </div>
            <ol className="mt-9 space-y-5 lg:my-auto">
              {[
                ["Siapkan nomor nota", "Gunakan nomor pada nota servis Anda."],
                ["Masukkan 4 digit terakhir WhatsApp", "Pakai nomor yang dicatat saat servis."],
                ["Lihat progres perangkat", "Status dan riwayat servis tersedia di satu halaman."],
              ].map(([title, desc], index) => <li key={title} className="flex items-start gap-4"><span className="flex size-9 shrink-0 items-center justify-center rounded-xl border border-white/15 bg-white/5 text-xs font-semibold text-accent-400">{index + 1}</span><div className="border-b border-white/10 pb-5"><h3 className="text-[13px] font-semibold">{title}</h3><p className="mt-1.5 text-xs leading-6 text-white/80">{desc}</p></div></li>)}
            </ol>
          </div>
        </section>

        <section aria-labelledby="catalog-title" className="py-8 sm:py-10 lg:py-12">
          <div className="mx-auto max-w-[1200px] px-5 sm:px-8">
            <div className="flex flex-col justify-between gap-4 sm:flex-row sm:items-end">
              <div><h2 id="catalog-title" className="text-3xl font-semibold sm:text-[36px]">HP second yang siap dibawa pulang</h2><p className="mt-3 text-sm leading-7 text-slate-500">Lihat unit yang tersedia, cocokkan kebutuhan dan anggaran Anda.</p></div>
              <Link to="/katalog" className="inline-flex min-h-11 shrink-0 items-center gap-3 self-start rounded-xl border border-slate-200 bg-white px-4 text-xs font-semibold text-brand-800 hover:bg-brand-50 sm:self-auto">Semua katalog <ArrowUpRight className="size-4" /></Link>
            </div>
            {catalogError ? <div role="alert" className="mt-8 rounded-2xl border border-accent-200 bg-accent-50 p-5 text-sm leading-relaxed text-accent-900">Pilihan HP belum dapat dimuat. Coba buka katalog kembali beberapa saat lagi.</div> : units === undefined ? <div className="mt-8" role="status"><span className="sr-only">Memuat pilihan HP…</span><div aria-hidden className="grid grid-cols-2 gap-3 sm:gap-5 lg:grid-cols-4">{Array.from({ length: 4 }, (_, index) => <div key={index} className="overflow-hidden rounded-[22px] border border-slate-200 bg-white motion-safe:animate-pulse"><div className="aspect-[5/4] bg-brand-100" /><div className="space-y-3 p-5"><div className="h-3 w-3/4 rounded-full bg-slate-100" /><div className="h-3 w-1/2 rounded-full bg-slate-100" /></div></div>)}</div></div> : featured?.length ? <div className="mt-8 grid grid-cols-2 gap-3 sm:gap-5 lg:grid-cols-4">{featured.map((unit) => <FeaturedProduct key={unit.kode} unit={unit} phone={store.phone} />)}</div> : <div className="mt-8 flex flex-col items-start gap-5 rounded-[24px] border border-slate-200 bg-white p-6 sm:flex-row sm:items-center sm:p-8"><span className="flex size-14 shrink-0 items-center justify-center rounded-2xl bg-brand-100 text-brand-700"><Smartphone className="size-6" /></span><div className="flex-1"><h3 className="font-semibold">Pilihan baru akan hadir di sini.</h3><p className="mt-2 text-sm leading-relaxed text-slate-500">Belum ada unit yang ditampilkan. Tanyakan pilihan HP yang Anda cari kepada kami.</p></div>{chatHref && <a href={waLink(store.phone, `Halo ${store.name}, saya ingin bertanya pilihan HP second yang tersedia.`)} target="_blank" rel="noreferrer" className="inline-flex min-h-11 shrink-0 items-center gap-2 rounded-xl bg-brand-950 px-4 text-xs font-semibold text-white hover:bg-brand-800">Tanya pilihan HP <ArrowUpRight className="size-4" /></a>}</div>}
          </div>
        </section>

        <section id="kontak" aria-labelledby="contact-title" className="mx-auto grid max-w-[1200px] scroll-mt-36 gap-10 px-5 py-8 sm:px-8 sm:py-10 md:scroll-mt-24 lg:grid-cols-2 lg:gap-20 lg:pb-16 lg:pt-12">
          <div>
            <h2 id="contact-title" className="text-3xl font-semibold leading-tight sm:text-[36px]">Datang ke konter</h2>
            <p className="mt-4 max-w-sm text-sm leading-7 text-slate-500">Kunjungi {store.name} untuk konsultasi perangkat atau melihat pilihan HP secara langsung.</p>
            <dl className="mt-7 space-y-5">
              <div className="flex items-start gap-3.5"><span className="flex size-10 shrink-0 items-center justify-center rounded-xl border border-slate-200 bg-white text-brand-700"><MapPin className="size-[18px]" /></span><div className="min-w-0"><dt className="text-xs font-semibold">Alamat konter</dt><dd className="mt-1.5 whitespace-pre-line break-words text-sm leading-6 text-slate-500">{store.address || "Informasi alamat akan segera tersedia."}</dd></div></div>
              <div className="flex items-start gap-3.5"><span className="flex size-10 shrink-0 items-center justify-center rounded-xl border border-slate-200 bg-white text-brand-700"><Clock className="size-[18px]" /></span><div className="min-w-0"><dt className="text-xs font-semibold">Jam operasional</dt><dd className="mt-1.5 whitespace-pre-line break-words text-sm leading-6 text-slate-500">{store.hours || "Informasi jam buka akan segera tersedia."}</dd></div></div>
            </dl>
            {chatHref && <a href={chatHref} target="_blank" rel="noreferrer" className="mt-7 inline-flex min-h-12 items-center gap-3 rounded-2xl bg-accent-500 px-5 text-sm font-semibold text-brand-950 hover:bg-accent-400"><MessageCircle className="size-[18px]" /> Hubungi via WhatsApp <ArrowUpRight className="size-4" /></a>}
          </div>
          <div className="self-start rounded-[24px] border border-slate-200 bg-white p-5 sm:p-7">
            <h3 className="text-lg font-semibold tracking-tight">Sebelum berkunjung</h3>
            <p className="mb-3 mt-2 text-xs leading-6 text-slate-500">Beberapa hal yang mungkin ingin Anda ketahui.</p>
            {[
              { question: "Apa yang perlu dibawa saat servis?", answer: "Bawa perangkat dan ceritakan keluhan yang dialami. Setelah penerimaan, simpan nomor nota untuk mengecek status dan pengambilan perangkat." },
              { question: "Bagaimana cara melihat progres servis?", answer: <>Buka <Link to="/cek" className="font-semibold text-brand-700 underline underline-offset-4">Cek servis</Link>, lalu masukkan nomor nota dan empat digit terakhir nomor WhatsApp yang dicatat saat penerimaan.</> },
              { question: "Bagaimana melihat harga dan kondisi HP?", answer: <>Buka <Link to="/katalog" className="font-semibold text-brand-700 underline underline-offset-4">Katalog HP</Link> untuk melihat pilihan unit, varian, kondisi, dan harga. Tanyakan ketersediaannya kepada konter sebelum datang.</> },
            ].map(({ question, answer }) => <details key={question} className="group border-t border-slate-100"><summary className="flex min-h-16 cursor-pointer list-none items-center justify-between gap-4 py-4 text-[13px] font-semibold [&::-webkit-details-marker]:hidden">{question}<ChevronDown className="size-4 shrink-0 text-slate-500 transition-transform group-open:rotate-180" /></summary><p className="pb-5 pr-6 text-[13px] leading-7 text-slate-500">{answer}</p></details>)}
          </div>
        </section>
      </main>
      <PublicFooter />
    </div>
  );
}

function FeaturedProduct({ unit, phone }: { unit: PublicProduct; phone: string; }) {
  return (
    <article className="group flex min-w-0 flex-col overflow-hidden rounded-[22px] border border-slate-200 bg-white">
      <div className="relative overflow-hidden bg-brand-100">
        {unit.photoUrl ? <img src={unit.photoUrl} alt={`${unit.brand} ${unit.model}`} loading="lazy" decoding="async" className="aspect-[5/4] w-full object-cover transition-transform duration-300 group-hover:scale-[1.03]" /> : unit.id ? <FirstPhoto refType="unit" refId={unit.id} className="aspect-[5/4] w-full rounded-none" /> : <div className="flex aspect-[5/4] items-center justify-center text-brand-300"><Smartphone className="size-12" strokeWidth={1} /></div>}
        {unit.garansiHari > 0 && <span className="absolute left-2.5 top-2.5 rounded-lg bg-white/95 px-2 py-1.5 text-xs font-semibold text-brand-800 sm:left-3 sm:top-3">Garansi {unit.garansiHari} hari</span>}
      </div>
      <div className="flex flex-1 flex-col p-3.5 sm:p-5">
        <p className="text-xs font-semibold text-brand-600">{unit.brand}</p>
        <h3 className="mt-1.5 break-words text-sm font-semibold leading-snug tracking-tight sm:text-base">{unit.model}</h3>
        <p className="mt-1.5 break-words text-xs leading-5 text-slate-500">{[unit.varian, unit.kondisi].filter(Boolean).join(" · ")}</p>
        <p className="mb-4 mt-4 break-words text-sm font-bold tracking-tight text-brand-950 sm:text-lg">{rp(unit.hargaJual)}</p>
        {phone ? <a href={waLink(phone, `Halo, saya berminat dengan ${unit.brand} ${unit.model} ${unit.varian} (${unit.kode}) yang di katalog. Masih ada?`)} target="_blank" rel="noreferrer" className="mt-auto inline-flex min-h-11 items-center justify-between gap-1.5 rounded-xl bg-brand-50 px-3 text-xs font-semibold text-brand-800 transition-colors hover:bg-brand-100 sm:text-xs">Tanya unit ini <ArrowUpRight className="size-3.5 shrink-0" /></a> : <Link to="/katalog" className="mt-auto inline-flex min-h-11 items-center justify-between gap-1.5 rounded-xl bg-brand-50 px-3 text-xs font-semibold text-brand-800 hover:bg-brand-100 sm:text-xs">Lihat katalog <ArrowUpRight className="size-3.5 shrink-0" /></Link>}
      </div>
    </article>
  );
}
