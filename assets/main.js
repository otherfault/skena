function truncate(str, maxLen) {
  const clean = String(str || "").replace(/\s+/g, " ").trim();
  return clean.length > maxLen ? clean.slice(0, maxLen - 1) + "…" : clean;
}

// Konfigurasi transisi default global untuk seluruh perpindahan screen
window.screen.transition({
  type: "slideLeft",
  duration: 300,
  easing: "ease-out",
});

// ============================================================================
// SCREEN 1: HOME (Daftar Postingan + Fetch + Spinner Loading)
// ============================================================================
const home = window.screen.add("home").render((control) => {
  let isLoading = false;
  let cachedPosts = [];

  // 1. Header
  const header = control.List()
    .scrollable(false)
    .direction("horizontal")
    .alignItems("center")
    .justifyContent("space-between")
    .width("100%")
    .height(64)
    .top(0)
    .left(0)
    .padding(12, 20)
    .background("#1E293B")
    .border(1, "#334155")
    .zIndex(10);

  const titleGroup = control.List()
    .scrollable(false)
    .direction("vertical")
    .gap(2)
    .children([
      control.Text("Dashboard Skena").fontSize(18).color("#F8FAFC"),
    ]);

  const statusText = control.Text("Siap memuat data")
    .fontSize(12)
    .color("#94A3B8");
  titleGroup.addChild(statusText);
  header.addChild(titleGroup);

  // 2. Scrollable List Postingan
  const postList = control.List()
    .direction("vertical")
    .alignItems("stretch")
    .width("94%")
    .height("84%")
    .align("bottomCenter")
    .bottom(16)
    .gap(12)
    .padding(12, 16)
    .background("#0F172A")
    .borderRadius(14)
    .border(1, "#1E293B")
    .scrollable(true)
    .inertia({ enabled: true, friction: 5.5 })
    .scrollbar({
      visibility: "auto",
      thickness: 6,
      margin: 4,
      color: "#64748B",
      activeColor: "#38BDF8",
    });

  // 3. Spinner Loading Overlay
  const spinAnim = control.Animation.create({
    rotate: { from: 0, to: 360 },
    duration: 900,
    easing: "linear",
    loop: true,
  });

  const pulseCoreAnim = control.Animation.create({
    scale: { from: 0.7, to: 1.15 },
    opacity: { from: 0.45, to: 1.0 },
    duration: 550,
    easing: "ease-in-out",
    yoyo: true,
    loop: true,
  });

  const spinnerRing = control.Relative()
    .size(52)
    .border(2, "#1E293B")
    .borderRadius(26)
    .animation(spinAnim)
    .children([
      control.Empty().size(10).align("topCenter").top(2).background("#38BDF8").borderRadius(5),
      control.Empty().size(8).align("centerRight").right(3).background("#0EA5E9").borderRadius(4),
      control.Empty().size(6).align("bottomCenter").bottom(4).background("#0284C7").borderRadius(3),
      control.Empty().size(5).align("centerLeft").left(5).background("#334155").borderRadius(3),
    ]);

  const spinnerCore = control.Empty()
    .size(12)
    .center()
    .background("#38BDF8")
    .borderRadius(6)
    .animation(pulseCoreAnim);

  const loadingOverlay = control.List()
    .scrollable(false)
    .direction("vertical")
    .alignItems("center")
    .justifyContent("center")
    .width(220)
    .height(124)
    .center()
    .padding(18)
    .gap(14)
    .background("#1E293B")
    .border(1, "#334155")
    .borderRadius(16)
    .zIndex(20)
    .visible(false)
    .children([
      control.Relative().size(52).children([spinnerRing, spinnerCore]),
      control.Text("Memuat data...").fontSize(13).color("#E2E8F0"),
    ]);

  // 4. Panel Error
  const errorDetail = control.Text("Periksa koneksi internet Anda.")
    .fontSize(12)
    .color("#94A3B8");

  const errorBox = control.List()
    .scrollable(false)
    .direction("vertical")
    .alignItems("center")
    .justifyContent("center")
    .width(300)
    .center()
    .padding(20)
    .gap(10)
    .background("#1E293B")
    .border(1, "#EF4444")
    .borderRadius(14)
    .zIndex(20)
    .visible(false)
    .children([
      control.Text("Gagal Memuat Data").fontSize(15).color("#EF4444"),
      errorDetail,
    ]);

  // 5. Tombol Muat Ulang (FAB)
  const fab = control.Text("↻ Muat Ulang")
    .align("bottomRight")
    .right(20)
    .bottom(20)
    .padding(12, 18)
    .fontSize(14)
    .color("#0F172A")
    .background("#38BDF8")
    .borderRadius(24)
    .zIndex(30);

  const root = control.Relative()
    .width("100%")
    .height("100%")
    .background("#020617")
    .children([postList, header, loadingOverlay, errorBox, fab]);

  control.setRoot(root);

  function openPostDetail(post) {
    statusText.text("Membuka Post #" + post.id);
    // Push ke screen "detail" sambil mengirim objek post melalui props
    home.push("detail", { post }, {
      type: "slideLeft",
      duration: 300,
      easing: "ease-out",
    });
  }

  function createPostCard(post) {
    const badge = control.List()
      .scrollable(false)
      .padding(2, 8)
      .background("#020617")
      .borderRadius(6)
      .children([
        control.Text("#" + post.id).fontSize(11).color("#38BDF8"),
      ]);

    const metaRow = control.List()
      .scrollable(false)
      .direction("horizontal")
      .alignItems("center")
      .justifyContent("space-between")
      .width("100%")
      .children([
        badge,
        control.Text("User #" + post.userId + "  ›").fontSize(11).color("#64748B"),
      ]);

    const card = control.List()
      .scrollable(false)
      .direction("vertical")
      .alignItems("start")
      .width("100%")
      .gap(6)
      .padding(14, 16)
      .background("#1E293B")
      .border(1, "#334155")
      .borderRadius(10)
      .children([
        metaRow,
        control.Text(truncate(post.title, 58)).fontSize(15).color("#F8FAFC"),
        control.Text(truncate(post.body, 92)).fontSize(12).color("#94A3B8"),
      ]);

    // Deteksi tap/klik agar gesture scroll tidak ikut membuka halaman detail
    let downX = 0;
    let downY = 0;

    card.onPointerDown((ev) => {
      downX = ev.x;
      downY = ev.y;
      return false;
    });

    card.onPointerUp((ev) => {
      if (Math.abs(ev.x - downX) < 10 && Math.abs(ev.y - downY) < 10) {
        openPostDetail(post);
        return true;
      }
      return false;
    });

    card.onTouchDown((ev) => {
      downX = ev.x;
      downY = ev.y;
      return false;
    });

    card.onTouchUp((ev) => {
      if (Math.abs(ev.x - downX) < 12 && Math.abs(ev.y - downY) < 12) {
        openPostDetail(post);
        return true;
      }
      return false;
    });

    return card;
  }

  function setSpinnerVisible(show) {
    loadingOverlay.visible(show);
    if (show) {
      spinAnim.play();
      pulseCoreAnim.play();
    } else {
      spinAnim.stop();
      pulseCoreAnim.stop();
    }
  }

  async function loadPosts() {
    if (isLoading) return;

    isLoading = true;
    errorBox.visible(false);
    setSpinnerVisible(true);
    fab.background("#334155").color("#94A3B8").text("Memuat...");
    statusText.text("Mengambil data dari server...");

    try {
      const res = await fetch("https://jsonplaceholder.typicode.com/posts?_limit=15");
      if (!res.ok) {
        throw new Error("HTTP " + res.status + " " + res.statusText);
      }

      cachedPosts = await res.json();

      postList.clearChildren();
      postList.scrollTo(0);
      postList.children(cachedPosts.map(createPostCard));

      statusText.text("Menampilkan " + cachedPosts.length + " postingan");
    } catch (err) {
      errorDetail.text(truncate(err.message || "Terjadi kesalahan jaringan", 44));
      errorBox.visible(true);
      statusText.text("Gagal memperbarui data");
      console.error("Fetch error:", err.message);
    } finally {
      isLoading = false;
      setSpinnerVisible(false);
      fab.background("#38BDF8").color("#0F172A").text("↻ Muat Ulang");
    }
  }

  const handleReload = () => {
    loadPosts();
    return true;
  };

  fab.onPointerDown(handleReload);
  fab.onTouchDown(handleReload);
  errorBox.onPointerDown(handleReload);
  errorBox.onTouchDown(handleReload);

  // Perbarui status saat kembali (pop) dari screen detail
  home.onResumed(() => {
    if (!isLoading && cachedPosts.length > 0) {
      statusText.text("Menampilkan " + cachedPosts.length + " postingan");
    }
  });

  loadPosts();
});

// ============================================================================
// SCREEN 2: DETAIL POSTINGAN + FETCH KOMENTAR
// ============================================================================
const detail = window.screen.add("detail")
  .transition({ type: "slideLeft", duration: 300, easing: "ease-out" })
  .render((control) => {
    const post = detail.props && detail.props.post
      ? detail.props.post
      : { id: 0, userId: 0, title: "Post tidak ditemukan", body: "" };

    // 1. Header dengan tombol Kembali (pop)
    const backBtn = control.Text("← Kembali")
      .padding(8, 14)
      .fontSize(13)
      .color("#38BDF8")
      .background("#0F172A")
      .border(1, "#334155")
      .borderRadius(8);

    const header = control.List()
      .scrollable(false)
      .direction("horizontal")
      .alignItems("center")
      .justifyContent("space-between")
      .width("100%")
      .height(64)
      .top(0)
      .left(0)
      .padding(12, 20)
      .background("#1E293B")
      .border(1, "#334155")
      .zIndex(10)
      .children([
        backBtn,
        control.Text("Detail Post #" + post.id).fontSize(16).color("#F8FAFC"),
        control.Text("User #" + post.userId).fontSize(12).color("#94A3B8"),
      ]);

    // 2. Konten Scrollable (Isi Post + Daftar Komentar)
    const contentList = control.List()
      .direction("vertical")
      .alignItems("stretch")
      .width("94%")
      .height("84%")
      .align("bottomCenter")
      .bottom(16)
      .gap(14)
      .padding(16, 20)
      .background("#0F172A")
      .border(1, "#1E293B")
      .borderRadius(14)
      .scrollable(true)
      .inertia({ enabled: true, friction: 5.5 })
      .scrollbar({
        visibility: "auto",
        thickness: 6,
        margin: 4,
        color: "#64748B",
        activeColor: "#38BDF8",
      });

    const postCard = control.List()
      .scrollable(false)
      .direction("vertical")
      .alignItems("start")
      .width("100%")
      .gap(10)
      .padding(18, 20)
      .background("#1E293B")
      .border(1, "#334155")
      .borderRadius(12)
      .animation(control.Animation.slideUp)
      .children([
        control.Text("POST #" + post.id + " • OLEH USER #" + post.userId)
          .fontSize(11)
          .color("#38BDF8"),
        control.Text(post.title).fontSize(18).color("#F8FAFC"),
        control.Empty().width("100%").height(1).background("#334155"),
        control.Text(post.body).fontSize(14).color("#CBD5E1"),
      ]);

    const commentHeader = control.Text("Memuat komentar...")
      .fontSize(14)
      .color("#94A3B8");

    contentList.children([postCard, commentHeader]);

    const root = control.Relative()
      .width("100%")
      .height("100%")
      .background("#020617")
      .children([contentList, header]);

    control.setRoot(root);

    // Kembali ke screen sebelumnya (otomatis membalik slideLeft -> slideRight)
    const goBack = () => {
      detail.pop();
      return true;
    };

    backBtn.onPointerDown(goBack);
    backBtn.onTouchDown(goBack);

    // Ambil komentar untuk post ini secara asynchronous
    async function loadComments() {
      if (!post.id) return;
      try {
        const res = await fetch(
          "https://jsonplaceholder.typicode.com/posts/" + post.id + "/comments"
        );
        if (!res.ok) throw new Error("HTTP " + res.status);

        const comments = await res.json();
        commentHeader.text("Komentar (" + comments.length + ")").color("#F8FAFC");

        for (const item of comments) {
          const commentCard = control.List()
            .scrollable(false)
            .direction("vertical")
            .alignItems("start")
            .width("100%")
            .gap(4)
            .padding(12, 14)
            .background("#1E293B")
            .border(1, "#334155")
            .borderRadius(10)
            .children([
              control.Text(truncate(item.email, 40)).fontSize(12).color("#38BDF8"),
              control.Text(truncate(item.body, 140)).fontSize(12).color("#94A3B8"),
            ]);
          contentList.addChild(commentCard);
        }
      } catch (err) {
        commentHeader.text("Gagal memuat komentar").color("#EF4444");
      }
    }

    loadComments();
  });
