# Review v1.1 — stok, kas, dan sinkronisasi (23 Desember 2026)

Pemicu: laporan user bahwa stok tidak sesuai setelah menambah dan menyesuaikan jumlah. Setiap temuan di tabel direproduksi pada kode lama atau dibaca langsung dari alurnya sebelum diperbaiki. Tidak ada data production yang dibaca atau diubah.

## Penyebab laporan

Kolom **Jumlah masuk** selalu mengisi ulang angka 1 saat dikosongkan. Menghapus 1 lalu mengetik 5 menghasilkan 15. Contoh: stok 10 pcs bermodal Rp100.000, membeli 5 pcs seharga Rp500.000, tercatat menjadi 25 pcs bermodal Rp60.000. Penyesuaian ke 15 pcs membetulkan jumlah tetapi bukan modal: nilai stok Rp900.000, padahal dibayar Rp1.500.000. Koreksi Pembelian kemudian ditolak karena stok sudah berubah.

## Perbaikan

| Area | Sebelum | Sesudah |
| --- | --- | --- |
| Input jumlah (restok, jual cepat, part servis) | Angka 1 muncul kembali; 5 menjadi 15 | Kolom boleh kosong, tombol simpan terkunci sampai terisi |
| Form restok | Isian restok sebelumnya muncul lagi untuk barang yang sama | Selalu kosong; menampilkan stok akhir, harga per pcs, dan modal rata-rata baru |
| Form penyesuaian | Kolom terhapus dianggap 0 dan dapat disimpan | Kosong berbeda dari 0; tersedia tautan ke Koreksi Pembelian |
| Koreksi pembelian | Terkunci setelah harga jual/nama diubah, walau barang belum bergerak | Terkunci hanya bila barang sudah dijual, dipakai, atau direstok lagi; penyesuaian diberi petunjuk cara mengembalikannya |
| Barang ganda | Tambah Item dengan nama sama membuat dua stok | Ditolak dan diarahkan ke Restok (nama, merek, dan kategori sama) |
| Servis batal | Sparepart di nota tetap hilang dari stok tanpa pemberitahuan | Wajib memilih: kembali ke stok atau tetap terpakai |
| Part dilepas dari nota | Kembali dengan modal stok saat ini, nilai persediaan berubah | Kembali dengan modal saat dikeluarkan |
| Konflik dua perangkat | Satu penolakan menghentikan semua pengiriman dari perangkat itu | Transaksi lain tetap terkirim; jual/pakai/restok dihitung ulang otomatis |
| Transaksi ditolak | Tidak ada cara menyelesaikannya di aplikasi | Pusat Sinkronisasi: pastikan hitungan stok, atau batalkan dengan alasan (Owner/Head Ops, tercatat di audit) |
| Tutup kas | Macet bila barang yang sama direstok dua kali sebelum tersinkron | Diterima |
| Ganti akun Kasir ke Owner/HO | Modal samaran Rp0 ikut terkirim, transaksi ditolak | Modal asli dimuat saat login; sisa kasus dihitung ulang |
| Koreksi kas | Mengoreksi transaksi batal dapat mengaktifkannya kembali; koreksi tanpa perubahan diterima | Status batal dipertahankan; koreksi kosong ditolak |
| WhatsApp nota | "Estimasi biaya Rp0" saat biaya belum ditentukan | "menunggu hasil pengecekan" |
| Laporan | Kas "Lainnya" di luar laba tidak terlihat | Ditampilkan sebagai baris terpisah; rumus laba tidak berubah |

## Review kedua — seluruh alur bisnis (23 Desember 2026)

Pengujian memakai simulasi beberapa perangkat dan peran (lihat **Pengujian**) serta use case harian lewat browser. Temuan yang diperbaiki:

| Area | Sebelum | Sesudah |
| --- | --- | --- |
| Kasir setelah tutup kas | Perangkat Kasir tidak diberi tahu kas sudah ditutup; penjualan tampak berhasil lalu semuanya ditolak server | Kasir menerima status tutup kas tanpa nominalnya; transaksi ditolak sebelum tersimpan |
| Pelunasan piutang oleh Kasir | Ditolak server bila nota memakai sparepart, karena modal part disamarkan untuk Kasir | Diterima; modal asli tetap dari server |
| Tutup kas lewat tengah malam | Selalu menutup tanggal baru, sehingga seluruh hari itu terkunci | Menawarkan tanggal kemarin yang belum ditutup; saldo dihitung sampai akhir tanggal itu |
| Tutup kas tidak sengaja | Langsung terkunci dengan satu ketukan | Ada konfirmasi dan peringatan koreksi yang masih menunggu |
| Antrean Kasir/Teknisi yang ditolak | Tidak terlihat saat Owner masuk di perangkat itu | Alasan penolakan tersimpan bersama antrean dan dapat diselesaikan Owner/Head Ops |
| Pelanggan sama dari dua perangkat | Nota perangkat kedua ditolak | Nota memakai profil pelanggan yang sudah ada |
| Koreksi DP/refund | Dapat membuat refund melebihi penerimaan atau harga jual | Ditolak sebelum disimpan |
| Koreksi kas saat nota belum terunduh | Kas berubah tetapi DP/piutang nota tidak | Ditolak perangkat dan server sampai notanya tersedia |
| Pengajuan koreksi kedaluwarsa | Tidak dapat disetujui maupun ditolak | Dapat ditolak |
| Teknisi mengubah nota tertutup | Diterima perangkat, ditolak server | Tombol disembunyikan dan ditolak dengan penjelasan |
| Nota cetak/WhatsApp | Nota penerimaan menulis "TOTAL Rp0"; nota lunas tidak menulis LUNAS | "Menunggu hasil pengecekan" dan "LUNAS" |

Migrasi `202612230001_v1_1_stock_integrity.sql` diperluas. Jika versi sebelumnya sudah pernah dijalankan, jalankan ulang file yang sama; isinya hanya definisi fungsi.

## Cara membetulkan data yang terlanjur salah

Berlaku bila barang belum dijual, dipakai, atau direstok lagi, dan kas hari pembelian belum ditutup.

1. Stok → barang → **Penyesuaian**, kembalikan ke jumlah tepat setelah restok yang salah.
2. **Riwayat / Koreksi Pembelian** → pilih restok itu → isi jumlah dan total biaya yang benar.

Jika barang sudah bergerak atau kas sudah ditutup, jumlah dapat dibetulkan lewat Penyesuaian, tetapi modalnya memerlukan rekonsiliasi terpisah.

## Keputusan pemilik (23 Desember 2026)

| Aturan | Keputusan | Penerapan |
| --- | --- | --- |
| Barang yang dibeli sebelum memakai aplikasi | Tetap memotong kas | Tidak ada perubahan. Catat Modal Masuk sebesar nilainya agar saldo laci tidak minus |
| Sparepart klaim garansi | Gratis selama garansi berlaku | Harga part Rp0 bila klaim dibuat paling lambat 7 hari setelah diambil; lewat itu harga normal. Modal part tetap dibebankan ke laba saat nota ditutup. Diperiksa juga di server |
| Stok rusak/hilang | Tidak mengurangi laba | Tidak ada perubahan |
| Kas keluar "Lainnya" | Mengikuti saran: tetap di luar laba | Form Kas menjelaskan pengaruh tiap kategori; Laporan mengingatkan untuk memeriksa "Lainnya" sebelum bagi hasil |

Nota klaim lama yang partnya sudah berharga tidak diubah otomatis. Selama notanya belum ditutup, hapus part itu lalu tambahkan lagi.

**Masih terbuka (teknis):** setiap siklus sinkronisasi mengambil seluruh tabel. v1.1 menghindari penulisan ulang data yang sama, tetapi pengambilan bertahap memerlukan perubahan server tersendiri.

## Sparepart "Beli khusus" (23 Desember 2026)

Untuk barang yang dibeli demi satu servis dan tidak pernah masuk daftar stok. Dicatat dari detail nota (**Tambah → Beli khusus**) atau saat membuat nota baru.

| Aturan | Penerapan |
| --- | --- |
| Pencatat | Owner, Head Ops, Kasir. Teknisi tidak, dan tidak melihat harga belinya. Kasir melihat harga beli barang khusus saja |
| Pembayaran | Lunas saat dicatat (tunai, QRIS, atau transfer); kas keluar tercatat otomatis |
| Laba | Pembelian tidak langsung mengurangi laba. Harga beli dihitung sekali sebagai modal saat nota ditutup |
| Nota pelanggan | Hanya memuat harga ke pelanggan. Klaim garansi yang masih berlaku tetap Rp0 |
| Dikeluarkan dari nota | Dikembalikan ke penjual (uang masuk kas) atau disimpan di stok |
| Servis batal | Dipilih per barang: disimpan di stok, dikembalikan ke penjual, atau hangus sebagai biaya toko |
| Salah harga beli | Ajukan koreksi pada baris kasnya. Setelah disetujui, modal di nota ikut berubah. Tidak berlaku lagi setelah barang keluar dari nota |

Barang yang disimpan ke stok digabung dengan sparepart bernama, merek, dan kategori sama memakai modal rata-rata; bila belum ada, dibuat baru. Pengujian: `tests/special-parts.test.ts` dan simulasi toko.

## Pengujian

- **Simulasi toko** (`tests/simulation/`): empat perangkat dengan peran Owner, Head Ops, Kasir, dan Teknisi menjalankan 25 jenis tindakan secara acak terhadap SQL asli, termasuk putus internet, ganti akun, tutup kas, dan penyelesaian transaksi yang ditolak. Setelah itu data setiap perangkat dibandingkan dengan server, lalu stok, saldo laci, piutang, status HP, dan laba dihitung ulang secara terpisah. Jalankan rentang lain dengan `bun tests/simulation/run.ts 1 20`. Empat bug yang sengaja ditanam tertangkap semuanya.
- Skenario konflik tertentu: `tests/fixtures/stock-sync-scenario.ts`. Aturan lokal: `tests/v11-stock-integrity.test.ts`. Upgrade migrasi dibandingkan dengan instalasi baru di `tests/preflight-cloud.test.ts`.
- Use case harian melalui Chromium dengan empat peran sekaligus: penerimaan servis sampai lunas, klaim garansi, beli–jual–retur HP, jual sparepart, koreksi dan persetujuan, pembatasan akses, laporan, serta tutup kas.

Belum diuji: Supabase production, HP Android/iPhone fisik, kamera, dan printer thermal. Rebase stok mengikuti harga jual terbaru di server; pemakaian part oleh Kasir/Teknisi yang harganya berubah saat itu tetap harus ditambahkan ulang.
