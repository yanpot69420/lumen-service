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
