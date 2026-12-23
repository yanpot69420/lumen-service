-- Lumen Service — skema PostgreSQL untuk Supabase
-- =================================================
-- Arsitektur: ONLINE + ANTREAN OFFLINE.
--   Supabase = sumber kebenaran. Aplikasi menyimpan cache + antrean tulis di
--   IndexedDB (Dexie) lokal, lalu mendorongnya ke sini saat online.
--
-- Instalasi BARU saja. Database yang sudah berisi data memakai file migrasi
-- supabase/migrations/202610200001_integrity.sql, bukan menjalankan ulang file ini.
--   Supabase Dashboard → SQL Editor → tempel seluruh file ini → Run.
--
-- Catatan foto: blob TIDAK disimpan di database. Foto diunggah ke Supabase
-- Storage (bucket privat "photos"); tabel photos hanya menyimpan path-nya.

-- ============================================================
-- 1. TABEL
-- ============================================================

create table users (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  username text unique not null,
  role text not null check (role in ('owner','headops','kasir','teknisi')),
  pin_hash text not null,
  pin_ver int not null default 2,
  salt text not null,
  recovery_hash text,
  recovery_salt text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table settings (
  key text primary key,
  value text not null
);

create table tickets (
  id uuid primary key default gen_random_uuid(),
  no_nota text unique not null,
  garansi_dari uuid references tickets(id),
  piutang bigint not null default 0,
  customer_name text not null,
  phone text not null default '',
  brand text not null,
  model text not null default '',
  keluhan text not null,
  kelengkapan text[] not null default '{}',
  estimasi bigint not null default 0,
  biaya_jasa bigint not null default 0,
  dp bigint not null default 0,
  status text not null default 'masuk'
    check (status in ('masuk','dicek','konfirmasi','dikerjakan','selesai','diambil','batal')),
  history jsonb not null default '[]',
  parts_used jsonb not null default '[]',
  created_by uuid not null references users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index tickets_status_idx on tickets(status);
create index tickets_created_idx on tickets(created_at desc);
create index tickets_phone_idx on tickets(phone);

create table units (
  id uuid primary key default gen_random_uuid(),
  kode text unique not null,
  brand text not null,
  model text not null default '',
  varian text not null default '',
  imei text not null,
  kondisi text not null default '',
  harga_beli bigint not null,
  harga_jual bigint not null default 0,
  status text not null default 'stok' check (status in ('stok','terjual')),
  seller_name text not null,
  seller_phone text not null default '',
  garansi_hari int not null default 7,
  bought_at timestamptz not null default now(),
  sold_at timestamptz,
  sold_price bigint,
  buyer_name text,
  buyer_phone text,
  created_by uuid not null references users(id)
);
create index units_imei_idx on units(imei);
create index units_status_idx on units(status);
create index units_bought_idx on units(bought_at desc);

create table parts (
  id uuid primary key default gen_random_uuid(),
  nama text not null,
  kategori text not null check (kategori in ('sparepart','aksesoris')),
  stok int not null default 0,
  harga_modal bigint not null default 0,
  harga_jual bigint not null default 0,
  min_stok int not null default 1
);

create table cash_entries (
  id uuid primary key default gen_random_uuid(),
  at timestamptz not null default now(),
  day_key date not null,
  type text not null check (type in ('in','out')),
  category text not null,
  method text not null default 'tunai' check (method in ('tunai','qris','transfer')),
  amount bigint not null,
  note text not null default '',
  ref_type text,
  ref_id uuid,
  meta jsonb,
  by_user uuid not null references users(id),
  by_name text not null,
  locked boolean not null default false,
  voided boolean not null default false
);
create index cash_day_idx on cash_entries(day_key);
create index cash_at_idx on cash_entries(at desc);

create table day_closes (
  day_key date primary key,
  expected bigint not null,
  counted bigint not null,
  selisih bigint not null,
  note text not null default '',
  closed_by uuid not null references users(id),
  closed_by_name text not null,
  closed_at timestamptz not null default now()
);

create table corrections (
  id uuid primary key default gen_random_uuid(),
  at timestamptz not null default now(),
  entity text not null,
  entity_id uuid not null,
  reason text not null,
  before_data jsonb not null,
  after_data jsonb not null,
  requested_by uuid not null references users(id),
  requested_by_name text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  decided_by uuid references users(id),
  decided_by_name text,
  decided_at timestamptz
);
create index corrections_status_idx on corrections(status);

create table audit_log (
  id uuid primary key default gen_random_uuid(),
  at timestamptz not null default now(),
  user_id uuid not null references users(id),
  user_name text not null,
  action text not null,
  entity text not null,
  entity_id text not null,
  summary text not null
);
create index audit_at_idx on audit_log(at desc);

create table photos (
  id uuid primary key default gen_random_uuid(),
  ref_type text not null check (ref_type in ('ticket','unit','unit-ktp')),
  ref_id uuid not null,
  path text not null,          -- lokasi objek di Storage bucket "photos"
  created_at timestamptz not null default now()
);
create index photos_ref_idx on photos(ref_type, ref_id);


-- Apply once to an existing Lumen database, before deploying the matching app.
-- Existing records and PIN hashes are preserved. No business table is cleared.
begin;
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

alter table public.users add column if not exists auth_id uuid unique references auth.users(id);
alter table public.users add column if not exists has_recovery boolean not null default false;
create table if not exists private.staff_credentials (
  user_id uuid primary key references public.users(id), pin_hash text not null,
  pin_ver integer not null default 2, salt text not null, recovery_hash text, recovery_salt text
);
do $$ begin
  if exists (select 1 from information_schema.columns where table_schema='public' and table_name='users' and column_name='pin_hash') then
    execute 'insert into private.staff_credentials select id,pin_hash,pin_ver,salt,recovery_hash,recovery_salt from public.users on conflict (user_id) do nothing';
    execute 'update public.users set has_recovery = recovery_hash is not null';
  end if;
end $$;
alter table public.users drop column if exists pin_hash, drop column if exists pin_ver,
  drop column if exists salt, drop column if exists recovery_hash, drop column if exists recovery_salt;
update public.users u set auth_id=a.id from auth.users a where a.email=u.id::text||'@lumen.local' and u.auth_id is null;
alter table public.tickets add column if not exists harga_final boolean not null default false;
update public.tickets set harga_final=true where biaya_jasa>0;
alter table public.photos add column if not exists deleted boolean not null default false;

do $$ declare t text; p record; begin
  foreach t in array array['users','settings','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos'] loop
    execute format('alter table public.%I add column if not exists revision bigint not null default 1',t);
    execute format('alter table public.%I enable row level security',t);
    for p in select policyname from pg_policies where schemaname='public' and tablename=t loop
      execute format('drop policy %I on public.%I',p.policyname,t);
    end loop;
    execute format('revoke all on public.%I from anon,authenticated',t);
    execute format('grant all on public.%I to service_role',t);
  end loop;
end $$;
drop view if exists public.public_catalog;
drop view if exists public.public_ticket_status;

create table if not exists private.applied_batches (
  id uuid primary key, actor_id uuid not null references public.users(id), fingerprint text not null,
  result jsonb not null, applied_at timestamptz not null default now()
);
create table if not exists private.auth_attempts (
  key text primary key, attempts integer not null, expires_at timestamptz not null
);

create or replace function private.actor() returns public.users
language plpgsql security definer set search_path='' as $$
declare u public.users;
begin
  select * into u from public.users where auth_id=auth.uid() and active;
  if not found then raise exception 'Staf tidak aktif atau sesi tidak terhubung' using errcode='42501'; end if;
  if not exists (select 1 from auth.sessions s where s.id=(auth.jwt()->>'session_id')::uuid and s.user_id=u.auth_id) then
    raise exception 'Sesi telah berakhir; silakan masuk lagi' using errcode='42501';
  end if;
  return u;
end $$;

create or replace function private.visible_row(t text,r jsonb,staff_role text) returns jsonb
language plpgsql immutable set search_path='' as $$
begin
  if t='users' then return r-'auth_id'; end if;
  if staff_role in ('owner','headops') then return r; end if;
  if t='units' then return r||jsonb_build_object('harga_beli',0,'seller_name','','seller_phone',''); end if;
  if t='parts' then return r||jsonb_build_object('harga_modal',0); end if;
  if t='cash_entries' then return r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||'{"modal":0}'::jsonb); end if;
  if t='tickets' then
    return r||jsonb_build_object('parts_used',(select coalesce(jsonb_agg(p||'{"modal":0}'::jsonb),'[]') from jsonb_array_elements(r->'parts_used') p));
  end if;
  return r;
end $$;

create or replace function public.sync_page(p_table text,p_after text default null,p_limit integer default 200) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); pk text; condition text:='true'; rows jsonb; lim integer:=least(greatest(p_limit,1),200);
begin
  if p_table<>all(array['users','settings','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) then raise exception 'Bukan tabel sinkronisasi'; end if;
  pk:=case p_table when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
  if p_table='settings' then condition:=$q$key in ('storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates')$q$; end if;
  if p_table='audit_log' and u.role<>'owner' then condition:='false'; end if;
  if p_table='day_closes' and u.role not in ('owner','headops') then condition:='false'; end if;
  if p_table='cash_entries' and u.role not in ('owner','headops') then
    condition:=case when u.role='kasir' then format('by_user=%L::uuid and category in (''servis'',''jual_unit'',''jual_aksesoris'')',u.id) else 'false' end;
  end if;
  if p_table='corrections' and u.role not in ('owner','headops') then condition:=format('requested_by=%L::uuid',u.id); end if;
  if p_table='photos' and u.role not in ('owner','headops') then condition:='ref_type<>''unit-ktp'''; end if;
  execute format('select coalesce(jsonb_agg(private.visible_row($3,to_jsonb(r),$4)),''[]'') from (select * from public.%I where (%s) and ($1 is null or %I::text>$1) order by %I::text limit $2) r',p_table,condition,pk,pk)
    into rows using p_after,lim,p_table,u.role;
  return jsonb_build_object('rows',rows,'next',case when jsonb_array_length(rows)=lim then rows->(lim-1)->>pk else null end);
end $$;

create or replace function private.valid_imei(value text) returns boolean
language plpgsql immutable set search_path='' as $$
declare total integer:=0; digit integer; n integer;
begin
  if value is null or value !~ '^\d{15}$' then return false; end if;
  for n in 1..15 loop
    digit:=substr(value,n,1)::integer;
    if n%2=0 then digit:=digit*2; if digit>9 then digit:=digit-9; end if; end if;
    total:=total+digit;
  end loop;
  return total%10=0;
end $$;

create or replace function public.apply_changes(p_batch_id uuid,p_changes jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); receipt private.applied_batches; c jsonb; r jsonb; old jsonb; old_rows jsonb:='{}';
  t text; k text; pk text; rev bigint; cols text; updates text; result jsonb:='[]'; item jsonb; original jsonb; part jsonb; parts jsonb;
  next_status text; delta numeric; used numeric; total numeric; paid numeric; previous_dp numeric;
begin
  perform pg_advisory_xact_lock(73801946);
  if jsonb_typeof(p_changes)<>'array' or jsonb_array_length(p_changes)=0 or jsonb_array_length(p_changes)>2000 then raise exception 'Ukuran transaksi tidak valid'; end if;
  select * into receipt from private.applied_batches where id=p_batch_id;
  if found then
    if receipt.actor_id<>u.id or receipt.fingerprint<>md5(p_changes::text) then raise exception 'Identitas transaksi sudah digunakan'; end if;
    return receipt.result;
  end if;
  if (select count(*) from jsonb_array_elements(p_changes))<>(select count(distinct (x->>'table',x->>'key')) from jsonb_array_elements(p_changes) x) then raise exception 'Baris transaksi duplikat'; end if;
  -- Validate all versions under the same lock before changing ANY table.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key';
    if t<>all(array['settings','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) or t is null then raise exception 'Tabel tidak diizinkan'; end if;
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    execute format('select to_jsonb(r) from public.%I r where %I::text=$1 for update',t,pk) into old using k;
    if coalesce((old->>'revision')::bigint,0)<>coalesce((c->>'expected_version')::bigint,-1) then raise exception 'Konflik pada %/%; data lokal tetap disimpan untuk diperiksa',t,k using errcode='40001'; end if;
    old_rows:=jsonb_set(old_rows,array[t||':'||k],coalesce(old,'null'));
  end loop;
  -- Write the graph in FK order, not client order.
  for c in select x from jsonb_array_elements(p_changes) x order by array_position(array['settings','parts','units','tickets','cash_entries','day_closes','corrections','audit_log','photos'],x->>'table') loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=nullif(c->'row','null');
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    if r is null then
      if t<>'photos' or old is null or u.role not in ('owner','headops') then raise exception 'Penghapusan tidak diizinkan'; end if;
      r:=old||'{"deleted":true}'::jsonb;
    end if;
    execute format('select to_jsonb(jsonb_populate_record(null::public.%I,$1))',t) into r using r;
    if r->>pk is distinct from k then raise exception 'Identitas baris berubah'; end if;
    if t in ('settings','day_closes') and u.role not in ('owner','headops') then raise exception 'Khusus Owner/Head Ops'; end if;
    if t='settings' and k<>all(array['storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates']) then raise exception 'Pengaturan perangkat tidak boleh dikirim'; end if;
    if t in ('audit_log','day_closes') and old is not null then raise exception 'Catatan permanen tidak dapat diubah'; end if;
    if t='units' then
      if (old is null or old->>'imei' is distinct from r->>'imei') and not private.valid_imei(r->>'imei') then raise exception 'IMEI harus 15 digit dan digit cek valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak boleh menjual/membeli unit'; end if;
      if u.role='kasir' then
        if old is null or old->>'status'<>'stok' or r->>'status'<>'terjual' then raise exception 'Kasir hanya boleh menjual unit stok'; end if;
        r:=r||jsonb_build_object('harga_beli',old->'harga_beli','seller_name',old->'seller_name','seller_phone',old->'seller_phone');
        if (r-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) is distinct from (old-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) then raise exception 'Data pembelian unit tidak boleh diubah Kasir'; end if;
      end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id); end if;
      if (r->>'harga_beli')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'garansi_hari')::int<0 then raise exception 'Harga/garansi unit tidak valid'; end if;
    end if;
    if t='parts' then
      if u.role not in ('owner','headops') then
        if old is null then raise exception 'Tidak boleh membuat item stok'; end if;
        r:=r||jsonb_build_object('harga_modal',old->'harga_modal');
        if r-array['stok','revision'] is distinct from old-array['stok','revision'] then raise exception 'Hanya jumlah stok yang dapat berubah'; end if;
      end if;
      if (r->>'stok')::bigint<0 or (r->>'harga_modal')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'min_stok')::bigint<0 then raise exception 'Stok/harga part tidak valid'; end if;
    end if;
    if t='tickets' then
      next_status:=r->>'status';
      if old is null then
        if next_status<>'masuk' then raise exception 'Nota baru harus berstatus masuk'; end if;
        r:=r||jsonb_build_object('created_by',u.id);
      elsif old->>'status'<>next_status then
        if old->>'status' in ('diambil','batal') or not ((old->>'status'='masuk' and next_status='dicek') or (old->>'status'='dicek' and next_status='konfirmasi') or (old->>'status'='konfirmasi' and next_status='dikerjakan') or (old->>'status'='dikerjakan' and next_status='selesai') or (old->>'status'='selesai' and next_status='diambil') or next_status='batal') then raise exception 'Transisi status servis tidak valid'; end if;
      end if;
      if old is not null and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] then raise exception 'Identitas dan estimasi awal nota tidak dapat diubah'; end if;
      if old->>'status' in ('diambil','batal') and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] then raise exception 'Harga/status nota yang sudah ditutup tidak dapat diubah'; end if;
      if u.role='teknisi' and (next_status in ('diambil','batal') or (r->>'dp')::bigint>0 and old is null) then raise exception 'Teknisi tidak boleh menerima pembayaran/pembatalan'; end if;
      if old is not null and old->>'created_by' is distinct from r->>'created_by' then raise exception 'Pembuat nota tidak dapat diubah'; end if;
      parts:='[]';
      for item in select * from jsonb_array_elements(r->'parts_used') loop
        if (item->>'qty')::int<=0 or (item->>'harga')::bigint<0 then raise exception 'Jumlah/harga part tidak valid'; end if;
        select to_jsonb(p) into part from public.parts p where id=(item->>'partId')::uuid;
        if part is null then raise exception 'Part tidak ditemukan'; end if;
        select x into original from jsonb_array_elements(coalesce(old->'parts_used','[]')) x
          where (item->>'id' is not null and x->>'id'=item->>'id') or (item->>'id' is null and x-'modal'=item-'modal') limit 1;
        if original is not null and original-'modal' is distinct from item-'modal' then raise exception 'Part terpakai harus dibatalkan lalu ditambahkan kembali'; end if;
        item:=item||jsonb_build_object('modal',coalesce(original->'modal',part->'harga_modal'));
        if original is null and u.role not in ('owner','headops') and item->'harga'<>part->'harga_jual' then raise exception 'Harga part berbeda dari stok'; end if;
        parts:=parts||jsonb_build_array(item);
      end loop;
      r:=r||jsonb_build_object('parts_used',parts);
      if (r->>'estimasi')::bigint<0 or (r->>'biaya_jasa')::bigint<0 or (r->>'dp')::bigint<0 or (r->>'piutang')::bigint<0 then raise exception 'Nominal servis tidak valid'; end if;
    end if;
    if t='cash_entries' then
      if u.role='teknisi' then raise exception 'Teknisi tidak memiliki akses kas'; end if;
      if old is null then
        if r->>'by_user'<>u.id::text then raise exception 'Masuk sebagai staf pembuat transaksi untuk mengirim antrean ini'; end if;
        if (r->>'amount')::bigint<=0 or r->>'category'<>all(array['servis','jual_unit','retur_unit','jual_aksesoris','beli_unit','restok_part','operasional','prive','modal_masuk','lainnya']) then raise exception 'Transaksi kas tidak valid'; end if;
        if (r->>'day_key')::date<>((r->>'at')::timestamptz at time zone 'Asia/Makassar')::date then raise exception 'Tanggal kas harus mengikuti zona waktu toko'; end if;
        if exists(select 1 from public.day_closes where day_key=(r->>'day_key')::date) then raise exception 'Kas tanggal ini sudah ditutup'; end if;
        if u.role='kasir' and not ((r->>'type'='in' and r->>'category' in ('servis','jual_unit','jual_aksesoris')) or (r->>'type'='out' and r->>'category'='servis')) then raise exception 'Kategori kas tidak diizinkan untuk Kasir'; end if;
        r:=r||jsonb_build_object('by_user',u.id,'by_name',u.name,'locked',false,'voided',false);
        if r->>'category'='jual_unit' then
          select harga_beli into total from public.units where id=(r->>'ref_id')::uuid;
          if total is null then raise exception 'Unit penjualan tidak ditemukan'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total));
        elsif r->>'category'='jual_aksesoris' then
          select harga_modal into total from public.parts where id=(r->>'ref_id')::uuid;
          if total is null or coalesce((r->'meta'->>'qty')::int,0)<=0 then raise exception 'Part penjualan tidak valid'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total*(r->'meta'->>'qty')::int));
        end if;
      elsif old-array['locked','revision'] = r-array['locked','revision'] and (r->>'locked')::boolean then
        if u.role not in ('owner','headops') or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='day_closes' and x->'row'->>'day_key'=r->>'day_key') then raise exception 'Penguncian kas harus melalui tutup kas'; end if;
      else
        if u.role<>'owner' or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='corrections' and x->'row'->>'entity_id'=k and x->'row'->>'status'='approved' and (x->'row'->'after_data'->>'amount')::bigint=(r->>'amount')::bigint and x->'row'->'after_data'->>'note'=r->>'note' and (x->'row'->'after_data'->>'voided')::int=case when (r->>'voided')::boolean then 1 else 0 end) then raise exception 'Perubahan kas wajib melalui koreksi Owner'; end if;
        if old-array['amount','note','voided','meta','revision'] is distinct from r-array['amount','note','voided','meta','revision'] then raise exception 'Koreksi tidak boleh mengubah referensi kas'; end if;
        if r->'meta' is distinct from old->'meta' and not (old->>'category'='servis' and old->>'type'='in' and old->>'note' like 'DP servis %' and old->'meta'->>'paymentKind' is null and r->'meta'=(coalesce(nullif(old->'meta','null'),'{}')||'{"paymentKind":"dp"}'::jsonb)) then raise exception 'Snapshot metadata kas tidak boleh diubah'; end if;
      end if;
    end if;
    if t='day_closes' then r:=r||jsonb_build_object('closed_by',u.id,'closed_by_name',u.name); end if;
    if t='corrections' then
      if r->>'entity'<>'cash' or length(trim(r->>'reason'))=0 or (r->'before_data'->>'amount')::bigint<0 or (r->'after_data'->>'amount')::bigint<0 or r->'after_data'->>'voided'<>all(array['0','1']) then raise exception 'Koreksi kas tidak valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak dapat mengajukan koreksi'; end if;
      if old is null then
        r:=r||jsonb_build_object('requested_by',u.id,'requested_by_name',u.name);
        if u.role<>'owner' and r->>'status'<>'pending' then raise exception 'Persetujuan khusus Owner'; end if;
        if u.role='kasir' and not exists(select 1 from public.cash_entries where id=(r->>'entity_id')::uuid and by_user=u.id) then raise exception 'Hanya transaksi sendiri'; end if;
      elsif u.role<>'owner' or old->>'status'<>'pending' or r-array['status','decided_by','decided_by_name','decided_at','revision'] is distinct from old-array['status','decided_by','decided_by_name','decided_at','revision'] then raise exception 'Koreksi tidak dapat diubah'; end if;
      if r->>'status'<>'pending' then r:=r||jsonb_build_object('decided_by',u.id,'decided_by_name',u.name); end if;
    end if;
    if t='audit_log' then
      if r->>'user_id'<>u.id::text then raise exception 'Masuk sebagai staf pembuat antrean sebelum mengirim transaksi'; end if;
      r:=r||jsonb_build_object('user_id',u.id,'user_name',u.name,'at',now());
    end if;
    if t='photos' then
      if r->>'ref_type'='ticket' and not exists(select 1 from public.tickets where id=(r->>'ref_id')::uuid) then raise exception 'Nota foto tidak ditemukan'; end if;
      if r->>'ref_type' in ('unit','unit-ktp') and not exists(select 1 from public.units where id=(r->>'ref_id')::uuid) then raise exception 'Unit foto tidak ditemukan'; end if;
      if r->>'ref_type'='unit-ktp' and u.role not in ('owner','headops') then raise exception 'KTP khusus Owner/Head Ops'; end if;
      if old is null and r->>'path'<>u.auth_id::text||'/'||k||'.jpg' then raise exception 'Lokasi foto tidak sah'; end if;
      if old is not null and r-array['deleted','revision'] is distinct from old-array['deleted','revision'] then raise exception 'Foto bukti tidak dapat diganti'; end if;
    end if;
    rev:=coalesce((old->>'revision')::bigint,0)+1;
    r:=r||jsonb_build_object('revision',rev);
    select string_agg(format('%I',a.attname),','),string_agg(format('%I=excluded.%I',a.attname,a.attname),',') into cols,updates
      from pg_attribute a where a.attrelid=format('public.%I',t)::regclass and a.attnum>0 and not a.attisdropped;
    execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I,$1) on conflict (%I) do update set %s',t,cols,cols,t,pk,updates) using r;
    result:=result||jsonb_build_array(jsonb_build_object('table',t,'key',k,'revision',rev));
  end loop;
  -- Validate relationships after all rows exist; a failure rolls back the graph.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=c->'row';
    if t='units' and old is not null and old->>'status'='stok' and r->>'status'='terjual' then
      if (r->>'sold_price')::bigint<=0 then raise exception 'Harga jual harus positif'; end if;
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='jual_unit' and x->'row'->>'type'='in' and (x->'row'->>'amount')::bigint=(r->>'sold_price')::bigint) then raise exception 'Penjualan unit harus menyertakan kas yang sesuai'; end if;
    end if;
    if t='units' and old is null then
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='beli_unit' and x->'row'->>'type'='out' and (x->'row'->>'amount')::bigint=(r->>'harga_beli')::bigint) then raise exception 'Pembelian unit harus menyertakan kas keluar'; end if;
    end if;
    if t='parts' and old is not null and u.role not in ('owner','headops') then
      delta:=(old->>'stok')::bigint-(r->>'stok')::bigint; used:=0;
      for item in select * from jsonb_array_elements(p_changes) where value->>'table'='tickets' loop
        select coalesce(sum((p->>'qty')::int),0) into total from jsonb_array_elements(item->'row'->'parts_used') p where p->>'partId'=k;
        select coalesce(sum((p->>'qty')::int),0) into previous_dp from jsonb_array_elements(coalesce(old_rows->('tickets:'||(item->>'key'))->'parts_used','[]')) p where p->>'partId'=k;
        used:=used+total-previous_dp;
      end loop;
      select used+coalesce(sum((x->'row'->'meta'->>'qty')::int),0) into used from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'category'='jual_aksesoris' and x->'row'->>'ref_id'=k;
      if delta<>used then raise exception 'Perubahan stok harus sesuai pemakaian/penjualan'; end if;
    end if;
    if t='tickets' then
      for item in select jsonb_build_object('id',p->>'partId') from jsonb_array_elements(coalesce(r->'parts_used','[]')||coalesce(old->'parts_used','[]')) p group by p->>'partId' loop
        select coalesce(sum((p->>'qty')::int),0) into used from jsonb_array_elements(coalesce(r->'parts_used','[]')) p where p->>'partId'=item->>'id';
        select coalesce(sum((p->>'qty')::int),0) into delta from jsonb_array_elements(coalesce(old->'parts_used','[]')) p where p->>'partId'=item->>'id';
        if used<>delta and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=item->>'id') then raise exception 'Part nota harus menyertakan perubahan stok'; end if;
      end loop;
      select case when harga_final then biaya_jasa else estimasi end+coalesce((select sum((p->>'harga')::bigint*(p->>'qty')::int) from jsonb_array_elements(parts_used) p),0) into total from public.tickets where id=k::uuid;
      select coalesce(sum(case when type='in' then amount else -amount end),0),coalesce(sum(case when type='in' and (meta->>'paymentKind'='dp' or (meta->>'paymentKind' is null and note like 'DP servis %')) then amount else 0 end),0) into paid,previous_dp from public.cash_entries where ref_id=k::uuid and category='servis' and not voided;
      if paid<0 then raise exception 'Refund melebihi penerimaan servis'; end if;
      if r->>'status'='diambil' then update public.tickets set piutang=greatest(0,total-paid),dp=previous_dp where id=k::uuid;
      elsif (r->>'dp')::bigint<>previous_dp then raise exception 'DP harus sesuai penerimaan kas'; end if;
    end if;
    if t='day_closes' then
      if (r->>'counted')::bigint<0 then raise exception 'Jumlah uang fisik tidak boleh negatif'; end if;
      select coalesce((select counted from public.day_closes where day_key<>k::date order by closed_at desc limit 1),0)
        +coalesce(sum(case when type='in' then amount else -amount end),0) into total
        from public.cash_entries where not voided and method='tunai'
          and at>coalesce((select closed_at from public.day_closes where day_key<>k::date order by closed_at desc limit 1),'-infinity'::timestamptz)
          and at<=(r->>'closed_at')::timestamptz;
      if total<>(r->>'expected')::bigint or (r->>'selisih')::bigint<>(r->>'counted')::bigint-total then raise exception 'Saldo tutup kas berbeda dari jurnal server'; end if;
    end if;
    if t='cash_entries' and old is null and u.role='kasir' then
      if r->>'category'='servis' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=r->>'ref_id') then raise exception 'Pembayaran harus menyertakan nota'; end if;
      if r->>'category'='jual_unit' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units' and x->>'key'=r->>'ref_id' and x->'row'->>'status'='terjual') then raise exception 'Penjualan harus menyertakan unit'; end if;
      if r->>'category'='jual_aksesoris' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Penjualan harus menyertakan stok'; end if;
    end if;
  end loop;
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) values(u.id,u.name,'cloud-commit','sistem',p_batch_id::text,'Transaksi atomik: '||(select string_agg(x->>'table'||'/'||(x->>'key'),', ') from jsonb_array_elements(p_changes) x));
  insert into private.applied_batches(id,actor_id,fingerprint,result) values(p_batch_id,u.id,md5(p_changes::text),result);
  return result;
end $$;

revoke all on function public.sync_page(text,text,integer), public.apply_changes(uuid,jsonb) from public,anon;
grant execute on function public.sync_page(text,text,integer), public.apply_changes(uuid,jsonb) to authenticated;
revoke all on all tables in schema private from public,anon,authenticated;
revoke all on all functions in schema private from public,anon,authenticated;
commit;

begin;
create or replace function public.auth_allow(p_key text,p_limit integer,p_seconds integer default 900) returns boolean
language plpgsql security definer set search_path='' as $$
declare n integer;
begin
  delete from private.auth_attempts where expires_at<now()-interval '1 day';
  insert into private.auth_attempts(key,attempts,expires_at) values(p_key,1,now()+make_interval(secs=>p_seconds))
    on conflict(key) do update set attempts=case when private.auth_attempts.expires_at<=now() then 1 else least(private.auth_attempts.attempts+1,100000) end,
      expires_at=case when private.auth_attempts.expires_at<=now() then now()+make_interval(secs=>p_seconds) else private.auth_attempts.expires_at end
    returning attempts into n;
  return n<=p_limit;
end $$;
create or replace function public.auth_lookup(p_username text) returns jsonb
language sql security definer set search_path='' as $$
  select to_jsonb(c)||to_jsonb(u) from public.users u join private.staff_credentials c on c.user_id=u.id where u.username=p_username
$$;
create or replace function public.auth_upgrade(p_user_id uuid,p_expected text,p_hash text) returns void
language sql security definer set search_path='' as $$
  update private.staff_credentials set pin_hash=p_hash,pin_ver=2 where user_id=p_user_id and pin_hash=p_expected and pin_ver=1
$$;
create or replace function public.bootstrap_store(p_store jsonb,p_users jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare p jsonb; owner_id uuid;
begin
  perform pg_advisory_xact_lock(73801946);
  if exists(select 1 from public.users) then raise exception 'Toko sudah di-setup'; end if;
  if jsonb_array_length(p_users)<>2 or (select count(*) from jsonb_array_elements(p_users) x where x->>'role'='owner')<>1 or (select count(*) from jsonb_array_elements(p_users) x where x->>'role'='headops')<>1 then raise exception 'Setup memerlukan Owner dan Head Ops'; end if;
  for p in select * from jsonb_array_elements(p_users) loop
    insert into public.users(id,name,username,role,active,has_recovery) values((p->>'id')::uuid,p->>'name',p->>'username',p->>'role',true,p->>'recovery_hash' is not null);
    insert into private.staff_credentials(user_id,pin_hash,pin_ver,salt,recovery_hash,recovery_salt) values((p->>'id')::uuid,p->>'pin_hash',2,p->>'salt',p->>'recovery_hash',p->>'recovery_salt');
    if p->>'role'='owner' then owner_id:=(p->>'id')::uuid; end if;
  end loop;
  insert into public.settings(key,value) values('storeName',p_store->>'name'),('storePhone',coalesce(p_store->>'phone',''));
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) select id,name,'setup','sistem','-','Setup awal: Owner dan Head Ops' from public.users where id=owner_id;
  return owner_id;
end $$;
create or replace function public.auth_recover(p_user_id uuid,p_expected text,p_hash text,p_salt text) returns void
language plpgsql security definer set search_path='' as $$
begin
  update private.staff_credentials set pin_hash=p_hash,salt=p_salt,pin_ver=2,recovery_hash=null,recovery_salt=null where user_id=p_user_id and recovery_hash=p_expected;
  if not found then raise exception 'Kode pemulihan sudah dipakai atau tidak valid'; end if;
  update public.users set has_recovery=false,revision=revision+1 where id=p_user_id and active;
  delete from auth.sessions where user_id=(select auth_id from public.users where id=p_user_id);
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) select id,name,'pulihkan-pin','pengguna',id::text,'PIN dipulihkan; kode sekali pakai dinonaktifkan' from public.users where id=p_user_id;
end $$;
create or replace function public.manage_staff(p_actor_auth uuid,p_target uuid,p_profile jsonb default null,p_credentials jsonb default null,p_session uuid default null) returns void
language plpgsql security definer set search_path='' as $$
declare actor public.users; target public.users;
begin
  select * into actor from public.users where auth_id=p_actor_auth and active and role='owner';
  if not found then raise exception 'Pengelolaan staf khusus Owner' using errcode='42501'; end if;
  if not exists(select 1 from auth.sessions where id=p_session and user_id=p_actor_auth) then raise exception 'Sesi Owner sudah berakhir' using errcode='42501'; end if;
  select * into target from public.users where id=p_target for update;
  if p_profile is not null then
    if target.id is null then
      if p_profile->>'role'<>all(array['headops','kasir','teknisi']) then raise exception 'Peran tidak valid'; end if;
      insert into public.users(id,name,username,role,active) values(p_target,p_profile->>'name',p_profile->>'username',p_profile->>'role',true);
    else
      if p_target=actor.id and p_profile->>'active'='false' then raise exception 'Owner tidak dapat menonaktifkan dirinya'; end if;
      update public.users set active=coalesce((p_profile->>'active')::boolean,active),revision=revision+1 where id=p_target;
    end if;
  end if;
  if p_credentials is not null then
    if p_credentials ? 'pin_hash' then
      insert into private.staff_credentials(user_id,pin_hash,salt,pin_ver) values(p_target,p_credentials->>'pin_hash',p_credentials->>'salt',2)
      on conflict(user_id) do update set pin_hash=excluded.pin_hash,salt=excluded.salt,pin_ver=2;
      delete from auth.sessions where user_id=(select auth_id from public.users where id=p_target);
    end if;
    if p_credentials ? 'recovery_hash' then
      update private.staff_credentials set recovery_hash=p_credentials->>'recovery_hash',recovery_salt=p_credentials->>'recovery_salt' where user_id=p_target;
      update public.users set has_recovery=true,revision=revision+1 where id=p_target;
    end if;
  end if;
  if p_profile->>'active'='false' then delete from auth.sessions where user_id=target.auth_id; end if;
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) values(actor.id,actor.name,'kelola-staf','pengguna',p_target::text,'Data akses staf diperbarui oleh Owner');
end $$;
revoke all on function public.auth_allow(text,integer,integer),public.auth_lookup(text),public.auth_upgrade(uuid,text,text),public.bootstrap_store(jsonb,jsonb),public.auth_recover(uuid,text,text,text),public.manage_staff(uuid,uuid,jsonb,jsonb,uuid) from public,anon,authenticated;
grant execute on function public.auth_allow(text,integer,integer),public.auth_lookup(text),public.auth_upgrade(uuid,text,text),public.bootstrap_store(jsonb,jsonb),public.auth_recover(uuid,text,text,text),public.manage_staff(uuid,uuid,jsonb,jsonb,uuid) to service_role;

-- Private bucket: uploads belong to the authenticated staff; reads require a
-- committed, non-deleted metadata row and the correct business permission.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('photos','photos',false,5242880,array['image/jpeg','image/png','image/webp'])
  on conflict(id) do update set public=false,file_size_limit=5242880,allowed_mime_types=excluded.allowed_mime_types;
create or replace function private.can_read_photo(p_path text) returns boolean
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor();
begin
  return exists(select 1 from public.photos p where path=p_path and not deleted and (ref_type<>'unit-ktp' or u.role in ('owner','headops')));
end $$;
create or replace function private.can_upload_photo(p_path text) returns boolean
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor();
begin return split_part(p_path,'/',1)=u.auth_id::text and p_path ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'; end $$;
drop policy if exists lumen_photo_read on storage.objects;
drop policy if exists lumen_photo_upload on storage.objects;
create policy lumen_photo_read on storage.objects for select to authenticated using(bucket_id='photos' and private.can_read_photo(name));
create policy lumen_photo_upload on storage.objects for insert to authenticated with check(bucket_id='photos' and private.can_upload_photo(name));
-- Helpers can be called through these policies; no private tables are exposed.
grant usage on schema private to authenticated;
grant execute on function private.can_read_photo(text),private.can_upload_photo(text) to authenticated;
commit;

begin;
create or replace function public.read_public(p_action text,p_payload jsonb default '{}') returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb; rows jsonb; t public.tickets; total bigint;
begin
  if p_action='profile' then
    select jsonb_object_agg(key,value) into result from public.settings where key in ('storeName','storeTagline','storeAddress','storePhone','storeHours');
    return coalesce(result,'{}');
  elsif p_action='catalog' then
    select coalesce(jsonb_agg(jsonb_build_object('kode',r.kode,'brand',r.brand,'model',r.model,'varian',r.varian,'kondisi',r.kondisi,'hargaJual',r.harga_jual,'garansiHari',r.garansi_hari,
      'photoPath',(select p.path from public.photos p where p.ref_type='unit' and p.ref_id=r.id and not p.deleted order by p.created_at,p.id limit 1))),'[]') into rows
      from (select * from public.units where status='stok' and harga_jual>0 and (p_payload->>'after' is null or kode>p_payload->>'after') order by kode limit 24) r;
    return jsonb_build_object('rows',rows,'next',case when jsonb_array_length(rows)=24 then rows->23->>'kode' else null end);
  elsif p_action='status' then
    if coalesce(p_payload->>'suffix','') !~ '^\d{4}$' or length(coalesce(p_payload->>'nota',''))>100 then return 'null'; end if;
    select * into t from public.tickets where no_nota=upper(trim(p_payload->>'nota')) and right(regexp_replace(phone,'\D','','g'),4)=p_payload->>'suffix' and length(regexp_replace(phone,'\D','','g'))>=8;
    if not found then return 'null'; end if;
    total:=(case when t.harga_final then t.biaya_jasa else t.estimasi end)+(select coalesce(sum((p->>'harga')::bigint*(p->>'qty')::int),0) from jsonb_array_elements(t.parts_used) p);
    return jsonb_build_object('noNota',t.no_nota,'brand',t.brand,'model',t.model,'status',t.status,'total',total,'dp',t.dp,
      'sisa',case when t.status='batal' then 0 when t.status='diambil' then t.piutang else greatest(0,total-t.dp) end,
      'history',(select coalesce(jsonb_agg(jsonb_build_object('status',h->>'status','at',h->'at')),'[]') from jsonb_array_elements(t.history) h));
  end if;
  raise exception 'Aksi publik tidak dikenal';
end $$;
revoke all on function public.read_public(text,jsonb) from public,anon,authenticated;
grant execute on function public.read_public(text,jsonb) to service_role;
commit;

-- Allow price confirmation and starting work to commit as one graph.
begin;
create or replace function private.has_confirmed_work_history(previous jsonb,current_row jsonb) returns boolean
language sql immutable set search_path='' as $$
  select coalesce((current_row->>'harga_final')::boolean,false)
    and jsonb_typeof(current_row->'history')='array'
    and jsonb_array_length(current_row->'history')=jsonb_array_length(coalesce(previous->'history','[]'::jsonb))+2
    and current_row->'history'->-2->>'status'='konfirmasi'
    and current_row->'history'->-1->>'status'='dikerjakan'
    and ((current_row->'history') - (jsonb_array_length(current_row->'history')-1) - (jsonb_array_length(current_row->'history')-2))=coalesce(previous->'history','[]'::jsonb);
$$;
revoke all on function private.has_confirmed_work_history(jsonb,jsonb) from public,anon,authenticated;

create or replace function public.apply_changes(p_batch_id uuid,p_changes jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); receipt private.applied_batches; c jsonb; r jsonb; old jsonb; old_rows jsonb:='{}';
  t text; k text; pk text; rev bigint; cols text; updates text; result jsonb:='[]'; item jsonb; original jsonb; part jsonb; parts jsonb;
  next_status text; delta numeric; used numeric; total numeric; paid numeric; previous_dp numeric;
begin
  perform pg_advisory_xact_lock(73801946);
  if jsonb_typeof(p_changes)<>'array' or jsonb_array_length(p_changes)=0 or jsonb_array_length(p_changes)>2000 then raise exception 'Ukuran transaksi tidak valid'; end if;
  select * into receipt from private.applied_batches where id=p_batch_id;
  if found then
    if receipt.actor_id<>u.id or receipt.fingerprint<>md5(p_changes::text) then raise exception 'Identitas transaksi sudah digunakan'; end if;
    return receipt.result;
  end if;
  if (select count(*) from jsonb_array_elements(p_changes))<>(select count(distinct (x->>'table',x->>'key')) from jsonb_array_elements(p_changes) x) then raise exception 'Baris transaksi duplikat'; end if;
  -- Validate all versions under the same lock before changing ANY table.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key';
    if t<>all(array['settings','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) or t is null then raise exception 'Tabel tidak diizinkan'; end if;
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    execute format('select to_jsonb(r) from public.%I r where %I::text=$1 for update',t,pk) into old using k;
    if coalesce((old->>'revision')::bigint,0)<>coalesce((c->>'expected_version')::bigint,-1) then raise exception 'Konflik pada %/%; data lokal tetap disimpan untuk diperiksa',t,k using errcode='40001'; end if;
    old_rows:=jsonb_set(old_rows,array[t||':'||k],coalesce(old,'null'));
  end loop;
  -- Write the graph in FK order, not client order.
  for c in select x from jsonb_array_elements(p_changes) x order by array_position(array['settings','parts','units','tickets','cash_entries','day_closes','corrections','audit_log','photos'],x->>'table') loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=nullif(c->'row','null');
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    if r is null then
      if t<>'photos' or old is null or u.role not in ('owner','headops') then raise exception 'Penghapusan tidak diizinkan'; end if;
      r:=old||'{"deleted":true}'::jsonb;
    end if;
    execute format('select to_jsonb(jsonb_populate_record(null::public.%I,$1))',t) into r using r;
    if r->>pk is distinct from k then raise exception 'Identitas baris berubah'; end if;
    if t in ('settings','day_closes') and u.role not in ('owner','headops') then raise exception 'Khusus Owner/Head Ops'; end if;
    if t='settings' and k<>all(array['storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates']) then raise exception 'Pengaturan perangkat tidak boleh dikirim'; end if;
    if t in ('audit_log','day_closes') and old is not null then raise exception 'Catatan permanen tidak dapat diubah'; end if;
    if t='units' then
      if (old is null or old->>'imei' is distinct from r->>'imei') and not private.valid_imei(r->>'imei') then raise exception 'IMEI harus 15 digit dan digit cek valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak boleh menjual/membeli unit'; end if;
      if u.role='kasir' then
        if old is null or old->>'status'<>'stok' or r->>'status'<>'terjual' then raise exception 'Kasir hanya boleh menjual unit stok'; end if;
        r:=r||jsonb_build_object('harga_beli',old->'harga_beli','seller_name',old->'seller_name','seller_phone',old->'seller_phone');
        if (r-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) is distinct from (old-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) then raise exception 'Data pembelian unit tidak boleh diubah Kasir'; end if;
      end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id); end if;
      if (r->>'harga_beli')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'garansi_hari')::int<0 then raise exception 'Harga/garansi unit tidak valid'; end if;
    end if;
    if t='parts' then
      if u.role not in ('owner','headops') then
        if old is null then raise exception 'Tidak boleh membuat item stok'; end if;
        r:=r||jsonb_build_object('harga_modal',old->'harga_modal');
        if r-array['stok','revision'] is distinct from old-array['stok','revision'] then raise exception 'Hanya jumlah stok yang dapat berubah'; end if;
      end if;
      if (r->>'stok')::bigint<0 or (r->>'harga_modal')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'min_stok')::bigint<0 then raise exception 'Stok/harga part tidak valid'; end if;
    end if;
    if t='tickets' then
      next_status:=r->>'status';
      if old is null then
        if next_status<>'masuk' then raise exception 'Nota baru harus berstatus masuk'; end if;
        r:=r||jsonb_build_object('created_by',u.id);
      elsif old->>'status'<>next_status then
        if old->>'status' in ('diambil','batal') or not ((old->>'status'='masuk' and next_status='dicek') or (old->>'status'='dicek' and next_status='konfirmasi') or (old->>'status'='dicek' and next_status='dikerjakan' and private.has_confirmed_work_history(old,r)) or (old->>'status'='konfirmasi' and next_status='dikerjakan') or (old->>'status'='dikerjakan' and next_status='selesai') or (old->>'status'='selesai' and next_status='diambil') or next_status='batal') then raise exception 'Transisi status servis tidak valid'; end if;
      end if;
      if old is not null and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] then raise exception 'Identitas dan estimasi awal nota tidak dapat diubah'; end if;
      if old->>'status' in ('diambil','batal') and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] then raise exception 'Harga/status nota yang sudah ditutup tidak dapat diubah'; end if;
      if u.role='teknisi' and (next_status in ('diambil','batal') or (r->>'dp')::bigint>0 and old is null) then raise exception 'Teknisi tidak boleh menerima pembayaran/pembatalan'; end if;
      if old is not null and old->>'created_by' is distinct from r->>'created_by' then raise exception 'Pembuat nota tidak dapat diubah'; end if;
      parts:='[]';
      for item in select * from jsonb_array_elements(r->'parts_used') loop
        if (item->>'qty')::int<=0 or (item->>'harga')::bigint<0 then raise exception 'Jumlah/harga part tidak valid'; end if;
        select to_jsonb(p) into part from public.parts p where id=(item->>'partId')::uuid;
        if part is null then raise exception 'Part tidak ditemukan'; end if;
        select x into original from jsonb_array_elements(coalesce(old->'parts_used','[]')) x
          where (item->>'id' is not null and x->>'id'=item->>'id') or (item->>'id' is null and x-'modal'=item-'modal') limit 1;
        if original is not null and original-'modal' is distinct from item-'modal' then raise exception 'Part terpakai harus dibatalkan lalu ditambahkan kembali'; end if;
        item:=item||jsonb_build_object('modal',coalesce(original->'modal',part->'harga_modal'));
        if original is null and u.role not in ('owner','headops') and item->'harga'<>part->'harga_jual' then raise exception 'Harga part berbeda dari stok'; end if;
        parts:=parts||jsonb_build_array(item);
      end loop;
      r:=r||jsonb_build_object('parts_used',parts);
      if (r->>'estimasi')::bigint<0 or (r->>'biaya_jasa')::bigint<0 or (r->>'dp')::bigint<0 or (r->>'piutang')::bigint<0 then raise exception 'Nominal servis tidak valid'; end if;
    end if;
    if t='cash_entries' then
      if u.role='teknisi' then raise exception 'Teknisi tidak memiliki akses kas'; end if;
      if old is null then
        if r->>'by_user'<>u.id::text then raise exception 'Masuk sebagai staf pembuat transaksi untuk mengirim antrean ini'; end if;
        if (r->>'amount')::bigint<=0 or r->>'category'<>all(array['servis','jual_unit','retur_unit','jual_aksesoris','beli_unit','restok_part','operasional','prive','modal_masuk','lainnya']) then raise exception 'Transaksi kas tidak valid'; end if;
        if (r->>'day_key')::date<>((r->>'at')::timestamptz at time zone 'Asia/Makassar')::date then raise exception 'Tanggal kas harus mengikuti zona waktu toko'; end if;
        if exists(select 1 from public.day_closes where day_key=(r->>'day_key')::date) then raise exception 'Kas tanggal ini sudah ditutup'; end if;
        if u.role='kasir' and not ((r->>'type'='in' and r->>'category' in ('servis','jual_unit','jual_aksesoris')) or (r->>'type'='out' and r->>'category'='servis')) then raise exception 'Kategori kas tidak diizinkan untuk Kasir'; end if;
        r:=r||jsonb_build_object('by_user',u.id,'by_name',u.name,'locked',false,'voided',false);
        if r->>'category'='jual_unit' then
          select harga_beli into total from public.units where id=(r->>'ref_id')::uuid;
          if total is null then raise exception 'Unit penjualan tidak ditemukan'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total));
        elsif r->>'category'='jual_aksesoris' then
          select harga_modal into total from public.parts where id=(r->>'ref_id')::uuid;
          if total is null or coalesce((r->'meta'->>'qty')::int,0)<=0 then raise exception 'Part penjualan tidak valid'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total*(r->'meta'->>'qty')::int));
        end if;
      elsif old-array['locked','revision'] = r-array['locked','revision'] and (r->>'locked')::boolean then
        if u.role not in ('owner','headops') or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='day_closes' and x->'row'->>'day_key'=r->>'day_key') then raise exception 'Penguncian kas harus melalui tutup kas'; end if;
      else
        if u.role<>'owner' or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='corrections' and x->'row'->>'entity_id'=k and x->'row'->>'status'='approved' and (x->'row'->'after_data'->>'amount')::bigint=(r->>'amount')::bigint and x->'row'->'after_data'->>'note'=r->>'note' and (x->'row'->'after_data'->>'voided')::int=case when (r->>'voided')::boolean then 1 else 0 end) then raise exception 'Perubahan kas wajib melalui koreksi Owner'; end if;
        if old-array['amount','note','voided','meta','revision'] is distinct from r-array['amount','note','voided','meta','revision'] then raise exception 'Koreksi tidak boleh mengubah referensi kas'; end if;
        if r->'meta' is distinct from old->'meta' and not (old->>'category'='servis' and old->>'type'='in' and old->>'note' like 'DP servis %' and old->'meta'->>'paymentKind' is null and r->'meta'=(coalesce(nullif(old->'meta','null'),'{}')||'{"paymentKind":"dp"}'::jsonb)) then raise exception 'Snapshot metadata kas tidak boleh diubah'; end if;
      end if;
    end if;
    if t='day_closes' then r:=r||jsonb_build_object('closed_by',u.id,'closed_by_name',u.name); end if;
    if t='corrections' then
      if r->>'entity'<>'cash' or length(trim(r->>'reason'))=0 or (r->'before_data'->>'amount')::bigint<0 or (r->'after_data'->>'amount')::bigint<0 or r->'after_data'->>'voided'<>all(array['0','1']) then raise exception 'Koreksi kas tidak valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak dapat mengajukan koreksi'; end if;
      if old is null then
        r:=r||jsonb_build_object('requested_by',u.id,'requested_by_name',u.name);
        if u.role<>'owner' and r->>'status'<>'pending' then raise exception 'Persetujuan khusus Owner'; end if;
        if u.role='kasir' and not exists(select 1 from public.cash_entries where id=(r->>'entity_id')::uuid and by_user=u.id) then raise exception 'Hanya transaksi sendiri'; end if;
      elsif u.role<>'owner' or old->>'status'<>'pending' or r-array['status','decided_by','decided_by_name','decided_at','revision'] is distinct from old-array['status','decided_by','decided_by_name','decided_at','revision'] then raise exception 'Koreksi tidak dapat diubah'; end if;
      if r->>'status'<>'pending' then r:=r||jsonb_build_object('decided_by',u.id,'decided_by_name',u.name); end if;
    end if;
    if t='audit_log' then
      if r->>'user_id'<>u.id::text then raise exception 'Masuk sebagai staf pembuat antrean sebelum mengirim transaksi'; end if;
      r:=r||jsonb_build_object('user_id',u.id,'user_name',u.name,'at',now());
    end if;
    if t='photos' then
      if r->>'ref_type'='ticket' and not exists(select 1 from public.tickets where id=(r->>'ref_id')::uuid) then raise exception 'Nota foto tidak ditemukan'; end if;
      if r->>'ref_type' in ('unit','unit-ktp') and not exists(select 1 from public.units where id=(r->>'ref_id')::uuid) then raise exception 'Unit foto tidak ditemukan'; end if;
      if r->>'ref_type'='unit-ktp' and u.role not in ('owner','headops') then raise exception 'KTP khusus Owner/Head Ops'; end if;
      if old is null and r->>'path'<>u.auth_id::text||'/'||k||'.jpg' then raise exception 'Lokasi foto tidak sah'; end if;
      if old is not null and r-array['deleted','revision'] is distinct from old-array['deleted','revision'] then raise exception 'Foto bukti tidak dapat diganti'; end if;
    end if;
    rev:=coalesce((old->>'revision')::bigint,0)+1;
    r:=r||jsonb_build_object('revision',rev);
    select string_agg(format('%I',a.attname),','),string_agg(format('%I=excluded.%I',a.attname,a.attname),',') into cols,updates
      from pg_attribute a where a.attrelid=format('public.%I',t)::regclass and a.attnum>0 and not a.attisdropped;
    execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I,$1) on conflict (%I) do update set %s',t,cols,cols,t,pk,updates) using r;
    result:=result||jsonb_build_array(jsonb_build_object('table',t,'key',k,'revision',rev));
  end loop;
  -- Validate relationships after all rows exist; a failure rolls back the graph.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=c->'row';
    if t='units' and old is not null and old->>'status'='stok' and r->>'status'='terjual' then
      if (r->>'sold_price')::bigint<=0 then raise exception 'Harga jual harus positif'; end if;
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='jual_unit' and x->'row'->>'type'='in' and (x->'row'->>'amount')::bigint=(r->>'sold_price')::bigint) then raise exception 'Penjualan unit harus menyertakan kas yang sesuai'; end if;
    end if;
    if t='units' and old is null then
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='beli_unit' and x->'row'->>'type'='out' and (x->'row'->>'amount')::bigint=(r->>'harga_beli')::bigint) then raise exception 'Pembelian unit harus menyertakan kas keluar'; end if;
    end if;
    if t='parts' and old is not null and u.role not in ('owner','headops') then
      delta:=(old->>'stok')::bigint-(r->>'stok')::bigint; used:=0;
      for item in select * from jsonb_array_elements(p_changes) where value->>'table'='tickets' loop
        select coalesce(sum((p->>'qty')::int),0) into total from jsonb_array_elements(item->'row'->'parts_used') p where p->>'partId'=k;
        select coalesce(sum((p->>'qty')::int),0) into previous_dp from jsonb_array_elements(coalesce(old_rows->('tickets:'||(item->>'key'))->'parts_used','[]')) p where p->>'partId'=k;
        used:=used+total-previous_dp;
      end loop;
      select used+coalesce(sum((x->'row'->'meta'->>'qty')::int),0) into used from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'category'='jual_aksesoris' and x->'row'->>'ref_id'=k;
      if delta<>used then raise exception 'Perubahan stok harus sesuai pemakaian/penjualan'; end if;
    end if;
    if t='tickets' then
      for item in select jsonb_build_object('id',p->>'partId') from jsonb_array_elements(coalesce(r->'parts_used','[]')||coalesce(old->'parts_used','[]')) p group by p->>'partId' loop
        select coalesce(sum((p->>'qty')::int),0) into used from jsonb_array_elements(coalesce(r->'parts_used','[]')) p where p->>'partId'=item->>'id';
        select coalesce(sum((p->>'qty')::int),0) into delta from jsonb_array_elements(coalesce(old->'parts_used','[]')) p where p->>'partId'=item->>'id';
        if used<>delta and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=item->>'id') then raise exception 'Part nota harus menyertakan perubahan stok'; end if;
      end loop;
      select case when harga_final then biaya_jasa else estimasi end+coalesce((select sum((p->>'harga')::bigint*(p->>'qty')::int) from jsonb_array_elements(parts_used) p),0) into total from public.tickets where id=k::uuid;
      select coalesce(sum(case when type='in' then amount else -amount end),0),coalesce(sum(case when type='in' and (meta->>'paymentKind'='dp' or (meta->>'paymentKind' is null and note like 'DP servis %')) then amount else 0 end),0) into paid,previous_dp from public.cash_entries where ref_id=k::uuid and category='servis' and not voided;
      if paid<0 then raise exception 'Refund melebihi penerimaan servis'; end if;
      if r->>'status'='diambil' then update public.tickets set piutang=greatest(0,total-paid),dp=previous_dp where id=k::uuid;
      elsif (r->>'dp')::bigint<>previous_dp then raise exception 'DP harus sesuai penerimaan kas'; end if;
    end if;
    if t='day_closes' then
      if (r->>'counted')::bigint<0 then raise exception 'Jumlah uang fisik tidak boleh negatif'; end if;
      select coalesce((select counted from public.day_closes where day_key<>k::date order by closed_at desc limit 1),0)
        +coalesce(sum(case when type='in' then amount else -amount end),0) into total
        from public.cash_entries where not voided and method='tunai'
          and at>coalesce((select closed_at from public.day_closes where day_key<>k::date order by closed_at desc limit 1),'-infinity'::timestamptz)
          and at<=(r->>'closed_at')::timestamptz;
      if total<>(r->>'expected')::bigint or (r->>'selisih')::bigint<>(r->>'counted')::bigint-total then raise exception 'Saldo tutup kas berbeda dari jurnal server'; end if;
    end if;
    if t='cash_entries' and old is null and u.role='kasir' then
      if r->>'category'='servis' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=r->>'ref_id') then raise exception 'Pembayaran harus menyertakan nota'; end if;
      if r->>'category'='jual_unit' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units' and x->>'key'=r->>'ref_id' and x->'row'->>'status'='terjual') then raise exception 'Penjualan harus menyertakan unit'; end if;
      if r->>'category'='jual_aksesoris' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Penjualan harus menyertakan stok'; end if;
    end if;
  end loop;
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) values(u.id,u.name,'cloud-commit','sistem',p_batch_id::text,'Transaksi atomik: '||(select string_agg(x->>'table'||'/'||(x->>'key'),', ') from jsonb_array_elements(p_changes) x));
  insert into private.applied_batches(id,actor_id,fingerprint,result) values(p_batch_id,u.id,md5(p_changes::text),result);
  return result;
end $$;

revoke all on function public.apply_changes(uuid,jsonb) from public,anon;
grant execute on function public.apply_changes(uuid,jsonb) to authenticated;
commit;

-- Add brand classification without rewriting existing parts or their revisions.
begin;
alter table public.parts add column if not exists brand text;
alter table public.parts add constraint parts_brand_valid check (
  brand is null or brand in (
    'Samsung','iPhone','vivo','OPPO','Xiaomi','realme','Infinix','TECNO','itel',
    'ASUS','Nokia','Huawei','Honor','Sony','Lenovo','Motorola','Google',
    'OnePlus','Nothing','Advan','ZTE','Universal','Lainnya'
  )
);
create index if not exists parts_brand_idx on public.parts(brand);
commit;

-- New category labels plus legacy values so existing rows/queues remain valid.
begin;
alter table public.parts drop constraint if exists parts_brand_valid;
alter table public.parts add constraint parts_brand_valid check (
  brand is null or brand in (
    'Samsung','Apple','Vivo','Oppo','Xiaomi','Realme','Infinix','Tecno','Universal','Lainnya',
    'iPhone','vivo','OPPO','realme','TECNO','itel','ASUS','Nokia','Huawei','Honor','Sony',
    'Lenovo','Motorola','Google','OnePlus','Nothing','Advan','ZTE'
  )
);
commit;

-- Customer profiles are separate from historical ticket identity snapshots.
-- Apply to the existing database before deploying the customer-management app.
begin;
create or replace function private.customer_phone(value text) returns text
language plpgsql immutable set search_path='' as $$
declare clean text:=regexp_replace(value,'[^0-9]','','g');
begin
  if left(clean,1)='0' then clean:='62'||substr(clean,2);
  elsif left(clean,1)='8' then clean:='62'||clean; end if;
  return clean;
end $$;
revoke all on function private.customer_phone(text) from public,anon,authenticated;

create table if not exists public.customers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text not null default '',
  phone_normalized text not null default '',
  notes text not null default '',
  is_regular boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid not null references public.users(id),
  revision bigint not null default 1,
  constraint customers_name_valid check (name=regexp_replace(btrim(name),'\s+',' ','g') and length(name) between 1 and 120),
  constraint customers_phone_valid check (
    phone=btrim(phone) and length(phone)<=40 and phone ~ '^\+?[0-9[:space:]()-]*$'
    and phone_normalized=private.customer_phone(phone)
    and ((phone='' and phone_normalized='') or phone_normalized ~ '^[0-9]{8,15}$')
  ),
  constraint customers_notes_valid check (length(notes)<=2000),
  constraint customers_revision_valid check (revision>0)
);
-- Families may share a number. Only the same name and number are duplicates.
create unique index if not exists customers_identity_unique
  on public.customers(phone_normalized,lower(regexp_replace(btrim(name),'\s+',' ','g')))
  where phone_normalized<>'';
create index if not exists customers_updated_idx on public.customers(updated_at desc);
alter table public.customers enable row level security;
revoke all on public.customers from public,anon,authenticated;
grant select,insert,update on public.customers to service_role;
alter table public.tickets add column if not exists customer_id uuid references public.customers(id);
create index if not exists tickets_customer_idx on public.tickets(customer_id);

create or replace function public.sync_page(p_table text,p_after text default null,p_limit integer default 200) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); pk text; condition text:='true'; rows jsonb; lim integer:=least(greatest(p_limit,1),200);
begin
  if p_table<>all(array['users','settings','customers','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) then raise exception 'Bukan tabel sinkronisasi'; end if;
  pk:=case p_table when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
  if p_table='settings' then condition:=$q$key in ('storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates')$q$; end if;
  if p_table='audit_log' and u.role<>'owner' then condition:='false'; end if;
  if p_table='day_closes' and u.role not in ('owner','headops') then condition:='false'; end if;
  if p_table='cash_entries' and u.role not in ('owner','headops') then
    condition:=case when u.role='kasir' then format('by_user=%L::uuid and category in (''servis'',''jual_unit'',''jual_aksesoris'')',u.id) else 'false' end;
  end if;
  if p_table='corrections' and u.role not in ('owner','headops') then condition:=format('requested_by=%L::uuid',u.id); end if;
  if p_table='photos' and u.role not in ('owner','headops') then condition:='ref_type<>''unit-ktp'''; end if;
  execute format('select coalesce(jsonb_agg(private.visible_row($3,to_jsonb(r),$4)),''[]'') from (select * from public.%I where (%s) and ($1 is null or %I::text>$1) order by %I::text limit $2) r',p_table,condition,pk,pk)
    into rows using p_after,lim,p_table,u.role;
  return jsonb_build_object('rows',rows,'next',case when jsonb_array_length(rows)=lim then rows->(lim-1)->>pk else null end);
end $$;

create or replace function public.apply_changes(p_batch_id uuid,p_changes jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); receipt private.applied_batches; c jsonb; r jsonb; old jsonb; old_rows jsonb:='{}';
  t text; k text; pk text; rev bigint; cols text; updates text; result jsonb:='[]'; item jsonb; original jsonb; part jsonb; parts jsonb;
  next_status text; delta numeric; used numeric; total numeric; paid numeric; previous_dp numeric;
begin
  perform pg_advisory_xact_lock(73801946);
  if jsonb_typeof(p_changes)<>'array' or jsonb_array_length(p_changes)=0 or jsonb_array_length(p_changes)>2000 then raise exception 'Ukuran transaksi tidak valid'; end if;
  select * into receipt from private.applied_batches where id=p_batch_id;
  if found then
    if receipt.actor_id<>u.id or receipt.fingerprint<>md5(p_changes::text) then raise exception 'Identitas transaksi sudah digunakan'; end if;
    return receipt.result;
  end if;
  if (select count(*) from jsonb_array_elements(p_changes))<>(select count(distinct (x->>'table',x->>'key')) from jsonb_array_elements(p_changes) x) then raise exception 'Baris transaksi duplikat'; end if;
  -- Validate all versions under the same lock before changing ANY table.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key';
    if t<>all(array['settings','customers','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) or t is null then raise exception 'Tabel tidak diizinkan'; end if;
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    execute format('select to_jsonb(r) from public.%I r where %I::text=$1 for update',t,pk) into old using k;
    if coalesce((old->>'revision')::bigint,0)<>coalesce((c->>'expected_version')::bigint,-1) then raise exception 'Konflik pada %/%; data lokal tetap disimpan untuk diperiksa',t,k using errcode='40001'; end if;
    old_rows:=jsonb_set(old_rows,array[t||':'||k],coalesce(old,'null'));
  end loop;
  -- Write the graph in FK order, not client order.
  for c in select x from jsonb_array_elements(p_changes) x order by array_position(array['settings','parts','units','customers','tickets','cash_entries','day_closes','corrections','audit_log','photos'],x->>'table') loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=nullif(c->'row','null');
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    if r is null then
      if t<>'photos' or old is null or u.role not in ('owner','headops') then raise exception 'Penghapusan tidak diizinkan'; end if;
      r:=old||'{"deleted":true}'::jsonb;
    end if;
    execute format('select to_jsonb(jsonb_populate_record(null::public.%I,$1))',t) into r using r;
    if r->>pk is distinct from k then raise exception 'Identitas baris berubah'; end if;
    if t in ('settings','day_closes') and u.role not in ('owner','headops') then raise exception 'Khusus Owner/Head Ops'; end if;
    if t='settings' and k<>all(array['storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates']) then raise exception 'Pengaturan perangkat tidak boleh dikirim'; end if;
    if t in ('audit_log','day_closes') and old is not null then raise exception 'Catatan permanen tidak dapat diubah'; end if;
    if t='customers' then
      if u.role='teknisi' then
        if old is not null or r->>'notes' is distinct from '' or r->'is_regular' is distinct from 'false'::jsonb
          or not exists(select 1 from jsonb_array_elements(p_changes) x
            where x->>'table'='tickets' and x->'row'->>'customer_id'=k
              and old_rows->('tickets:'||(x->>'key'))='null'::jsonb) then
          raise exception 'Teknisi hanya boleh membuat profil awal bersama nota baru';
        end if;
      elsif u.role not in ('owner','headops','kasir') then raise exception 'Tidak boleh mengubah pelanggan'; end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id);
      elsif old-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision']
        is distinct from r-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision'] then
        raise exception 'Identitas dan pembuat profil tidak dapat diubah';
      end if;
    end if;
    if t='units' then
      if (old is null or old->>'imei' is distinct from r->>'imei') and not private.valid_imei(r->>'imei') then raise exception 'IMEI harus 15 digit dan digit cek valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak boleh menjual/membeli unit'; end if;
      if u.role='kasir' then
        if old is null or old->>'status'<>'stok' or r->>'status'<>'terjual' then raise exception 'Kasir hanya boleh menjual unit stok'; end if;
        r:=r||jsonb_build_object('harga_beli',old->'harga_beli','seller_name',old->'seller_name','seller_phone',old->'seller_phone');
        if (r-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) is distinct from (old-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) then raise exception 'Data pembelian unit tidak boleh diubah Kasir'; end if;
      end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id); end if;
      if (r->>'harga_beli')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'garansi_hari')::int<0 then raise exception 'Harga/garansi unit tidak valid'; end if;
    end if;
    if t='parts' then
      if u.role not in ('owner','headops') then
        if old is null then raise exception 'Tidak boleh membuat item stok'; end if;
        r:=r||jsonb_build_object('harga_modal',old->'harga_modal');
        if r-array['stok','revision'] is distinct from old-array['stok','revision'] then raise exception 'Hanya jumlah stok yang dapat berubah'; end if;
      end if;
      if (r->>'stok')::bigint<0 or (r->>'harga_modal')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'min_stok')::bigint<0 then raise exception 'Stok/harga part tidak valid'; end if;
    end if;
    if t='tickets' then
      if old is not null and old->'customer_id' is distinct from r->'customer_id' then
        raise exception 'Pelanggan pada nota yang sudah dibuat tidak dapat diganti';
      end if;
      if r->>'customer_id' is not null and not exists(select 1 from public.customers where id=(r->>'customer_id')::uuid) then
        raise exception 'Profil pelanggan tidak ditemukan';
      end if;
      next_status:=r->>'status';
      if old is null then
        if next_status<>'masuk' then raise exception 'Nota baru harus berstatus masuk'; end if;
        r:=r||jsonb_build_object('created_by',u.id);
      elsif old->>'status'<>next_status then
        if old->>'status' in ('diambil','batal') or not ((old->>'status'='masuk' and next_status='dicek') or (old->>'status'='dicek' and next_status='konfirmasi') or (old->>'status'='dicek' and next_status='dikerjakan' and private.has_confirmed_work_history(old,r)) or (old->>'status'='konfirmasi' and next_status='dikerjakan') or (old->>'status'='dikerjakan' and next_status='selesai') or (old->>'status'='selesai' and next_status='diambil') or next_status='batal') then raise exception 'Transisi status servis tidak valid'; end if;
      end if;
      if old is not null and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] then raise exception 'Identitas dan estimasi awal nota tidak dapat diubah'; end if;
      if old->>'status' in ('diambil','batal') and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] then raise exception 'Harga/status nota yang sudah ditutup tidak dapat diubah'; end if;
      if u.role='teknisi' and (next_status in ('diambil','batal') or (r->>'dp')::bigint>0 and old is null) then raise exception 'Teknisi tidak boleh menerima pembayaran/pembatalan'; end if;
      if old is not null and old->>'created_by' is distinct from r->>'created_by' then raise exception 'Pembuat nota tidak dapat diubah'; end if;
      parts:='[]';
      for item in select * from jsonb_array_elements(r->'parts_used') loop
        if (item->>'qty')::int<=0 or (item->>'harga')::bigint<0 then raise exception 'Jumlah/harga part tidak valid'; end if;
        select to_jsonb(p) into part from public.parts p where id=(item->>'partId')::uuid;
        if part is null then raise exception 'Part tidak ditemukan'; end if;
        select x into original from jsonb_array_elements(coalesce(old->'parts_used','[]')) x
          where (item->>'id' is not null and x->>'id'=item->>'id') or (item->>'id' is null and x-'modal'=item-'modal') limit 1;
        if original is not null and original-'modal' is distinct from item-'modal' then raise exception 'Part terpakai harus dibatalkan lalu ditambahkan kembali'; end if;
        item:=item||jsonb_build_object('modal',coalesce(original->'modal',part->'harga_modal'));
        if original is null and u.role not in ('owner','headops') and item->'harga'<>part->'harga_jual' then raise exception 'Harga part berbeda dari stok'; end if;
        parts:=parts||jsonb_build_array(item);
      end loop;
      r:=r||jsonb_build_object('parts_used',parts);
      if (r->>'estimasi')::bigint<0 or (r->>'biaya_jasa')::bigint<0 or (r->>'dp')::bigint<0 or (r->>'piutang')::bigint<0 then raise exception 'Nominal servis tidak valid'; end if;
    end if;
    if t='cash_entries' then
      if u.role='teknisi' then raise exception 'Teknisi tidak memiliki akses kas'; end if;
      if old is null then
        if r->>'by_user'<>u.id::text then raise exception 'Masuk sebagai staf pembuat transaksi untuk mengirim antrean ini'; end if;
        if (r->>'amount')::bigint<=0 or r->>'category'<>all(array['servis','jual_unit','retur_unit','jual_aksesoris','beli_unit','restok_part','operasional','prive','modal_masuk','lainnya']) then raise exception 'Transaksi kas tidak valid'; end if;
        if (r->>'day_key')::date<>((r->>'at')::timestamptz at time zone 'Asia/Makassar')::date then raise exception 'Tanggal kas harus mengikuti zona waktu toko'; end if;
        if exists(select 1 from public.day_closes where day_key=(r->>'day_key')::date) then raise exception 'Kas tanggal ini sudah ditutup'; end if;
        if u.role='kasir' and not ((r->>'type'='in' and r->>'category' in ('servis','jual_unit','jual_aksesoris')) or (r->>'type'='out' and r->>'category'='servis')) then raise exception 'Kategori kas tidak diizinkan untuk Kasir'; end if;
        r:=r||jsonb_build_object('by_user',u.id,'by_name',u.name,'locked',false,'voided',false);
        if r->>'category'='jual_unit' then
          select harga_beli into total from public.units where id=(r->>'ref_id')::uuid;
          if total is null then raise exception 'Unit penjualan tidak ditemukan'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total));
        elsif r->>'category'='jual_aksesoris' then
          select harga_modal into total from public.parts where id=(r->>'ref_id')::uuid;
          if total is null or coalesce((r->'meta'->>'qty')::int,0)<=0 then raise exception 'Part penjualan tidak valid'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total*(r->'meta'->>'qty')::int));
        end if;
      elsif old-array['locked','revision'] = r-array['locked','revision'] and (r->>'locked')::boolean then
        if u.role not in ('owner','headops') or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='day_closes' and x->'row'->>'day_key'=r->>'day_key') then raise exception 'Penguncian kas harus melalui tutup kas'; end if;
      else
        if u.role<>'owner' or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='corrections' and x->'row'->>'entity_id'=k and x->'row'->>'status'='approved' and (x->'row'->'after_data'->>'amount')::bigint=(r->>'amount')::bigint and x->'row'->'after_data'->>'note'=r->>'note' and (x->'row'->'after_data'->>'voided')::int=case when (r->>'voided')::boolean then 1 else 0 end) then raise exception 'Perubahan kas wajib melalui koreksi Owner'; end if;
        if old-array['amount','note','voided','meta','revision'] is distinct from r-array['amount','note','voided','meta','revision'] then raise exception 'Koreksi tidak boleh mengubah referensi kas'; end if;
        if r->'meta' is distinct from old->'meta' and not (old->>'category'='servis' and old->>'type'='in' and old->>'note' like 'DP servis %' and old->'meta'->>'paymentKind' is null and r->'meta'=(coalesce(nullif(old->'meta','null'),'{}')||'{"paymentKind":"dp"}'::jsonb)) then raise exception 'Snapshot metadata kas tidak boleh diubah'; end if;
      end if;
    end if;
    if t='day_closes' then r:=r||jsonb_build_object('closed_by',u.id,'closed_by_name',u.name); end if;
    if t='corrections' then
      if r->>'entity'<>'cash' or length(trim(r->>'reason'))=0 or (r->'before_data'->>'amount')::bigint<0 or (r->'after_data'->>'amount')::bigint<0 or r->'after_data'->>'voided'<>all(array['0','1']) then raise exception 'Koreksi kas tidak valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak dapat mengajukan koreksi'; end if;
      if old is null then
        r:=r||jsonb_build_object('requested_by',u.id,'requested_by_name',u.name);
        if u.role<>'owner' and r->>'status'<>'pending' then raise exception 'Persetujuan khusus Owner'; end if;
        if u.role='kasir' and not exists(select 1 from public.cash_entries where id=(r->>'entity_id')::uuid and by_user=u.id) then raise exception 'Hanya transaksi sendiri'; end if;
      elsif u.role<>'owner' or old->>'status'<>'pending' or r-array['status','decided_by','decided_by_name','decided_at','revision'] is distinct from old-array['status','decided_by','decided_by_name','decided_at','revision'] then raise exception 'Koreksi tidak dapat diubah'; end if;
      if r->>'status'<>'pending' then r:=r||jsonb_build_object('decided_by',u.id,'decided_by_name',u.name); end if;
    end if;
    if t='audit_log' then
      if r->>'user_id'<>u.id::text then raise exception 'Masuk sebagai staf pembuat antrean sebelum mengirim transaksi'; end if;
      r:=r||jsonb_build_object('user_id',u.id,'user_name',u.name,'at',now());
    end if;
    if t='photos' then
      if r->>'ref_type'='ticket' and not exists(select 1 from public.tickets where id=(r->>'ref_id')::uuid) then raise exception 'Nota foto tidak ditemukan'; end if;
      if r->>'ref_type' in ('unit','unit-ktp') and not exists(select 1 from public.units where id=(r->>'ref_id')::uuid) then raise exception 'Unit foto tidak ditemukan'; end if;
      if r->>'ref_type'='unit-ktp' and u.role not in ('owner','headops') then raise exception 'KTP khusus Owner/Head Ops'; end if;
      if old is null and r->>'path'<>u.auth_id::text||'/'||k||'.jpg' then raise exception 'Lokasi foto tidak sah'; end if;
      if old is not null and r-array['deleted','revision'] is distinct from old-array['deleted','revision'] then raise exception 'Foto bukti tidak dapat diganti'; end if;
    end if;
    rev:=coalesce((old->>'revision')::bigint,0)+1;
    r:=r||jsonb_build_object('revision',rev);
    select string_agg(format('%I',a.attname),','),string_agg(format('%I=excluded.%I',a.attname,a.attname),',') into cols,updates
      from pg_attribute a where a.attrelid=format('public.%I',t)::regclass and a.attnum>0 and not a.attisdropped;
    execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I,$1) on conflict (%I) do update set %s',t,cols,cols,t,pk,updates) using r;
    result:=result||jsonb_build_array(jsonb_build_object('table',t,'key',k,'revision',rev));
  end loop;
  -- Validate relationships after all rows exist; a failure rolls back the graph.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=c->'row';
    if t='units' and old is not null and old->>'status'='stok' and r->>'status'='terjual' then
      if (r->>'sold_price')::bigint<=0 then raise exception 'Harga jual harus positif'; end if;
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='jual_unit' and x->'row'->>'type'='in' and (x->'row'->>'amount')::bigint=(r->>'sold_price')::bigint) then raise exception 'Penjualan unit harus menyertakan kas yang sesuai'; end if;
    end if;
    if t='units' and old is null then
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='beli_unit' and x->'row'->>'type'='out' and (x->'row'->>'amount')::bigint=(r->>'harga_beli')::bigint) then raise exception 'Pembelian unit harus menyertakan kas keluar'; end if;
    end if;
    if t='parts' and old is not null and u.role not in ('owner','headops') then
      delta:=(old->>'stok')::bigint-(r->>'stok')::bigint; used:=0;
      for item in select * from jsonb_array_elements(p_changes) where value->>'table'='tickets' loop
        select coalesce(sum((p->>'qty')::int),0) into total from jsonb_array_elements(item->'row'->'parts_used') p where p->>'partId'=k;
        select coalesce(sum((p->>'qty')::int),0) into previous_dp from jsonb_array_elements(coalesce(old_rows->('tickets:'||(item->>'key'))->'parts_used','[]')) p where p->>'partId'=k;
        used:=used+total-previous_dp;
      end loop;
      select used+coalesce(sum((x->'row'->'meta'->>'qty')::int),0) into used from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'category'='jual_aksesoris' and x->'row'->>'ref_id'=k;
      if delta<>used then raise exception 'Perubahan stok harus sesuai pemakaian/penjualan'; end if;
    end if;
    if t='tickets' then
      for item in select jsonb_build_object('id',p->>'partId') from jsonb_array_elements(coalesce(r->'parts_used','[]')||coalesce(old->'parts_used','[]')) p group by p->>'partId' loop
        select coalesce(sum((p->>'qty')::int),0) into used from jsonb_array_elements(coalesce(r->'parts_used','[]')) p where p->>'partId'=item->>'id';
        select coalesce(sum((p->>'qty')::int),0) into delta from jsonb_array_elements(coalesce(old->'parts_used','[]')) p where p->>'partId'=item->>'id';
        if used<>delta and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=item->>'id') then raise exception 'Part nota harus menyertakan perubahan stok'; end if;
      end loop;
      select case when harga_final then biaya_jasa else estimasi end+coalesce((select sum((p->>'harga')::bigint*(p->>'qty')::int) from jsonb_array_elements(parts_used) p),0) into total from public.tickets where id=k::uuid;
      select coalesce(sum(case when type='in' then amount else -amount end),0),coalesce(sum(case when type='in' and (meta->>'paymentKind'='dp' or (meta->>'paymentKind' is null and note like 'DP servis %')) then amount else 0 end),0) into paid,previous_dp from public.cash_entries where ref_id=k::uuid and category='servis' and not voided;
      if paid<0 then raise exception 'Refund melebihi penerimaan servis'; end if;
      if r->>'status'='diambil' then update public.tickets set piutang=greatest(0,total-paid),dp=previous_dp where id=k::uuid;
      elsif (r->>'dp')::bigint<>previous_dp then raise exception 'DP harus sesuai penerimaan kas'; end if;
    end if;
    if t='day_closes' then
      if (r->>'counted')::bigint<0 then raise exception 'Jumlah uang fisik tidak boleh negatif'; end if;
      select coalesce((select counted from public.day_closes where day_key<>k::date order by closed_at desc limit 1),0)
        +coalesce(sum(case when type='in' then amount else -amount end),0) into total
        from public.cash_entries where not voided and method='tunai'
          and at>coalesce((select closed_at from public.day_closes where day_key<>k::date order by closed_at desc limit 1),'-infinity'::timestamptz)
          and at<=(r->>'closed_at')::timestamptz;
      if total<>(r->>'expected')::bigint or (r->>'selisih')::bigint<>(r->>'counted')::bigint-total then raise exception 'Saldo tutup kas berbeda dari jurnal server'; end if;
    end if;
    if t='cash_entries' and old is null and u.role='kasir' then
      if r->>'category'='servis' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=r->>'ref_id') then raise exception 'Pembayaran harus menyertakan nota'; end if;
      if r->>'category'='jual_unit' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units' and x->>'key'=r->>'ref_id' and x->'row'->>'status'='terjual') then raise exception 'Penjualan harus menyertakan unit'; end if;
      if r->>'category'='jual_aksesoris' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Penjualan harus menyertakan stok'; end if;
    end if;
  end loop;
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) values(u.id,u.name,'cloud-commit','sistem',p_batch_id::text,'Transaksi atomik: '||(select string_agg(x->>'table'||'/'||(x->>'key'),', ') from jsonb_array_elements(p_changes) x));
  insert into private.applied_batches(id,actor_id,fingerprint,result) values(p_batch_id,u.id,md5(p_changes::text),result);
  return result;
end $$;


revoke all on function public.sync_page(text,text,integer) from public,anon;
grant execute on function public.sync_page(text,text,integer) to authenticated;
revoke all on function public.apply_changes(uuid,jsonb) from public,anon;
grant execute on function public.apply_changes(uuid,jsonb) to authenticated;
commit;

-- Pre-deployment integrity fixes: original warranty sources, active-stock IMEI,
-- and a complete return ledger even when the agreed refund is zero.
-- Existing duplicate active IMEIs require Owner reconciliation; no data is deleted.
begin;
do $$ begin
  if exists(select 1 from public.units where status='stok' group by imei having count(*)>1) then
    raise exception 'Migrasi dibatalkan: ada IMEI ganda pada stok aktif. Rekonsiliasikan unit bersama Owner; seluruh data tetap disimpan.';
  end if;
end $$;
create unique index if not exists units_active_imei_unique on public.units(imei) where status='stok';

create or replace function public.apply_changes(p_batch_id uuid,p_changes jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); receipt private.applied_batches; c jsonb; r jsonb; old jsonb; old_rows jsonb:='{}';
  t text; k text; pk text; rev bigint; cols text; updates text; result jsonb:='[]'; item jsonb; original jsonb; part jsonb; parts jsonb;
  next_status text; delta numeric; used numeric; total numeric; paid numeric; previous_dp numeric;
begin
  perform pg_advisory_xact_lock(73801946);
  if jsonb_typeof(p_changes)<>'array' or jsonb_array_length(p_changes)=0 or jsonb_array_length(p_changes)>2000 then raise exception 'Ukuran transaksi tidak valid'; end if;
  select * into receipt from private.applied_batches where id=p_batch_id;
  if found then
    if receipt.actor_id<>u.id or receipt.fingerprint<>md5(p_changes::text) then raise exception 'Identitas transaksi sudah digunakan'; end if;
    return receipt.result;
  end if;
  if (select count(*) from jsonb_array_elements(p_changes))<>(select count(distinct (x->>'table',x->>'key')) from jsonb_array_elements(p_changes) x) then raise exception 'Baris transaksi duplikat'; end if;
  -- Validate all versions under the same lock before changing ANY table.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key';
    if t<>all(array['settings','customers','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) or t is null then raise exception 'Tabel tidak diizinkan'; end if;
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    execute format('select to_jsonb(r) from public.%I r where %I::text=$1 for update',t,pk) into old using k;
    if coalesce((old->>'revision')::bigint,0)<>coalesce((c->>'expected_version')::bigint,-1) then raise exception 'Konflik pada %/%; data lokal tetap disimpan untuk diperiksa',t,k using errcode='40001'; end if;
    old_rows:=jsonb_set(old_rows,array[t||':'||k],coalesce(old,'null'));
  end loop;
  -- Write the graph in FK order, not client order.
  for c in select x from jsonb_array_elements(p_changes) x order by array_position(array['settings','parts','units','customers','tickets','cash_entries','day_closes','corrections','audit_log','photos'],x->>'table') loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=nullif(c->'row','null');
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    if r is null then
      if t<>'photos' or old is null or u.role not in ('owner','headops') then raise exception 'Penghapusan tidak diizinkan'; end if;
      r:=old||'{"deleted":true}'::jsonb;
    end if;
    execute format('select to_jsonb(jsonb_populate_record(null::public.%I,$1))',t) into r using r;
    if r->>pk is distinct from k then raise exception 'Identitas baris berubah'; end if;
    if t in ('settings','day_closes') and u.role not in ('owner','headops') then raise exception 'Khusus Owner/Head Ops'; end if;
    if t='settings' and k<>all(array['storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates']) then raise exception 'Pengaturan perangkat tidak boleh dikirim'; end if;
    if t in ('audit_log','day_closes') and old is not null then raise exception 'Catatan permanen tidak dapat diubah'; end if;
    if t='customers' then
      if u.role='teknisi' then
        if old is not null or r->>'notes' is distinct from '' or r->'is_regular' is distinct from 'false'::jsonb
          or not exists(select 1 from jsonb_array_elements(p_changes) x
            where x->>'table'='tickets' and x->'row'->>'customer_id'=k
              and old_rows->('tickets:'||(x->>'key'))='null'::jsonb) then
          raise exception 'Teknisi hanya boleh membuat profil awal bersama nota baru';
        end if;
      elsif u.role not in ('owner','headops','kasir') then raise exception 'Tidak boleh mengubah pelanggan'; end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id);
      elsif old-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision']
        is distinct from r-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision'] then
        raise exception 'Identitas dan pembuat profil tidak dapat diubah';
      end if;
    end if;
    if t='units' then
      if (old is null or old->>'imei' is distinct from r->>'imei') and not private.valid_imei(r->>'imei') then raise exception 'IMEI harus 15 digit dan digit cek valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak boleh menjual/membeli unit'; end if;
      if u.role='kasir' then
        if old is null or old->>'status'<>'stok' or r->>'status'<>'terjual' then raise exception 'Kasir hanya boleh menjual unit stok'; end if;
        r:=r||jsonb_build_object('harga_beli',old->'harga_beli','seller_name',old->'seller_name','seller_phone',old->'seller_phone');
        if (r-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) is distinct from (old-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) then raise exception 'Data pembelian unit tidak boleh diubah Kasir'; end if;
      end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id); end if;
      if (r->>'harga_beli')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'garansi_hari')::int<0 then raise exception 'Harga/garansi unit tidak valid'; end if;
    end if;
    if t='parts' then
      if u.role not in ('owner','headops') then
        if old is null then raise exception 'Tidak boleh membuat item stok'; end if;
        r:=r||jsonb_build_object('harga_modal',old->'harga_modal');
        if r-array['stok','revision'] is distinct from old-array['stok','revision'] then raise exception 'Hanya jumlah stok yang dapat berubah'; end if;
      end if;
      if (r->>'stok')::bigint<0 or (r->>'harga_modal')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'min_stok')::bigint<0 then raise exception 'Stok/harga part tidak valid'; end if;
    end if;
    if t='tickets' then
      if old is not null and old->'customer_id' is distinct from r->'customer_id' then
        raise exception 'Pelanggan pada nota yang sudah dibuat tidak dapat diganti';
      end if;
      if r->>'customer_id' is not null and not exists(select 1 from public.customers where id=(r->>'customer_id')::uuid) then
        raise exception 'Profil pelanggan tidak ditemukan';
      end if;
      next_status:=r->>'status';
      if old is null then
        if next_status<>'masuk' then raise exception 'Nota baru harus berstatus masuk'; end if;
        if r->>'garansi_dari' is not null and not exists(
          select 1 from public.tickets source where source.id=(r->>'garansi_dari')::uuid
            and source.status='diambil' and source.garansi_dari is null
        ) then raise exception 'Garansi harus merujuk nota asli yang sudah diambil'; end if;
        r:=r||jsonb_build_object('created_by',u.id);
      elsif old->>'status'<>next_status then
        if old->>'status' in ('diambil','batal') or not ((old->>'status'='masuk' and next_status='dicek') or (old->>'status'='dicek' and next_status='konfirmasi') or (old->>'status'='dicek' and next_status='dikerjakan' and private.has_confirmed_work_history(old,r)) or (old->>'status'='konfirmasi' and next_status='dikerjakan') or (old->>'status'='dikerjakan' and next_status='selesai') or (old->>'status'='selesai' and next_status='diambil') or next_status='batal') then raise exception 'Transisi status servis tidak valid'; end if;
      end if;
      if old is not null and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] then raise exception 'Identitas dan estimasi awal nota tidak dapat diubah'; end if;
      if old->>'status' in ('diambil','batal') and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] then raise exception 'Harga/status nota yang sudah ditutup tidak dapat diubah'; end if;
      if u.role='teknisi' and (next_status in ('diambil','batal') or (r->>'dp')::bigint>0 and old is null) then raise exception 'Teknisi tidak boleh menerima pembayaran/pembatalan'; end if;
      if old is not null and old->>'created_by' is distinct from r->>'created_by' then raise exception 'Pembuat nota tidak dapat diubah'; end if;
      parts:='[]';
      for item in select * from jsonb_array_elements(r->'parts_used') loop
        if (item->>'qty')::int<=0 or (item->>'harga')::bigint<0 then raise exception 'Jumlah/harga part tidak valid'; end if;
        select to_jsonb(p) into part from public.parts p where id=(item->>'partId')::uuid;
        if part is null then raise exception 'Part tidak ditemukan'; end if;
        select x into original from jsonb_array_elements(coalesce(old->'parts_used','[]')) x
          where (item->>'id' is not null and x->>'id'=item->>'id') or (item->>'id' is null and x-'modal'=item-'modal') limit 1;
        if original is not null and original-'modal' is distinct from item-'modal' then raise exception 'Part terpakai harus dibatalkan lalu ditambahkan kembali'; end if;
        item:=item||jsonb_build_object('modal',coalesce(original->'modal',part->'harga_modal'));
        if original is null and u.role not in ('owner','headops') and item->'harga'<>part->'harga_jual' then raise exception 'Harga part berbeda dari stok'; end if;
        parts:=parts||jsonb_build_array(item);
      end loop;
      r:=r||jsonb_build_object('parts_used',parts);
      if (r->>'estimasi')::bigint<0 or (r->>'biaya_jasa')::bigint<0 or (r->>'dp')::bigint<0 or (r->>'piutang')::bigint<0 then raise exception 'Nominal servis tidak valid'; end if;
    end if;
    if t='cash_entries' then
      if u.role='teknisi' then raise exception 'Teknisi tidak memiliki akses kas'; end if;
      if old->>'category'='retur_unit' and (r->>'voided')::boolean then
        raise exception 'Retur unit tidak dapat dibatalkan melalui koreksi kas';
      end if;
      if old is null then
        if r->>'by_user'<>u.id::text then raise exception 'Masuk sebagai staf pembuat transaksi untuk mengirim antrean ini'; end if;
        if (r->>'amount')::bigint<0 or ((r->>'amount')::bigint=0 and not (
          r->>'category'='retur_unit' and r->>'type'='out' and r->>'ref_type'='unit'
          and exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
            and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok'
            and old_rows->('units:'||(x->>'key'))->>'status'='terjual')
        )) or r->>'category'<>all(array['servis','jual_unit','retur_unit','jual_aksesoris','beli_unit','restok_part','operasional','prive','modal_masuk','lainnya']) then raise exception 'Transaksi kas tidak valid'; end if;
        if (r->>'day_key')::date<>((r->>'at')::timestamptz at time zone 'Asia/Makassar')::date then raise exception 'Tanggal kas harus mengikuti zona waktu toko'; end if;
        if exists(select 1 from public.day_closes where day_key=(r->>'day_key')::date) then raise exception 'Kas tanggal ini sudah ditutup'; end if;
        if u.role='kasir' and not ((r->>'type'='in' and r->>'category' in ('servis','jual_unit','jual_aksesoris')) or (r->>'type'='out' and r->>'category'='servis')) then raise exception 'Kategori kas tidak diizinkan untuk Kasir'; end if;
        r:=r||jsonb_build_object('by_user',u.id,'by_name',u.name,'locked',false,'voided',false);
        if r->>'category'='jual_unit' then
          select harga_beli into total from public.units where id=(r->>'ref_id')::uuid;
          if total is null then raise exception 'Unit penjualan tidak ditemukan'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total));
        elsif r->>'category'='retur_unit' then
          original:=old_rows->('units:'||(r->>'ref_id'));
          if r->>'type'<>'out' or r->>'ref_type'<>'unit' or original->>'status' is distinct from 'terjual'
            or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
              and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok') then
            raise exception 'Retur harus menyertakan unit terjual yang kembali ke stok';
          end if;
          if (r->>'amount')::bigint>coalesce((original->>'sold_price')::bigint,0) then raise exception 'Refund melebihi harga jual'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',(original->>'harga_beli')::bigint));
        elsif r->>'category'='jual_aksesoris' then
          select harga_modal into total from public.parts where id=(r->>'ref_id')::uuid;
          if total is null or coalesce((r->'meta'->>'qty')::int,0)<=0 then raise exception 'Part penjualan tidak valid'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total*(r->'meta'->>'qty')::int));
        end if;
      elsif old-array['locked','revision'] = r-array['locked','revision'] and (r->>'locked')::boolean then
        if u.role not in ('owner','headops') or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='day_closes' and x->'row'->>'day_key'=r->>'day_key') then raise exception 'Penguncian kas harus melalui tutup kas'; end if;
      else
        if u.role<>'owner' or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='corrections' and x->'row'->>'entity_id'=k and x->'row'->>'status'='approved' and (x->'row'->'after_data'->>'amount')::bigint=(r->>'amount')::bigint and x->'row'->'after_data'->>'note'=r->>'note' and (x->'row'->'after_data'->>'voided')::int=case when (r->>'voided')::boolean then 1 else 0 end) then raise exception 'Perubahan kas wajib melalui koreksi Owner'; end if;
        if old-array['amount','note','voided','meta','revision'] is distinct from r-array['amount','note','voided','meta','revision'] then raise exception 'Koreksi tidak boleh mengubah referensi kas'; end if;
        if r->'meta' is distinct from old->'meta' and not (old->>'category'='servis' and old->>'type'='in' and old->>'note' like 'DP servis %' and old->'meta'->>'paymentKind' is null and r->'meta'=(coalesce(nullif(old->'meta','null'),'{}')||'{"paymentKind":"dp"}'::jsonb)) then raise exception 'Snapshot metadata kas tidak boleh diubah'; end if;
      end if;
    end if;
    if t='day_closes' then r:=r||jsonb_build_object('closed_by',u.id,'closed_by_name',u.name); end if;
    if t='corrections' then
      if r->>'entity'<>'cash' or length(trim(r->>'reason'))=0 or (r->'before_data'->>'amount')::bigint<0 or (r->'after_data'->>'amount')::bigint<0 or r->'after_data'->>'voided'<>all(array['0','1']) then raise exception 'Koreksi kas tidak valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak dapat mengajukan koreksi'; end if;
      if old is null then
        r:=r||jsonb_build_object('requested_by',u.id,'requested_by_name',u.name);
        if u.role<>'owner' and r->>'status'<>'pending' then raise exception 'Persetujuan khusus Owner'; end if;
        if u.role='kasir' and not exists(select 1 from public.cash_entries where id=(r->>'entity_id')::uuid and by_user=u.id) then raise exception 'Hanya transaksi sendiri'; end if;
      elsif u.role<>'owner' or old->>'status'<>'pending' or r-array['status','decided_by','decided_by_name','decided_at','revision'] is distinct from old-array['status','decided_by','decided_by_name','decided_at','revision'] then raise exception 'Koreksi tidak dapat diubah'; end if;
      if r->>'status'<>'pending' then r:=r||jsonb_build_object('decided_by',u.id,'decided_by_name',u.name); end if;
    end if;
    if t='audit_log' then
      if r->>'user_id'<>u.id::text then raise exception 'Masuk sebagai staf pembuat antrean sebelum mengirim transaksi'; end if;
      r:=r||jsonb_build_object('user_id',u.id,'user_name',u.name,'at',now());
    end if;
    if t='photos' then
      if r->>'ref_type'='ticket' and not exists(select 1 from public.tickets where id=(r->>'ref_id')::uuid) then raise exception 'Nota foto tidak ditemukan'; end if;
      if r->>'ref_type' in ('unit','unit-ktp') and not exists(select 1 from public.units where id=(r->>'ref_id')::uuid) then raise exception 'Unit foto tidak ditemukan'; end if;
      if r->>'ref_type'='unit-ktp' and u.role not in ('owner','headops') then raise exception 'KTP khusus Owner/Head Ops'; end if;
      if old is null and r->>'path'<>u.auth_id::text||'/'||k||'.jpg' then raise exception 'Lokasi foto tidak sah'; end if;
      if old is not null and r-array['deleted','revision'] is distinct from old-array['deleted','revision'] then raise exception 'Foto bukti tidak dapat diganti'; end if;
    end if;
    rev:=coalesce((old->>'revision')::bigint,0)+1;
    r:=r||jsonb_build_object('revision',rev);
    select string_agg(format('%I',a.attname),','),string_agg(format('%I=excluded.%I',a.attname,a.attname),',') into cols,updates
      from pg_attribute a where a.attrelid=format('public.%I',t)::regclass and a.attnum>0 and not a.attisdropped;
    execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I,$1) on conflict (%I) do update set %s',t,cols,cols,t,pk,updates) using r;
    result:=result||jsonb_build_array(jsonb_build_object('table',t,'key',k,'revision',rev));
  end loop;
  -- Validate relationships after all rows exist; a failure rolls back the graph.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=c->'row';
    if t='units' and old is not null and old->>'status'='stok' and r->>'status'='terjual' then
      if (r->>'sold_price')::bigint<=0 then raise exception 'Harga jual harus positif'; end if;
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='jual_unit' and x->'row'->>'type'='in' and (x->'row'->>'amount')::bigint=(r->>'sold_price')::bigint) then raise exception 'Penjualan unit harus menyertakan kas yang sesuai'; end if;
    end if;
    if t='units' and old is not null and old->>'status'='terjual' and r->>'status'='stok' then
      if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries'
        and x->'row'->>'ref_id'=k and x->'row'->>'ref_type'='unit' and x->'row'->>'category'='retur_unit'
        and x->'row'->>'type'='out' and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1 then
        raise exception 'Retur unit harus menyertakan satu catatan refund, termasuk refund nol';
      end if;
    end if;
    if t='units' and old is null then
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='beli_unit' and x->'row'->>'type'='out' and (x->'row'->>'amount')::bigint=(r->>'harga_beli')::bigint) then raise exception 'Pembelian unit harus menyertakan kas keluar'; end if;
    end if;
    if t='parts' and old is not null and u.role not in ('owner','headops') then
      delta:=(old->>'stok')::bigint-(r->>'stok')::bigint; used:=0;
      for item in select * from jsonb_array_elements(p_changes) where value->>'table'='tickets' loop
        select coalesce(sum((p->>'qty')::int),0) into total from jsonb_array_elements(item->'row'->'parts_used') p where p->>'partId'=k;
        select coalesce(sum((p->>'qty')::int),0) into previous_dp from jsonb_array_elements(coalesce(old_rows->('tickets:'||(item->>'key'))->'parts_used','[]')) p where p->>'partId'=k;
        used:=used+total-previous_dp;
      end loop;
      select used+coalesce(sum((x->'row'->'meta'->>'qty')::int),0) into used from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'category'='jual_aksesoris' and x->'row'->>'ref_id'=k;
      if delta<>used then raise exception 'Perubahan stok harus sesuai pemakaian/penjualan'; end if;
    end if;
    if t='tickets' then
      for item in select jsonb_build_object('id',p->>'partId') from jsonb_array_elements(coalesce(r->'parts_used','[]')||coalesce(old->'parts_used','[]')) p group by p->>'partId' loop
        select coalesce(sum((p->>'qty')::int),0) into used from jsonb_array_elements(coalesce(r->'parts_used','[]')) p where p->>'partId'=item->>'id';
        select coalesce(sum((p->>'qty')::int),0) into delta from jsonb_array_elements(coalesce(old->'parts_used','[]')) p where p->>'partId'=item->>'id';
        if used<>delta and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=item->>'id') then raise exception 'Part nota harus menyertakan perubahan stok'; end if;
      end loop;
      select case when harga_final then biaya_jasa else estimasi end+coalesce((select sum((p->>'harga')::bigint*(p->>'qty')::int) from jsonb_array_elements(parts_used) p),0) into total from public.tickets where id=k::uuid;
      select coalesce(sum(case when type='in' then amount else -amount end),0),coalesce(sum(case when type='in' and (meta->>'paymentKind'='dp' or (meta->>'paymentKind' is null and note like 'DP servis %')) then amount else 0 end),0) into paid,previous_dp from public.cash_entries where ref_id=k::uuid and category='servis' and not voided;
      if paid<0 then raise exception 'Refund melebihi penerimaan servis'; end if;
      if r->>'status'='diambil' then update public.tickets set piutang=greatest(0,total-paid),dp=previous_dp where id=k::uuid;
      elsif (r->>'dp')::bigint<>previous_dp then raise exception 'DP harus sesuai penerimaan kas'; end if;
    end if;
    if t='day_closes' then
      if (r->>'counted')::bigint<0 then raise exception 'Jumlah uang fisik tidak boleh negatif'; end if;
      select coalesce((select counted from public.day_closes where day_key<>k::date order by closed_at desc limit 1),0)
        +coalesce(sum(case when type='in' then amount else -amount end),0) into total
        from public.cash_entries where not voided and method='tunai'
          and at>coalesce((select closed_at from public.day_closes where day_key<>k::date order by closed_at desc limit 1),'-infinity'::timestamptz)
          and at<=(r->>'closed_at')::timestamptz;
      if total<>(r->>'expected')::bigint or (r->>'selisih')::bigint<>(r->>'counted')::bigint-total then raise exception 'Saldo tutup kas berbeda dari jurnal server'; end if;
    end if;
    if t='cash_entries' and old is null and u.role='kasir' then
      if r->>'category'='servis' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=r->>'ref_id') then raise exception 'Pembayaran harus menyertakan nota'; end if;
      if r->>'category'='jual_unit' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units' and x->>'key'=r->>'ref_id' and x->'row'->>'status'='terjual') then raise exception 'Penjualan harus menyertakan unit'; end if;
      if r->>'category'='jual_aksesoris' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Penjualan harus menyertakan stok'; end if;
    end if;
  end loop;
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) values(u.id,u.name,'cloud-commit','sistem',p_batch_id::text,'Transaksi atomik: '||(select string_agg(x->>'table'||'/'||(x->>'key'),', ') from jsonb_array_elements(p_changes) x));
  insert into private.applied_batches(id,actor_id,fingerprint,result) values(p_batch_id,u.id,md5(p_changes::text),result);
  return result;
end $$;

revoke all on function public.apply_changes(uuid,jsonb) from public,anon;
grant execute on function public.apply_changes(uuid,jsonb) to authenticated;
commit;

-- Atomic purchase corrections for Owner/HO without approval queue.
begin;
-- Direct purchase corrections for Owner/HO. Validate the entire graph before
-- allowing the narrowly scoped exception to the Owner-only cash policy.
create or replace function private.validate_purchase_corrections(changes jsonb, originals jsonb, actor public.users)
returns text[] language plpgsql security definer set search_path='' as $$
declare c jsonb; proposal jsonb; source jsonb; target jsonb; old_part jsonb; new_part jsonb; snap jsonb;
  b jsonb; a jsonb; expected_meta jsonb; refund_row jsonb; pending public.corrections;
  cash_id text; part_id text; ids text[]:=array[]::text[]; used_parts text[]:=array[]::text[];
  quantity bigint; old_quantity bigint; base_stock bigint; base_cost bigint; net_cost bigint; old_net bigint; refunds bigint;
  stock bigint; cost bigint; refund_count int; kind text;
begin
  for c in select x from jsonb_array_elements(changes) x where x->>'table'='corrections' and x->'row'->'after_data'->'purchase' is not null loop
    proposal:=c->'row'; cash_id:=proposal->>'entity_id';
    if actor.role not in ('owner','headops') or proposal->>'status'<>'approved' or proposal->>'entity'<>'cash'
      or coalesce(length(trim(proposal->>'reason')),0)=0 or originals->('corrections:'||(c->>'key')) is distinct from 'null'::jsonb
      or cash_id=any(ids) then raise exception 'Koreksi pembelian langsung hanya untuk Owner/HO dan harus berupa catatan baru'; end if;
    source:=nullif(originals->('cash_entries:'||cash_id),'null');
    select x->'row' into target from jsonb_array_elements(changes) x where x->>'table'='cash_entries' and x->>'key'=cash_id;
    if source is null or target is null or source->>'category'<>'restok_part' or source->>'type'<>'out'
      or source->>'ref_type'<>'part' or (source->>'voided')::boolean then raise exception 'Sumber koreksi pembelian tidak valid'; end if;
    if (source->>'locked')::boolean or exists(select 1 from public.day_closes where day_key=(source->>'day_key')::date) then raise exception 'Kas pembelian sudah ditutup'; end if;
    part_id:=source->>'ref_id'; old_part:=nullif(originals->('parts:'||part_id),'null');
    if part_id=any(used_parts) then raise exception 'Satu transaksi hanya boleh mengoreksi satu pembelian per barang'; end if;
    used_parts:=array_append(used_parts,part_id);
    select x->'row' into new_part from jsonb_array_elements(changes) x where x->>'table'='parts' and x->>'key'=part_id;
    if old_part is null or new_part is null or new_part-array['stok','harga_modal','revision'] is distinct from old_part-array['stok','harga_modal','revision'] then raise exception 'Koreksi pembelian harus menyertakan stok dan modal barang yang sama'; end if;
    select coalesce(sum(amount),0) into refunds from public.cash_entries where ref_type='part' and ref_id=part_id::uuid and type='in' and not voided and meta->>'purchaseRefundFor'=cash_id;
    old_net:=(source->>'amount')::bigint-refunds;
    snap:=source->'meta'->'purchase';
    if snap is not null then
      if (snap->>'partVersion')::bigint is distinct from (old_part->>'revision')::bigint
        or (snap->>'stockAfter')::bigint is distinct from (old_part->>'stok')::bigint
        or (snap->>'costAfter')::bigint is distinct from (old_part->>'harga_modal')::bigint
        or (snap->>'totalCost')::bigint is distinct from old_net then raise exception 'Stok atau pembelian sudah berubah; rekonsiliasi diperlukan'; end if;
      old_quantity:=(snap->>'qty')::bigint; base_stock:=(snap->>'stockBefore')::bigint; base_cost:=(snap->>'costBefore')::bigint;
    else
      if (select count(*) from public.cash_entries where ref_type='part' and ref_id=part_id::uuid and type='out' and category='restok_part')<>1
        or exists(select 1 from public.cash_entries where ref_type='part' and ref_id=part_id::uuid and category='jual_aksesoris')
        or exists(select 1 from public.tickets t cross join lateral jsonb_array_elements(t.parts_used) p where p->>'partId'=part_id)
        or (old_part->>'stok')::bigint<=0 or old_net<0 then raise exception 'Pembelian lama dengan pemakaian atau beberapa pembelian memerlukan rekonsiliasi'; end if;
      old_quantity:=(old_part->>'stok')::bigint; base_stock:=0; base_cost:=0;
    end if;
    a:=proposal->'after_data'->'purchase'; kind:=a->>'kind';
    quantity:=(a->>'qty')::bigint; net_cost:=(a->>'totalCost')::bigint;
    if quantity is null or quantity<=0 or net_cost is null or net_cost<0 or kind is null or kind not in ('record','refund') then raise exception 'Jumlah/total koreksi pembelian tidak valid'; end if;
    stock:=base_stock+quantity; cost:=round((base_stock::numeric*base_cost+net_cost)/stock);
    b:=jsonb_build_object('partId',part_id,'qty',old_quantity,'stock',(old_part->>'stok')::bigint,'unitCost',(old_part->>'harga_modal')::bigint,'totalCost',old_net,'kind',kind);
    if proposal->'before_data' is distinct from jsonb_build_object('amount',(source->>'amount')::bigint,'note',source->>'note','voided',0,'purchase',b)
      or a is distinct from jsonb_build_object('partId',part_id,'qty',quantity,'stock',stock,'unitCost',cost,'totalCost',net_cost,'kind',kind)
      or (new_part->>'stok')::bigint is distinct from stock or (new_part->>'harga_modal')::bigint is distinct from cost then raise exception 'Perhitungan modal atau snapshot koreksi pembelian tidak sesuai'; end if;
    expected_meta:=jsonb_build_object('qty',quantity,'stockBefore',base_stock,'costBefore',base_cost,'stockAfter',stock,'costAfter',cost,'totalCost',net_cost,'partVersion',(old_part->>'revision')::bigint+1);
    if target->'meta' is distinct from (coalesce(nullif(source->'meta','null'),'{}')||jsonb_build_object('purchase',expected_meta)) then raise exception 'Snapshot pembelian tidak sesuai'; end if;
    if proposal->'after_data' is distinct from jsonb_build_object('amount',case when kind='record' then net_cost+refunds else (source->>'amount')::bigint end,'note',source->>'note','voided',0,'purchase',a)
      or (target->>'amount')::bigint is distinct from (proposal->'after_data'->>'amount')::bigint
      or target->>'note' is distinct from source->>'note' or (target->>'voided')::boolean then raise exception 'Nominal kas koreksi pembelian tidak sesuai'; end if;
    select count(*) into refund_count from jsonb_array_elements(changes) x where x->>'table'='cash_entries' and x->'row'->'meta'->>'purchaseRefundFor'=cash_id;
    if kind='refund' then
      if quantity<>old_quantity or net_cost>=old_net or refund_count<>1 then raise exception 'Pengembalian supplier harus mengurangi biaya dan mempertahankan jumlah pembelian'; end if;
      select x into refund_row from jsonb_array_elements(changes) x where x->>'table'='cash_entries' and x->'row'->'meta'->>'purchaseRefundFor'=cash_id;
      if originals->('cash_entries:'||(refund_row->>'key')) is distinct from 'null'::jsonb
        or refund_row->'row'->>'type'<>'in' or refund_row->'row'->>'category'<>'restok_part' or refund_row->'row'->>'ref_type'<>'part'
        or refund_row->'row'->>'ref_id'<>part_id or (refund_row->'row'->>'amount')::bigint<>old_net-net_cost
        or refund_row->'row'->'meta' is distinct from jsonb_build_object('purchaseRefundFor',cash_id) then raise exception 'Jurnal pengembalian supplier tidak sesuai'; end if;
    elsif refund_count<>0 then raise exception 'Koreksi pencatatan tidak membuat pengembalian uang'; end if;
    if stock=(old_part->>'stok')::bigint and cost=(old_part->>'harga_modal')::bigint and net_cost=old_net and quantity=old_quantity then raise exception 'Tidak ada perubahan pembelian'; end if;
    for pending in select * from public.corrections where entity_id=cash_id::uuid and status='pending' loop
      if not exists(select 1 from jsonb_array_elements(changes) x where x->>'table'='corrections' and x->>'key'=pending.id::text and x->'row'->>'status'='rejected') then raise exception 'Permintaan lama harus ditandai digantikan oleh koreksi pembelian'; end if;
    end loop;
    ids:=array_append(ids,cash_id);
  end loop;
  return ids;
end $$;
revoke all on function private.validate_purchase_corrections(jsonb,jsonb,public.users) from public,anon,authenticated;

create or replace function public.apply_changes(p_batch_id uuid,p_changes jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); receipt private.applied_batches; c jsonb; r jsonb; old jsonb; old_rows jsonb:='{}';
  t text; k text; pk text; rev bigint; cols text; updates text; result jsonb:='[]'; item jsonb; original jsonb; part jsonb; parts jsonb;
  purchase_cash_ids text[]; purchase_change boolean;
  next_status text; delta numeric; used numeric; total numeric; paid numeric; previous_dp numeric;
begin
  perform pg_advisory_xact_lock(73801946);
  if jsonb_typeof(p_changes)<>'array' or jsonb_array_length(p_changes)=0 or jsonb_array_length(p_changes)>2000 then raise exception 'Ukuran transaksi tidak valid'; end if;
  select * into receipt from private.applied_batches where id=p_batch_id;
  if found then
    if receipt.actor_id<>u.id or receipt.fingerprint<>md5(p_changes::text) then raise exception 'Identitas transaksi sudah digunakan'; end if;
    return receipt.result;
  end if;
  if (select count(*) from jsonb_array_elements(p_changes))<>(select count(distinct (x->>'table',x->>'key')) from jsonb_array_elements(p_changes) x) then raise exception 'Baris transaksi duplikat'; end if;
  -- Validate all versions under the same lock before changing ANY table.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key';
    if t<>all(array['settings','customers','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) or t is null then raise exception 'Tabel tidak diizinkan'; end if;
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    execute format('select to_jsonb(r) from public.%I r where %I::text=$1 for update',t,pk) into old using k;
    if coalesce((old->>'revision')::bigint,0)<>coalesce((c->>'expected_version')::bigint,-1) then raise exception 'Konflik pada %/%; data lokal tetap disimpan untuk diperiksa',t,k using errcode='40001'; end if;
    old_rows:=jsonb_set(old_rows,array[t||':'||k],coalesce(old,'null'));
  end loop;
  purchase_cash_ids:=private.validate_purchase_corrections(p_changes,old_rows,u);
  -- Write the graph in FK order, not client order.
  for c in select x from jsonb_array_elements(p_changes) x order by array_position(array['settings','parts','units','customers','tickets','cash_entries','day_closes','corrections','audit_log','photos'],x->>'table') loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=nullif(c->'row','null');
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    if r is null then
      if t<>'photos' or old is null or u.role not in ('owner','headops') then raise exception 'Penghapusan tidak diizinkan'; end if;
      r:=old||'{"deleted":true}'::jsonb;
    end if;
    execute format('select to_jsonb(jsonb_populate_record(null::public.%I,$1))',t) into r using r;
    if r->>pk is distinct from k then raise exception 'Identitas baris berubah'; end if;
    if t in ('settings','day_closes') and u.role not in ('owner','headops') then raise exception 'Khusus Owner/Head Ops'; end if;
    if t='settings' and k<>all(array['storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates']) then raise exception 'Pengaturan perangkat tidak boleh dikirim'; end if;
    if t in ('audit_log','day_closes') and old is not null then raise exception 'Catatan permanen tidak dapat diubah'; end if;
    if t='customers' then
      if u.role='teknisi' then
        if old is not null or r->>'notes' is distinct from '' or r->'is_regular' is distinct from 'false'::jsonb
          or not exists(select 1 from jsonb_array_elements(p_changes) x
            where x->>'table'='tickets' and x->'row'->>'customer_id'=k
              and old_rows->('tickets:'||(x->>'key'))='null'::jsonb) then
          raise exception 'Teknisi hanya boleh membuat profil awal bersama nota baru';
        end if;
      elsif u.role not in ('owner','headops','kasir') then raise exception 'Tidak boleh mengubah pelanggan'; end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id);
      elsif old-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision']
        is distinct from r-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision'] then
        raise exception 'Identitas dan pembuat profil tidak dapat diubah';
      end if;
    end if;
    if t='units' then
      if (old is null or old->>'imei' is distinct from r->>'imei') and not private.valid_imei(r->>'imei') then raise exception 'IMEI harus 15 digit dan digit cek valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak boleh menjual/membeli unit'; end if;
      if u.role='kasir' then
        if old is null or old->>'status'<>'stok' or r->>'status'<>'terjual' then raise exception 'Kasir hanya boleh menjual unit stok'; end if;
        r:=r||jsonb_build_object('harga_beli',old->'harga_beli','seller_name',old->'seller_name','seller_phone',old->'seller_phone');
        if (r-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) is distinct from (old-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) then raise exception 'Data pembelian unit tidak boleh diubah Kasir'; end if;
      end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id); end if;
      if (r->>'harga_beli')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'garansi_hari')::int<0 then raise exception 'Harga/garansi unit tidak valid'; end if;
    end if;
    if t='parts' then
      if old is not null and old->'harga_modal' is distinct from r->'harga_modal' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and ((x->>'key'=any(purchase_cash_ids)) or (old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb and x->'row'->>'type'='out' and x->'row'->>'category'='restok_part' and x->'row'->'meta'->'purchase' is not null))) then raise exception 'Perubahan modal harus melalui Restok atau Koreksi Pembelian'; end if;
      if u.role not in ('owner','headops') then
        if old is null then raise exception 'Tidak boleh membuat item stok'; end if;
        r:=r||jsonb_build_object('harga_modal',old->'harga_modal');
        if r-array['stok','revision'] is distinct from old-array['stok','revision'] then raise exception 'Hanya jumlah stok yang dapat berubah'; end if;
      end if;
      if (r->>'stok')::bigint<0 or (r->>'harga_modal')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'min_stok')::bigint<0 then raise exception 'Stok/harga part tidak valid'; end if;
    end if;
    if t='tickets' then
      if old is not null and old->'customer_id' is distinct from r->'customer_id' then
        raise exception 'Pelanggan pada nota yang sudah dibuat tidak dapat diganti';
      end if;
      if r->>'customer_id' is not null and not exists(select 1 from public.customers where id=(r->>'customer_id')::uuid) then
        raise exception 'Profil pelanggan tidak ditemukan';
      end if;
      next_status:=r->>'status';
      if old is null then
        if next_status<>'masuk' then raise exception 'Nota baru harus berstatus masuk'; end if;
        if r->>'garansi_dari' is not null and not exists(
          select 1 from public.tickets source where source.id=(r->>'garansi_dari')::uuid
            and source.status='diambil' and source.garansi_dari is null
        ) then raise exception 'Garansi harus merujuk nota asli yang sudah diambil'; end if;
        r:=r||jsonb_build_object('created_by',u.id);
      elsif old->>'status'<>next_status then
        if old->>'status' in ('diambil','batal') or not ((old->>'status'='masuk' and next_status='dicek') or (old->>'status'='dicek' and next_status='konfirmasi') or (old->>'status'='dicek' and next_status='dikerjakan' and private.has_confirmed_work_history(old,r)) or (old->>'status'='konfirmasi' and next_status='dikerjakan') or (old->>'status'='dikerjakan' and next_status='selesai') or (old->>'status'='selesai' and next_status='diambil') or next_status='batal') then raise exception 'Transisi status servis tidak valid'; end if;
      end if;
      if old is not null and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] then raise exception 'Identitas dan estimasi awal nota tidak dapat diubah'; end if;
      if old->>'status' in ('diambil','batal') and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] then raise exception 'Harga/status nota yang sudah ditutup tidak dapat diubah'; end if;
      if u.role='teknisi' and (next_status in ('diambil','batal') or (r->>'dp')::bigint>0 and old is null) then raise exception 'Teknisi tidak boleh menerima pembayaran/pembatalan'; end if;
      if old is not null and old->>'created_by' is distinct from r->>'created_by' then raise exception 'Pembuat nota tidak dapat diubah'; end if;
      parts:='[]';
      for item in select * from jsonb_array_elements(r->'parts_used') loop
        if (item->>'qty')::int<=0 or (item->>'harga')::bigint<0 then raise exception 'Jumlah/harga part tidak valid'; end if;
        select to_jsonb(p) into part from public.parts p where id=(item->>'partId')::uuid;
        if part is null then raise exception 'Part tidak ditemukan'; end if;
        select x into original from jsonb_array_elements(coalesce(old->'parts_used','[]')) x
          where (item->>'id' is not null and x->>'id'=item->>'id') or (item->>'id' is null and x-'modal'=item-'modal') limit 1;
        if original is not null and original-'modal' is distinct from item-'modal' then raise exception 'Part terpakai harus dibatalkan lalu ditambahkan kembali'; end if;
        item:=item||jsonb_build_object('modal',coalesce(original->'modal',part->'harga_modal'));
        if original is null and u.role not in ('owner','headops') and item->'harga'<>part->'harga_jual' then raise exception 'Harga part berbeda dari stok'; end if;
        parts:=parts||jsonb_build_array(item);
      end loop;
      r:=r||jsonb_build_object('parts_used',parts);
      if (r->>'estimasi')::bigint<0 or (r->>'biaya_jasa')::bigint<0 or (r->>'dp')::bigint<0 or (r->>'piutang')::bigint<0 then raise exception 'Nominal servis tidak valid'; end if;
    end if;
    if t='cash_entries' then
      purchase_change:=k=any(purchase_cash_ids);
      if u.role='teknisi' then raise exception 'Teknisi tidak memiliki akses kas'; end if;
      if old->>'category'='retur_unit' and (r->>'voided')::boolean then
        raise exception 'Retur unit tidak dapat dibatalkan melalui koreksi kas';
      end if;
      if old is null then
        if r->'meta'->>'purchaseRefundFor' is not null and not (r->'meta'->>'purchaseRefundFor'=any(purchase_cash_ids)) then raise exception 'Pengembalian supplier wajib menyertakan koreksi pembelian'; end if;
        if r->'meta'->'purchase' is not null then
          if r->>'category'<>'restok_part' or r->>'type'<>'out' or r->>'ref_type'<>'part' then raise exception 'Snapshot pembelian hanya untuk pembelian sparepart'; end if;
          original:=nullif(old_rows->('parts:'||(r->>'ref_id')),'null');
          select to_jsonb(p) into part from public.parts p where id=(r->>'ref_id')::uuid;
          if part is null or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Pembelian harus menyertakan perubahan stok'; end if;
          delta:=(part->>'stok')::bigint-coalesce((original->>'stok')::bigint,0);
          total:=round((coalesce((original->>'stok')::numeric,0)*coalesce((original->>'harga_modal')::numeric,0)+(r->>'amount')::numeric)/(part->>'stok')::numeric);
          if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=r->>'ref_id' and x->'row'->'meta'->'purchase' is not null and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1 then raise exception 'Satu pembelian harus memiliki satu jurnal pembayaran'; end if;
          if delta<=0 or (part->>'harga_modal')::bigint<>total then raise exception 'Modal pembelian tidak sesuai jumlah dan total pembayaran'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('purchase',jsonb_build_object('qty',delta,'stockBefore',coalesce((original->>'stok')::bigint,0),'costBefore',coalesce((original->>'harga_modal')::bigint,0),'stockAfter',(part->>'stok')::bigint,'costAfter',total,'totalCost',(r->>'amount')::bigint,'partVersion',(part->>'revision')::bigint)));
        end if;
        if r->>'by_user'<>u.id::text then raise exception 'Masuk sebagai staf pembuat transaksi untuk mengirim antrean ini'; end if;
        if (r->>'amount')::bigint<0 or ((r->>'amount')::bigint=0 and not (
          r->>'category'='retur_unit' and r->>'type'='out' and r->>'ref_type'='unit'
          and exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
            and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok'
            and old_rows->('units:'||(x->>'key'))->>'status'='terjual')
        )) or r->>'category'<>all(array['servis','jual_unit','retur_unit','jual_aksesoris','beli_unit','restok_part','operasional','prive','modal_masuk','lainnya']) then raise exception 'Transaksi kas tidak valid'; end if;
        if (r->>'day_key')::date<>((r->>'at')::timestamptz at time zone 'Asia/Makassar')::date then raise exception 'Tanggal kas harus mengikuti zona waktu toko'; end if;
        if exists(select 1 from public.day_closes where day_key=(r->>'day_key')::date) then raise exception 'Kas tanggal ini sudah ditutup'; end if;
        if u.role='kasir' and not ((r->>'type'='in' and r->>'category' in ('servis','jual_unit','jual_aksesoris')) or (r->>'type'='out' and r->>'category'='servis')) then raise exception 'Kategori kas tidak diizinkan untuk Kasir'; end if;
        r:=r||jsonb_build_object('by_user',u.id,'by_name',u.name,'locked',false,'voided',false);
        if r->>'category'='jual_unit' then
          select harga_beli into total from public.units where id=(r->>'ref_id')::uuid;
          if total is null then raise exception 'Unit penjualan tidak ditemukan'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total));
        elsif r->>'category'='retur_unit' then
          original:=old_rows->('units:'||(r->>'ref_id'));
          if r->>'type'<>'out' or r->>'ref_type'<>'unit' or original->>'status' is distinct from 'terjual'
            or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
              and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok') then
            raise exception 'Retur harus menyertakan unit terjual yang kembali ke stok';
          end if;
          if (r->>'amount')::bigint>coalesce((original->>'sold_price')::bigint,0) then raise exception 'Refund melebihi harga jual'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',(original->>'harga_beli')::bigint));
        elsif r->>'category'='jual_aksesoris' then
          select harga_modal into total from public.parts where id=(r->>'ref_id')::uuid;
          if total is null or coalesce((r->'meta'->>'qty')::int,0)<=0 then raise exception 'Part penjualan tidak valid'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total*(r->'meta'->>'qty')::int));
        end if;
      elsif old-array['locked','revision'] = r-array['locked','revision'] and (r->>'locked')::boolean then
        if u.role not in ('owner','headops') or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='day_closes' and x->'row'->>'day_key'=r->>'day_key') then raise exception 'Penguncian kas harus melalui tutup kas'; end if;
      else
        if (old->'meta'->'purchase' is not null or old->'meta'->>'purchaseRefundFor' is not null) and not purchase_change then raise exception 'Gunakan Koreksi Pembelian untuk mengubah kas pembelian tertaut'; end if;
        if not purchase_change and (u.role<>'owner' or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='corrections' and x->'row'->>'entity_id'=k and x->'row'->>'status'='approved' and (x->'row'->'after_data'->>'amount')::bigint=(r->>'amount')::bigint and x->'row'->'after_data'->>'note'=r->>'note' and (x->'row'->'after_data'->>'voided')::int=case when (r->>'voided')::boolean then 1 else 0 end)) then raise exception 'Perubahan kas wajib melalui koreksi Owner'; end if;
        if old-array['amount','note','voided','meta','revision'] is distinct from r-array['amount','note','voided','meta','revision'] then raise exception 'Koreksi tidak boleh mengubah referensi kas'; end if;
        if not purchase_change and r->'meta' is distinct from old->'meta' and not (old->>'category'='servis' and old->>'type'='in' and old->>'note' like 'DP servis %' and old->'meta'->>'paymentKind' is null and r->'meta'=(coalesce(nullif(old->'meta','null'),'{}')||'{"paymentKind":"dp"}'::jsonb)) then raise exception 'Snapshot metadata kas tidak boleh diubah'; end if;
      end if;
    end if;
    if t='day_closes' then r:=r||jsonb_build_object('closed_by',u.id,'closed_by_name',u.name); end if;
    if t='corrections' then
      if r->>'entity'<>'cash' or length(trim(r->>'reason'))=0 or (r->'before_data'->>'amount')::bigint<0 or (r->'after_data'->>'amount')::bigint<0 or r->'after_data'->>'voided'<>all(array['0','1']) then raise exception 'Koreksi kas tidak valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak dapat mengajukan koreksi'; end if;
      if old is null then
        r:=r||jsonb_build_object('requested_by',u.id,'requested_by_name',u.name);
        if u.role<>'owner' and r->>'status'<>'pending' and not (r->>'entity_id'=any(purchase_cash_ids) and r->>'status'='approved' and r->'after_data'->'purchase' is not null) then raise exception 'Persetujuan khusus Owner'; end if;
        if u.role='kasir' and not exists(select 1 from public.cash_entries where id=(r->>'entity_id')::uuid and by_user=u.id) then raise exception 'Hanya transaksi sendiri'; end if;
      elsif (u.role<>'owner' and not (r->>'entity_id'=any(purchase_cash_ids) and r->>'status'='rejected')) or old->>'status'<>'pending' or r-array['status','decided_by','decided_by_name','decided_at','revision'] is distinct from old-array['status','decided_by','decided_by_name','decided_at','revision'] then raise exception 'Koreksi tidak dapat diubah'; end if;
      if r->>'status'<>'pending' then r:=r||jsonb_build_object('decided_by',u.id,'decided_by_name',u.name); end if;
    end if;
    if t='audit_log' then
      if r->>'user_id'<>u.id::text then raise exception 'Masuk sebagai staf pembuat antrean sebelum mengirim transaksi'; end if;
      r:=r||jsonb_build_object('user_id',u.id,'user_name',u.name,'at',now());
    end if;
    if t='photos' then
      if r->>'ref_type'='ticket' and not exists(select 1 from public.tickets where id=(r->>'ref_id')::uuid) then raise exception 'Nota foto tidak ditemukan'; end if;
      if r->>'ref_type' in ('unit','unit-ktp') and not exists(select 1 from public.units where id=(r->>'ref_id')::uuid) then raise exception 'Unit foto tidak ditemukan'; end if;
      if r->>'ref_type'='unit-ktp' and u.role not in ('owner','headops') then raise exception 'KTP khusus Owner/Head Ops'; end if;
      if old is null and r->>'path'<>u.auth_id::text||'/'||k||'.jpg' then raise exception 'Lokasi foto tidak sah'; end if;
      if old is not null and r-array['deleted','revision'] is distinct from old-array['deleted','revision'] then raise exception 'Foto bukti tidak dapat diganti'; end if;
    end if;
    rev:=coalesce((old->>'revision')::bigint,0)+1;
    r:=r||jsonb_build_object('revision',rev);
    select string_agg(format('%I',a.attname),','),string_agg(format('%I=excluded.%I',a.attname,a.attname),',') into cols,updates
      from pg_attribute a where a.attrelid=format('public.%I',t)::regclass and a.attnum>0 and not a.attisdropped;
    execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I,$1) on conflict (%I) do update set %s',t,cols,cols,t,pk,updates) using r;
    result:=result||jsonb_build_array(jsonb_build_object('table',t,'key',k,'revision',rev));
  end loop;
  -- Validate relationships after all rows exist; a failure rolls back the graph.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=c->'row';
    if t='units' and old is not null and old->>'status'='stok' and r->>'status'='terjual' then
      if (r->>'sold_price')::bigint<=0 then raise exception 'Harga jual harus positif'; end if;
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='jual_unit' and x->'row'->>'type'='in' and (x->'row'->>'amount')::bigint=(r->>'sold_price')::bigint) then raise exception 'Penjualan unit harus menyertakan kas yang sesuai'; end if;
    end if;
    if t='units' and old is not null and old->>'status'='terjual' and r->>'status'='stok' then
      if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries'
        and x->'row'->>'ref_id'=k and x->'row'->>'ref_type'='unit' and x->'row'->>'category'='retur_unit'
        and x->'row'->>'type'='out' and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1 then
        raise exception 'Retur unit harus menyertakan satu catatan refund, termasuk refund nol';
      end if;
    end if;
    if t='units' and old is null then
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='beli_unit' and x->'row'->>'type'='out' and (x->'row'->>'amount')::bigint=(r->>'harga_beli')::bigint) then raise exception 'Pembelian unit harus menyertakan kas keluar'; end if;
    end if;
    if t='parts' and old is not null and u.role not in ('owner','headops') then
      delta:=(old->>'stok')::bigint-(r->>'stok')::bigint; used:=0;
      for item in select * from jsonb_array_elements(p_changes) where value->>'table'='tickets' loop
        select coalesce(sum((p->>'qty')::int),0) into total from jsonb_array_elements(item->'row'->'parts_used') p where p->>'partId'=k;
        select coalesce(sum((p->>'qty')::int),0) into previous_dp from jsonb_array_elements(coalesce(old_rows->('tickets:'||(item->>'key'))->'parts_used','[]')) p where p->>'partId'=k;
        used:=used+total-previous_dp;
      end loop;
      select used+coalesce(sum((x->'row'->'meta'->>'qty')::int),0) into used from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'category'='jual_aksesoris' and x->'row'->>'ref_id'=k;
      if delta<>used then raise exception 'Perubahan stok harus sesuai pemakaian/penjualan'; end if;
    end if;
    if t='tickets' then
      for item in select jsonb_build_object('id',p->>'partId') from jsonb_array_elements(coalesce(r->'parts_used','[]')||coalesce(old->'parts_used','[]')) p group by p->>'partId' loop
        select coalesce(sum((p->>'qty')::int),0) into used from jsonb_array_elements(coalesce(r->'parts_used','[]')) p where p->>'partId'=item->>'id';
        select coalesce(sum((p->>'qty')::int),0) into delta from jsonb_array_elements(coalesce(old->'parts_used','[]')) p where p->>'partId'=item->>'id';
        if used<>delta and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=item->>'id') then raise exception 'Part nota harus menyertakan perubahan stok'; end if;
      end loop;
      select case when harga_final then biaya_jasa else estimasi end+coalesce((select sum((p->>'harga')::bigint*(p->>'qty')::int) from jsonb_array_elements(parts_used) p),0) into total from public.tickets where id=k::uuid;
      select coalesce(sum(case when type='in' then amount else -amount end),0),coalesce(sum(case when type='in' and (meta->>'paymentKind'='dp' or (meta->>'paymentKind' is null and note like 'DP servis %')) then amount else 0 end),0) into paid,previous_dp from public.cash_entries where ref_id=k::uuid and category='servis' and not voided;
      if paid<0 then raise exception 'Refund melebihi penerimaan servis'; end if;
      if r->>'status'='diambil' then update public.tickets set piutang=greatest(0,total-paid),dp=previous_dp where id=k::uuid;
      elsif (r->>'dp')::bigint<>previous_dp then raise exception 'DP harus sesuai penerimaan kas'; end if;
    end if;
    if t='day_closes' then
      if (r->>'counted')::bigint<0 then raise exception 'Jumlah uang fisik tidak boleh negatif'; end if;
      select coalesce((select counted from public.day_closes where day_key<>k::date order by closed_at desc limit 1),0)
        +coalesce(sum(case when type='in' then amount else -amount end),0) into total
        from public.cash_entries where not voided and method='tunai'
          and at>coalesce((select closed_at from public.day_closes where day_key<>k::date order by closed_at desc limit 1),'-infinity'::timestamptz)
          and at<=(r->>'closed_at')::timestamptz;
      if total<>(r->>'expected')::bigint or (r->>'selisih')::bigint<>(r->>'counted')::bigint-total then raise exception 'Saldo tutup kas berbeda dari jurnal server'; end if;
    end if;
    if t='cash_entries' and old is null and u.role='kasir' then
      if r->>'category'='servis' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=r->>'ref_id') then raise exception 'Pembayaran harus menyertakan nota'; end if;
      if r->>'category'='jual_unit' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units' and x->>'key'=r->>'ref_id' and x->'row'->>'status'='terjual') then raise exception 'Penjualan harus menyertakan unit'; end if;
      if r->>'category'='jual_aksesoris' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Penjualan harus menyertakan stok'; end if;
    end if;
  end loop;
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) values(u.id,u.name,'cloud-commit','sistem',p_batch_id::text,'Transaksi atomik: '||(select string_agg(x->>'table'||'/'||(x->>'key'),', ') from jsonb_array_elements(p_changes) x));
  insert into private.applied_batches(id,actor_id,fingerprint,result) values(p_batch_id,u.id,md5(p_changes::text),result);
  return result;
end $$;

revoke all on function public.apply_changes(uuid,jsonb) from public,anon;
grant execute on function public.apply_changes(uuid,jsonb) to authenticated;
commit;


-- Review: keep cash corrections, unit cost and returned accessory stock atomic.
begin;
create or replace function private.validate_inventory_corrections(changes jsonb, originals jsonb, actor public.users)
returns text[] language plpgsql security definer set search_path='' as $$
declare c jsonb; source jsonb; target jsonb; prior jsonb; revised jsonb; item_id text; qty bigint; modal bigint; seen text[]:=array[]::text[]; returned_ids text[]:=array[]::text[];
begin
  for c in select x from jsonb_array_elements(changes) x where x->>'table'='cash_entries' loop
    source:=nullif(originals->('cash_entries:'||(c->>'key')),'null');
    select to_jsonb(jsonb_populate_record(null::public.cash_entries,c->'row')) into target;
    if source is null then continue; end if;
    if ((source->>'locked')::boolean or exists(select 1 from public.day_closes where day_key=(source->>'day_key')::date))
      and source-array['locked','revision'] is distinct from target-array['locked','revision'] then raise exception 'Kas tanggal transaksi sudah ditutup; koreksi memerlukan rekonsiliasi pada periode terbuka'; end if;
    if source->>'category'='beli_unit' and source-array['locked','revision'] is distinct from target-array['locked','revision'] then
      if (target->>'voided')::boolean or (source->>'voided')::boolean then raise exception 'Pembelian unit tidak dapat dibatalkan melalui kas; rekonsiliasi diperlukan'; end if;
      if source->'amount' is distinct from target->'amount' then
        item_id:=source->>'ref_id'; prior:=nullif(originals->('units:'||item_id),'null');
        select to_jsonb(jsonb_populate_record(null::public.units,x->'row')) into revised from jsonb_array_elements(changes) x where x->>'table'='units' and x->>'key'=item_id;
        if source->>'ref_type' is distinct from 'unit' or source->>'type' is distinct from 'out' or prior is null or revised is null
          or prior->>'status' is distinct from 'stok' or prior->>'sold_at' is not null or (target->>'amount')::bigint<=0
          or exists(select 1 from public.cash_entries where ref_id=item_id::uuid and category in ('jual_unit','retur_unit'))
          or exists(select 1 from jsonb_array_elements(changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=item_id and x->'row'->>'category' in ('jual_unit','retur_unit'))
          or (select count(*) from public.cash_entries where ref_id=item_id::uuid and category='beli_unit')<>1 then raise exception 'Koreksi pembelian unit harus menyertakan modal unit belum pernah terjual/retur; rekonsiliasi diperlukan'; end if;
        if revised-array['harga_beli','revision'] is distinct from prior-array['harga_beli','revision']
          or (revised->>'harga_beli')::bigint is distinct from (target->>'amount')::bigint then raise exception 'Modal unit harus sama dengan koreksi kas pembelian'; end if;
      end if;
    end if;
    if source->>'category'='jual_unit' and (target->>'voided')::boolean then raise exception 'Pembatalan penjualan unit harus melalui Retur Unit'; end if;
    if source->>'category'='jual_aksesoris' and source->'voided' is distinct from target->'voided' then
      if (source->>'voided')::boolean then raise exception 'Penjualan yang sudah dibatalkan tidak dapat diaktifkan kembali; buat penjualan baru'; end if;
      item_id:=source->>'ref_id'; qty:=(source->'meta'->>'qty')::bigint; modal:=(source->'meta'->>'modal')::bigint;
      prior:=nullif(originals->('parts:'||item_id),'null');
      select to_jsonb(jsonb_populate_record(null::public.parts,x->'row')) into revised from jsonb_array_elements(changes) x where x->>'table'='parts' and x->>'key'=item_id;
      if item_id=any(seen) or source->>'ref_type' is distinct from 'part' or source->>'type' is distinct from 'in' or qty is null or qty<=0 or modal is null or modal<0
        or prior is null or revised is null then raise exception 'Pembatalan penjualan harus menyertakan stok dan jumlah barang yang valid'; end if;
      seen:=array_append(seen,item_id);
      if revised-array['stok','harga_modal','revision'] is distinct from prior-array['stok','harga_modal','revision']
        or (revised->>'stok')::bigint is distinct from (prior->>'stok')::bigint+qty
        or (revised->>'harga_modal')::bigint is distinct from round(((prior->>'stok')::numeric*(prior->>'harga_modal')::numeric+modal)/((prior->>'stok')::numeric+qty))
        or exists(select 1 from jsonb_array_elements(changes) x where x->>'table'='cash_entries' and x->>'key'<>c->>'key' and x->'row'->>'ref_id'=item_id)
        or exists(select 1 from jsonb_array_elements(changes) x where x->>'table'='tickets' and exists(select 1 from jsonb_array_elements(coalesce(x->'row'->'parts_used','[]')||coalesce(originals->('tickets:'||(x->>'key'))->'parts_used','[]')) p where p->>'partId'=item_id)) then raise exception 'Pembatalan penjualan harus mengembalikan stok tepat satu kali dan memulihkan modal asli tanpa perubahan barang lain'; end if;
      returned_ids:=array_append(returned_ids,c->>'key');
    end if;
  end loop;
  for c in select x from jsonb_array_elements(changes) x where x->>'table'='units' loop
    prior:=nullif(originals->('units:'||(c->>'key')),'null'); revised:=c->'row';
    -- Cashier sync rows hide purchase cost. Match the canonicalization used
    -- below before deciding whether this is an attempted cost correction.
    if actor.role='kasir' and prior is not null then revised:=revised||jsonb_build_object('harga_beli',prior->'harga_beli'); end if;
    if prior is not null and prior->'harga_beli' is distinct from revised->'harga_beli' then
      if not exists(select 1 from jsonb_array_elements(changes) x where x->>'table'='cash_entries'
        and x->'row'->>'category'='beli_unit' and x->'row'->>'ref_type'='unit' and x->'row'->>'ref_id'=c->>'key'
        and nullif(originals->('cash_entries:'||(x->>'key')),'null') is not null
        and originals->('cash_entries:'||(x->>'key'))->'amount' is distinct from x->'row'->'amount'
        and (x->'row'->>'amount')::bigint=(revised->>'harga_beli')::bigint) then raise exception 'Modal unit hanya dapat diubah bersama koreksi pembelian'; end if;
    end if;
  end loop;
  return returned_ids;
end $$;
revoke all on function private.validate_inventory_corrections(jsonb,jsonb,public.users) from public,anon,authenticated;

create or replace function public.apply_changes(p_batch_id uuid,p_changes jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); receipt private.applied_batches; c jsonb; r jsonb; old jsonb; old_rows jsonb:='{}';
  t text; k text; pk text; rev bigint; cols text; updates text; result jsonb:='[]'; item jsonb; original jsonb; part jsonb; parts jsonb;
  purchase_cash_ids text[]; returned_cash_ids text[]; purchase_change boolean;
  next_status text; delta numeric; used numeric; total numeric; paid numeric; previous_dp numeric;
begin
  perform pg_advisory_xact_lock(73801946);
  if jsonb_typeof(p_changes)<>'array' or jsonb_array_length(p_changes)=0 or jsonb_array_length(p_changes)>2000 then raise exception 'Ukuran transaksi tidak valid'; end if;
  select * into receipt from private.applied_batches where id=p_batch_id;
  if found then
    if receipt.actor_id<>u.id or receipt.fingerprint<>md5(p_changes::text) then raise exception 'Identitas transaksi sudah digunakan'; end if;
    return receipt.result;
  end if;
  if (select count(*) from jsonb_array_elements(p_changes))<>(select count(distinct (x->>'table',x->>'key')) from jsonb_array_elements(p_changes) x) then raise exception 'Baris transaksi duplikat'; end if;
  -- Validate all versions under the same lock before changing ANY table.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key';
    if t<>all(array['settings','customers','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) or t is null then raise exception 'Tabel tidak diizinkan'; end if;
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    execute format('select to_jsonb(r) from public.%I r where %I::text=$1 for update',t,pk) into old using k;
    if coalesce((old->>'revision')::bigint,0)<>coalesce((c->>'expected_version')::bigint,-1) then raise exception 'Konflik pada %/%; data lokal tetap disimpan untuk diperiksa',t,k using errcode='40001'; end if;
    old_rows:=jsonb_set(old_rows,array[t||':'||k],coalesce(old,'null'));
  end loop;
  purchase_cash_ids:=private.validate_purchase_corrections(p_changes,old_rows,u);
  returned_cash_ids:=private.validate_inventory_corrections(p_changes,old_rows,u);
  -- Write the graph in FK order, not client order.
  for c in select x from jsonb_array_elements(p_changes) x order by array_position(array['settings','parts','units','customers','tickets','cash_entries','day_closes','corrections','audit_log','photos'],x->>'table') loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=nullif(c->'row','null');
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    if r is null then
      if t<>'photos' or old is null or u.role not in ('owner','headops') then raise exception 'Penghapusan tidak diizinkan'; end if;
      r:=old||'{"deleted":true}'::jsonb;
    end if;
    execute format('select to_jsonb(jsonb_populate_record(null::public.%I,$1))',t) into r using r;
    if r->>pk is distinct from k then raise exception 'Identitas baris berubah'; end if;
    if t in ('settings','day_closes') and u.role not in ('owner','headops') then raise exception 'Khusus Owner/Head Ops'; end if;
    if t='settings' and k<>all(array['storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates']) then raise exception 'Pengaturan perangkat tidak boleh dikirim'; end if;
    if t in ('audit_log','day_closes') and old is not null then raise exception 'Catatan permanen tidak dapat diubah'; end if;
    if t='customers' then
      if u.role='teknisi' then
        if old is not null or r->>'notes' is distinct from '' or r->'is_regular' is distinct from 'false'::jsonb
          or not exists(select 1 from jsonb_array_elements(p_changes) x
            where x->>'table'='tickets' and x->'row'->>'customer_id'=k
              and old_rows->('tickets:'||(x->>'key'))='null'::jsonb) then
          raise exception 'Teknisi hanya boleh membuat profil awal bersama nota baru';
        end if;
      elsif u.role not in ('owner','headops','kasir') then raise exception 'Tidak boleh mengubah pelanggan'; end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id);
      elsif old-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision']
        is distinct from r-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision'] then
        raise exception 'Identitas dan pembuat profil tidak dapat diubah';
      end if;
    end if;
    if t='units' then
      if (old is null or old->>'imei' is distinct from r->>'imei') and not private.valid_imei(r->>'imei') then raise exception 'IMEI harus 15 digit dan digit cek valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak boleh menjual/membeli unit'; end if;
      if u.role='kasir' then
        if old is null or old->>'status'<>'stok' or r->>'status'<>'terjual' then raise exception 'Kasir hanya boleh menjual unit stok'; end if;
        r:=r||jsonb_build_object('harga_beli',old->'harga_beli','seller_name',old->'seller_name','seller_phone',old->'seller_phone');
        if (r-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) is distinct from (old-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) then raise exception 'Data pembelian unit tidak boleh diubah Kasir'; end if;
      end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id); end if;
      if (r->>'harga_beli')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'garansi_hari')::int<0 then raise exception 'Harga/garansi unit tidak valid'; end if;
    end if;
    if t='parts' then
      if u.role not in ('owner','headops') then
        if old is null then raise exception 'Tidak boleh membuat item stok'; end if;
        r:=r||jsonb_build_object('harga_modal',old->'harga_modal');
        if r-array['stok','revision'] is distinct from old-array['stok','revision'] then raise exception 'Hanya jumlah stok yang dapat berubah'; end if;
      end if;
      if old is not null and old->'harga_modal' is distinct from r->'harga_modal' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and ((x->>'key'=any(purchase_cash_ids)) or (x->>'key'=any(returned_cash_ids)) or (old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb and x->'row'->>'type'='out' and x->'row'->>'category'='restok_part' and x->'row'->'meta'->'purchase' is not null))) then raise exception 'Perubahan modal harus melalui Restok atau Koreksi Pembelian'; end if;
      if (r->>'stok')::bigint<0 or (r->>'harga_modal')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'min_stok')::bigint<0 then raise exception 'Stok/harga part tidak valid'; end if;
    end if;
    if t='tickets' then
      if old is not null and old->'customer_id' is distinct from r->'customer_id' then
        raise exception 'Pelanggan pada nota yang sudah dibuat tidak dapat diganti';
      end if;
      if r->>'customer_id' is not null and not exists(select 1 from public.customers where id=(r->>'customer_id')::uuid) then
        raise exception 'Profil pelanggan tidak ditemukan';
      end if;
      next_status:=r->>'status';
      if old is null then
        if next_status<>'masuk' then raise exception 'Nota baru harus berstatus masuk'; end if;
        if r->>'garansi_dari' is not null and not exists(
          select 1 from public.tickets source where source.id=(r->>'garansi_dari')::uuid
            and source.status='diambil' and source.garansi_dari is null
        ) then raise exception 'Garansi harus merujuk nota asli yang sudah diambil'; end if;
        r:=r||jsonb_build_object('created_by',u.id);
      elsif old->>'status'<>next_status then
        if old->>'status' in ('diambil','batal') or not ((old->>'status'='masuk' and next_status='dicek') or (old->>'status'='dicek' and next_status='konfirmasi') or (old->>'status'='dicek' and next_status='dikerjakan' and private.has_confirmed_work_history(old,r)) or (old->>'status'='konfirmasi' and next_status='dikerjakan') or (old->>'status'='dikerjakan' and next_status='selesai') or (old->>'status'='selesai' and next_status='diambil') or next_status='batal') then raise exception 'Transisi status servis tidak valid'; end if;
      end if;
      if old is not null and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] then raise exception 'Identitas dan estimasi awal nota tidak dapat diubah'; end if;
      if old->>'status' in ('diambil','batal') and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','dp','piutang','updated_at','revision'] then raise exception 'Harga/status nota yang sudah ditutup tidak dapat diubah'; end if;
      if u.role='teknisi' and (next_status in ('diambil','batal') or (r->>'dp')::bigint>0 and old is null) then raise exception 'Teknisi tidak boleh menerima pembayaran/pembatalan'; end if;
      if old is not null and old->>'created_by' is distinct from r->>'created_by' then raise exception 'Pembuat nota tidak dapat diubah'; end if;
      parts:='[]';
      for item in select * from jsonb_array_elements(r->'parts_used') loop
        if (item->>'qty')::int<=0 or (item->>'harga')::bigint<0 then raise exception 'Jumlah/harga part tidak valid'; end if;
        select to_jsonb(p) into part from public.parts p where id=(item->>'partId')::uuid;
        if part is null then raise exception 'Part tidak ditemukan'; end if;
        select x into original from jsonb_array_elements(coalesce(old->'parts_used','[]')) x
          where (item->>'id' is not null and x->>'id'=item->>'id') or (item->>'id' is null and x-'modal'=item-'modal') limit 1;
        if original is not null and original-'modal' is distinct from item-'modal' then raise exception 'Part terpakai harus dibatalkan lalu ditambahkan kembali'; end if;
        item:=item||jsonb_build_object('modal',coalesce(original->'modal',part->'harga_modal'));
        if original is null and u.role not in ('owner','headops') and item->'harga'<>part->'harga_jual' then raise exception 'Harga part berbeda dari stok'; end if;
        parts:=parts||jsonb_build_array(item);
      end loop;
      r:=r||jsonb_build_object('parts_used',parts);
      if (r->>'estimasi')::bigint<0 or (r->>'biaya_jasa')::bigint<0 or (r->>'dp')::bigint<0 or (r->>'piutang')::bigint<0 then raise exception 'Nominal servis tidak valid'; end if;
    end if;
    if t='cash_entries' then
      purchase_change:=k=any(purchase_cash_ids);
      if u.role='teknisi' then raise exception 'Teknisi tidak memiliki akses kas'; end if;
      if old->>'category'='retur_unit' and (r->>'voided')::boolean then
        raise exception 'Retur unit tidak dapat dibatalkan melalui koreksi kas';
      end if;
      if old is null then
        if r->'meta'->>'purchaseRefundFor' is not null and not (r->'meta'->>'purchaseRefundFor'=any(purchase_cash_ids)) then raise exception 'Pengembalian supplier wajib menyertakan koreksi pembelian'; end if;
        if r->'meta'->'purchase' is not null then
          if r->>'category'<>'restok_part' or r->>'type'<>'out' or r->>'ref_type'<>'part' then raise exception 'Snapshot pembelian hanya untuk pembelian sparepart'; end if;
          original:=nullif(old_rows->('parts:'||(r->>'ref_id')),'null');
          select to_jsonb(p) into part from public.parts p where id=(r->>'ref_id')::uuid;
          if part is null or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Pembelian harus menyertakan perubahan stok'; end if;
          delta:=(part->>'stok')::bigint-coalesce((original->>'stok')::bigint,0);
          total:=round((coalesce((original->>'stok')::numeric,0)*coalesce((original->>'harga_modal')::numeric,0)+(r->>'amount')::numeric)/(part->>'stok')::numeric);
          if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=r->>'ref_id' and x->'row'->'meta'->'purchase' is not null and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1 then raise exception 'Satu pembelian harus memiliki satu jurnal pembayaran'; end if;
          if delta<=0 or (part->>'harga_modal')::bigint<>total then raise exception 'Modal pembelian tidak sesuai jumlah dan total pembayaran'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('purchase',jsonb_build_object('qty',delta,'stockBefore',coalesce((original->>'stok')::bigint,0),'costBefore',coalesce((original->>'harga_modal')::bigint,0),'stockAfter',(part->>'stok')::bigint,'costAfter',total,'totalCost',(r->>'amount')::bigint,'partVersion',(part->>'revision')::bigint)));
        end if;
        if r->>'by_user'<>u.id::text then raise exception 'Masuk sebagai staf pembuat transaksi untuk mengirim antrean ini'; end if;
        if (r->>'amount')::bigint<0 or ((r->>'amount')::bigint=0 and not (
          r->>'category'='retur_unit' and r->>'type'='out' and r->>'ref_type'='unit'
          and exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
            and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok'
            and old_rows->('units:'||(x->>'key'))->>'status'='terjual')
        )) or r->>'category'<>all(array['servis','jual_unit','retur_unit','jual_aksesoris','beli_unit','restok_part','operasional','prive','modal_masuk','lainnya']) then raise exception 'Transaksi kas tidak valid'; end if;
        if (r->>'day_key')::date<>((r->>'at')::timestamptz at time zone 'Asia/Makassar')::date then raise exception 'Tanggal kas harus mengikuti zona waktu toko'; end if;
        if exists(select 1 from public.day_closes where day_key=(r->>'day_key')::date) then raise exception 'Kas tanggal ini sudah ditutup'; end if;
        if u.role='kasir' and not ((r->>'type'='in' and r->>'category' in ('servis','jual_unit','jual_aksesoris')) or (r->>'type'='out' and r->>'category'='servis')) then raise exception 'Kategori kas tidak diizinkan untuk Kasir'; end if;
        r:=r||jsonb_build_object('by_user',u.id,'by_name',u.name,'locked',false,'voided',false);
        if r->>'category'='jual_unit' then
          select harga_beli into total from public.units where id=(r->>'ref_id')::uuid;
          if total is null then raise exception 'Unit penjualan tidak ditemukan'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total));
        elsif r->>'category'='retur_unit' then
          original:=old_rows->('units:'||(r->>'ref_id'));
          if r->>'type'<>'out' or r->>'ref_type'<>'unit' or original->>'status' is distinct from 'terjual'
            or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
              and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok') then
            raise exception 'Retur harus menyertakan unit terjual yang kembali ke stok';
          end if;
          if (r->>'amount')::bigint>coalesce((original->>'sold_price')::bigint,0) then raise exception 'Refund melebihi harga jual'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',(original->>'harga_beli')::bigint));
        elsif r->>'category'='jual_aksesoris' then
          select harga_modal into total from public.parts where id=(r->>'ref_id')::uuid;
          if total is null or coalesce((r->'meta'->>'qty')::int,0)<=0 then raise exception 'Part penjualan tidak valid'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total*(r->'meta'->>'qty')::int));
        end if;
      elsif old-array['locked','revision'] = r-array['locked','revision'] and (r->>'locked')::boolean then
        if u.role not in ('owner','headops') or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='day_closes' and x->'row'->>'day_key'=r->>'day_key') then raise exception 'Penguncian kas harus melalui tutup kas'; end if;
      else
        if (old->'meta'->'purchase' is not null or old->'meta'->>'purchaseRefundFor' is not null) and not purchase_change then raise exception 'Gunakan Koreksi Pembelian untuk mengubah kas pembelian tertaut'; end if;
        if not purchase_change and (u.role<>'owner' or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='corrections' and x->'row'->>'entity_id'=k and x->'row'->>'status'='approved' and (x->'row'->'after_data'->>'amount')::bigint=(r->>'amount')::bigint and x->'row'->'after_data'->>'note'=r->>'note' and (x->'row'->'after_data'->>'voided')::int=case when (r->>'voided')::boolean then 1 else 0 end)) then raise exception 'Perubahan kas wajib melalui koreksi Owner'; end if;
        if old-array['amount','note','voided','meta','revision'] is distinct from r-array['amount','note','voided','meta','revision'] then raise exception 'Koreksi tidak boleh mengubah referensi kas'; end if;
        if not purchase_change and r->'meta' is distinct from old->'meta' and not (old->>'category'='servis' and old->>'type'='in' and old->>'note' like 'DP servis %' and old->'meta'->>'paymentKind' is null and r->'meta'=(coalesce(nullif(old->'meta','null'),'{}')||'{"paymentKind":"dp"}'::jsonb)) then raise exception 'Snapshot metadata kas tidak boleh diubah'; end if;
      end if;
    end if;
    if t='day_closes' then r:=r||jsonb_build_object('closed_by',u.id,'closed_by_name',u.name); end if;
    if t='corrections' then
      if r->>'entity'<>'cash' or length(trim(r->>'reason'))=0 or (r->'before_data'->>'amount')::bigint<0 or (r->'after_data'->>'amount')::bigint<0 or r->'after_data'->>'voided'<>all(array['0','1']) then raise exception 'Koreksi kas tidak valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak dapat mengajukan koreksi'; end if;
      if old is null then
        r:=r||jsonb_build_object('requested_by',u.id,'requested_by_name',u.name);
        if u.role<>'owner' and r->>'status'<>'pending' and not (r->>'entity_id'=any(purchase_cash_ids) and r->>'status'='approved' and r->'after_data'->'purchase' is not null) then raise exception 'Persetujuan khusus Owner'; end if;
        if u.role='kasir' and not exists(select 1 from public.cash_entries where id=(r->>'entity_id')::uuid and by_user=u.id) then raise exception 'Hanya transaksi sendiri'; end if;
      elsif (u.role<>'owner' and not (r->>'entity_id'=any(purchase_cash_ids) and r->>'status'='rejected')) or old->>'status'<>'pending' or r-array['status','decided_by','decided_by_name','decided_at','revision'] is distinct from old-array['status','decided_by','decided_by_name','decided_at','revision'] then raise exception 'Koreksi tidak dapat diubah'; end if;
      if r->>'status'<>'pending' then r:=r||jsonb_build_object('decided_by',u.id,'decided_by_name',u.name); end if;
    end if;
    if t='audit_log' then
      if r->>'user_id'<>u.id::text then raise exception 'Masuk sebagai staf pembuat antrean sebelum mengirim transaksi'; end if;
      r:=r||jsonb_build_object('user_id',u.id,'user_name',u.name,'at',now());
    end if;
    if t='photos' then
      if r->>'ref_type'='ticket' and not exists(select 1 from public.tickets where id=(r->>'ref_id')::uuid) then raise exception 'Nota foto tidak ditemukan'; end if;
      if r->>'ref_type' in ('unit','unit-ktp') and not exists(select 1 from public.units where id=(r->>'ref_id')::uuid) then raise exception 'Unit foto tidak ditemukan'; end if;
      if r->>'ref_type'='unit-ktp' and u.role not in ('owner','headops') then raise exception 'KTP khusus Owner/Head Ops'; end if;
      if old is null and r->>'path'<>u.auth_id::text||'/'||k||'.jpg' then raise exception 'Lokasi foto tidak sah'; end if;
      if old is not null and r-array['deleted','revision'] is distinct from old-array['deleted','revision'] then raise exception 'Foto bukti tidak dapat diganti'; end if;
    end if;
    rev:=coalesce((old->>'revision')::bigint,0)+1;
    r:=r||jsonb_build_object('revision',rev);
    select string_agg(format('%I',a.attname),','),string_agg(format('%I=excluded.%I',a.attname,a.attname),',') into cols,updates
      from pg_attribute a where a.attrelid=format('public.%I',t)::regclass and a.attnum>0 and not a.attisdropped;
    execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I,$1) on conflict (%I) do update set %s',t,cols,cols,t,pk,updates) using r;
    result:=result||jsonb_build_array(jsonb_build_object('table',t,'key',k,'revision',rev));
  end loop;
  -- Validate relationships after all rows exist; a failure rolls back the graph.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=c->'row';
    if t='units' and old is not null and old->>'status'='stok' and r->>'status'='terjual' then
      if (r->>'sold_price')::bigint<=0 then raise exception 'Harga jual harus positif'; end if;
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='jual_unit' and x->'row'->>'type'='in' and (x->'row'->>'amount')::bigint=(r->>'sold_price')::bigint) then raise exception 'Penjualan unit harus menyertakan kas yang sesuai'; end if;
    end if;
    if t='units' and old is not null and old->>'status'='terjual' and r->>'status'='stok' then
      if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries'
        and x->'row'->>'ref_id'=k and x->'row'->>'ref_type'='unit' and x->'row'->>'category'='retur_unit'
        and x->'row'->>'type'='out' and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1 then
        raise exception 'Retur unit harus menyertakan satu catatan refund, termasuk refund nol';
      end if;
    end if;
    if t='units' and old is null then
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='beli_unit' and x->'row'->>'type'='out' and (x->'row'->>'amount')::bigint=(r->>'harga_beli')::bigint) then raise exception 'Pembelian unit harus menyertakan kas keluar'; end if;
    end if;
    if t='parts' and old is not null and u.role not in ('owner','headops') then
      delta:=(old->>'stok')::bigint-(r->>'stok')::bigint; used:=0;
      for item in select * from jsonb_array_elements(p_changes) where value->>'table'='tickets' loop
        select coalesce(sum((p->>'qty')::int),0) into total from jsonb_array_elements(item->'row'->'parts_used') p where p->>'partId'=k;
        select coalesce(sum((p->>'qty')::int),0) into previous_dp from jsonb_array_elements(coalesce(old_rows->('tickets:'||(item->>'key'))->'parts_used','[]')) p where p->>'partId'=k;
        used:=used+total-previous_dp;
      end loop;
      select used+coalesce(sum((x->'row'->'meta'->>'qty')::int),0) into used from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'category'='jual_aksesoris' and x->'row'->>'ref_id'=k;
      if delta<>used then raise exception 'Perubahan stok harus sesuai pemakaian/penjualan'; end if;
    end if;
    if t='tickets' then
      for item in select jsonb_build_object('id',p->>'partId') from jsonb_array_elements(coalesce(r->'parts_used','[]')||coalesce(old->'parts_used','[]')) p group by p->>'partId' loop
        select coalesce(sum((p->>'qty')::int),0) into used from jsonb_array_elements(coalesce(r->'parts_used','[]')) p where p->>'partId'=item->>'id';
        select coalesce(sum((p->>'qty')::int),0) into delta from jsonb_array_elements(coalesce(old->'parts_used','[]')) p where p->>'partId'=item->>'id';
        if used<>delta and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=item->>'id') then raise exception 'Part nota harus menyertakan perubahan stok'; end if;
      end loop;
      select case when harga_final then biaya_jasa else estimasi end+coalesce((select sum((p->>'harga')::bigint*(p->>'qty')::int) from jsonb_array_elements(parts_used) p),0) into total from public.tickets where id=k::uuid;
      select coalesce(sum(case when type='in' then amount else -amount end),0),coalesce(sum(case when type='in' and (meta->>'paymentKind'='dp' or (meta->>'paymentKind' is null and note like 'DP servis %')) then amount else 0 end),0) into paid,previous_dp from public.cash_entries where ref_id=k::uuid and category='servis' and not voided;
      if paid<0 then raise exception 'Refund melebihi penerimaan servis'; end if;
      if r->>'status'='diambil' then update public.tickets set piutang=greatest(0,total-paid),dp=previous_dp where id=k::uuid;
      elsif (r->>'dp')::bigint<>previous_dp then raise exception 'DP harus sesuai penerimaan kas'; end if;
    end if;
    if t='day_closes' then
      if (r->>'counted')::bigint<0 then raise exception 'Jumlah uang fisik tidak boleh negatif'; end if;
      select coalesce((select counted from public.day_closes where day_key<>k::date order by closed_at desc limit 1),0)
        +coalesce(sum(case when type='in' then amount else -amount end),0) into total
        from public.cash_entries where not voided and method='tunai'
          and at>coalesce((select closed_at from public.day_closes where day_key<>k::date order by closed_at desc limit 1),'-infinity'::timestamptz)
          and at<=(r->>'closed_at')::timestamptz;
      if total<>(r->>'expected')::bigint or (r->>'selisih')::bigint<>(r->>'counted')::bigint-total then raise exception 'Saldo tutup kas berbeda dari jurnal server'; end if;
    end if;
    if t='cash_entries' and old is null and u.role='kasir' then
      if r->>'category'='servis' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=r->>'ref_id') then raise exception 'Pembayaran harus menyertakan nota'; end if;
      if r->>'category'='jual_unit' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units' and x->>'key'=r->>'ref_id' and x->'row'->>'status'='terjual') then raise exception 'Penjualan harus menyertakan unit'; end if;
      if r->>'category'='jual_aksesoris' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Penjualan harus menyertakan stok'; end if;
    end if;
  end loop;
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) values(u.id,u.name,'cloud-commit','sistem',p_batch_id::text,'Transaksi atomik: '||(select string_agg(x->>'table'||'/'||(x->>'key'),', ') from jsonb_array_elements(p_changes) x));
  insert into private.applied_batches(id,actor_id,fingerprint,result) values(p_batch_id,u.id,md5(p_changes::text),result);
  return result;
end $$;

revoke all on function public.apply_changes(uuid,jsonb) from public,anon;
grant execute on function public.apply_changes(uuid,jsonb) to authenticated;
commit;

-- v1.1: keep one stock mistake from blocking or distorting later records.
-- Redefines functions only; no business row is changed. Safe to run once more.
begin;
-- A claim made within seven days of collection covers its parts. The date of
-- the claim counts, so a long repair queue never costs the customer that right.
create or replace function private.warranty_covers(claim jsonb) returns boolean
language sql stable set search_path='' as $$
  select coalesce((
    select floor((extract(epoch from (claim->>'created_at')::timestamptz)*1000-(
      select (h->>'at')::numeric from jsonb_array_elements(source.history) with ordinality x(h,n) where h->>'status'='diambil' order by n desc limit 1
    ))/86400000)<=7
    from public.tickets source where source.id=(claim->>'garansi_dari')::uuid
  ),false);
$$;
revoke all on function private.warranty_covers(jsonb) from public,anon,authenticated;

create or replace function private.visible_row(t text,r jsonb,staff_role text) returns jsonb
language plpgsql immutable set search_path='' as $$
begin
  if t='users' then return r-'auth_id'; end if;
  if staff_role in ('owner','headops') then return r; end if;
  if t='units' then return r||jsonb_build_object('harga_beli',0,'seller_name','','seller_phone',''); end if;
  if t='parts' then return r||jsonb_build_object('harga_modal',0); end if;
  if t='cash_entries' then return r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||'{"modal":0}'::jsonb); end if;
  if t='tickets' then
    return r||jsonb_build_object('parts_used',(select coalesce(jsonb_agg(p||'{"modal":0}'::jsonb),'[]') from jsonb_array_elements(r->'parts_used') p));
  end if;
  -- Cashiers must know that a day is closed, not how much was in the drawer.
  if t='day_closes' then return r||jsonb_build_object('expected',0,'counted',0,'selisih',0,'note',''); end if;
  return r;
end $$;
revoke all on function private.visible_row(text,jsonb,text) from public,anon,authenticated;

create or replace function public.sync_page(p_table text,p_after text default null,p_limit integer default 200) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); pk text; condition text:='true'; rows jsonb; lim integer:=least(greatest(p_limit,1),200);
begin
  if p_table<>all(array['users','settings','customers','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) then raise exception 'Bukan tabel sinkronisasi'; end if;
  pk:=case p_table when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
  if p_table='settings' then condition:=$q$key in ('storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates')$q$; end if;
  if p_table='audit_log' and u.role<>'owner' then condition:='false'; end if;
  if p_table='day_closes' and u.role not in ('owner','headops','kasir') then condition:='false'; end if;
  if p_table='cash_entries' and u.role not in ('owner','headops') then
    condition:=case when u.role='kasir' then format('by_user=%L::uuid and category in (''servis'',''jual_unit'',''jual_aksesoris'')',u.id) else 'false' end;
  end if;
  if p_table='corrections' and u.role not in ('owner','headops') then condition:=format('requested_by=%L::uuid',u.id); end if;
  if p_table='photos' and u.role not in ('owner','headops') then condition:='ref_type<>''unit-ktp'''; end if;
  execute format('select coalesce(jsonb_agg(private.visible_row($3,to_jsonb(r),$4)),''[]'') from (select * from public.%I where (%s) and ($1 is null or %I::text>$1) order by %I::text limit $2) r',p_table,condition,pk,pk)
    into rows using p_after,lim,p_table,u.role;
  return jsonb_build_object('rows',rows,'next',case when jsonb_array_length(rows)=lim then rows->(lim-1)->>pk else null end);
end $$;
revoke all on function public.sync_page(text,text,integer) from public,anon;
grant execute on function public.sync_page(text,text,integer) to authenticated;

create or replace function private.validate_purchase_corrections(changes jsonb, originals jsonb, actor public.users)
returns text[] language plpgsql security definer set search_path='' as $$
declare c jsonb; proposal jsonb; source jsonb; target jsonb; old_part jsonb; new_part jsonb; snap jsonb;
  b jsonb; a jsonb; expected_meta jsonb; refund_row jsonb; pending public.corrections;
  cash_id text; part_id text; ids text[]:=array[]::text[]; used_parts text[]:=array[]::text[];
  quantity bigint; old_quantity bigint; base_stock bigint; base_cost bigint; net_cost bigint; old_net bigint; refunds bigint;
  stock bigint; cost bigint; refund_count int; kind text;
begin
  for c in select x from jsonb_array_elements(changes) x where x->>'table'='corrections' and x->'row'->'after_data'->'purchase' is not null loop
    proposal:=c->'row'; cash_id:=proposal->>'entity_id';
    if actor.role not in ('owner','headops') or proposal->>'status'<>'approved' or proposal->>'entity'<>'cash'
      or coalesce(length(trim(proposal->>'reason')),0)=0 or originals->('corrections:'||(c->>'key')) is distinct from 'null'::jsonb
      or cash_id=any(ids) then raise exception 'Koreksi pembelian langsung hanya untuk Owner/HO dan harus berupa catatan baru'; end if;
    source:=nullif(originals->('cash_entries:'||cash_id),'null');
    select x->'row' into target from jsonb_array_elements(changes) x where x->>'table'='cash_entries' and x->>'key'=cash_id;
    if source is null or target is null or source->>'category'<>'restok_part' or source->>'type'<>'out'
      or source->>'ref_type'<>'part' or (source->>'voided')::boolean then raise exception 'Sumber koreksi pembelian tidak valid'; end if;
    if (source->>'locked')::boolean or exists(select 1 from public.day_closes where day_key=(source->>'day_key')::date) then raise exception 'Kas pembelian sudah ditutup'; end if;
    part_id:=source->>'ref_id'; old_part:=nullif(originals->('parts:'||part_id),'null');
    if part_id=any(used_parts) then raise exception 'Satu transaksi hanya boleh mengoreksi satu pembelian per barang'; end if;
    used_parts:=array_append(used_parts,part_id);
    select x->'row' into new_part from jsonb_array_elements(changes) x where x->>'table'='parts' and x->>'key'=part_id;
    if old_part is null or new_part is null or new_part-array['stok','harga_modal','revision'] is distinct from old_part-array['stok','harga_modal','revision'] then raise exception 'Koreksi pembelian harus menyertakan stok dan modal barang yang sama'; end if;
    select coalesce(sum(amount),0) into refunds from public.cash_entries where ref_type='part' and ref_id=part_id::uuid and type='in' and not voided and meta->>'purchaseRefundFor'=cash_id;
    old_net:=(source->>'amount')::bigint-refunds;
    snap:=source->'meta'->'purchase';
    if snap is not null then
      -- Name, price and minimum edits also advance the revision. Refuse only when
      -- goods moved after this purchase, because that cost is already historical.
      if (snap->>'partVersion')::bigint is distinct from (old_part->>'revision')::bigint and (
        exists(select 1 from public.cash_entries where ref_type='part' and ref_id=part_id::uuid and id<>cash_id::uuid and at>=(source->>'at')::timestamptz
          and (category='jual_aksesoris' or (category='restok_part' and type='out')))
        or exists(select 1 from public.tickets t cross join lateral jsonb_array_elements(t.parts_used) p where p->>'partId'=part_id and t.updated_at>=(source->>'at')::timestamptz)
      ) then raise exception 'Barang sudah dijual, dipakai, atau direstok setelah pembelian; rekonsiliasi diperlukan'; end if;
      if (snap->>'stockAfter')::bigint is distinct from (old_part->>'stok')::bigint
        or (snap->>'costAfter')::bigint is distinct from (old_part->>'harga_modal')::bigint
        or (snap->>'totalCost')::bigint is distinct from old_net then raise exception 'Stok atau pembelian sudah berubah; rekonsiliasi diperlukan'; end if;
      old_quantity:=(snap->>'qty')::bigint; base_stock:=(snap->>'stockBefore')::bigint; base_cost:=(snap->>'costBefore')::bigint;
    else
      if (select count(*) from public.cash_entries where ref_type='part' and ref_id=part_id::uuid and type='out' and category='restok_part')<>1
        or exists(select 1 from public.cash_entries where ref_type='part' and ref_id=part_id::uuid and category='jual_aksesoris')
        or exists(select 1 from public.tickets t cross join lateral jsonb_array_elements(t.parts_used) p where p->>'partId'=part_id)
        or (old_part->>'stok')::bigint<=0 or old_net<0 then raise exception 'Pembelian lama dengan pemakaian atau beberapa pembelian memerlukan rekonsiliasi'; end if;
      old_quantity:=(old_part->>'stok')::bigint; base_stock:=0; base_cost:=0;
    end if;
    a:=proposal->'after_data'->'purchase'; kind:=a->>'kind';
    quantity:=(a->>'qty')::bigint; net_cost:=(a->>'totalCost')::bigint;
    if quantity is null or quantity<=0 or net_cost is null or net_cost<0 or kind is null or kind not in ('record','refund') then raise exception 'Jumlah/total koreksi pembelian tidak valid'; end if;
    stock:=base_stock+quantity; cost:=round((base_stock::numeric*base_cost+net_cost)/stock);
    b:=jsonb_build_object('partId',part_id,'qty',old_quantity,'stock',(old_part->>'stok')::bigint,'unitCost',(old_part->>'harga_modal')::bigint,'totalCost',old_net,'kind',kind);
    if proposal->'before_data' is distinct from jsonb_build_object('amount',(source->>'amount')::bigint,'note',source->>'note','voided',0,'purchase',b)
      or a is distinct from jsonb_build_object('partId',part_id,'qty',quantity,'stock',stock,'unitCost',cost,'totalCost',net_cost,'kind',kind)
      or (new_part->>'stok')::bigint is distinct from stock or (new_part->>'harga_modal')::bigint is distinct from cost then raise exception 'Perhitungan modal atau snapshot koreksi pembelian tidak sesuai'; end if;
    expected_meta:=jsonb_build_object('qty',quantity,'stockBefore',base_stock,'costBefore',base_cost,'stockAfter',stock,'costAfter',cost,'totalCost',net_cost,'partVersion',(old_part->>'revision')::bigint+1);
    if target->'meta' is distinct from (coalesce(nullif(source->'meta','null'),'{}')||jsonb_build_object('purchase',expected_meta)) then raise exception 'Snapshot pembelian tidak sesuai'; end if;
    if proposal->'after_data' is distinct from jsonb_build_object('amount',case when kind='record' then net_cost+refunds else (source->>'amount')::bigint end,'note',source->>'note','voided',0,'purchase',a)
      or (target->>'amount')::bigint is distinct from (proposal->'after_data'->>'amount')::bigint
      or target->>'note' is distinct from source->>'note' or (target->>'voided')::boolean then raise exception 'Nominal kas koreksi pembelian tidak sesuai'; end if;
    select count(*) into refund_count from jsonb_array_elements(changes) x where x->>'table'='cash_entries' and x->'row'->'meta'->>'purchaseRefundFor'=cash_id;
    if kind='refund' then
      if quantity<>old_quantity or net_cost>=old_net or refund_count<>1 then raise exception 'Pengembalian supplier harus mengurangi biaya dan mempertahankan jumlah pembelian'; end if;
      select x into refund_row from jsonb_array_elements(changes) x where x->>'table'='cash_entries' and x->'row'->'meta'->>'purchaseRefundFor'=cash_id;
      if originals->('cash_entries:'||(refund_row->>'key')) is distinct from 'null'::jsonb
        or refund_row->'row'->>'type'<>'in' or refund_row->'row'->>'category'<>'restok_part' or refund_row->'row'->>'ref_type'<>'part'
        or refund_row->'row'->>'ref_id'<>part_id or (refund_row->'row'->>'amount')::bigint<>old_net-net_cost
        or refund_row->'row'->'meta' is distinct from jsonb_build_object('purchaseRefundFor',cash_id) then raise exception 'Jurnal pengembalian supplier tidak sesuai'; end if;
    elsif refund_count<>0 then raise exception 'Koreksi pencatatan tidak membuat pengembalian uang'; end if;
    if stock=(old_part->>'stok')::bigint and cost=(old_part->>'harga_modal')::bigint and net_cost=old_net and quantity=old_quantity then raise exception 'Tidak ada perubahan pembelian'; end if;
    for pending in select * from public.corrections where entity_id=cash_id::uuid and status='pending' loop
      if not exists(select 1 from jsonb_array_elements(changes) x where x->>'table'='corrections' and x->>'key'=pending.id::text and x->'row'->>'status'='rejected') then raise exception 'Permintaan lama harus ditandai digantikan oleh koreksi pembelian'; end if;
    end loop;
    ids:=array_append(ids,cash_id);
  end loop;
  return ids;
end $$;
revoke all on function private.validate_purchase_corrections(jsonb,jsonb,public.users) from public,anon,authenticated;

create or replace function public.apply_changes(p_batch_id uuid,p_changes jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); receipt private.applied_batches; c jsonb; r jsonb; old jsonb; old_rows jsonb:='{}';
  t text; k text; pk text; rev bigint; cols text; updates text; result jsonb:='[]'; item jsonb; original jsonb; part jsonb; parts jsonb;
  purchase_cash_ids text[]; returned_cash_ids text[]; purchase_change boolean; returned_qty bigint; returned_cost numeric;
  next_status text; delta numeric; used numeric; total numeric; paid numeric; previous_dp numeric;
begin
  perform pg_advisory_xact_lock(73801946);
  if jsonb_typeof(p_changes)<>'array' or jsonb_array_length(p_changes)=0 or jsonb_array_length(p_changes)>2000 then raise exception 'Ukuran transaksi tidak valid'; end if;
  select * into receipt from private.applied_batches where id=p_batch_id;
  if found then
    if receipt.actor_id<>u.id or receipt.fingerprint<>md5(p_changes::text) then raise exception 'Identitas transaksi sudah digunakan'; end if;
    return receipt.result;
  end if;
  if (select count(*) from jsonb_array_elements(p_changes))<>(select count(distinct (x->>'table',x->>'key')) from jsonb_array_elements(p_changes) x) then raise exception 'Baris transaksi duplikat'; end if;
  -- Validate all versions under the same lock before changing ANY table.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key';
    if t<>all(array['settings','customers','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) or t is null then raise exception 'Tabel tidak diizinkan'; end if;
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    execute format('select to_jsonb(r) from public.%I r where %I::text=$1 for update',t,pk) into old using k;
    if coalesce((old->>'revision')::bigint,0)<>coalesce((c->>'expected_version')::bigint,-1) then raise exception 'Konflik pada %/%; data lokal tetap disimpan untuk diperiksa',t,k using errcode='40001'; end if;
    old_rows:=jsonb_set(old_rows,array[t||':'||k],coalesce(old,'null'));
  end loop;
  purchase_cash_ids:=private.validate_purchase_corrections(p_changes,old_rows,u);
  returned_cash_ids:=private.validate_inventory_corrections(p_changes,old_rows,u);
  -- Write the graph in FK order, not client order.
  for c in select x from jsonb_array_elements(p_changes) x order by array_position(array['settings','parts','units','customers','tickets','cash_entries','day_closes','corrections','audit_log','photos'],x->>'table') loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=nullif(c->'row','null');
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    if r is null then
      if t<>'photos' or old is null or u.role not in ('owner','headops') then raise exception 'Penghapusan tidak diizinkan'; end if;
      r:=old||'{"deleted":true}'::jsonb;
    end if;
    execute format('select to_jsonb(jsonb_populate_record(null::public.%I,$1))',t) into r using r;
    if r->>pk is distinct from k then raise exception 'Identitas baris berubah'; end if;
    if t in ('settings','day_closes') and u.role not in ('owner','headops') then raise exception 'Khusus Owner/Head Ops'; end if;
    if t='settings' and k<>all(array['storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates']) then raise exception 'Pengaturan perangkat tidak boleh dikirim'; end if;
    if t in ('audit_log','day_closes') and old is not null then raise exception 'Catatan permanen tidak dapat diubah'; end if;
    if t='customers' then
      if u.role='teknisi' then
        if old is not null or r->>'notes' is distinct from '' or r->'is_regular' is distinct from 'false'::jsonb
          or not exists(select 1 from jsonb_array_elements(p_changes) x
            where x->>'table'='tickets' and x->'row'->>'customer_id'=k
              and old_rows->('tickets:'||(x->>'key'))='null'::jsonb) then
          raise exception 'Teknisi hanya boleh membuat profil awal bersama nota baru';
        end if;
      elsif u.role not in ('owner','headops','kasir') then raise exception 'Tidak boleh mengubah pelanggan'; end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id);
      elsif old-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision']
        is distinct from r-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision'] then
        raise exception 'Identitas dan pembuat profil tidak dapat diubah';
      end if;
    end if;
    if t='units' then
      if (old is null or old->>'imei' is distinct from r->>'imei') and not private.valid_imei(r->>'imei') then raise exception 'IMEI harus 15 digit dan digit cek valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak boleh menjual/membeli unit'; end if;
      if u.role='kasir' then
        if old is null or old->>'status'<>'stok' or r->>'status'<>'terjual' then raise exception 'Kasir hanya boleh menjual unit stok'; end if;
        r:=r||jsonb_build_object('harga_beli',old->'harga_beli','seller_name',old->'seller_name','seller_phone',old->'seller_phone');
        if (r-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) is distinct from (old-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) then raise exception 'Data pembelian unit tidak boleh diubah Kasir'; end if;
      end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id); end if;
      if (r->>'harga_beli')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'garansi_hari')::int<0 then raise exception 'Harga/garansi unit tidak valid'; end if;
    end if;
    if t='parts' then
      if u.role not in ('owner','headops') then
        if old is null then raise exception 'Tidak boleh membuat item stok'; end if;
        r:=r||jsonb_build_object('harga_modal',old->'harga_modal');
        if r-array['stok','revision'] is distinct from old-array['stok','revision'] then raise exception 'Hanya jumlah stok yang dapat berubah'; end if;
      end if;
      -- Unused goods taken off a ticket re-enter stock at the cost they left with.
      -- The server computes it, since restricted staff never receive that cost.
      select coalesce(sum((p->>'qty')::bigint),0),coalesce(sum((p->>'qty')::numeric*(p->>'modal')::numeric),0) into returned_qty,returned_cost
        from jsonb_array_elements(p_changes) x
        cross join lateral jsonb_array_elements(coalesce(old_rows->('tickets:'||(x->>'key'))->'parts_used','[]')) p
        where x->>'table'='tickets' and p->>'partId'=k
          and not exists(select 1 from jsonb_array_elements(coalesce(x->'row'->'parts_used','[]')) q where case when p->>'id' is not null then q->>'id'=p->>'id' else q-'modal'=p-'modal' end);
      if old is not null and returned_qty>0 and (r->>'stok')::bigint-(old->>'stok')::bigint=returned_qty then
        r:=r||jsonb_build_object('harga_modal',round(((old->>'stok')::numeric*(old->>'harga_modal')::numeric+returned_cost)/(r->>'stok')::numeric)::bigint);
      elsif old is not null and old->'harga_modal' is distinct from r->'harga_modal' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and ((x->>'key'=any(purchase_cash_ids)) or (x->>'key'=any(returned_cash_ids)) or (old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb and x->'row'->>'type'='out' and x->'row'->>'category'='restok_part' and x->'row'->'meta'->'purchase' is not null))) then raise exception 'Perubahan modal harus melalui Restok atau Koreksi Pembelian'; end if;
      if (r->>'stok')::bigint<0 or (r->>'harga_modal')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'min_stok')::bigint<0 then raise exception 'Stok/harga part tidak valid'; end if;
    end if;
    if t='tickets' then
      if old is not null and old->'customer_id' is distinct from r->'customer_id' then
        raise exception 'Pelanggan pada nota yang sudah dibuat tidak dapat diganti';
      end if;
      if r->>'customer_id' is not null and not exists(select 1 from public.customers where id=(r->>'customer_id')::uuid) then
        raise exception 'Profil pelanggan tidak ditemukan';
      end if;
      next_status:=r->>'status';
      if old is null then
        if next_status<>'masuk' then raise exception 'Nota baru harus berstatus masuk'; end if;
        if r->>'garansi_dari' is not null and not exists(
          select 1 from public.tickets source where source.id=(r->>'garansi_dari')::uuid
            and source.status='diambil' and source.garansi_dari is null
        ) then raise exception 'Garansi harus merujuk nota asli yang sudah diambil'; end if;
        r:=r||jsonb_build_object('created_by',u.id);
      elsif old->>'status'<>next_status then
        if old->>'status' in ('diambil','batal') or not ((old->>'status'='masuk' and next_status='dicek') or (old->>'status'='dicek' and next_status='konfirmasi') or (old->>'status'='dicek' and next_status='dikerjakan' and private.has_confirmed_work_history(old,r)) or (old->>'status'='konfirmasi' and next_status='dikerjakan') or (old->>'status'='dikerjakan' and next_status='selesai') or (old->>'status'='selesai' and next_status='diambil') or next_status='batal') then raise exception 'Transisi status servis tidak valid'; end if;
      end if;
      if old is not null and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] then raise exception 'Identitas dan estimasi awal nota tidak dapat diubah'; end if;
      -- Restricted staff receive parts without cost, so compare everything else
      -- on those parts; the stored cost is restored below. Otherwise a cashier
      -- could never receive an outstanding payment on a ticket with parts.
      if old->>'status' in ('diambil','batal') and (
        r-array['customer_name','phone','brand','model','keluhan','kelengkapan','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','parts_used','dp','piutang','updated_at','revision']
        or (select jsonb_agg(p-'modal' order by n) from jsonb_array_elements(coalesce(r->'parts_used','[]')) with ordinality x(p,n)) is distinct from (select jsonb_agg(p-'modal' order by n) from jsonb_array_elements(coalesce(old->'parts_used','[]')) with ordinality x(p,n))
      ) then raise exception 'Harga/status nota yang sudah ditutup tidak dapat diubah'; end if;
      if u.role='teknisi' and (next_status in ('diambil','batal') or (r->>'dp')::bigint>0 and old is null) then raise exception 'Teknisi tidak boleh menerima pembayaran/pembatalan'; end if;
      if old is not null and old->>'created_by' is distinct from r->>'created_by' then raise exception 'Pembuat nota tidak dapat diubah'; end if;
      parts:='[]';
      for item in select * from jsonb_array_elements(r->'parts_used') loop
        if (item->>'qty')::int<=0 or (item->>'harga')::bigint<0 then raise exception 'Jumlah/harga part tidak valid'; end if;
        select to_jsonb(p) into part from public.parts p where id=(item->>'partId')::uuid;
        if part is null then raise exception 'Part tidak ditemukan'; end if;
        select x into original from jsonb_array_elements(coalesce(old->'parts_used','[]')) x
          where (item->>'id' is not null and x->>'id'=item->>'id') or (item->>'id' is null and x-'modal'=item-'modal') limit 1;
        if original is not null and original-'modal' is distinct from item-'modal' then raise exception 'Part terpakai harus dibatalkan lalu ditambahkan kembali'; end if;
        item:=item||jsonb_build_object('modal',coalesce(original->'modal',part->'harga_modal'));
        if original is null and u.role not in ('owner','headops') and item->'harga'<>part->'harga_jual' and not ((item->>'harga')::bigint=0 and private.warranty_covers(r)) then raise exception 'Harga part berbeda dari stok'; end if;
        parts:=parts||jsonb_build_array(item);
      end loop;
      r:=r||jsonb_build_object('parts_used',parts);
      if (r->>'estimasi')::bigint<0 or (r->>'biaya_jasa')::bigint<0 or (r->>'dp')::bigint<0 or (r->>'piutang')::bigint<0 then raise exception 'Nominal servis tidak valid'; end if;
    end if;
    if t='cash_entries' then
      purchase_change:=k=any(purchase_cash_ids);
      if u.role='teknisi' then raise exception 'Teknisi tidak memiliki akses kas'; end if;
      if old->>'category'='retur_unit' and (r->>'voided')::boolean then
        raise exception 'Retur unit tidak dapat dibatalkan melalui koreksi kas';
      end if;
      if old is null then
        if r->'meta'->>'purchaseRefundFor' is not null and not (r->'meta'->>'purchaseRefundFor'=any(purchase_cash_ids)) then raise exception 'Pengembalian supplier wajib menyertakan koreksi pembelian'; end if;
        if r->'meta'->'purchase' is not null then
          if r->>'category'<>'restok_part' or r->>'type'<>'out' or r->>'ref_type'<>'part' then raise exception 'Snapshot pembelian hanya untuk pembelian sparepart'; end if;
          original:=nullif(old_rows->('parts:'||(r->>'ref_id')),'null');
          select to_jsonb(p) into part from public.parts p where id=(r->>'ref_id')::uuid;
          if part is null or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Pembelian harus menyertakan perubahan stok'; end if;
          delta:=(part->>'stok')::bigint-coalesce((original->>'stok')::bigint,0);
          total:=round((coalesce((original->>'stok')::numeric,0)*coalesce((original->>'harga_modal')::numeric,0)+(r->>'amount')::numeric)/(part->>'stok')::numeric);
          if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=r->>'ref_id' and x->'row'->'meta'->'purchase' is not null and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1 then raise exception 'Satu pembelian harus memiliki satu jurnal pembayaran'; end if;
          if delta<=0 or (part->>'harga_modal')::bigint<>total then raise exception 'Modal pembelian tidak sesuai jumlah dan total pembayaran'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('purchase',jsonb_build_object('qty',delta,'stockBefore',coalesce((original->>'stok')::bigint,0),'costBefore',coalesce((original->>'harga_modal')::bigint,0),'stockAfter',(part->>'stok')::bigint,'costAfter',total,'totalCost',(r->>'amount')::bigint,'partVersion',(part->>'revision')::bigint)));
        end if;
        if r->>'by_user'<>u.id::text then raise exception 'Masuk sebagai staf pembuat transaksi untuk mengirim antrean ini'; end if;
        if (r->>'amount')::bigint<0 or ((r->>'amount')::bigint=0 and not (
          r->>'category'='retur_unit' and r->>'type'='out' and r->>'ref_type'='unit'
          and exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
            and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok'
            and old_rows->('units:'||(x->>'key'))->>'status'='terjual')
        )) or r->>'category'<>all(array['servis','jual_unit','retur_unit','jual_aksesoris','beli_unit','restok_part','operasional','prive','modal_masuk','lainnya']) then raise exception 'Transaksi kas tidak valid'; end if;
        if (r->>'day_key')::date<>((r->>'at')::timestamptz at time zone 'Asia/Makassar')::date then raise exception 'Tanggal kas harus mengikuti zona waktu toko'; end if;
        if exists(select 1 from public.day_closes where day_key=(r->>'day_key')::date) then raise exception 'Kas tanggal ini sudah ditutup'; end if;
        if u.role='kasir' and not ((r->>'type'='in' and r->>'category' in ('servis','jual_unit','jual_aksesoris')) or (r->>'type'='out' and r->>'category'='servis')) then raise exception 'Kategori kas tidak diizinkan untuk Kasir'; end if;
        r:=r||jsonb_build_object('by_user',u.id,'by_name',u.name,'locked',false,'voided',false);
        if r->>'category'='jual_unit' then
          select harga_beli into total from public.units where id=(r->>'ref_id')::uuid;
          if total is null then raise exception 'Unit penjualan tidak ditemukan'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total));
        elsif r->>'category'='retur_unit' then
          original:=old_rows->('units:'||(r->>'ref_id'));
          if r->>'type'<>'out' or r->>'ref_type'<>'unit' or original->>'status' is distinct from 'terjual'
            or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
              and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok') then
            raise exception 'Retur harus menyertakan unit terjual yang kembali ke stok';
          end if;
          if (r->>'amount')::bigint>coalesce((original->>'sold_price')::bigint,0) then raise exception 'Refund melebihi harga jual'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',(original->>'harga_beli')::bigint));
        elsif r->>'category'='jual_aksesoris' then
          select harga_modal into total from public.parts where id=(r->>'ref_id')::uuid;
          if total is null or coalesce((r->'meta'->>'qty')::int,0)<=0 then raise exception 'Part penjualan tidak valid'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total*(r->'meta'->>'qty')::int));
        end if;
      -- Cost snapshots are server-owned; a device closing cash before it pulled
      -- the final snapshot must not have its closing refused.
      elsif old-array['locked','revision','meta'] = r-array['locked','revision','meta'] and (r->>'locked')::boolean then
        r:=r||jsonb_build_object('meta',old->'meta');
        if u.role not in ('owner','headops') or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='day_closes' and x->'row'->>'day_key'=r->>'day_key') then raise exception 'Penguncian kas harus melalui tutup kas'; end if;
      else
        if (old->'meta'->'purchase' is not null or old->'meta'->>'purchaseRefundFor' is not null) and not purchase_change then raise exception 'Gunakan Koreksi Pembelian untuk mengubah kas pembelian tertaut'; end if;
        if not purchase_change and (u.role<>'owner' or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='corrections' and x->'row'->>'entity_id'=k and x->'row'->>'status'='approved' and (x->'row'->'after_data'->>'amount')::bigint=(r->>'amount')::bigint and x->'row'->'after_data'->>'note'=r->>'note' and (x->'row'->'after_data'->>'voided')::int=case when (r->>'voided')::boolean then 1 else 0 end)) then raise exception 'Perubahan kas wajib melalui koreksi Owner'; end if;
        if old-array['amount','note','voided','meta','revision'] is distinct from r-array['amount','note','voided','meta','revision'] then raise exception 'Koreksi tidak boleh mengubah referensi kas'; end if;
        if not purchase_change and r->'meta' is distinct from old->'meta' and not (old->>'category'='servis' and old->>'type'='in' and old->>'note' like 'DP servis %' and old->'meta'->>'paymentKind' is null and r->'meta'=(coalesce(nullif(old->'meta','null'),'{}')||'{"paymentKind":"dp"}'::jsonb)) then raise exception 'Snapshot metadata kas tidak boleh diubah'; end if;
      end if;
    end if;
    if t='day_closes' then r:=r||jsonb_build_object('closed_by',u.id,'closed_by_name',u.name); end if;
    if t='corrections' then
      if r->>'entity'<>'cash' or length(trim(r->>'reason'))=0 or (r->'before_data'->>'amount')::bigint<0 or (r->'after_data'->>'amount')::bigint<0 or r->'after_data'->>'voided'<>all(array['0','1']) then raise exception 'Koreksi kas tidak valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak dapat mengajukan koreksi'; end if;
      if old is null then
        r:=r||jsonb_build_object('requested_by',u.id,'requested_by_name',u.name);
        if u.role<>'owner' and r->>'status'<>'pending' and not (r->>'entity_id'=any(purchase_cash_ids) and r->>'status'='approved' and r->'after_data'->'purchase' is not null) then raise exception 'Persetujuan khusus Owner'; end if;
        if u.role='kasir' and not exists(select 1 from public.cash_entries where id=(r->>'entity_id')::uuid and by_user=u.id) then raise exception 'Hanya transaksi sendiri'; end if;
      elsif (u.role<>'owner' and not (r->>'entity_id'=any(purchase_cash_ids) and r->>'status'='rejected')) or old->>'status'<>'pending' or r-array['status','decided_by','decided_by_name','decided_at','revision'] is distinct from old-array['status','decided_by','decided_by_name','decided_at','revision'] then raise exception 'Koreksi tidak dapat diubah'; end if;
      if r->>'status'<>'pending' then r:=r||jsonb_build_object('decided_by',u.id,'decided_by_name',u.name); end if;
    end if;
    if t='audit_log' then
      if r->>'user_id'<>u.id::text then raise exception 'Masuk sebagai staf pembuat antrean sebelum mengirim transaksi'; end if;
      r:=r||jsonb_build_object('user_id',u.id,'user_name',u.name,'at',now());
    end if;
    if t='photos' then
      if r->>'ref_type'='ticket' and not exists(select 1 from public.tickets where id=(r->>'ref_id')::uuid) then raise exception 'Nota foto tidak ditemukan'; end if;
      if r->>'ref_type' in ('unit','unit-ktp') and not exists(select 1 from public.units where id=(r->>'ref_id')::uuid) then raise exception 'Unit foto tidak ditemukan'; end if;
      if r->>'ref_type'='unit-ktp' and u.role not in ('owner','headops') then raise exception 'KTP khusus Owner/Head Ops'; end if;
      if old is null and r->>'path'<>u.auth_id::text||'/'||k||'.jpg' then raise exception 'Lokasi foto tidak sah'; end if;
      if old is not null and r-array['deleted','revision'] is distinct from old-array['deleted','revision'] then raise exception 'Foto bukti tidak dapat diganti'; end if;
    end if;
    rev:=coalesce((old->>'revision')::bigint,0)+1;
    r:=r||jsonb_build_object('revision',rev);
    select string_agg(format('%I',a.attname),','),string_agg(format('%I=excluded.%I',a.attname,a.attname),',') into cols,updates
      from pg_attribute a where a.attrelid=format('public.%I',t)::regclass and a.attnum>0 and not a.attisdropped;
    execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I,$1) on conflict (%I) do update set %s',t,cols,cols,t,pk,updates) using r;
    result:=result||jsonb_build_array(jsonb_build_object('table',t,'key',k,'revision',rev));
  end loop;
  -- Validate relationships after all rows exist; a failure rolls back the graph.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=c->'row';
    if t='units' and old is not null and old->>'status'='stok' and r->>'status'='terjual' then
      if (r->>'sold_price')::bigint<=0 then raise exception 'Harga jual harus positif'; end if;
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='jual_unit' and x->'row'->>'type'='in' and (x->'row'->>'amount')::bigint=(r->>'sold_price')::bigint) then raise exception 'Penjualan unit harus menyertakan kas yang sesuai'; end if;
    end if;
    if t='units' and old is not null and old->>'status'='terjual' and r->>'status'='stok' then
      if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries'
        and x->'row'->>'ref_id'=k and x->'row'->>'ref_type'='unit' and x->'row'->>'category'='retur_unit'
        and x->'row'->>'type'='out' and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1 then
        raise exception 'Retur unit harus menyertakan satu catatan refund, termasuk refund nol';
      end if;
    end if;
    if t='units' and old is null then
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='beli_unit' and x->'row'->>'type'='out' and (x->'row'->>'amount')::bigint=(r->>'harga_beli')::bigint) then raise exception 'Pembelian unit harus menyertakan kas keluar'; end if;
    end if;
    if t='parts' and old is not null and u.role not in ('owner','headops') then
      delta:=(old->>'stok')::bigint-(r->>'stok')::bigint; used:=0;
      for item in select * from jsonb_array_elements(p_changes) where value->>'table'='tickets' loop
        select coalesce(sum((p->>'qty')::int),0) into total from jsonb_array_elements(item->'row'->'parts_used') p where p->>'partId'=k;
        select coalesce(sum((p->>'qty')::int),0) into previous_dp from jsonb_array_elements(coalesce(old_rows->('tickets:'||(item->>'key'))->'parts_used','[]')) p where p->>'partId'=k;
        used:=used+total-previous_dp;
      end loop;
      select used+coalesce(sum((x->'row'->'meta'->>'qty')::int),0) into used from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'category'='jual_aksesoris' and x->'row'->>'ref_id'=k;
      if delta<>used then raise exception 'Perubahan stok harus sesuai pemakaian/penjualan'; end if;
    end if;
    if t='tickets' then
      for item in select jsonb_build_object('id',p->>'partId') from jsonb_array_elements(coalesce(r->'parts_used','[]')||coalesce(old->'parts_used','[]')) p group by p->>'partId' loop
        select coalesce(sum((p->>'qty')::int),0) into used from jsonb_array_elements(coalesce(r->'parts_used','[]')) p where p->>'partId'=item->>'id';
        select coalesce(sum((p->>'qty')::int),0) into delta from jsonb_array_elements(coalesce(old->'parts_used','[]')) p where p->>'partId'=item->>'id';
        if used<>delta and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=item->>'id') then raise exception 'Part nota harus menyertakan perubahan stok'; end if;
      end loop;
      select case when harga_final then biaya_jasa else estimasi end+coalesce((select sum((p->>'harga')::bigint*(p->>'qty')::int) from jsonb_array_elements(parts_used) p),0) into total from public.tickets where id=k::uuid;
      select coalesce(sum(case when type='in' then amount else -amount end),0),coalesce(sum(case when type='in' and (meta->>'paymentKind'='dp' or (meta->>'paymentKind' is null and note like 'DP servis %')) then amount else 0 end),0) into paid,previous_dp from public.cash_entries where ref_id=k::uuid and category='servis' and not voided;
      if paid<0 then raise exception 'Refund melebihi penerimaan servis'; end if;
      if r->>'status'='diambil' then update public.tickets set piutang=greatest(0,total-paid),dp=previous_dp where id=k::uuid;
      elsif (r->>'dp')::bigint<>previous_dp then raise exception 'DP harus sesuai penerimaan kas'; end if;
    end if;
    if t='day_closes' then
      if (r->>'counted')::bigint<0 then raise exception 'Jumlah uang fisik tidak boleh negatif'; end if;
      select coalesce((select counted from public.day_closes where day_key<>k::date order by closed_at desc limit 1),0)
        +coalesce(sum(case when type='in' then amount else -amount end),0) into total
        from public.cash_entries where not voided and method='tunai'
          and at>coalesce((select closed_at from public.day_closes where day_key<>k::date order by closed_at desc limit 1),'-infinity'::timestamptz)
          and at<=(r->>'closed_at')::timestamptz;
      if total<>(r->>'expected')::bigint or (r->>'selisih')::bigint<>(r->>'counted')::bigint-total then raise exception 'Saldo tutup kas berbeda dari jurnal server'; end if;
    end if;
    -- A correction must carry the ticket or phone whose balance it changes.
    if t='cash_entries' and old is not null and (old->'amount' is distinct from r->'amount' or (old->>'voided')::boolean is distinct from (r->>'voided')::boolean) then
      if old->>'category'='servis' and old->>'ref_type'='ticket' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=old->>'ref_id') then raise exception 'Koreksi kas servis harus menyertakan notanya'; end if;
      if old->>'category'='jual_unit' and exists(select 1 from public.units un where un.id=(old->>'ref_id')::uuid and un.status='terjual' and un.sold_price is distinct from (select amount from public.cash_entries where ref_id=un.id and category='jual_unit' order by at desc limit 1)) then raise exception 'Koreksi penjualan harus menyertakan harga jual unit'; end if;
    end if;
    if t='cash_entries' and old is null and u.role='kasir' then
      if r->>'category'='servis' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=r->>'ref_id') then raise exception 'Pembayaran harus menyertakan nota'; end if;
      if r->>'category'='jual_unit' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units' and x->>'key'=r->>'ref_id' and x->'row'->>'status'='terjual') then raise exception 'Penjualan harus menyertakan unit'; end if;
      if r->>'category'='jual_aksesoris' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Penjualan harus menyertakan stok'; end if;
    end if;
  end loop;
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) values(u.id,u.name,'cloud-commit','sistem',p_batch_id::text,'Transaksi atomik: '||(select string_agg(x->>'table'||'/'||(x->>'key'),', ') from jsonb_array_elements(p_changes) x));
  insert into private.applied_batches(id,actor_id,fingerprint,result) values(p_batch_id,u.id,md5(p_changes::text),result);
  return result;
end $$;

revoke all on function public.apply_changes(uuid,jsonb) from public,anon;
grant execute on function public.apply_changes(uuid,jsonb) to authenticated;
commit;

-- v1.1: spare parts bought for one service ticket and paid on the spot.
-- Run after 202612230001. Redefines functions only; no business row is changed.
-- Safe to run once more.
begin;
-- A ticket records which stock item received goods it did not use, because such
-- goods carry no stock reference of their own.
create or replace function private.moved_to_stock(ticket jsonb,used jsonb,stock_id text) returns boolean
language sql immutable set search_path='' as $$
  select used ? 'khusus' and not exists(select 1 from jsonb_array_elements(coalesce(ticket->'parts_used','[]')) p where p->>'id'=used->>'id')
    and exists(select 1 from jsonb_array_elements(coalesce(ticket->'history','[]')) h cross join lateral jsonb_array_elements(coalesce(h->'masukStok','[]')) m
      where m->>'id'=used->>'id' and m->>'partId'=stock_id);
$$;
revoke all on function private.moved_to_stock(jsonb,jsonb,text) from public,anon,authenticated;

create or replace function private.visible_row(t text,r jsonb,staff_role text) returns jsonb
language plpgsql immutable set search_path='' as $$
begin
  if t='users' then return r-'auth_id'; end if;
  if staff_role in ('owner','headops') then return r; end if;
  if t='units' then return r||jsonb_build_object('harga_beli',0,'seller_name','','seller_phone',''); end if;
  if t='parts' then return r||jsonb_build_object('harga_modal',0); end if;
  if t='cash_entries' then return r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||'{"modal":0}'::jsonb); end if;
  if t='tickets' then
    -- The cashier paid for goods bought for this ticket and may have to take that
    -- money back, so their price stays visible. Every other cost stays hidden.
    return r||jsonb_build_object('parts_used',(select coalesce(jsonb_agg(case when staff_role='kasir' and p ? 'khusus' then p else p||'{"modal":0}'::jsonb end),'[]') from jsonb_array_elements(r->'parts_used') p));
  end if;
  -- Cashiers must know that a day is closed, not how much was in the drawer.
  if t='day_closes' then return r||jsonb_build_object('expected',0,'counted',0,'selisih',0,'note',''); end if;
  return r;
end $$;
revoke all on function private.visible_row(text,jsonb,text) from public,anon,authenticated;

create or replace function public.sync_page(p_table text,p_after text default null,p_limit integer default 200) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); pk text; condition text:='true'; rows jsonb; lim integer:=least(greatest(p_limit,1),200);
begin
  if p_table<>all(array['users','settings','customers','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) then raise exception 'Bukan tabel sinkronisasi'; end if;
  pk:=case p_table when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
  if p_table='settings' then condition:=$q$key in ('storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates')$q$; end if;
  if p_table='audit_log' and u.role<>'owner' then condition:='false'; end if;
  if p_table='day_closes' and u.role not in ('owner','headops','kasir') then condition:='false'; end if;
  if p_table='cash_entries' and u.role not in ('owner','headops') then
    condition:=case when u.role='kasir' then format('by_user=%L::uuid and (category in (''servis'',''jual_unit'',''jual_aksesoris'') or (category=''restok_part'' and ref_type=''ticket''))',u.id) else 'false' end;
  end if;
  if p_table='corrections' and u.role not in ('owner','headops') then condition:=format('requested_by=%L::uuid',u.id); end if;
  if p_table='photos' and u.role not in ('owner','headops') then condition:='ref_type<>''unit-ktp'''; end if;
  execute format('select coalesce(jsonb_agg(private.visible_row($3,to_jsonb(r),$4)),''[]'') from (select * from public.%I where (%s) and ($1 is null or %I::text>$1) order by %I::text limit $2) r',p_table,condition,pk,pk)
    into rows using p_after,lim,p_table,u.role;
  return jsonb_build_object('rows',rows,'next',case when jsonb_array_length(rows)=lim then rows->(lim-1)->>pk else null end);
end $$;
revoke all on function public.sync_page(text,text,integer) from public,anon;
grant execute on function public.sync_page(text,text,integer) to authenticated;

create or replace function public.apply_changes(p_batch_id uuid,p_changes jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u public.users:=private.actor(); receipt private.applied_batches; c jsonb; r jsonb; old jsonb; old_rows jsonb:='{}';
  t text; k text; pk text; rev bigint; cols text; updates text; result jsonb:='[]'; item jsonb; original jsonb; part jsonb; parts jsonb;
  purchase_cash_ids text[]; returned_cash_ids text[]; purchase_change boolean; bought jsonb; returned_qty bigint; returned_cost numeric;
  next_status text; delta numeric; used numeric; total numeric; paid numeric; previous_dp numeric;
begin
  perform pg_advisory_xact_lock(73801946);
  if jsonb_typeof(p_changes)<>'array' or jsonb_array_length(p_changes)=0 or jsonb_array_length(p_changes)>2000 then raise exception 'Ukuran transaksi tidak valid'; end if;
  select * into receipt from private.applied_batches where id=p_batch_id;
  if found then
    if receipt.actor_id<>u.id or receipt.fingerprint<>md5(p_changes::text) then raise exception 'Identitas transaksi sudah digunakan'; end if;
    return receipt.result;
  end if;
  if (select count(*) from jsonb_array_elements(p_changes))<>(select count(distinct (x->>'table',x->>'key')) from jsonb_array_elements(p_changes) x) then raise exception 'Baris transaksi duplikat'; end if;
  -- Validate all versions under the same lock before changing ANY table.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key';
    if t<>all(array['settings','customers','tickets','units','parts','cash_entries','day_closes','corrections','audit_log','photos']) or t is null then raise exception 'Tabel tidak diizinkan'; end if;
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    execute format('select to_jsonb(r) from public.%I r where %I::text=$1 for update',t,pk) into old using k;
    if coalesce((old->>'revision')::bigint,0)<>coalesce((c->>'expected_version')::bigint,-1) then raise exception 'Konflik pada %/%; data lokal tetap disimpan untuk diperiksa',t,k using errcode='40001'; end if;
    old_rows:=jsonb_set(old_rows,array[t||':'||k],coalesce(old,'null'));
  end loop;
  purchase_cash_ids:=private.validate_purchase_corrections(p_changes,old_rows,u);
  returned_cash_ids:=private.validate_inventory_corrections(p_changes,old_rows,u);
  -- Write the graph in FK order, not client order.
  for c in select x from jsonb_array_elements(p_changes) x order by array_position(array['settings','parts','units','customers','tickets','cash_entries','day_closes','corrections','audit_log','photos'],x->>'table') loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=nullif(c->'row','null');
    pk:=case t when 'settings' then 'key' when 'day_closes' then 'day_key' else 'id' end;
    if r is null then
      if t<>'photos' or old is null or u.role not in ('owner','headops') then raise exception 'Penghapusan tidak diizinkan'; end if;
      r:=old||'{"deleted":true}'::jsonb;
    end if;
    execute format('select to_jsonb(jsonb_populate_record(null::public.%I,$1))',t) into r using r;
    if r->>pk is distinct from k then raise exception 'Identitas baris berubah'; end if;
    if t in ('settings','day_closes') and u.role not in ('owner','headops') then raise exception 'Khusus Owner/Head Ops'; end if;
    if t='settings' and k<>all(array['storeName','storeTagline','storeAddress','storePhone','storeHours','notaFooter','waTemplates']) then raise exception 'Pengaturan perangkat tidak boleh dikirim'; end if;
    if t in ('audit_log','day_closes') and old is not null then raise exception 'Catatan permanen tidak dapat diubah'; end if;
    if t='customers' then
      if u.role='teknisi' then
        if old is not null or r->>'notes' is distinct from '' or r->'is_regular' is distinct from 'false'::jsonb
          or not exists(select 1 from jsonb_array_elements(p_changes) x
            where x->>'table'='tickets' and x->'row'->>'customer_id'=k
              and old_rows->('tickets:'||(x->>'key'))='null'::jsonb) then
          raise exception 'Teknisi hanya boleh membuat profil awal bersama nota baru';
        end if;
      elsif u.role not in ('owner','headops','kasir') then raise exception 'Tidak boleh mengubah pelanggan'; end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id);
      elsif old-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision']
        is distinct from r-array['name','phone','phone_normalized','notes','is_regular','updated_at','revision'] then
        raise exception 'Identitas dan pembuat profil tidak dapat diubah';
      end if;
    end if;
    if t='units' then
      if (old is null or old->>'imei' is distinct from r->>'imei') and not private.valid_imei(r->>'imei') then raise exception 'IMEI harus 15 digit dan digit cek valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak boleh menjual/membeli unit'; end if;
      if u.role='kasir' then
        if old is null or old->>'status'<>'stok' or r->>'status'<>'terjual' then raise exception 'Kasir hanya boleh menjual unit stok'; end if;
        r:=r||jsonb_build_object('harga_beli',old->'harga_beli','seller_name',old->'seller_name','seller_phone',old->'seller_phone');
        if (r-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) is distinct from (old-array['status','sold_at','sold_price','buyer_name','buyer_phone','garansi_hari','revision']) then raise exception 'Data pembelian unit tidak boleh diubah Kasir'; end if;
      end if;
      if old is null then r:=r||jsonb_build_object('created_by',u.id); end if;
      if (r->>'harga_beli')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'garansi_hari')::int<0 then raise exception 'Harga/garansi unit tidak valid'; end if;
    end if;
    if t='parts' then
      if u.role not in ('owner','headops') and old is not null then
        r:=r||jsonb_build_object('harga_modal',old->'harga_modal');
        if r-array['stok','revision'] is distinct from old-array['stok','revision'] then raise exception 'Hanya jumlah stok yang dapat berubah'; end if;
      end if;
      -- Unused goods taken off a ticket re-enter stock at the cost they left with.
      -- The server computes it, since restricted staff never receive that cost.
      select coalesce(sum((p->>'qty')::bigint),0),coalesce(sum((p->>'qty')::numeric*(p->>'modal')::numeric),0) into returned_qty,returned_cost
        from jsonb_array_elements(p_changes) x
        cross join lateral jsonb_array_elements(coalesce(old_rows->('tickets:'||(x->>'key'))->'parts_used','[]')) p
        where x->>'table'='tickets' and (p->>'partId'=k or private.moved_to_stock(x->'row',p,k))
          and not exists(select 1 from jsonb_array_elements(coalesce(x->'row'->'parts_used','[]')) q where case when p->>'id' is not null then q->>'id'=p->>'id' else q-'modal'=p-'modal' end);
      if old is null and u.role not in ('owner','headops') and (returned_qty=0 or (r->>'stok')::bigint<>returned_qty or r->>'kategori'<>'sparepart' or (r->>'min_stok')::bigint<>0) then raise exception 'Tidak boleh membuat item stok'; end if;
      if old is null and returned_qty>0 then
        if (r->>'stok')::bigint<>returned_qty then raise exception 'Stok baru harus sama dengan barang yang keluar dari nota'; end if;
        r:=r||jsonb_build_object('harga_modal',round(returned_cost/returned_qty)::bigint);
      elsif old is not null and returned_qty>0 and (r->>'stok')::bigint-(old->>'stok')::bigint=returned_qty then
        r:=r||jsonb_build_object('harga_modal',round(((old->>'stok')::numeric*(old->>'harga_modal')::numeric+returned_cost)/(r->>'stok')::numeric)::bigint);
      elsif old is not null and old->'harga_modal' is distinct from r->'harga_modal' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and ((x->>'key'=any(purchase_cash_ids)) or (x->>'key'=any(returned_cash_ids)) or (old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb and x->'row'->>'type'='out' and x->'row'->>'category'='restok_part' and x->'row'->'meta'->'purchase' is not null))) then raise exception 'Perubahan modal harus melalui Restok atau Koreksi Pembelian'; end if;
      if (r->>'stok')::bigint<0 or (r->>'harga_modal')::bigint<0 or (r->>'harga_jual')::bigint<0 or (r->>'min_stok')::bigint<0 then raise exception 'Stok/harga part tidak valid'; end if;
    end if;
    if t='tickets' then
      if old is not null and old->'customer_id' is distinct from r->'customer_id' then
        raise exception 'Pelanggan pada nota yang sudah dibuat tidak dapat diganti';
      end if;
      if r->>'customer_id' is not null and not exists(select 1 from public.customers where id=(r->>'customer_id')::uuid) then
        raise exception 'Profil pelanggan tidak ditemukan';
      end if;
      next_status:=r->>'status';
      if old is null then
        if next_status<>'masuk' then raise exception 'Nota baru harus berstatus masuk'; end if;
        if r->>'garansi_dari' is not null and not exists(
          select 1 from public.tickets source where source.id=(r->>'garansi_dari')::uuid
            and source.status='diambil' and source.garansi_dari is null
        ) then raise exception 'Garansi harus merujuk nota asli yang sudah diambil'; end if;
        r:=r||jsonb_build_object('created_by',u.id);
      elsif old->>'status'<>next_status then
        if old->>'status' in ('diambil','batal') or not ((old->>'status'='masuk' and next_status='dicek') or (old->>'status'='dicek' and next_status='konfirmasi') or (old->>'status'='dicek' and next_status='dikerjakan' and private.has_confirmed_work_history(old,r)) or (old->>'status'='konfirmasi' and next_status='dikerjakan') or (old->>'status'='dikerjakan' and next_status='selesai') or (old->>'status'='selesai' and next_status='diambil') or next_status='batal') then raise exception 'Transisi status servis tidak valid'; end if;
      end if;
      if old is not null and r-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','biaya_jasa','harga_final','status','history','parts_used','dp','piutang','updated_at','revision'] then raise exception 'Identitas dan estimasi awal nota tidak dapat diubah'; end if;
      -- Restricted staff receive parts without cost, so compare everything else
      -- on those parts; the stored cost is restored below. Otherwise a cashier
      -- could never receive an outstanding payment on a ticket with parts.
      if old->>'status' in ('diambil','batal') and (
        r-array['customer_name','phone','brand','model','keluhan','kelengkapan','parts_used','dp','piutang','updated_at','revision'] is distinct from old-array['customer_name','phone','brand','model','keluhan','kelengkapan','parts_used','dp','piutang','updated_at','revision']
        or (select jsonb_agg(p-'modal' order by n) from jsonb_array_elements(coalesce(r->'parts_used','[]')) with ordinality x(p,n)) is distinct from (select jsonb_agg(p-'modal' order by n) from jsonb_array_elements(coalesce(old->'parts_used','[]')) with ordinality x(p,n))
      ) then raise exception 'Harga/status nota yang sudah ditutup tidak dapat diubah'; end if;
      if u.role='teknisi' and (next_status in ('diambil','batal') or (r->>'dp')::bigint>0 and old is null) then raise exception 'Teknisi tidak boleh menerima pembayaran/pembatalan'; end if;
      if old is not null and old->>'created_by' is distinct from r->>'created_by' then raise exception 'Pembuat nota tidak dapat diubah'; end if;
      parts:='[]';
      for item in select * from jsonb_array_elements(r->'parts_used') loop
        if (item->>'qty')::int<=0 or (item->>'harga')::bigint<0 then raise exception 'Jumlah/harga part tidak valid'; end if;
        -- Goods bought for this ticket alone never touch stock. Their cost is
        -- whatever the linked payment says, never what a later edit claims.
        if item ? 'khusus' then
          if item->'khusus'<>'true'::jsonb or item->>'partId'<>'' or coalesce(item->>'id','')='' or coalesce(length(trim(item->>'nama')),0)=0
            or (select count(*) from jsonb_array_elements(r->'parts_used') x where x->>'id'=item->>'id')<>1 then raise exception 'Sparepart khusus tidak valid'; end if;
          select x into original from jsonb_array_elements(coalesce(old->'parts_used','[]')) x where x->>'id'=item->>'id';
          select x->'row' into bought from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->'meta'->>'khusus'=item->>'id';
          if original is null then
            if u.role not in ('owner','headops','kasir') then raise exception 'Pembelian sparepart khusus hanya untuk Kasir/Owner/Head Ops'; end if;
            if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->'meta'->>'khusus'=item->>'id' and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1
              or exists(select 1 from public.cash_entries where ref_id=k::uuid and meta->>'khusus'=item->>'id')
              or bought->>'type'<>'out' or bought->>'category'<>'restok_part' or bought->>'ref_type'<>'ticket' or bought->>'ref_id'<>k
              or coalesce((item->>'modal')::bigint,0)<=0 or (bought->>'amount')::bigint is distinct from (item->>'modal')::bigint*(item->>'qty')::int then raise exception 'Sparepart khusus harus menyertakan pembayaran yang sesuai'; end if;
          else
            if original-'modal' is distinct from item-'modal' then raise exception 'Part terpakai harus dibatalkan lalu ditambahkan kembali'; end if;
            item:=item||jsonb_build_object('modal',original->'modal');
            if bought is not null then -- An approved correction of the payment.
              total:=case when (bought->>'voided')::boolean then 0 else (bought->>'amount')::bigint end;
              if mod(total,(item->>'qty')::int)<>0 then raise exception 'Total pembelian harus habis dibagi jumlah barang'; end if;
              item:=item||jsonb_build_object('modal',(total/(item->>'qty')::int)::bigint);
            end if;
          end if;
          parts:=parts||jsonb_build_array(item);
          continue;
        end if;
        select to_jsonb(p) into part from public.parts p where id=(item->>'partId')::uuid;
        if part is null then raise exception 'Part tidak ditemukan'; end if;
        select x into original from jsonb_array_elements(coalesce(old->'parts_used','[]')) x
          where (item->>'id' is not null and x->>'id'=item->>'id') or (item->>'id' is null and x-'modal'=item-'modal') limit 1;
        if original is not null and original-'modal' is distinct from item-'modal' then raise exception 'Part terpakai harus dibatalkan lalu ditambahkan kembali'; end if;
        item:=item||jsonb_build_object('modal',coalesce(original->'modal',part->'harga_modal'));
        if original is null and u.role not in ('owner','headops') and item->'harga'<>part->'harga_jual' and not ((item->>'harga')::bigint=0 and private.warranty_covers(r)) then raise exception 'Harga part berbeda dari stok'; end if;
        parts:=parts||jsonb_build_array(item);
      end loop;
      r:=r||jsonb_build_object('parts_used',parts);
      -- Goods leaving a ticket either enter stock or bring their money back.
      for item in select p from jsonb_array_elements(coalesce(old->'parts_used','[]')) p where p ? 'khusus' and not exists(select 1 from jsonb_array_elements(parts) q where q->>'id'=p->>'id') loop
        if u.role not in ('owner','headops','kasir') then raise exception 'Sparepart khusus hanya dapat dilepas oleh Kasir/Owner/Head Ops'; end if;
        select count(*),coalesce(sum((x->'row'->>'amount')::bigint),0) into used,total from jsonb_array_elements(p_changes) x
          where x->>'table'='cash_entries' and x->'row'->'meta'->>'khususRefund'=item->>'id' and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb;
        select count(*) into delta from jsonb_array_elements(p_changes) x where x->>'table'='parts' and private.moved_to_stock(r,item,x->>'key');
        if used+delta>1 or (used+delta=0 and (item->>'modal')::bigint>0) or (used=1 and total<>(item->>'modal')::bigint*(item->>'qty')::int) then raise exception 'Sparepart khusus yang dilepas harus masuk stok atau uangnya kembali ke kas'; end if;
      end loop;
      if (r->>'estimasi')::bigint<0 or (r->>'biaya_jasa')::bigint<0 or (r->>'dp')::bigint<0 or (r->>'piutang')::bigint<0 then raise exception 'Nominal servis tidak valid'; end if;
    end if;
    if t='cash_entries' then
      purchase_change:=k=any(purchase_cash_ids);
      if u.role='teknisi' then raise exception 'Teknisi tidak memiliki akses kas'; end if;
      if old->>'category'='retur_unit' and (r->>'voided')::boolean then
        raise exception 'Retur unit tidak dapat dibatalkan melalui koreksi kas';
      end if;
      if old is null then
        if r->'meta'->>'khusus' is not null or r->'meta'->>'khususRefund' is not null then
          select x->'row' into item from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=r->>'ref_id';
          original:=nullif(old_rows->('tickets:'||(r->>'ref_id')),'null');
          if item is null or r->>'category'<>'restok_part' or r->>'ref_type'<>'ticket' or (r->'meta'->>'khusus' is not null and r->'meta'->>'khususRefund' is not null)
            or (r->'meta'->>'khusus' is not null and (r->>'type'<>'out' or exists(select 1 from jsonb_array_elements(coalesce(original->'parts_used','[]')) p where p->>'id'=r->'meta'->>'khusus') or not exists(select 1 from jsonb_array_elements(item->'parts_used') p where p ? 'khusus' and p->>'id'=r->'meta'->>'khusus')))
            or (r->'meta'->>'khususRefund' is not null and (r->>'type'<>'in' or exists(select 1 from jsonb_array_elements(item->'parts_used') p where p->>'id'=r->'meta'->>'khususRefund') or not exists(select 1 from jsonb_array_elements(coalesce(original->'parts_used','[]')) p where p ? 'khusus' and p->>'id'=r->'meta'->>'khususRefund')))
          then raise exception 'Kas sparepart khusus harus sesuai notanya'; end if;
        elsif r->>'category'='restok_part' and r->>'ref_type'='ticket' then raise exception 'Kas sparepart khusus harus sesuai notanya'; end if;
        if r->'meta'->>'purchaseRefundFor' is not null and not (r->'meta'->>'purchaseRefundFor'=any(purchase_cash_ids)) then raise exception 'Pengembalian supplier wajib menyertakan koreksi pembelian'; end if;
        if r->'meta'->'purchase' is not null then
          if r->>'category'<>'restok_part' or r->>'type'<>'out' or r->>'ref_type'<>'part' then raise exception 'Snapshot pembelian hanya untuk pembelian sparepart'; end if;
          original:=nullif(old_rows->('parts:'||(r->>'ref_id')),'null');
          select to_jsonb(p) into part from public.parts p where id=(r->>'ref_id')::uuid;
          if part is null or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Pembelian harus menyertakan perubahan stok'; end if;
          delta:=(part->>'stok')::bigint-coalesce((original->>'stok')::bigint,0);
          total:=round((coalesce((original->>'stok')::numeric,0)*coalesce((original->>'harga_modal')::numeric,0)+(r->>'amount')::numeric)/(part->>'stok')::numeric);
          if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=r->>'ref_id' and x->'row'->'meta'->'purchase' is not null and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1 then raise exception 'Satu pembelian harus memiliki satu jurnal pembayaran'; end if;
          if delta<=0 or (part->>'harga_modal')::bigint<>total then raise exception 'Modal pembelian tidak sesuai jumlah dan total pembayaran'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('purchase',jsonb_build_object('qty',delta,'stockBefore',coalesce((original->>'stok')::bigint,0),'costBefore',coalesce((original->>'harga_modal')::bigint,0),'stockAfter',(part->>'stok')::bigint,'costAfter',total,'totalCost',(r->>'amount')::bigint,'partVersion',(part->>'revision')::bigint)));
        end if;
        if r->>'by_user'<>u.id::text then raise exception 'Masuk sebagai staf pembuat transaksi untuk mengirim antrean ini'; end if;
        if (r->>'amount')::bigint<0 or ((r->>'amount')::bigint=0 and not (
          r->>'category'='retur_unit' and r->>'type'='out' and r->>'ref_type'='unit'
          and exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
            and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok'
            and old_rows->('units:'||(x->>'key'))->>'status'='terjual')
        )) or r->>'category'<>all(array['servis','jual_unit','retur_unit','jual_aksesoris','beli_unit','restok_part','operasional','prive','modal_masuk','lainnya']) then raise exception 'Transaksi kas tidak valid'; end if;
        if (r->>'day_key')::date<>((r->>'at')::timestamptz at time zone 'Asia/Makassar')::date then raise exception 'Tanggal kas harus mengikuti zona waktu toko'; end if;
        if exists(select 1 from public.day_closes where day_key=(r->>'day_key')::date) then raise exception 'Kas tanggal ini sudah ditutup'; end if;
        if u.role='kasir' and not ((r->>'type'='in' and r->>'category' in ('servis','jual_unit','jual_aksesoris')) or (r->>'type'='out' and r->>'category'='servis') or (r->>'category'='restok_part' and r->>'ref_type'='ticket')) then raise exception 'Kategori kas tidak diizinkan untuk Kasir'; end if;
        r:=r||jsonb_build_object('by_user',u.id,'by_name',u.name,'locked',false,'voided',false);
        if r->>'category'='jual_unit' then
          select harga_beli into total from public.units where id=(r->>'ref_id')::uuid;
          if total is null then raise exception 'Unit penjualan tidak ditemukan'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total));
        elsif r->>'category'='retur_unit' then
          original:=old_rows->('units:'||(r->>'ref_id'));
          if r->>'type'<>'out' or r->>'ref_type'<>'unit' or original->>'status' is distinct from 'terjual'
            or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units'
              and x->>'key'=r->>'ref_id' and x->'row'->>'status'='stok') then
            raise exception 'Retur harus menyertakan unit terjual yang kembali ke stok';
          end if;
          if (r->>'amount')::bigint>coalesce((original->>'sold_price')::bigint,0) then raise exception 'Refund melebihi harga jual'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',(original->>'harga_beli')::bigint));
        elsif r->>'category'='jual_aksesoris' then
          select harga_modal into total from public.parts where id=(r->>'ref_id')::uuid;
          if total is null or coalesce((r->'meta'->>'qty')::int,0)<=0 then raise exception 'Part penjualan tidak valid'; end if;
          r:=r||jsonb_build_object('meta',coalesce(nullif(r->'meta','null'),'{}')||jsonb_build_object('modal',total*(r->'meta'->>'qty')::int));
        end if;
      -- Cost snapshots are server-owned; a device closing cash before it pulled
      -- the final snapshot must not have its closing refused.
      elsif old-array['locked','revision','meta'] = r-array['locked','revision','meta'] and (r->>'locked')::boolean then
        r:=r||jsonb_build_object('meta',old->'meta');
        if u.role not in ('owner','headops') or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='day_closes' and x->'row'->>'day_key'=r->>'day_key') then raise exception 'Penguncian kas harus melalui tutup kas'; end if;
      else
        if (old->'meta'->'purchase' is not null or old->'meta'->>'purchaseRefundFor' is not null) and not purchase_change then raise exception 'Gunakan Koreksi Pembelian untuk mengubah kas pembelian tertaut'; end if;
        if not purchase_change and (u.role<>'owner' or not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='corrections' and x->'row'->>'entity_id'=k and x->'row'->>'status'='approved' and (x->'row'->'after_data'->>'amount')::bigint=(r->>'amount')::bigint and x->'row'->'after_data'->>'note'=r->>'note' and (x->'row'->'after_data'->>'voided')::int=case when (r->>'voided')::boolean then 1 else 0 end)) then raise exception 'Perubahan kas wajib melalui koreksi Owner'; end if;
        if old-array['amount','note','voided','meta','revision'] is distinct from r-array['amount','note','voided','meta','revision'] then raise exception 'Koreksi tidak boleh mengubah referensi kas'; end if;
        if not purchase_change and r->'meta' is distinct from old->'meta' and not (old->>'category'='servis' and old->>'type'='in' and old->>'note' like 'DP servis %' and old->'meta'->>'paymentKind' is null and r->'meta'=(coalesce(nullif(old->'meta','null'),'{}')||'{"paymentKind":"dp"}'::jsonb)) then raise exception 'Snapshot metadata kas tidak boleh diubah'; end if;
      end if;
    end if;
    if t='day_closes' then r:=r||jsonb_build_object('closed_by',u.id,'closed_by_name',u.name); end if;
    if t='corrections' then
      if r->>'entity'<>'cash' or length(trim(r->>'reason'))=0 or (r->'before_data'->>'amount')::bigint<0 or (r->'after_data'->>'amount')::bigint<0 or r->'after_data'->>'voided'<>all(array['0','1']) then raise exception 'Koreksi kas tidak valid'; end if;
      if u.role='teknisi' then raise exception 'Teknisi tidak dapat mengajukan koreksi'; end if;
      if old is null then
        r:=r||jsonb_build_object('requested_by',u.id,'requested_by_name',u.name);
        if u.role<>'owner' and r->>'status'<>'pending' and not (r->>'entity_id'=any(purchase_cash_ids) and r->>'status'='approved' and r->'after_data'->'purchase' is not null) then raise exception 'Persetujuan khusus Owner'; end if;
        if u.role='kasir' and not exists(select 1 from public.cash_entries where id=(r->>'entity_id')::uuid and by_user=u.id) then raise exception 'Hanya transaksi sendiri'; end if;
      elsif (u.role<>'owner' and not (r->>'entity_id'=any(purchase_cash_ids) and r->>'status'='rejected')) or old->>'status'<>'pending' or r-array['status','decided_by','decided_by_name','decided_at','revision'] is distinct from old-array['status','decided_by','decided_by_name','decided_at','revision'] then raise exception 'Koreksi tidak dapat diubah'; end if;
      if r->>'status'<>'pending' then r:=r||jsonb_build_object('decided_by',u.id,'decided_by_name',u.name); end if;
    end if;
    if t='audit_log' then
      if r->>'user_id'<>u.id::text then raise exception 'Masuk sebagai staf pembuat antrean sebelum mengirim transaksi'; end if;
      r:=r||jsonb_build_object('user_id',u.id,'user_name',u.name,'at',now());
    end if;
    if t='photos' then
      if r->>'ref_type'='ticket' and not exists(select 1 from public.tickets where id=(r->>'ref_id')::uuid) then raise exception 'Nota foto tidak ditemukan'; end if;
      if r->>'ref_type' in ('unit','unit-ktp') and not exists(select 1 from public.units where id=(r->>'ref_id')::uuid) then raise exception 'Unit foto tidak ditemukan'; end if;
      if r->>'ref_type'='unit-ktp' and u.role not in ('owner','headops') then raise exception 'KTP khusus Owner/Head Ops'; end if;
      if old is null and r->>'path'<>u.auth_id::text||'/'||k||'.jpg' then raise exception 'Lokasi foto tidak sah'; end if;
      if old is not null and r-array['deleted','revision'] is distinct from old-array['deleted','revision'] then raise exception 'Foto bukti tidak dapat diganti'; end if;
    end if;
    rev:=coalesce((old->>'revision')::bigint,0)+1;
    r:=r||jsonb_build_object('revision',rev);
    select string_agg(format('%I',a.attname),','),string_agg(format('%I=excluded.%I',a.attname,a.attname),',') into cols,updates
      from pg_attribute a where a.attrelid=format('public.%I',t)::regclass and a.attnum>0 and not a.attisdropped;
    execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I,$1) on conflict (%I) do update set %s',t,cols,cols,t,pk,updates) using r;
    result:=result||jsonb_build_array(jsonb_build_object('table',t,'key',k,'revision',rev));
  end loop;
  -- Validate relationships after all rows exist; a failure rolls back the graph.
  for c in select * from jsonb_array_elements(p_changes) loop
    t:=c->>'table'; k:=c->>'key'; old:=nullif(old_rows->(t||':'||k),'null'); r:=c->'row';
    if t='units' and old is not null and old->>'status'='stok' and r->>'status'='terjual' then
      if (r->>'sold_price')::bigint<=0 then raise exception 'Harga jual harus positif'; end if;
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='jual_unit' and x->'row'->>'type'='in' and (x->'row'->>'amount')::bigint=(r->>'sold_price')::bigint) then raise exception 'Penjualan unit harus menyertakan kas yang sesuai'; end if;
    end if;
    if t='units' and old is not null and old->>'status'='terjual' and r->>'status'='stok' then
      if (select count(*) from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries'
        and x->'row'->>'ref_id'=k and x->'row'->>'ref_type'='unit' and x->'row'->>'category'='retur_unit'
        and x->'row'->>'type'='out' and old_rows->('cash_entries:'||(x->>'key'))='null'::jsonb)<>1 then
        raise exception 'Retur unit harus menyertakan satu catatan refund, termasuk refund nol';
      end if;
    end if;
    if t='units' and old is null then
      if not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'ref_id'=k and x->'row'->>'category'='beli_unit' and x->'row'->>'type'='out' and (x->'row'->>'amount')::bigint=(r->>'harga_beli')::bigint) then raise exception 'Pembelian unit harus menyertakan kas keluar'; end if;
    end if;
    if t='parts' and old is not null and u.role not in ('owner','headops') then
      delta:=(old->>'stok')::bigint-(r->>'stok')::bigint; used:=0;
      for item in select * from jsonb_array_elements(p_changes) where value->>'table'='tickets' loop
        select coalesce(sum((p->>'qty')::int),0) into total from jsonb_array_elements(item->'row'->'parts_used') p where p->>'partId'=k;
        select coalesce(sum((p->>'qty')::int),0) into previous_dp from jsonb_array_elements(coalesce(old_rows->('tickets:'||(item->>'key'))->'parts_used','[]')) p where p->>'partId'=k;
        used:=used+total-previous_dp;
        select coalesce(sum((p->>'qty')::int),0) into total from jsonb_array_elements(coalesce(old_rows->('tickets:'||(item->>'key'))->'parts_used','[]')) p where private.moved_to_stock(item->'row',p,k);
        used:=used-total;
      end loop;
      select used+coalesce(sum((x->'row'->'meta'->>'qty')::int),0) into used from jsonb_array_elements(p_changes) x where x->>'table'='cash_entries' and x->'row'->>'category'='jual_aksesoris' and x->'row'->>'ref_id'=k;
      if delta<>used then raise exception 'Perubahan stok harus sesuai pemakaian/penjualan'; end if;
    end if;
    if t='tickets' then
      for item in select jsonb_build_object('id',p->>'partId') from jsonb_array_elements(coalesce(r->'parts_used','[]')||coalesce(old->'parts_used','[]')) p where not p ? 'khusus' group by p->>'partId' loop
        select coalesce(sum((p->>'qty')::int),0) into used from jsonb_array_elements(coalesce(r->'parts_used','[]')) p where p->>'partId'=item->>'id';
        select coalesce(sum((p->>'qty')::int),0) into delta from jsonb_array_elements(coalesce(old->'parts_used','[]')) p where p->>'partId'=item->>'id';
        if used<>delta and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=item->>'id') then raise exception 'Part nota harus menyertakan perubahan stok'; end if;
      end loop;
      select case when harga_final then biaya_jasa else estimasi end+coalesce((select sum((p->>'harga')::bigint*(p->>'qty')::int) from jsonb_array_elements(parts_used) p),0) into total from public.tickets where id=k::uuid;
      select coalesce(sum(case when type='in' then amount else -amount end),0),coalesce(sum(case when type='in' and (meta->>'paymentKind'='dp' or (meta->>'paymentKind' is null and note like 'DP servis %')) then amount else 0 end),0) into paid,previous_dp from public.cash_entries where ref_id=k::uuid and category='servis' and not voided;
      if paid<0 then raise exception 'Refund melebihi penerimaan servis'; end if;
      if r->>'status'='diambil' then update public.tickets set piutang=greatest(0,total-paid),dp=previous_dp where id=k::uuid;
      elsif (r->>'dp')::bigint<>previous_dp then raise exception 'DP harus sesuai penerimaan kas'; end if;
    end if;
    if t='day_closes' then
      if (r->>'counted')::bigint<0 then raise exception 'Jumlah uang fisik tidak boleh negatif'; end if;
      select coalesce((select counted from public.day_closes where day_key<>k::date order by closed_at desc limit 1),0)
        +coalesce(sum(case when type='in' then amount else -amount end),0) into total
        from public.cash_entries where not voided and method='tunai'
          and at>coalesce((select closed_at from public.day_closes where day_key<>k::date order by closed_at desc limit 1),'-infinity'::timestamptz)
          and at<=(r->>'closed_at')::timestamptz;
      if total<>(r->>'expected')::bigint or (r->>'selisih')::bigint<>(r->>'counted')::bigint-total then raise exception 'Saldo tutup kas berbeda dari jurnal server'; end if;
    end if;
    -- A correction must carry the ticket or phone whose balance it changes.
    if t='cash_entries' and old is not null and (old->'amount' is distinct from r->'amount' or (old->>'voided')::boolean is distinct from (r->>'voided')::boolean) then
      if old->'meta'->>'khususRefund' is not null then raise exception 'Pengembalian sparepart khusus tidak dapat dikoreksi sendiri'; end if;
      if old->'meta'->>'khusus' is not null and not exists(select 1 from jsonb_array_elements(p_changes) x cross join lateral jsonb_array_elements(x->'row'->'parts_used') p where x->>'table'='tickets' and x->>'key'=old->>'ref_id' and p->>'id'=old->'meta'->>'khusus') then raise exception 'Koreksi pembelian khusus harus menyertakan notanya'; end if;
      if old->>'category'='servis' and old->>'ref_type'='ticket' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=old->>'ref_id') then raise exception 'Koreksi kas servis harus menyertakan notanya'; end if;
      if old->>'category'='jual_unit' and exists(select 1 from public.units un where un.id=(old->>'ref_id')::uuid and un.status='terjual' and un.sold_price is distinct from (select amount from public.cash_entries where ref_id=un.id and category='jual_unit' order by at desc limit 1)) then raise exception 'Koreksi penjualan harus menyertakan harga jual unit'; end if;
    end if;
    if t='cash_entries' and old is null and u.role='kasir' then
      if r->>'category'='servis' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='tickets' and x->>'key'=r->>'ref_id') then raise exception 'Pembayaran harus menyertakan nota'; end if;
      if r->>'category'='jual_unit' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='units' and x->>'key'=r->>'ref_id' and x->'row'->>'status'='terjual') then raise exception 'Penjualan harus menyertakan unit'; end if;
      if r->>'category'='jual_aksesoris' and not exists(select 1 from jsonb_array_elements(p_changes) x where x->>'table'='parts' and x->>'key'=r->>'ref_id') then raise exception 'Penjualan harus menyertakan stok'; end if;
    end if;
  end loop;
  insert into public.audit_log(user_id,user_name,action,entity,entity_id,summary) values(u.id,u.name,'cloud-commit','sistem',p_batch_id::text,'Transaksi atomik: '||(select string_agg(x->>'table'||'/'||(x->>'key'),', ') from jsonb_array_elements(p_changes) x));
  insert into private.applied_batches(id,actor_id,fingerprint,result) values(p_batch_id,u.id,md5(p_changes::text),result);
  return result;
end $$;

revoke all on function public.apply_changes(uuid,jsonb) from public,anon;
grant execute on function public.apply_changes(uuid,jsonb) to authenticated;
commit;
