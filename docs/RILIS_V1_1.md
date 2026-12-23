# Panduan rilis v1.1

Kerjakan di luar jam ramai. **Database lebih dulu, baru merge PR.** Bila Vercel terhubung ke `master`, merge langsung memasang aplikasi baru; jika databasenya belum siap, sebagian transaksi ditolak server.

Yang tidak berubah: variabel lingkungan, dependensi, dan Edge Functions `auth`/`public`. Ketiganya tidak perlu dipasang ulang untuk v1.1.

## 1. Persiapan

- [ ] Pemeriksaan otomatis **Check** di PR hijau.
- [ ] Semua perangkat sudah online dan Pusat Sinkronisasi menunjukkan antrean kosong.
- [ ] Kas hari itu sudah ditutup, atau semua staf berhenti mencatat sementara.
- [ ] Owner mengunduh backup aplikasi beserta foto dari Pengaturan.
- [ ] Backup database Supabase tersedia (Database > Backups, atau `pg_dump`).

## 2. Database

- [ ] Jalankan [cek-rilis-v1-1.sql](../supabase/cek-rilis-v1-1.sql) di SQL Editor. Baris 1–8 harus "sudah". Jika ada yang "BELUM", berhenti dan ikuti [DEPLOYMENT.md](DEPLOYMENT.md).
- [ ] Jalankan [202612230001_v1_1_stock_integrity.sql](../supabase/migrations/202612230001_v1_1_stock_integrity.sql).
- [ ] Jalankan [202612230002_v1_1_special_parts.sql](../supabase/migrations/202612230002_v1_1_special_parts.sql).
- [ ] Jalankan skrip cek sekali lagi. Seluruh baris harus "sudah".

Kedua migrasi hanya mengganti fungsi, tidak mengubah data toko. Bila salah satu gagal, seluruh isinya dibatalkan otomatis. Aplikasi lama tetap dapat dipakai sesudahnya.

## 3. Aplikasi

- [ ] Merge PR ke `master`, tunggu deployment Vercel selesai.
- [ ] Buka aplikasi di **setiap** perangkat dan terima pembaruan sampai tampilan baru muncul. Jangan mencampur versi lama dan baru.

## 4. Uji di HP toko

- [ ] Kasir: nota servis dengan satu "Beli khusus", nominal kecil. Kas keluar tercatat.
- [ ] Teknisi: buka nota itu. Harga beli tidak terlihat.
- [ ] Kasir: selesaikan sampai "Diambil & Bayar", lalu cetak nota 58 mm.
- [ ] Owner: Laporan menunjukkan laba yang benar.
- [ ] Matikan internet, catat satu transaksi, nyalakan lagi, pastikan antrean kosong.

Gunakan transaksi asli atau batalkan sesudahnya, karena uji ini masuk pembukuan toko.

## Bila bermasalah

Kembalikan aplikasi melalui Vercel (Deployments > versi sebelumnya > Rollback). Database tidak perlu dikembalikan karena versi lama tetap diterima. Selama memakai versi lama, jangan mengubah atau membatalkan nota yang berisi "Beli khusus". Jangan menghapus data browser; antreannya bisa hilang.

## Pratinjau Vercel

Pratinjau PR dapat memakai database production bila variabel Supabase di Vercel juga berlaku untuk lingkungan Preview. Jangan mencatat transaksi percobaan di sana sebelum memastikannya.
