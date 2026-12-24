// Zero-dependency RFC 1951 ZIP archive builder using Node's built-in zlib.
// Used to package White Paper Markdown + all image/SVG assets + standalone HTML into one portable .zip bundle.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import zlib from "node:zlib";

export interface ZipEntryInput {
  name: string;
  data: Buffer | string;
}

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[i] = c >>> 0;
  }
  return table;
})();

function crc32(buf: Buffer): number {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function dosDateTime(date: Date): { time: number; date: number } {
  const year = Math.max(1980, date.getUTCFullYear());
  const dosTime = ((date.getUTCHours() & 0x1f) << 11)
    | ((date.getUTCMinutes() & 0x3f) << 5)
    | ((Math.floor(date.getUTCSeconds() / 2)) & 0x1f);
  const dosDate = (((year - 1980) & 0x7f) << 9)
    | (((date.getUTCMonth() + 1) & 0x0f) << 5)
    | (date.getUTCDate() & 0x1f);
  return { time: dosTime, date: dosDate };
}

export function sanitizeZipEntryName(rawName: string): string {
  const normalized = String(rawName || "")
    .replace(/[\x00-\x1f\x7f]/g, "")
    .replace(/\\/g, "/");
  const safeSegments: string[] = [];
  for (const rawSeg of normalized.split("/")) {
    let seg = rawSeg.trim();
    if (!seg || seg === "." || seg === "..") continue;
    // Strip Windows drive prefixes even after leading slashes, traversal segments, or spaces (e.g. "/C:/evil", "../C:\\evil").
    if (safeSegments.length === 0) {
      seg = seg.replace(/^[A-Za-z]:+/, "").trim();
      if (!seg || seg === "." || seg === "..") continue;
    }
    safeSegments.push(seg);
  }
  return safeSegments.length > 0 ? safeSegments.join("/") : "file";
}

export function buildZipArchive(entries: ZipEntryInput[], now = new Date()): Buffer {
  const localParts: Buffer[] = [];
  const centralParts: Buffer[] = [];
  let offset = 0;
  const dt = dosDateTime(now);

  for (const entry of entries) {
    const cleanName = sanitizeZipEntryName(entry.name);
    const nameBuf = Buffer.from(cleanName, "utf8");
    const rawBuf = Buffer.isBuffer(entry.data) ? entry.data : Buffer.from(entry.data, "utf8");
    const crc = crc32(rawBuf);

    // Already-compressed formats (png/jpg/webp) store cleanly without wasting CPU; deflate text/svg/md/html.
    const isPreCompressed = /\.(png|jpe?g|webp|gif|pdf)$/i.test(cleanName);
    const deflated = isPreCompressed ? rawBuf : zlib.deflateRawSync(rawBuf, { level: 6 });
    const useDeflate = !isPreCompressed && deflated.length < rawBuf.length;
    const method = useDeflate ? 8 : 0;
    const payload = useDeflate ? deflated : rawBuf;

    // Local file header (30 bytes + name)
    const localHeader = Buffer.alloc(30);
    localHeader.writeUInt32LE(0x04034b50, 0);
    localHeader.writeUInt16LE(20, 4); // version needed
    localHeader.writeUInt16LE(0x0800, 6); // UTF-8 filename flag
    localHeader.writeUInt16LE(method, 8);
    localHeader.writeUInt16LE(dt.time, 10);
    localHeader.writeUInt16LE(dt.date, 12);
    localHeader.writeUInt32LE(crc, 14);
    localHeader.writeUInt32LE(payload.length, 18);
    localHeader.writeUInt32LE(rawBuf.length, 22);
    localHeader.writeUInt16LE(nameBuf.length, 26);
    localHeader.writeUInt16LE(0, 28);

    localParts.push(localHeader, nameBuf, payload);

    // Central directory header (46 bytes + name)
    const centralHeader = Buffer.alloc(46);
    centralHeader.writeUInt32LE(0x02014b50, 0);
    centralHeader.writeUInt16LE(20, 4); // version made by
    centralHeader.writeUInt16LE(20, 6); // version needed
    centralHeader.writeUInt16LE(0x0800, 8); // UTF-8 flag
    centralHeader.writeUInt16LE(method, 10);
    centralHeader.writeUInt16LE(dt.time, 12);
    centralHeader.writeUInt16LE(dt.date, 14);
    centralHeader.writeUInt32LE(crc, 16);
    centralHeader.writeUInt32LE(payload.length, 20);
    centralHeader.writeUInt32LE(rawBuf.length, 24);
    centralHeader.writeUInt16LE(nameBuf.length, 28);
    centralHeader.writeUInt16LE(0, 30);
    centralHeader.writeUInt16LE(0, 32);
    centralHeader.writeUInt16LE(0, 34);
    centralHeader.writeUInt16LE(0, 36);
    centralHeader.writeUInt32LE(0, 38);
    centralHeader.writeUInt32LE(offset, 42);

    centralParts.push(centralHeader, nameBuf);
    offset += localHeader.length + nameBuf.length + payload.length;
  }

  const centralDirSize = centralParts.reduce((s, b) => s + b.length, 0);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(centralDirSize, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);

  return Buffer.concat([...localParts, ...centralParts, eocd]);
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const zip = buildZipArchive([
    { name: "report.md", data: "# Hello White Paper\n\n![Figure 1](assets/fig-1.svg)\n" },
    { name: "assets/fig-1.svg", data: "<svg></svg>" },
    { name: "assets/cover.png", data: Buffer.from([0x89, 0x50, 0x4e, 0x47]) },
  ]);
  assert.equal(zip.readUInt32LE(0), 0x04034b50);
  assert.equal(zip.readUInt32LE(zip.length - 22), 0x06054b50);
  assert.equal(zip.readUInt16LE(zip.length - 12), 3);

  // REL-4: Zip-slip traversal & drive-prefix sanitization checks
  assert.equal(sanitizeZipEntryName("../../etc/passwd"), "etc/passwd");
  assert.equal(sanitizeZipEntryName("/abs/path/./report.md"), "abs/path/report.md");
  assert.equal(sanitizeZipEntryName("C:\\evil\\..\\assets\\fig-1.png"), "evil/assets/fig-1.png");
  assert.equal(sanitizeZipEntryName("/C:/evil/fig.png"), "evil/fig.png");
  assert.equal(sanitizeZipEntryName("../C:\\evil\\fig.png"), "evil/fig.png");
  assert.equal(sanitizeZipEntryName(" C:\\evil\\fig.png"), "evil/fig.png");
  assert.equal(sanitizeZipEntryName("assets\r\n/fig-1.png"), "assets/fig-1.png");
  assert.equal(sanitizeZipEntryName("../../../"), "file");
  assert.equal(sanitizeZipEntryName("assets/fig-1.svg"), "assets/fig-1.svg");
  const traversalZip = buildZipArchive([{ name: "../../secret.txt", data: "safe" }]);
  assert.ok(!traversalZip.toString("latin1").includes(".."), "ZIP headers must never contain '..' traversal segments");
  assert.ok(traversalZip.toString("latin1").includes("secret.txt"));
  console.log("zip-builder self-check ✓");
}
