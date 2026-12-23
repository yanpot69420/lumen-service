import { liveQuery } from "dexie";
import { useSyncExternalStore } from "react";
import { db, markRemoteWrite, type OutboxEntry } from "./db";
import { isCloud, supabase } from "./supabase";
import { M } from "./sync-mappers";
import { repairRoundedPurchaseBatch } from "./sync-purchase-repair";
import { planSyncQueue, type BlockedSyncAccount, type QueuePlan } from "./sync-queue";
import { adoptExistingCustomers, discardQueuedBatch, rebaseStockBatch, type RebaseResult } from "./sync-recovery";
import { canSeeMoney } from "@/auth/roles";
import type { Customer, Part, Photo, Role, User } from "./types";
export type { BlockedSyncAccount } from "./sync-queue";

export type SyncState = "off" | "idle" | "syncing" | "error" | "offline";
/** Transaksi yang ditolak server. "count": stok server berubah dan hasil hitung fisik perlu dipastikan staf. */
export interface RejectedSync { batchId: string; message: string; kind: "count" | "other"; }
interface Status { rejected: RejectedSync[]; state: SyncState; pending: number; lastSync: number; error?: string; blocked: number; blockedAccounts: BlockedSyncAccount[]; }
let status: Status = { state: "off", pending: 0, lastSync: 0, blocked: 0, blockedAccounts: [], rejected: [] };
const listeners = new Set<() => void>();
function setStatus(patch: Partial<Status>) { status = { ...status, ...patch }; listeners.forEach((fn) => fn()); }
const subscribe = (fn: () => void) => { listeners.add(fn); return () => { listeners.delete(fn); }; };
export function useSyncStatus() { return useSyncExternalStore(subscribe, () => status); }
export const getSyncStatus = () => status;
const ORDER = ["users", "settings", "customers", "parts", "units", "tickets", "cash", "dayCloses", "corrections", "audit", "photos"];
function cloudError(message: string) {
  if (/Staf tidak aktif|Sesi telah berakhir|JWT expired/i.test(message) && typeof window !== "undefined") window.dispatchEvent(new Event("lumen:session-expired"));
  return new Error(message);
}

export function coalesceChanges(entries: OutboxEntry[]) {
  const rows = new Map<string, OutboxEntry>();
  for (const e of entries) {
    const key = `${e.table}:${e.key}`;
    const prior = rows.get(key);
    rows.set(key, prior ? { ...e, before: prior.before } : e);
  }
  return [...rows.values()];
}

/** Rows are compared without key order, so an unchanged pull costs no write
 * and does not re-render every open page. */
function sameRow(a: unknown, b: unknown): boolean {
  if (Object.is(a, b)) return true;
  if (!a || !b || typeof a !== "object" || typeof b !== "object" || Array.isArray(a) !== Array.isArray(b)) return false;
  const left = a as Record<string, unknown>, right = b as Record<string, unknown>;
  const keys = (row: Record<string, unknown>) => Object.keys(row).filter((key) => row[key] !== undefined);
  const names = keys(left);
  return names.length === keys(right).length && names.every((key) => sameRow(left[key], right[key]));
}

export async function applyRemoteRows(name: string, remote: Record<string, unknown>[], assertCurrent = () => {}, keepNewer = false) {
  const records: Record<string, unknown>[] = [];
  for (const row of remote) {
    if (name === "photos" && !row.deleted) {
      const local = await db.photos.get(String(row.id));
      if (local && local.remotePath === row.path && local.blob) { records.push({ ...row, blob: local.blob }); continue; }
      const { data, error } = await supabase!.storage.from("photos").download(String(row.path));
      if (error || !data) throw new Error(`Foto belum terunduh: ${error?.message}`);
      records.push({ ...row, blob: data });
    } else records.push(row);
  }
  await db.transaction("rw", [db.table(name), db.outbox], async () => {
    assertCurrent();
    markRemoteWrite();
    const pending = new Set((await db.outbox.where("table").equals(name).toArray()).map((r) => r.key));
    for (const record of records) {
      const local = { ...M[name].toLocal(record), _version: record.revision ?? 1 };
      const key = String(local.id ?? local.key ?? local.dayKey);
      if (pending.has(key)) continue;
      if (name === "photos" && record.deleted) await db.photos.delete(key);
      else if (name === "photos") {
        const { blob, ...cached } = (await db.photos.get(key)) ?? {} as Partial<Photo>;
        if (!blob || !sameRow(cached, local)) await db.photos.put({ ...local, blob: record.blob } as never);
      }
      else {
        const cached = await db.table(name).get(key);
        // A read that raced a push may still carry the previous revision.
        if (keepNewer && Number(cached?._version ?? 0) > Number(local._version)) continue;
        if (!sameRow(cached, local)) await db.table(name).put(local);
      }
    }
  });
}

async function pullOne(name: string, assertCurrent = () => {}, keepNewer = false) {
  if (!supabase) return;
  let after: string | null = null;
  do {
    const result: { data: unknown; error: { message: string; } | null; } = await supabase.rpc("sync_page", { p_table: M[name].remote, p_after: after, p_limit: 200 });
    assertCurrent();
    const data = result.data as { rows: Record<string, unknown>[]; next?: string | null; } | null;
    const error = result.error;
    if (error) throw cloudError(`Gagal mengambil ${name}: ${error.message}`);
    if (!data || !Array.isArray(data.rows)) throw new Error("Versi server belum cocok. Jalankan migrasi keamanan cloud.");
    await applyRemoteRows(name, data.rows, assertCurrent, keepNewer);
    if (data.next && data.next === after) throw new Error("Cursor sinkronisasi tidak bergerak");
    after = data.next ?? null;
  } while (after);
}
/** Kasir/Teknisi menerima modal yang disamarkan menjadi 0. Peran terakhir yang
 * mengisi cache dicatat agar Owner/HO tidak menghitung dari angka samaran. */
const CACHE_ROLE_KEY = "lumen.cache.role";
const cacheStore = () => typeof localStorage === "undefined" ? undefined : localStorage;
export async function pullCore(userId?: string) {
  for (const name of ["users", "settings"]) await pullOne(name);
  const role = userId ? (await db.users.get(userId))?.role : undefined;
  const cached = cacheStore()?.getItem(CACHE_ROLE_KEY) as Role | null | undefined;
  if (role && canSeeMoney(role) && cached && !canSeeMoney(cached)) {
    for (const name of ["parts", "units", "tickets", "cash", "dayCloses"]) await pullOne(name);
    cacheStore()?.setItem(CACHE_ROLE_KEY, role);
  }
}

/** Claim before copying work out of IndexedDB. This also serializes with Undo
 * in browsers without cross-tab Web Locks; a stale copy can never be sent. */
export async function claimSyncBatch(actorId?: string, rejected: ReadonlySet<string> = new Set()): Promise<QueuePlan> {
  return db.transaction("rw", [db.outbox, db.parts, db.users], async () => {
    const empty: QueuePlan = { batch: [], blocked: 0, blockedAccounts: [] };
    const entries = await db.outbox.orderBy("seq").toArray();
    const plan = actorId ? planSyncQueue(entries, actorId, new Map((await db.users.toArray()).map((user) => [user.id, user.name])), undefined, rejected) : empty;
    const first = actorId ? plan.batch[0] : entries[0];
    if (!first) return plan;
    if (!first.batchId) throw new Error("Ada antrean dari versi lama. Unduh backup sebelum migrasi antrean; data lokal tetap disimpan.");
    const batch = await db.outbox.where("batchId").equals(first.batchId).sortBy("seq");
    const notBefore = Math.max(...batch.map((entry) => entry.notBefore ?? 0));
    if (notBefore > Date.now()) return { ...plan, batch: [], retryAt: notBefore };
    await repairRoundedPurchaseBatch(batch);
    for (const entry of batch) await db.outbox.update(entry.seq!, { inFlight: true });
    return { ...plan, batch };
  });
}

/** The server examined this transaction and refused it. Connection, session and
 * schema failures are not listed: those affect every batch and are retried. */
class RejectedBatch extends Error {
  constructor(readonly batchId: string, readonly partKeys: string[], message: string) { super(message); }
}
const isRejection = (code: unknown) => typeof code === "string" && /^(P0001|40001|22...|23...)$/.test(code);

async function fetchServerPart(key: string): Promise<Part | undefined> {
  const { data, error } = await supabase!.rpc("sync_page", { p_table: M.parts.remote, p_after: key.slice(0, -1), p_limit: 50 });
  if (error) throw cloudError(`Gagal memeriksa stok server: ${error.message}`);
  const row = (data as { rows?: Record<string, unknown>[] } | null)?.rows?.find((item) => item.id === key);
  return row ? { ...M.parts.toLocal(row), _version: Number(row.revision ?? 1) } as Part : undefined;
}

async function adoptDuplicateCustomer(batchId: string, assertCurrent: () => void) {
  const customers: Customer[] = [];
  for (let after: string | null = null; ;) {
    const { data, error } = await supabase!.rpc("sync_page", { p_table: M.customers.remote, p_after: after, p_limit: 200 });
    assertCurrent();
    if (error) throw cloudError(`Gagal memeriksa pelanggan server: ${error.message}`);
    const page = data as { rows: Record<string, unknown>[]; next?: string | null };
    customers.push(...page.rows.map((row) => ({ ...M.customers.toLocal(row), _version: Number(row.revision ?? 1) }) as Customer));
    after = page.next ?? null;
    if (!after) return adoptExistingCustomers(batchId, customers);
  }
}

async function rebaseRejected(batchId: string, keys: string[], allowCount: boolean, assertCurrent = () => {}): Promise<RebaseResult> {
  if (!keys.length) return "impossible";
  const parts: Part[] = [];
  for (const key of keys) {
    const part = await fetchServerPart(key);
    assertCurrent();
    if (part) parts.push(part);
  }
  return rebaseStockBatch(batchId, parts, allowCount);
}

async function pushBatch(actorId: string, assertCurrent: () => void, rejected: ReadonlySet<string>) {
  if (!supabase) return false;
  const { batch, retryAt } = await claimSyncBatch(actorId, rejected);
  assertCurrent();
  if (retryAt) scheduleSync(retryAt - Date.now());
  if (!batch.length) return false;
  const first = batch[0];
  const rows = coalesceChanges(batch);
  const changes = [];
  for (const e of rows) {
    if (!M[e.table] || e.before === undefined || e.payload === undefined) throw new Error("Antrean lama perlu diperiksa; data tidak dihapus.");
    if (e.table === "photos" && e.payload) {
      const photo = e.payload;
      const session = await supabase.auth.getSession();
      assertCurrent();
      if (session.data.session?.user.email !== `${actorId}@lumen.local`) throw new SyncSessionChanged();
      const path = `${session.data.session!.user.id}/${e.key}.jpg`;
      e.payload = { ...photo, remotePath: path };
      const { error } = await supabase.storage.from("photos").upload(path, photo.blob as Blob, { contentType: "image/jpeg", upsert: false });
      if (error && !["409", "Duplicate"].includes(String((error as { statusCode?: string; }).statusCode)) && !error.message.toLowerCase().includes("already exists")) throw new Error(`Unggah foto gagal: ${error.message}`);
    }
    changes.push({ table: M[e.table].remote, key: e.key, expected_version: e.before?._version ?? 0, row: e.payload ? M[e.table].toRemote(e.payload) : null });
  }
  assertCurrent();
  const { data, error } = await supabase.rpc("apply_changes", { p_batch_id: first.batchId, p_changes: changes });
  assertCurrent();
  if (error && isRejection((error as { code?: unknown }).code)) throw new RejectedBatch(first.batchId!, [...new Set(batch.filter((entry) => entry.table === "parts").map((entry) => entry.key))], error.message);
  if (error) throw cloudError(`Perubahan belum terkirim: ${error.message}`);
  await acknowledgeSyncBatch(batch, data);
  return true;
}

/** Only discard durable changes after every sent row has an exact receipt.
 * Empty/partial responses and duplicate acknowledgments must never lose work. */
export async function acknowledgeSyncBatch(batch: OutboxEntry[], data: unknown): Promise<void> {
  const expected = new Map(coalesceChanges(batch).map((entry) => [`${M[entry.table]?.remote}:${entry.key}`, entry]));
  const invalid = () => new Error("Konfirmasi server tidak lengkap atau tidak sesuai; antrean tetap disimpan untuk dicoba kembali");
  if (!batch.length || !Array.isArray(data) || data.length !== expected.size) throw invalid();
  const seen = new Set<string>();
  const receipts: { table: string; key: string; revision: number; }[] = [];
  for (const ack of data) {
    if (!ack || typeof ack !== "object" || typeof ack.table !== "string" || typeof ack.key !== "string") throw invalid();
    const identity = `${ack.table}:${ack.key}`;
    const entry = expected.get(identity);
    if (!entry || seen.has(identity) || !Number.isSafeInteger(ack.revision) || ack.revision !== Number(entry.before?._version ?? 0) + 1) throw invalid();
    seen.add(identity);
    receipts.push({ table: entry.table, key: ack.key, revision: ack.revision });
  }
  await db.transaction("rw", [db.outbox, ...ORDER.map((n) => db.table(n))], async () => {
    markRemoteWrite();
    const queued = await db.outbox.bulkGet(batch.map((entry) => entry.seq!));
    // Another tab can finish the same idempotent RPC first. Do not apply its
    // old receipt a second time and downgrade revisions of later edits.
    if (queued.every((entry) => !entry)) return;
    if (queued.some((entry, index) => !entry || entry.batchId !== batch[index].batchId || entry.table !== batch[index].table || entry.key !== batch[index].key)) throw invalid();
    await db.outbox.bulkDelete(batch.map((e) => e.seq!));
    for (const ack of receipts) {
      const table = ack.table;
      const remaining = await db.outbox.where("table").equals(table).filter((e) => e.key === ack.key).toArray();
      for (const entry of remaining) {
        await db.outbox.update(entry.seq!, { before: entry.before ? { ...entry.before, _version: ack.revision } : entry.before });
      }
      await db.table(table).update(ack.key, { _version: ack.revision });
    }
  });
}

/** Older releases stored photos only on the device. Queue them without
 * replacing any pending work or claiming that they are already backed up. */
export async function queueLegacyPhotos(actorId?: string) {
  await db.transaction("rw", [db.photos, db.outbox, db.users], async () => {
    const actor = actorId ? await db.users.get(actorId) : undefined;
    const pending = new Set((await db.outbox.where("table").equals("photos").toArray()).map((e) => e.key));
    for (const photo of await db.photos.toArray()) {
      if (photo.refType === "draft" || photo._version || pending.has(photo.id)) continue;
      if (actorId && (!actor?.active || (photo.refType === "unit-ktp" && actor.role !== "owner" && actor.role !== "headops"))) continue;
      await db.outbox.add({ table: "photos", key: photo.id, at: Date.now(), batchId: crypto.randomUUID(), before: null, payload: { ...photo }, ...(actorId ? { actorId } : {}) });
    }
  });
}

let syncing = false;
let started = false;
let sessionGeneration = 0;
let activeActorId: string | undefined;
class SyncSessionChanged extends Error {}
/** Refusals recorded for any account on this device, oldest first. */
async function storedRefusals(): Promise<RejectedSync[]> {
  return (await db.outbox.orderBy("seq").toArray()).flatMap((entry) => entry.refusal && entry.batchId ? [{ batchId: entry.batchId, ...entry.refusal }] : []);
}
async function recordRefusal(batchId: string, refusal?: OutboxEntry["refusal"]) {
  await db.transaction("rw", db.outbox, async () => {
    const rows = await db.outbox.where("batchId").equals(batchId).sortBy("seq");
    if (rows.length) await db.outbox.where("seq").equals(rows[0].seq!).modify((row) => { if (refusal) row.refusal = refusal; else delete row.refusal; });
  });
}
export async function inspectSyncQueue(actorId: string, rejected: ReadonlySet<string> = new Set()) {
  const [entries, users] = await Promise.all([db.outbox.orderBy("seq").toArray(), db.users.toArray()]);
  return { pending: entries.length, ...planSyncQueue(entries, actorId, new Map(users.map((user) => [user.id, user.name])), undefined, rejected) };
}
async function tick() {
  if (syncing || !supabase) return;
  syncing = true;
  const generation = sessionGeneration;
  const actorId = activeActorId;
  const assertCurrent = () => { if (generation !== sessionGeneration || !actorId || actorId !== activeActorId) throw new SyncSessionChanged(); };
  try {
    if (!actorId) return;
    const known = await storedRefusals();
    const initial = await inspectSyncQueue(actorId, new Set(known.map((item) => item.batchId)));
    assertCurrent();
    setStatus({ rejected: known, pending: initial.pending, blocked: initial.blocked, blockedAccounts: initial.blockedAccounts });
    if (!navigator.onLine) { setStatus({ state: "offline" }); return; }
    const { data } = await supabase.auth.getSession();
    assertCurrent();
    if (!data.session) { setStatus({ state: "off" }); return; }
    if (data.session.user.email !== `${actorId}@lumen.local`) throw new SyncSessionChanged();
    setStatus({ state: "syncing", error: undefined });
    await queueLegacyPhotos(actorId);
    // One RPC per native transaction: cash, stock, ticket and audit commit together.
    let failure: unknown;
    const rejectedIds = new Set<string>();
    const rebased = new Set<string>();
    const merged = new Set<string>();
    try {
      let guard = 0;
      while (guard++ < 100) {
        try { if (!await pushBatch(actorId, assertCurrent, rejectedIds)) break; }
        catch (error) {
          assertCurrent();
          if (!(error instanceof RejectedBatch)) throw error;
          // Never drop it: recompute against the latest stock once, otherwise
          // set this transaction aside and continue with unrelated ones.
          if (/customers_identity_unique/.test(error.message) && !merged.has(error.batchId)) {
            merged.add(error.batchId);
            if (await adoptDuplicateCustomer(error.batchId, assertCurrent)) continue;
          }
          const result = rebased.has(error.batchId) ? "impossible" : await rebaseRejected(error.batchId, error.partKeys, false, assertCurrent);
          rebased.add(error.batchId);
          if (result === "done") continue;
          rejectedIds.add(error.batchId);
          await recordRefusal(error.batchId, { message: error.message, kind: result === "count" ? "count" : "other" });
          failure ??= new Error("Ada transaksi yang ditolak server dan perlu diselesaikan");
        }
      }
    } catch (error) { assertCurrent(); failure ??= error; }
    const rejected = await storedRefusals();
    assertCurrent();
    setStatus({ rejected });
    if (rejected.length) failure ??= new Error("Ada transaksi yang ditolak server dan perlu diselesaikan");
    const role = (await db.users.get(actorId))?.role;
    if (role && !canSeeMoney(role)) cacheStore()?.setItem(CACHE_ROLE_KEY, role);
    // A rejected or foreign journal must not prevent fresh authorized reads.
    for (const name of ORDER) {
      try { await pullOne(name, assertCurrent); }
      catch (error) { assertCurrent(); failure ??= error; }
    }
    if (!failure && role) cacheStore()?.setItem(CACHE_ROLE_KEY, role);
    const queue = await inspectSyncQueue(actorId, new Set(rejected.map((item) => item.batchId)));
    assertCurrent();
    setStatus({ state: failure ? "error" : "idle", pending: queue.pending, blocked: queue.blocked, blockedAccounts: queue.blockedAccounts, ...(!failure ? { lastSync: Date.now() } : {}), error: failure instanceof Error ? failure.message : failure ? "Sinkronisasi gagal" : undefined });
    if (queue.retryAt) scheduleSync(queue.retryAt - Date.now());
    else if (!failure && queue.batch.length) scheduleSync();
  } catch (e) {
    if (e instanceof SyncSessionChanged) return;
    setStatus({ state: "error", pending: await db.outbox.count(), error: e instanceof Error ? e.message : "Sinkronisasi gagal" });
  } finally { syncing = false; if (generation !== sessionGeneration && started) scheduleSync(1); }
}

let running: Promise<void> | undefined;
export async function syncNow() {
  if (running) return running;
  running = (async () => {
    if (typeof navigator !== "undefined" && navigator.locks) {
      await navigator.locks.request("lumen-cloud-sync", { ifAvailable: true }, async (lock) => { if (lock) await tick(); });
    } else await tick();
  })();
  try { await running; } finally { running = undefined; }
}

async function withSyncLock<T>(work: () => Promise<T>): Promise<T> {
  if (running) await running;
  if (typeof navigator !== "undefined" && navigator.locks) return navigator.locks.request("lumen-cloud-sync", work) as Promise<T>;
  return work();
}
async function assertRejected(batchId: string) {
  if (!(await storedRefusals()).some((item) => item.batchId === batchId)) throw new Error("Hanya transaksi yang ditolak server yang dapat diselesaikan di sini");
}
const clearRejected = (batchId: string) => setStatus({ rejected: status.rejected.filter((item) => item.batchId !== batchId) });

/** Staf memastikan hasil hitung fisiknya berlaku walau stok server berubah. */
export async function confirmRejectedCount(batchId: string) {
  await withSyncLock(async () => {
    await assertRejected(batchId);
    const keys = [...new Set((await db.outbox.where("batchId").equals(batchId).toArray()).filter((entry) => entry.table === "parts").map((entry) => entry.key))];
    if (await rebaseRejected(batchId, keys, true) !== "done") throw new Error("Hitungan ini tidak dapat diterapkan lagi. Batalkan transaksinya, lalu lakukan Penyesuaian baru.");
    await recordRefusal(batchId);
    clearRejected(batchId);
  });
  void syncNow();
}
export async function serverStock(key: string) { return (await fetchServerPart(key))?.stok; }
export async function discardRejected(user: User, batchId: string, reason: string) {
  const count = await withSyncLock(async () => {
    await assertRejected(batchId);
    const total = await discardQueuedBatch(user, batchId, reason);
    clearRejected(batchId);
    return total;
  });
  void syncNow();
  return count;
}

/** A direct receipt link may be opened on a freshly signed-in device. Fetch
 * its table independently of queued writes and slow photo downloads. */
export async function refreshReceiptData(type: "servis" | "unit", actorId: string) {
  if (!supabase) return;
  const generation = sessionGeneration;
  const assertCurrent = () => { if (generation !== sessionGeneration || activeActorId !== actorId) throw new SyncSessionChanged(); };
  const { data, error } = await supabase.auth.getSession();
  assertCurrent();
  if (error || data.session?.user.email !== `${actorId}@lumen.local`) throw new Error("Sesi cloud belum tersedia. Masuk kembali untuk mengambil nota.");
  // Have store identity ready before publishing a previously uncached receipt.
  await pullOne("settings", assertCurrent, true);
  await pullOne(type === "servis" ? "tickets" : "units", assertCurrent, true);
}
let timer: ReturnType<typeof setTimeout> | null = null;
let timerAt = 0;
let interval: ReturnType<typeof setInterval> | null = null;
let observer: { unsubscribe(): void; } | null = null;
export function scheduleSync(delayOrEvent: number | Event = 2000) {
  if (!started) return;
  const delay = typeof delayOrEvent === "number" ? delayOrEvent : 2000;
  const deadline = Date.now() + delay;
  if (timer && timerAt <= deadline) return;
  if (timer) clearTimeout(timer);
  timerAt = deadline;
  timer = setTimeout(() => { timer = null; timerAt = 0; void syncNow(); }, Math.max(1, delay));
}
export function startSync(actorId: string) {
  if (!isCloud || (started && activeActorId === actorId)) return;
  if (started) stopSync();
  started = true;
  activeActorId = actorId;
  sessionGeneration++;
  observer = liveQuery(() => db.outbox.count()).subscribe(() => scheduleSync());
  interval = setInterval(scheduleSync, 30_000);
  window.addEventListener("focus", scheduleSync); window.addEventListener("online", scheduleSync);
  scheduleSync(1);
}
export function stopSync() {
  started = false;
  activeActorId = undefined;
  sessionGeneration++;
  if (timer) clearTimeout(timer); if (interval) clearInterval(interval);
  timer = null; interval = null; observer?.unsubscribe(); observer = null;
  window.removeEventListener("focus", scheduleSync); window.removeEventListener("online", scheduleSync);
  setStatus({ state: "off", pending: 0, lastSync: 0, error: undefined, blocked: 0, blockedAccounts: [], rejected: [] });
}
