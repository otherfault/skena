window.screen.add("teks").render((control) => {
  // Root container
  const root = control.List()
    .width("100%")
    .height("100%")
    .padding(24)
    .gap(16)
    .background("#0F172A")
    .alignItems("center")
    .scrollable(true);

  // Kartu mengikuti lebar layar (100%) supaya tidak terpotong di HP yang
  // lebar logisnya hanya 360px setelah dikurangi padding root.
  const card = control.List()
    .width("100%")
    .padding(20)
    .gap(14)
    .background("#1E293B")
    .border(1, "#334155")
    .borderRadius(12);

  // 1. Text otomatis wrap multiline & bisa diseleksi
  const judul = control.Text("Catatan Harian & Pengujian Input")
    .width("100%")
    .wrap(true)
    .fontSize(18)
    .color("#F8FAFC");

  const statusText = control.Text("Status: Siap")
    .width("100%")
    .wrap(true)
    .fontSize(12)
    .color("#38BDF8");

  const deskripsi = control.Text(
    "Teks ini memakai .wrap(true) sehingga otomatis turun ke baris berikutnya tanpa keluar dari kartu. Aktifkan .selectable(true) agar teks bisa diblok dengan mouse lalu disalin dengan Ctrl+C."
  )
    .width("100%")
    .wrap(true)
    .selectable(true)
    .onSelect((selected) => {
      statusText.setText(selected.length
        ? "Teks dipilih: " + selected
        : "Status: Siap");
    })
    .fontSize(13)
    .color("#94A3B8");

  // 2. Input Single-Line (geser horizontal dengan touch jika teks melebihi width / parent)
  const labelJudul = control.Text("Judul (geser horizontal jika panjang)")
    .fontSize(13)
    .color("#CBD5E1");

  const inputSingle = control.Input("Ketik judul panjang...")
    .width("100%")
    .fontSize(14)
    .background("#0F172A")
    .border(1, "#334155")
    .focusBorderColor("#38BDF8")
    .borderRadius(8)
    .value("Contoh teks satu baris yang sangat panjang sehingga melebihi lebar input dan bisa digeser memakai sentuhan jari");

  // 3. Input Multiline (geser vertikal dengan touch jika baris melebihi height / parent)
  const labelCatatan = control.Text("Isi Catatan (Multiline + Touch Scroll + Seleksi)")
    .fontSize(13)
    .color("#CBD5E1");

  const inputMultiline = control.Input("Tulis catatan di sini...")
    .width("100%")
    .multiline(true)
    .imeType("text")
    .capitalize("sentences")
    .autocorrect(true)
    .lines(4)
    .minLines(2)
    .padding(10, 12)
    .fontSize(14)
    .background("#0F172A")
    .border(1, "#334155")
    .focusBorderColor("#38BDF8")
    .selectionColor("#38BDF855")
    .borderRadius(8)
    .value(
      "Baris 1: Ketik atau tempel paragraf panjang di sini.\n" +
      "Baris 2: Geser ke atas/bawah dengan jari (touch) saat tinggi teks melewati 4 baris.\n" +
      "Baris 3: Drag mouse atau tahan jari (long-press) untuk menyeleksi teks.\n" +
      "Baris 4: Gunakan Ctrl+A, Ctrl+C, Ctrl+X, Ctrl+V.\n" +
      "Baris 5: Tekan Enter untuk baris baru, atau Ctrl+Enter untuk submit.\n" +
      "Baris 6: Konten tambahan agar area scroll vertikal langsung aktif."
    )
    .onSelect((selected) => {
      statusText.setText(selected.length
        ? "Input dipilih: " + selected
        : "Seleksi input dibersihkan");
    })
    .onChange((val) => {
      statusText.setText("Karakter: " + val.length + " | Baris: " + val.split("\n").length);
    })
    .onSubmit((val) => {
      statusText.setText("Terkirim (" + val.length + " karakter)!");
    });

  // Tombol Submit
  const btnSubmit = control.List()
    .width("100%")
    .height(40)
    .background("#0284C7")
    .borderRadius(8)
    .alignItems("center")
    .justifyContent("center")
    .children([
      control.Text("Simpan Catatan").fontSize(14).color("#FFFFFF")
    ])
    .onPointerDown(() => {
      statusText.setText("Tersimpan: " + inputSingle.value() + " (" + inputMultiline.value().length + " char)");
    });

  card.children([
    judul,
    deskripsi,
    labelJudul,
    inputSingle,
    labelCatatan,
    inputMultiline,
    statusText,
    btnSubmit
  ]);

  root.children([card]);
  control.setRoot(root);

})
