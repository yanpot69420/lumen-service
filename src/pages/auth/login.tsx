import { hashPin, newSalt } from "@/auth/pin";
import { useSession } from "@/auth/session";
import { BrandMark } from "@/components/brand";
import { Illustration } from "@/components/illustration";
import { BRAND_NAME } from "@/lib/brand";
import { Button } from "@/components/ui/button";
import { Field, Input } from "@/components/ui/field";
import { Sheet } from "@/components/ui/sheet";
import { useToast } from "@/components/ui/toast";
import { logAudit } from "@/db/audit";
import { cloudLogin, cloudRecover, isCloud, offlineLogin } from "@/db/cloud";
import { db } from "@/db/db";
import { ArrowRight } from "lucide-react";
import { useState } from "react";
import { Navigate, useNavigate } from "react-router-dom";

/** Terima input kode dengan/tanpa strip, huruf kecil, spasi. */
function normalizeRecoveryCode(raw: string): string {
  const clean = raw.toUpperCase().replace(/[^A-Z0-9]/g, "").slice(0, 12);
  const parts = [clean.slice(0, 4), clean.slice(4, 8), clean.slice(8, 12)];
  return parts.filter(Boolean).join("-");
}

export function LoginPage() {
  const { user, login, adopt, hasUsers, ready } = useSession();
  const nav = useNavigate();
  const toast = useToast();
  const [username, setUsername] = useState("");
  const [pin, setPin] = useState("");
  const [busy, setBusy] = useState(false);
  const [recoverOpen, setRecoverOpen] = useState(false);
  const [rUser, setRUser] = useState("");
  const [rCode, setRCode] = useState("");
  const [rPin, setRPin] = useState("");

  if (user) return <Navigate to="/app/beranda" replace />;
  // Mode lokal: tanpa user → ke setup. Mode cloud: cache lokal bisa kosong di
  // perangkat baru meski cloud sudah ada isinya, jadi jangan auto-redirect.
  if (ready && !hasUsers && !isCloud)
    return <Navigate to="/app/setup" replace />;

  const valid = username.trim().length >= 3 && pin.length >= 4;

  async function submit() {
    if (!valid || busy) return;
    setBusy(true);
    try {
      if (isCloud && !navigator.onLine) {
        const id = await offlineLogin(username, pin);
        if (!id) { toast("Akses offline hanya untuk staf terakhir yang login online dalam 24 jam. Sambungkan internet untuk akun lain.", "error"); return; }
        adopt(id); nav("/app/beranda", { replace: true }); return;
      }
      if (isCloud) {
        // Verifikasi PIN di server → sesi cloud + tarik users ke cache lokal.
        const r = await cloudLogin(username, pin);
        if (!r.ok) {
          toast(r.error ?? "Username atau PIN salah", "error");
          setPin("");
          return;
        }
        // Server sudah memverifikasi — set sesi langsung tanpa hash PIN ulang.
        if (r.userId) {
          adopt(r.userId);
          nav("/app/beranda", { replace: true });
          return;
        }
      }
      const ok = await login(username, pin);
      if (ok) {
        nav("/app/beranda", { replace: true });
      } else {
        toast("Username atau PIN salah", "error");
        setPin("");
      }
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="flex min-h-dvh items-center justify-center bg-slate-50 p-5 lg:p-8">
      <div className="mx-auto grid w-full max-w-[1120px] gap-8 lg:min-h-[650px] lg:grid-cols-[1.1fr_1fr]">
        <section className="hidden flex-col clay-dark rounded-[48px] p-10 lg:flex" aria-label={BRAND_NAME}>
          <div className="flex items-center gap-3"><BrandMark /><p className="text-lg font-semibold tracking-tight">{BRAND_NAME}</p></div>
          <h2 className="mt-10 max-w-[12ch] text-[44px] font-semibold leading-[1.08]">Servis, stok, dan kas di satu tempat</h2>
          <Illustration name="teknisi" className="mt-auto h-auto w-full" />
        </section>
        <div className="flex items-center justify-center py-6 lg:py-10">
        <div className="w-full max-w-[390px]">
          <div className="mb-8 flex items-center justify-center gap-2.5 lg:hidden"><BrandMark /><p className="text-lg font-semibold tracking-tight text-brand-950">{BRAND_NAME}</p></div>
          <h1 className="text-[34px] font-semibold">Masuk</h1>
          <p className="mt-2 text-sm leading-relaxed text-slate-500">Gunakan akun toko Anda.</p>
      <div className="clay mt-6 space-y-5 rounded-[32px] p-6">
        <Field label="Username" required>
          <Input
            autoFocus
            autoCapitalize="none"
            autoCorrect="off"
            spellCheck={false}
            placeholder="username"
            value={username}
            onChange={(e) =>
              setUsername(e.target.value.toLowerCase().replace(/\s/g, ""))
            }
            onKeyDown={(e) => e.key === "Enter" && submit()}
          />
        </Field>
        <Field label="PIN" required>
          <Input
            type="password"
            inputMode="numeric"
            maxLength={6}
            placeholder="••••••"
            className="text-center text-lg tracking-[0.5em]"
            value={pin}
            onChange={(e) => setPin(e.target.value.replace(/\D/g, ""))}
            onKeyDown={(e) => e.key === "Enter" && submit()}
          />
        </Field>
        <Button size="lg" className="w-full" disabled={!valid || busy} onClick={submit}>
          {busy ? "Memeriksa akun…" : <>Masuk <ArrowRight className="size-4" /></>}
        </Button>
        <button
          onClick={() => {
            setRUser(username);
            setRCode("");
            setRPin("");
            setRecoverOpen(true);
          }}
          className="min-h-10 w-full text-center text-xs font-medium text-slate-500 underline decoration-slate-300 underline-offset-4 hover:text-brand-700"
        >
          Lupa PIN? Pakai kode pemulihan
        </button>
      </div>
      <p className="mt-5 text-center text-xs leading-relaxed text-slate-400">Akses mengikuti peran akun yang terdaftar di toko.</p>
        </div>
        </div>
      </div>

      <Sheet
        open={recoverOpen}
        onClose={() => setRecoverOpen(false)}
        title="Pemulihan PIN"
      >
        <div className="space-y-4">
          <p className="text-sm text-slate-500">
            Masukkan kode pemulihan yang dicatat saat setup (atau yang dibuat di
            Pengaturan). Kode hangus setelah dipakai.
          </p>
          <Field label="Username" required>
            <Input
              autoCapitalize="none"
              value={rUser}
              onChange={(e) =>
                setRUser(e.target.value.toLowerCase().replace(/\s/g, ""))
              }
            />
          </Field>
          <Field label="Kode pemulihan" required>
            <Input
              autoCapitalize="characters"
              placeholder="XXXX-XXXX-XXXX"
              className="font-mono uppercase"
              value={rCode}
              onChange={(e) => setRCode(normalizeRecoveryCode(e.target.value))}
            />
          </Field>
          <Field label="PIN baru (4–6 digit)" required>
            <Input
              type="password"
              inputMode="numeric"
              maxLength={6}
              value={rPin}
              onChange={(e) => setRPin(e.target.value.replace(/\D/g, ""))}
            />
          </Field>
          <Button
            size="lg"
            className="w-full"
            disabled={
              busy || rUser.length < 3 || rCode.length < 14 || !/^\d{4,6}$/.test(rPin)
            }
            onClick={async () => {
              setBusy(true);
              try {
                if (isCloud) {
                  await cloudRecover(rUser, rCode, rPin);
                  toast("PIN cloud berhasil dipulihkan. Masuk dengan PIN baru."); setRecoverOpen(false); return;
                }
                const u = await db.users.where("username").equals(rUser).first();
                if (!u || !u.active || !u.recoveryHash || !u.recoverySalt) {
                  toast("Username atau kode pemulihan salah", "error");
                  return;
                }
                const hash = await hashPin(rCode, u.recoverySalt);
                if (hash !== u.recoveryHash) {
                  toast("Username atau kode pemulihan salah", "error");
                  return;
                }
                const salt = newSalt();
                await db.users.update(u.id, {
                  salt,
                  pinHash: await hashPin(rPin, salt),
                  pinVer: 2,
                  recoveryHash: undefined,
                  recoverySalt: undefined,
                });
                await logAudit(
                  u, "pulihkan-pin", "pengguna", u.id,
                  `PIN ${u.name} direset via kode pemulihan (kode hangus)`,
                );
                toast("PIN baru tersimpan. Buat kode pemulihan baru di Pengaturan.");
                setRecoverOpen(false);
              } finally {
                setBusy(false);
              }
            }}
          >
            Reset PIN
          </Button>
        </div>
      </Sheet>
    </div>
  );
}
