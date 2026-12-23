# EZ Capture

Aplikasi Mac untuk merekam layar. Ada tiga cara merekam: seluruh layar (**Full Screen**), area pilihan (**Selected Area**), atau satu jendela (**Window**). Suara sistem dan mikrofon juga bisa ikut direkam.

![EZ Capture](docs/screenshot.png)

## Fitur

- **Full Screen**: merekam satu layar penuh. Jendela EZ Capture sendiri tidak ikut terekam.
- **Selected Area**: layar meredup, lalu kamu menyeret kotak area yang mau direkam. Kotak bisa digeser. Tekan **Start Recording** atau Enter untuk mulai, Esc untuk batal. Selama merekam, area diberi garis putus-putus ungu.
- **Window**: memilih satu jendela dari daftar yang ada gambar kecilnya. Jendela tetap terekam walaupun tertutup jendela lain.
- **System audio** dan **Microphone**: kalau keduanya nyala, suaranya digabung jadi satu jalur supaya terdengar di semua pemutar video.
- **Resolution**: *Original* memakai piksel asli layar. 4K, 1440p, 1080p, 720p, dan 480p memperbesar atau memperkecil video ke ukuran itu dengan bentuk tetap sama. Contoh: separuh layar dengan pilihan 4K menjadi 2160×2534. **Frame rate**: 15, 24, 30, 60 FPS.
- **Kualitas**: video H.264 High (atau HEVC) dengan bitrate tinggi, sekitar 0,14 bit per piksel per frame (minimal 8 Mbps; separuh layar 4K sekitar 22 Mbps). Hasilnya tulisan tetap tajam.
- **Save to**: Desktop, Documents, Downloads, Movies, atau folder lain lewat *Choose Folder…*.
- Selama merekam, tombol berubah jadi **Stop Recording** dan menu bar menampilkan ● dengan waktu rekaman. Dari menu itu rekaman bisa dihentikan.
- **Settings** (ikon roda gigi): tampilkan kursor, sorot klik mouse, hitung mundur 3/5/10 detik, format MP4/MOV, codec H.264/HEVC, buka Finder setelah selesai, sembunyikan EZ Capture saat merekam, dan pilihan layar untuk Full Screen.
- Pintasan: ⌘R mulai/berhenti, ⌘1/⌘2/⌘3 pilih mode, ⌘, buka Settings.

File disimpan dengan nama seperti `EZ Capture 2026-12-23 at 14.30.12.mp4`.

## Kebutuhan

- macOS 15 (Sequoia) atau yang lebih baru.
- Izin **Screen & System Audio Recording**. Saat pertama kali menekan Start Recording, macOS akan meminta izin ini. Buka System Settings › Privacy & Security › Screen & System Audio Recording, nyalakan **EZ Capture**, lalu buka ulang aplikasinya.
- Izin **Microphone**, hanya kalau Microphone dinyalakan.

## Membangun aplikasi

Cukup Command Line Tools (tidak perlu Xcode):

```bash
./build.sh            # untuk Mac ini
./build.sh universal  # satu app untuk Mac Intel dan Apple Silicon
```

Hasilnya `EZ Capture.app` di folder ini. Ikon dibuat dari `Resources/icon-source.webp` oleh `scripts/make_icon.swift`.

Aplikasi ditandatangani *ad-hoc* (tanpa akun Apple Developer). Setiap kali aplikasi dibangun ulang, macOS menganggapnya aplikasi baru. Izin rekam layar perlu dimatikan lalu dinyalakan lagi di System Settings.

## Uji otomatis

```bash
scripts/selftest.sh
```

Skrip ini merekam beberapa detik dalam mode Full Screen, Selected Area, dan Window, ditambah satu rekaman dengan suara sistem. Setelah itu skrip memeriksa ukuran video, jumlah frame, dan suaranya dengan `ffmpeg`. Video hasil uji disimpan di `selftest-output/`.

```bash
scripts/area_and_merge_test.sh
```

Skrip ini memeriksa dua hal:
- Posisi area: jendela uji berwarna magenta ditampilkan di tempat tertentu, lalu area itu direkam. Video hasilnya harus berwarna magenta.
- Penggabungan suara: video berisi dua jalur suara harus jadi satu jalur, dan kedua nadanya tetap terdengar.

## Struktur kode

| File | Isi |
| --- | --- |
| `Sources/EZCapture/ContentView.swift` | Jendela utama sesuai desain |
| `Sources/EZCapture/Components.swift` | Kartu, sakelar ungu, dropdown, tombol rekam |
| `Sources/EZCapture/RecorderController.swift` | Alur rekam: pilih target, hitung mundur, mulai, simpan |
| `Sources/EZCapture/ScreenRecorder.swift` | ScreenCaptureKit + `AVAssetWriter` (bitrate tinggi), penggabung jalur suara |
| `Sources/EZCapture/Overlays.swift` | Pemilih area, garis area, hitung mundur, timer di menu bar |
| `Sources/EZCapture/WindowPicker.swift` | Daftar jendela dengan gambar kecil |
| `Sources/EZCapture/SettingsView.swift` | Halaman Settings |
| `Sources/EZCapture/AppSettings.swift` | Pilihan yang disimpan antar pemakaian |
