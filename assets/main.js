const home = window.screen.add("home").render((control) => {
  // 1. Header menempel atas dengan lebar 100%
  const header = control.Text("Dashboard Skena")
    .width("100%")
    .height(52)
    .top(0)
    .left(0)
    .fontSize(18)
    .color("#F8FAFC")
    .padding(14, 18)
    .background("#1E293B")
    .zIndex(10);

  // 2. Card terpusat otomatis dengan lebar 80% dan tinggi 50% layar
  const centerCard = control.List()
    .width("80%")
    .height("50%")
    .center()
    .gap(12)
    .padding(16)
    .background("#0F172A")
    .borderRadius(14)
    .border(1, "#334155")
    .children([
      control.Text("Kontainer Responsif (80% x 50%)").fontSize(16).color("#38BDF8"),
      control.Text("Otomatis menyesuaikan ukuran window").fontSize(13).color("#94A3B8")
    ]);

  // 3. Tombol mengambang (FAB) di pojok kanan bawah
  const fab = control.Text("+ Tambah")
    .align("bottomRight")
    .right(20)
    .bottom(20)
    .padding(12, 18)
    .fontSize(15)
    .color("#0F172A")
    .background("#38BDF8")
    .borderRadius(24)
    .zIndex(20);

  // Root Relative penuh 100% x 100% ukuran window
  const root = control.Relative()
    .width("100%")
    .height("100%")
    .background("#020617")
    .children([centerCard, header, fab]);

  control.setRoot(root);
});
