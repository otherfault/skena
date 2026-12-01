import { createHash } from "node:crypto";
import { mkdir, readFile, rename, rm, stat, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";

const RELEASE_API =
  "https://api.github.com/repos/otherfault/SkenaCoreLibs/releases/tags/latest";

// Linux memakai varian baseline agar tetap jalan di CPU x86-64 lama yang
// tidak punya AVX2/BMI2 (mis. Intel i3-3217U).
const PLATFORMS = {
  android: "skena-sdk-android-arm64.zip",
  windows: "skena-sdk-windows-x64.zip",
  linux: "skena-sdk-linux-x64-baseline.tar.gz",
  wasm: "skena-sdk-wasm.zip",
};

const BUILD_HINT = {
  android: (p) => `zig build -Dtarget=aarch64-linux-android -Dcorelibs=${p}`,
  windows: (p) =>
    `zig build -Dtarget=x86_64-windows-msvc -Dcorelibs=${p} -Dwindows-sdk=/path/to/Windows/Kits/10`,
  linux: (p) => `zig build -Dcorelibs=${p}`,
  wasm: () => "target wasm belum didukung build.zig",
};

const MARKER = ".skena-corelibs.json";
const REQUIRED_DIRS = ["include", "lib", "modules", "third_party"];

function usage() {
  console.log(`Usage:
  bun scripts/download-corelibs.js [target...] [--out <dir>] [--force]
  bun scripts/download-corelibs.js --help

Target: ${Object.keys(PLATFORMS).join(", ")}, all, atau comma-separated.
Default: android,windows,linux

Contoh:
  bun scripts/download-corelibs.js android
  bun scripts/download-corelibs.js android,windows,linux --out corelibs
  bun run sdk:all
`);
}

function parseArgs(argv) {
  const opts = {
    targets: ["android", "windows", "linux"],
    out: resolve("corelibs"),
    force: false,
    help: false,
  };

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--help" || arg === "-h") {
      opts.help = true;
    } else if (arg === "--force") {
      opts.force = true;
    } else if (arg === "--out") {
      const value = argv[++i];
      if (!value || value.startsWith("--")) throw new Error("--out butuh path");
      opts.out = resolve(value);
    } else if (!arg.startsWith("--")) {
      const list = arg
        .split(",")
        .map((s) => s.trim().toLowerCase())
        .filter(Boolean);
      opts.targets = list.includes("all") ? Object.keys(PLATFORMS) : list;
    } else {
      throw new Error(`Argumen tidak dikenal: ${arg}`);
    }
  }

  for (const target of opts.targets) {
    if (!PLATFORMS[target]) {
      throw new Error(`Target tidak dikenal: ${target}. Pilih ${Object.keys(PLATFORMS).join(", ")}, all.`);
    }
  }
  return opts;
}

function formatBytes(bytes) {
  if (!Number.isFinite(bytes) || bytes <= 0) return "?";
  const units = ["B", "KiB", "MiB", "GiB"];
  let value = bytes;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return `${value.toFixed(unit === 0 ? 0 : 1)} ${units[unit]}`;
}

async function fetchReleaseAssets() {
  const headers = {
    Accept: "application/vnd.github+json",
    "User-Agent": "skena-corelibs-downloader",
  };
  if (process.env.GITHUB_TOKEN) {
    headers.Authorization = `Bearer ${process.env.GITHUB_TOKEN}`;
  }

  const response = await fetch(RELEASE_API, { headers });
  if (!response.ok) {
    throw new Error(`Gagal ambil metadata release: HTTP ${response.status} ${response.statusText}`);
  }

  const release = await response.json();
  const assets = new Map();
  for (const asset of release.assets ?? []) {
    assets.set(asset.name, asset);
  }
  return { tag: release.tag_name, assets };
}

async function sha256File(path) {
  const hash = createHash("sha256");
  for await (const chunk of Bun.file(path).stream()) {
    hash.update(chunk);
  }
  return `sha256:${hash.digest("hex")}`;
}

async function fileExists(path) {
  try {
    await stat(path);
    return true;
  } catch {
    return false;
  }
}

async function download(url, dest, label) {
  const tmp = `${dest}.part`;
  await rm(tmp, { force: true });

  const response = await fetch(url, { redirect: "follow" });
  if (!response.ok) {
    throw new Error(`Gagal unduh ${label}: HTTP ${response.status} ${response.statusText}`);
  }

  const total = Number(response.headers.get("content-length") ?? 0);
  const writer = Bun.file(tmp).writer();
  let received = 0;
  let lastPercent = -1;

  if (response.body) {
    for await (const chunk of response.body) {
      await writer.write(chunk);
      received += chunk.byteLength;
      const percent = total > 0 ? Math.floor((received * 100) / total) : -1;
      if (percent !== lastPercent && percent >= 0) {
        process.stdout.write(`\r  ${percent}% (${formatBytes(received)}/${formatBytes(total)})`);
        lastPercent = percent;
      }
    }
  } else {
    const buffer = await response.arrayBuffer();
    await writer.write(buffer);
    received = buffer.byteLength;
  }
  await writer.end();
  if (lastPercent >= 0) process.stdout.write("\n");

  await rm(dest, { force: true });
  await rename(tmp, dest);
  return received;
}

async function run(cmd) {
  const child = Bun.spawn(cmd, { stdout: "inherit", stderr: "inherit" });
  const code = await child.exited;
  if (code !== 0) {
    throw new Error(`Perintah gagal (exit ${code}): ${cmd.join(" ")}`);
  }
}

async function extract(archive, dest, isTarball) {
  await rm(dest, { recursive: true, force: true });
  await mkdir(dest, { recursive: true });

  if (isTarball) {
    await run(["tar", "-xzf", archive, "-C", dest]);
    return;
  }

  if (process.platform === "win32") {
    const literal = (value) => `'${value.replaceAll("'", "''")}'`;
    await run([
      "powershell",
      "-NoProfile",
      "-NonInteractive",
      "-Command",
      `Expand-Archive -LiteralPath ${literal(archive)} -DestinationPath ${literal(dest)} -Force`,
    ]);
    return;
  }

  await run(["unzip", "-q", "-o", archive, "-d", dest]);
}

async function isExtracted(dest, digest) {
  try {
    const marker = JSON.parse(await readFile(join(dest, MARKER), "utf8"));
    if (marker.digest !== digest) return false;
    for (const dir of REQUIRED_DIRS) {
      const info = await stat(join(dest, dir));
      if (!info.isDirectory()) return false;
    }
    return true;
  } catch {
    return false;
  }
}

async function writeMarker(dest, data) {
  await writeFile(join(dest, MARKER), `${JSON.stringify(data, null, 2)}\n`);
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.help) {
    usage();
    return;
  }

  const { tag, assets } = await fetchReleaseAssets();
  console.log(`Release ${tag}: ${assets.size} aset ditemukan.`);
  await mkdir(opts.out, { recursive: true });

  const cacheDir = join(opts.out, ".cache");
  await mkdir(cacheDir, { recursive: true });

  for (const target of opts.targets) {
    const name = PLATFORMS[target];
    const asset = assets.get(name);
    if (!asset) throw new Error(`Aset ${name} tidak ada di release ${tag}`);

    const archive = join(cacheDir, name);
    const dest = join(opts.out, target);
    const expectedDigest = asset.digest ?? null;
    const isTarball = name.endsWith(".tar.gz");

    console.log(`\n[${target}] ${name} (${formatBytes(asset.size)})`);

    let cachedDigest = null;
    let validArchive = !opts.force && (await fileExists(archive));
    if (validArchive && expectedDigest) {
      process.stdout.write("  verifikasi arsip cache...\n");
      cachedDigest = await sha256File(archive);
      validArchive = cachedDigest === expectedDigest;
      if (!validArchive) console.log("  arsip tidak cocok, unduh ulang.");
    }

    if (!validArchive) {
      console.log(`  unduh ${asset.browser_download_url}`);
      await download(asset.browser_download_url, archive, name);
      cachedDigest = null;
    } else {
      console.log("  arsip cache valid, skip download.");
    }

    const actual = cachedDigest ?? (await sha256File(archive));
    const digest = expectedDigest ?? actual;
    if (expectedDigest) {
      if (actual !== expectedDigest) {
        throw new Error(`SHA-256 ${name} tidak cocok.\n  expected: ${expectedDigest}\n  actual:   ${actual}`);
      }
      console.log("  SHA-256 OK.");
    } else {
      console.log("  (release tidak menyediakan digest, verifikasi dilewati)");
    }

    if (!opts.force && (await isExtracted(dest, digest))) {
      console.log(`  sudah diekstrak: ${dest}`);
    } else {
      console.log(`  ekstrak ke ${dest}`);
      await extract(archive, dest, isTarball);
      await writeMarker(dest, {
        asset: name,
        digest,
        release: tag,
        extracted_at: new Date().toISOString(),
      });
    }

    if (target === "linux") {
      console.log("  arsip Linux baseline: aman untuk CPU tanpa AVX2/BMI2");
    }

    console.log(`  siap: ${dest}`);
    console.log(`  build: ${BUILD_HINT[target](dest)}`);
  }

  console.log("\nSelesai. Gunakan path di atas sebagai -Dcorelibs=<path>.");
}

main().catch((err) => {
  console.error(`\nerror: ${err.message}`);
  process.exit(1);
});
