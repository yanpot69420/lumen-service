-- Pemeriksaan rilis v1.1. Hanya membaca, tidak mengubah apa pun.
-- Jalankan di Supabase > SQL Editor, sebelum dan sesudah memasang migrasi.
select migrasi, case when terpasang then 'sudah' else 'BELUM' end as status
from (values
  (1, '202610200001_integrity', to_regclass('private.applied_batches') is not null),
  (2, '202610200002_auth_storage', to_regproc('public.bootstrap_store') is not null),
  (3, '202610200003_public', to_regproc('public.read_public') is not null),
  (4, '202610200004_service_workflow', to_regproc('private.has_confirmed_work_history') is not null),
  (5, '202610200005 dan 006 (merek sparepart)', exists(select 1 from information_schema.columns
      where table_schema='public' and table_name='parts' and column_name='brand')),
  (6, '202610200007_customers', to_regclass('public.customers') is not null),
  (7, '202610210001 dan 210002 (koreksi pembelian)', to_regproc('private.validate_purchase_corrections') is not null),
  (8, '202610220001_review_business_integrity', to_regproc('private.validate_inventory_corrections') is not null),
  (9, '202612230001_v1_1_stock_integrity', to_regproc('private.warranty_covers') is not null),
  (10, '202612230002_v1_1_special_parts', to_regproc('private.moved_to_stock') is not null)
) as daftar(urutan, migrasi, terpasang)
order by urutan;
