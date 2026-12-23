// Several devices and roles trade at random against one real SQL server, going
// offline, closing cash and resolving refusals. Afterwards stock, cash, debts
// and profit are recomputed independently and must agree everywhere.
import { strict as assert } from "node:assert";
import { readFile } from "node:fs/promises";
import { PGlite } from "@electric-sql/pglite";
import type { MonthlyReport } from "@/db/money";
import { M } from "@/db/sync-mappers";
import type { User } from "@/db/types";

export interface SimulationResult { actions: number; refusedLocally: Record<string, number>; rejected: Record<string, number>; discarded: number; batches: number; }

export async function simulate(seed: number, { days = 3, rounds = 4, actions = 12 } = {}): Promise<SimulationResult> {
  const pg = new PGlite();
  const staff = (["owner", "headops", "kasir", "teknisi"] as const).map((role, i): User => ({ id: `00000000-0000-4000-c000-00000000000${i + 1}`, name: role, username: role, role, pinHash: "", salt: "", active: 1, createdAt: 1 }));
  const by = Object.fromEntries(staff.map((u) => [u.role, u])) as Record<User["role"], User>;
  await pg.exec(`create role anon; create role authenticated; create role service_role bypassrls;
    create schema storage; create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]); create table storage.objects(id uuid,bucket_id text,name text); alter table storage.objects enable row level security;
    create schema auth; create table auth.users(id uuid primary key,email text); create table auth.sessions(id uuid primary key,user_id uuid);
    create function auth.uid() returns uuid language sql as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
    create function auth.jwt() returns jsonb language sql as $$select jsonb_build_object('session_id',current_setting('request.jwt.claim.sub',true))$$;`);
  await pg.exec(await readFile(new URL("../../docs/supabase/schema.sql", import.meta.url), "utf8"));
  for (const u of staff) {
    await pg.query("insert into auth.users values($1,$2)", [u.id, `${u.id}@lumen.local`]); await pg.query("insert into auth.sessions values($1,$1)", [u.id]);
    await pg.query("insert into users(id,auth_id,name,username,role) values($1,$1,$2,$3,$4)", [u.id, u.name, u.username, u.role]);
  }
  // Independent journal of every stock movement, kept outside the application.
  await pg.exec(`create schema test; create table test.moves(tx bigint,part uuid,stok0 bigint,stok1 bigint,modal0 bigint,modal1 bigint); create table test.counts(tx bigint);
    create function test.move() returns trigger language plpgsql security definer as $$begin insert into test.moves values(txid_current(),new.id,coalesce(old.stok,0),new.stok,coalesce(old.harga_modal,0),new.harga_modal); return new; end$$;
    create trigger move after insert or update on public.parts for each row execute function test.move();
    create table test.gifts(part text,qty int);
    create function test.gift() returns trigger language plpgsql security definer as $$begin
      insert into test.gifts select m->>'partId',(p->>'qty')::int from jsonb_array_elements(old.parts_used) p, jsonb_array_elements(new.history) h, jsonb_array_elements(coalesce(h->'masukStok','[]')) m
        where p ? 'khusus' and m->>'id'=p->>'id' and not exists(select 1 from jsonb_array_elements(new.parts_used) q where q->>'id'=p->>'id'); return new; end$$;
    create trigger gift after update on public.tickets for each row execute function test.gift();
    create function test.count() returns trigger language plpgsql security definer as $$begin if new.action='opname' then insert into test.counts values(txid_current()); end if; return new; end$$;
    create trigger counted after insert on public.audit_log for each row execute function test.count();`);

  let batches = 0;
  async function rpc(actor: string, fn: string, args: Record<string, unknown>) {
    try {
      const data = await pg.transaction(async (tx) => {
        await tx.query("select set_config('request.jwt.claim.sub',$1,true)", [actor]); await tx.exec("set local role authenticated");
        return (await (fn === "apply_changes" ? tx.query<{ r: unknown }>("select apply_changes($1,$2::jsonb) r", [args.p_batch_id, JSON.stringify(args.p_changes)]) : tx.query<{ r: unknown }>("select sync_page($1,$2,$3) r", [args.p_table, args.p_after, args.p_limit]))).rows[0].r;
      });
      if (fn === "apply_changes") batches++;
      return { data, error: null };
    } catch (error) { return { data: null, error: { message: (error as Error).message, code: (error as { code?: string }).code } }; }
  }
  const server = Bun.serve({ port: 0, async fetch(request) { return Response.json(await rpc(request.headers.get("actor")!, new URL(request.url).pathname.slice(1), await request.json() as Record<string, unknown>)); } });

  function device(name: string, n: number) {
    const child = Bun.spawn([process.execPath, new URL("./device.ts", import.meta.url).pathname, `http://localhost:${server.port}`, name, String(seed * 100 + n)], { cwd: new URL("../..", import.meta.url).pathname, stdin: "pipe", stdout: "pipe", stderr: "inherit" });
    const waiting = new Map<number, { ok: (v: never) => void; no: (e: Error) => void }>();
    void (async () => {
      let rest = ""; const decoder = new TextDecoder();
      for await (const chunk of child.stdout) {
        rest += decoder.decode(chunk, { stream: true }); const lines = rest.split("\n"); rest = lines.pop()!;
        for (const line of lines) { if (!line.startsWith("{")) continue; const m = JSON.parse(line); const w = waiting.get(m.id); if (!w) continue; waiting.delete(m.id); if (m.error) w.no(new Error(`${name}: ${m.error}`)); else w.ok(m.result as never); }
      }
      for (const w of waiting.values()) w.no(new Error(`${name} berhenti`));
    })();
    let id = 0;
    const call = <T>(cmd: string, arg?: unknown) => new Promise<T>((ok, no) => { waiting.set(++id, { ok, no }); child.stdin.write(`${JSON.stringify({ id, cmd, arg })}\n`); child.stdin.flush(); });
    return { name, call, user: by.owner, stop: () => child.kill() };
  }
  const devices = ["HO", "Owner", "Kasir", "Teknisi"].map(device);
  const [ho, own, till, tech] = devices;
  const result: SimulationResult = { actions: 0, refusedLocally: {}, rejected: {}, discarded: 0, batches: 0 };
  const tally = (into: Record<string, number>, message: string) => { const key = message.replace(/[0-9a-f]{8}-[0-9a-f-]{27}/g, "…").replace(/\d+/g, "#").replace(/"[^"]+"/g, "…"); into[key] = (into[key] ?? 0) + 1; };
  const login = async (d: typeof ho, u: User) => { d.user = u; await d.call("login", u); };
  type Status = { state: string; error?: string; pending: number; rejected: { batchId: string; message: string; kind: string }[]; blocked: { reason: string; userId?: string }[] };
  /** Bring one device online and finish everything its operator would finish. */
  async function settle(d: typeof ho) {
    await d.call("offline", false);
    const original = d.user;
    for (let i = 0; i < 60; i++) {
      const s = await d.call<Status>("sync");
      if (s.pending === 0) { assert.equal(s.state, "idle", `${d.name}: ${s.error}`); if (d.user !== original) { await login(d, original); continue; } return; }
      if (!s.rejected.length) {
        // Work of the previous account is waiting for that account to return.
        assert.ok(d.user !== original || s.blocked.length || i < 5, `${d.name} macet tanpa penjelasan: ${JSON.stringify(s)}`);
        const waiting = staff.find((u) => u !== d.user && s.blocked.some((b) => b.reason === "account" && b.userId === u.id));
        if (waiting) await login(d, waiting);
        continue;
      }
      if (!["owner", "headops"].includes(d.user.role)) { await login(d, by.owner); continue; }
      const r = s.rejected[0]; tally(result.rejected, r.message);
      const x = await d.call<{ how: string }>("resolve", r); if (x.how === "discard") result.discarded++;
    }
    assert.fail(`${d.name} tidak pernah selesai sinkron: ${JSON.stringify(await d.call("sync"))}`);
  }
  try {
    await login(ho, by.headops); await login(own, by.owner); await login(till, by.kasir); await login(tech, by.teknisi);
    for (const d of devices) await d.call("offline", false);
    for (const d of devices) await d.call("sync");
    let s = seed; const dice = () => { s = (s * 48271) % 2147483647; return s / 2147483647; };
    for (let day = 0; day < days; day++) {
      for (const d of devices) await d.call("clock", day * 86_400_000);
      for (let round = 0; round < rounds; round++) {
        for (const d of devices) await d.call("offline", dice() < 0.4);
        const logs = await Promise.all(devices.map((d) => d.call<[string, string][]>("run", { count: actions, skip: [] })));
        for (const log of logs) for (const [action, outcome] of log) { result.actions++; if (outcome !== "ok") tally(result.refusedLocally, `${action}: ${outcome}`); }
        for (const d of devices) if (dice() < 0.6) await settle(d);
        if (dice() < 0.3) { await settle(till); await login(till, till.user === by.kasir ? by.headops : by.kasir); }
      }
      // Usually everyone is synchronised before closing; sometimes not.
      const late = dice() < 0.4 ? (dice() < 0.5 ? tech : till) : undefined;
      for (const d of devices) if (d !== late) await settle(d);
      const midnight = dice() < 0.4;
      if (midnight) for (const d of devices) await d.call("clock", (day + 1) * 86_400_000);
      await ho.call("sync");
      if (midnight) { await ho.call("run", { count: 3, skip: [] }); await settle(ho); }
      await ho.call("close", midnight); await settle(ho);
      for (const d of devices) await settle(d);
      if (!midnight) { // The shop stays open for unpaid work after closing cash.
        const closed = () => Object.entries(result.rejected).filter(([message]) => message.includes("sudah ditutup")).reduce((sum, [, count]) => sum + count, 0);
        const before = closed();
        for (const log of await Promise.all(devices.map((d) => d.call<[string, string][]>("run", { count: 6, skip: [] })))) for (const [action, outcome] of log) { result.actions++; if (outcome !== "ok") tally(result.refusedLocally, `${action}: ${outcome}`); }
        for (const d of devices) await settle(d);
        assert.equal(closed(), before, "perangkat tidak tahu kas sudah ditutup");
      }
    }
    for (const d of devices) await settle(d);
    for (const d of devices) await d.call("sync");
    await verify(pg, rpc, devices);
    result.batches = batches;
    return result;
  } finally { for (const d of devices) d.stop(); server.stop(true); await pg.close(); }
}

type Device = { name: string; user: User; call: <T>(cmd: string, arg?: unknown) => Promise<T> };
async function verify(pg: PGlite, rpc: (a: string, f: string, x: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }>, devices: Device[]) {
  const rows = async <T>(sql: string) => (await pg.query<T>(sql)).rows;
  const problems: string[] = [];
  const check = (ok: boolean, message: string) => { if (!ok) problems.push(message); };

  // Every device shows what the server holds for its role.
  for (const d of devices) {
    const dump = await d.call<Record<string, Record<string, unknown>[]> & { outbox: number; expected: number }>("dump");
    check(dump.outbox === 0, `${d.name}: antrean tersisa ${dump.outbox}`);
    for (const table of ["customers", "parts", "units", "tickets", "cash", "dayCloses", "corrections"]) {
      const local = new Map(dump[table].map((row) => [String(row.id ?? row.dayKey), row])); const seen = new Set<string>();
      for (let after: string | null = null; ;) {
        const page = await rpc(d.user.id, "sync_page", { p_table: M[table].remote, p_after: after, p_limit: 200 }); if (page.error) throw new Error(page.error.message);
        const data = page.data as { rows: Record<string, unknown>[]; next: string | null };
        for (const row of data.rows) {
          const want = JSON.parse(JSON.stringify({ ...M[table].toLocal(row), _version: row.revision })) as Record<string, unknown>; const key = String(want.id ?? want.dayKey); seen.add(key);
          const have = local.get(key);
          for (const field of new Set([...Object.keys(want), ...Object.keys(have ?? {})])) if (!Bun.deepEquals(have?.[field], want[field])) check(false, `${d.name} ${table}/${key}.${field}: perangkat ${JSON.stringify(have?.[field])} server ${JSON.stringify(want[field])}`);
        }
        after = data.next; if (!after) break;
      }
      if (["owner", "headops"].includes(d.user.role)) for (const key of local.keys()) check(seen.has(key), `${d.name} ${table}/${key} tidak ada di server`);
    }
    if (["owner", "headops"].includes(d.user.role)) {
      const [{ v }] = await rows<{ v: number }>(`select (coalesce((select counted from day_closes order by closed_at desc limit 1),0)+coalesce(sum(case when type='in' then amount else -amount end),0))::float8 v from cash_entries where not voided and method='tunai' and at>coalesce((select closed_at from day_closes order by closed_at desc limit 1),'-infinity')`);
      check(dump.expected === v, `${d.name}: saldo laci ${dump.expected}, seharusnya ${v}`);
    }
  }
  for (const d of devices) if (["owner", "headops"].includes(d.user.role)) await d.call("backup");
  // Stock quantity: opening and purchases, minus sales and services, plus counts.
  for (const p of await rows<{ nama: string; stok: number; want: number }>(`select nama,stok::int,(
      coalesce((select sum((meta->'purchase'->>'qty')::int) from cash_entries where ref_id=p.id and category='restok_part' and type='out'),0)
      -coalesce((select sum((meta->>'qty')::int) from cash_entries where ref_id=p.id and category='jual_aksesoris' and not voided),0)
      -coalesce((select sum((x->>'qty')::int) from tickets t cross join lateral jsonb_array_elements(t.parts_used) x where x->>'partId'=p.id::text),0)
      +coalesce((select sum(qty) from test.gifts g where g.part=p.id::text),0)
      +coalesce((select sum(stok1-stok0) from test.moves m where m.part=p.id and m.tx in (select tx from test.counts)),0))::int want from parts p`))
    check(p.stok === p.want && p.stok >= 0, `stok ${p.nama}: ${p.stok}, seharusnya ${p.want}`);
  // Service: what was billed equals what was paid plus what is still owed.
  for (const t of await rows<{ no_nota: string; status: string; total: number; paid: number; dp: number; dps: number; piutang: number }>(`select no_nota,status,dp::float8,coalesce(piutang,0)::float8 piutang,
      (case when harga_final then biaya_jasa else estimasi end+coalesce((select sum((x->>'harga')::bigint*(x->>'qty')::int) from jsonb_array_elements(parts_used) x),0))::float8 total,
      coalesce((select sum(case when type='in' then amount else -amount end) from cash_entries where ref_id=t.id and category='servis' and not voided),0)::float8 paid,
      coalesce((select sum(amount) from cash_entries where ref_id=t.id and not voided and meta->>'paymentKind'='dp'),0)::float8 dps from tickets t`)) {
    check(t.dp === t.dps, `nota ${t.no_nota}: DP ${t.dp}, kas DP ${t.dps}`);
    if (t.status === "diambil") check(t.piutang === Math.max(0, t.total - t.paid), `nota ${t.no_nota}: total ${t.total}, dibayar ${t.paid}, piutang ${t.piutang}`);
    else check(t.piutang === 0, `nota ${t.no_nota} ${t.status} masih berpiutang`);
    check(t.paid >= 0, `nota ${t.no_nota}: kas neto minus`);
  }
  // Goods bought for one ticket: their cost is exactly what the till paid, and
  // whatever left the ticket is matched by money back or by stock.
  for (const x of await rows<{ no_nota: string; cost: number; paid: number }>(`select no_nota,(x->>'modal')::float8*(x->>'qty')::int cost,(select coalesce(sum(case when voided then 0 else amount end),-1) from cash_entries where meta->>'khusus'=x->>'id')::float8 paid from tickets t cross join lateral jsonb_array_elements(t.parts_used) x where x ? 'khusus'`)) check(x.cost === x.paid, `nota ${x.no_nota}: modal khusus ${x.cost}, kas ${x.paid}`);
  const [specials] = await rows<{ bought: number; held: number; back: number; moved: number }>(`select (select count(*) from cash_entries where meta->>'khusus' is not null)::int bought,(select count(*) from tickets t cross join lateral jsonb_array_elements(t.parts_used) x where x ? 'khusus')::int held,(select count(*) from cash_entries where meta->>'khususRefund' is not null)::int back,(select count(*) from test.gifts)::int moved`);
  check(specials.bought >= specials.held + specials.back + specials.moved, `barang khusus tidak seimbang ${JSON.stringify(specials)}`);
  // Every simulated claim falls inside the warranty, so its parts are free.
  for (const t of await rows<{ no_nota: string; harga: number }>("select no_nota,(x->>'harga')::float8 harga from tickets t cross join lateral jsonb_array_elements(t.parts_used) x where garansi_dari is not null")) check(t.harga === 0, `klaim garansi ${t.no_nota} menagih part ${t.harga}`);
  // Phones: one purchase each; sold exactly when sales exceed returns by one.
  for (const u of await rows<{ kode: string; status: string; beli: number; modal: number; jual: number; retur: number; sold: number; last: number }>(`select kode,status,harga_beli::float8 modal,sold_price::float8 sold,
      (select sum(amount) from cash_entries where ref_id=u.id and category='beli_unit' and not voided)::float8 beli,(select count(*) from cash_entries where ref_id=u.id and category='jual_unit' and not voided)::int jual,(select count(*) from cash_entries where ref_id=u.id and category='retur_unit')::int retur,
      (select amount from cash_entries where ref_id=u.id and category='jual_unit' order by at desc limit 1)::float8 last from units u`)) {
    check(u.beli === u.modal, `unit ${u.kode}: modal ${u.modal}, kas ${u.beli}`);
    check(u.jual - u.retur === (u.status === "terjual" ? 1 : 0), `unit ${u.kode} ${u.status}: jual ${u.jual}, retur ${u.retur}`);
    if (u.status === "terjual") check(u.sold === u.last, `unit ${u.kode}: harga jual ${u.sold}, kas ${u.last}`);
  }
  // Profit: cash earned, plus goods still held, minus goods found or lost by counting.
  const months = (await rows<{ m: string }>("select distinct to_char(day_key,'YYYY-MM') m from cash_entries order by 1")).map((r) => r.m);
  const [a, b] = await Promise.all(devices.slice(0, 2).map((d) => d.call<MonthlyReport[]>("report", months)));
  check(Bun.deepEquals(a, b), "laporan HO dan Owner berbeda");
  const [f] = await rows<{ net: number; parts: number; units: number; wip: number; counted: number; slack: number }>(`select
      (select coalesce(sum(case when type='in' then amount else -amount end),0) from cash_entries where not voided and category not in ('prive','modal_masuk','lainnya'))::float8 net,
      (select coalesce(sum(stok*harga_modal),0) from parts)::float8 parts,(select coalesce(sum(harga_beli),0) from units where status='stok')::float8 units,
      (select coalesce(sum((x->>'modal')::bigint*(x->>'qty')::int),0) from tickets t cross join lateral jsonb_array_elements(t.parts_used) x where t.status not in ('diambil','batal'))::float8 wip,
      (select coalesce(sum((stok1-stok0)*modal0),0) from test.moves where tx in (select tx from test.counts))::float8 counted,
      (select coalesce(sum(stok1),0)/2.0+1 from test.moves where modal0<>modal1)::float8 slack`);
  const profit = a.reduce((sum, r) => sum + r.laba, 0); const want = f.net + f.parts + f.units + f.wip - f.counted;
  check(Math.abs(profit - want) <= f.slack, `laba ${profit}, seharusnya ${want} (toleransi pembulatan ${f.slack})`);
  assert.deepEqual(problems.slice(0, 25), [], `${problems.length} ketidakcocokan`);
}

if (import.meta.main) {
  const [first = "1", last = first, rounds = "4", actions = "12"] = process.argv.slice(2);
  for (let seed = Number(first); seed <= Number(last); seed++) {
    const start = Date.now();
    try { const r = await simulate(seed, { rounds: Number(rounds), actions: Number(actions) }); console.log(`seed ${seed} OK ${Date.now() - start}ms`, JSON.stringify(r, null, 1)); }
    catch (error) { console.log(`seed ${seed} GAGAL ${Date.now() - start}ms\n${(error as Error).message}`.slice(0, 4500)); }
  }
}
