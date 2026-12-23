# Tema tampilan

Arah tampilan: *light claymorphism* dengan susunan bento. Token warna, huruf, dan bayangan ada di `src/index.css`; rancangan layarnya ada di kanvas "Rancangan tampilan D&R GadgetCare".

## Warna

| Warna | Hex | Dipakai untuk |
|---|---|---|
| Oranye | `#FF9808` | Tombol utama, uang masuk dan laba, hal yang perlu dilihat |
| Pasir | `#ECCEA8` | Kartu pengingat dan saran, kolom grafik bulan lalu |
| Mauve | `#A98585` | Uang keluar, pembanding, panel formulir publik (versi muda) |
| Arang | `#494848` | Teks, kartu gelap, laba bersih |

Latar dan kartu adalah versi muda dari pasir (`#F3E7D8`, `#FFF9F1`). Teks di atas oranye memakai `#333131` dan teks oranye memakai `accent-700` agar kontrasnya di atas 4,5:1. Oranye di atas kartu terang kurang kontras untuk garis tipis, jadi grafik selalu disertai angka, legenda, atau tampilan tabel.

## Kedalaman

`clay` untuk kartu, `clay-puff` dan `clay-key` untuk yang bisa ditekan, `clay-well` untuk cekungan (kolom isian, jalur batang), `clay-dark`, `clay-sand`, dan `clay-mauve` untuk kartu berwarna. Radius mengikuti ukuran kotak, tidak disamakan.

## Huruf

Gabarito untuk judul dan angka besar, Figtree untuk isi. Berkasnya disimpan di `src/assets/fonts` agar tetap tampil saat offline (lisensi OFL).

## Ilustrasi

Berkas di `public/clay`, dipasang lewat `src/components/illustration.tsx`. Satu atau dua per layar: maskot HP di Beranda, celengan ayam di Kas, kotak sparepart di Stok, tangga grafik di Laporan, teknisi di halaman publik, dan maskot tidur untuk keadaan kosong.

## Laporan

Rumus grafik ada di `src/db/insights.ts` dan diuji di `tests/insights.test.ts`. Laba harian memakai aturan yang sama dengan `computeMonthlyReport`, sehingga jumlahnya selalu cocok dengan laba bulanan.

Perkiraan akhir bulan = laba sampai hari ini + rata-rata laba tiap hari (Senin, Selasa, dan seterusnya) dari delapan minggu sebelum hari ini. Kisarannya sekitar 80% dan melebar bila laba harian naik turun. Perkiraan tidak ditampilkan bila catatan kas belum delapan minggu.

Pembaruan ini tidak mengubah database, transaksi, izin, maupun sinkronisasi. Nota thermal 58 mm tetap hitam putih.
