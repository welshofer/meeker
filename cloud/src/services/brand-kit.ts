// Strictly sanitized Custom Brand Kit engine for Meeker Slides Studio v2, White Papers & SVG Charts.
// Enforces hex color regex, font-pair allowlist, and strict logo MIME/size bounds (zero CSS/SVG/XSS injection).
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { BrandKit, SlideDeckMode } from "../types";

const HEX_COLOR_RE = /^#[0-9A-Fa-f]{6}$/;
const LOGO_DATA_URL_RE = /^data:(image\/(?:png|jpeg));base64,([A-Za-z0-9+/=]+)$/;
export const MAX_BRAND_LOGO_BYTES = 180_000;

export interface BrandFontPair {
  id: string;
  label: string;
  displayFont: string;
  bodyFont: string;
  cssDisplay: string;
  cssBody: string;
}

export const BRAND_FONT_PRESETS: Readonly<Record<string, BrandFontPair>> = Object.freeze({
  editorial: {
    id: "editorial",
    label: "Editorial Serif",
    displayFont: "Playfair Display",
    bodyFont: "DM Sans",
    cssDisplay: "Georgia, 'Playfair Display', 'Times New Roman', serif",
    cssBody: "-apple-system, BlinkMacSystemFont, 'DM Sans', 'Helvetica Neue', sans-serif",
  },
  modern: {
    id: "modern",
    label: "Modern Sans",
    displayFont: "Inter",
    bodyFont: "Inter",
    cssDisplay: "-apple-system, BlinkMacSystemFont, 'Inter', 'Helvetica Neue', sans-serif",
    cssBody: "-apple-system, BlinkMacSystemFont, 'Inter', 'Helvetica Neue', sans-serif",
  },
  swiss: {
    id: "swiss",
    label: "Swiss Geometric",
    displayFont: "Plus Jakarta Sans",
    bodyFont: "Inter",
    cssDisplay: "'Plus Jakarta Sans', 'Helvetica Neue', Arial, sans-serif",
    cssBody: "-apple-system, BlinkMacSystemFont, 'Inter', 'Helvetica Neue', sans-serif",
  },
  technical: {
    id: "technical",
    label: "Systems Grotesk",
    displayFont: "Space Grotesk",
    bodyFont: "Inter",
    cssDisplay: "'Space Grotesk', -apple-system, BlinkMacSystemFont, sans-serif",
    cssBody: "-apple-system, BlinkMacSystemFont, 'Inter', sans-serif",
  },
  academic: {
    id: "academic",
    label: "Classic Serif",
    displayFont: "Merriweather",
    bodyFont: "Source Sans 3",
    cssDisplay: "'Merriweather', Georgia, 'Times New Roman', serif",
    cssBody: "'Source Sans 3', -apple-system, BlinkMacSystemFont, sans-serif",
  },
});

const VALID_DECK_MODES = new Set<SlideDeckMode>(["executive", "strategy", "keynote", "technical"]);

export function isValidHexColor(raw?: string | null): boolean {
  return Boolean(raw && HEX_COLOR_RE.test(raw.trim()));
}

export function decodeBrandLogoDataUrl(raw?: string | null): { mimeType: "image/png" | "image/jpeg"; data: Buffer } | null {
  if (!raw || typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (trimmed.length > 260_000) return null;
  const match = trimmed.match(LOGO_DATA_URL_RE);
  if (!match) return null;
  const mimeType = match[1] as "image/png" | "image/jpeg";
  const data = Buffer.from(match[2], "base64");
  if (data.length < 32 || data.length > MAX_BRAND_LOGO_BYTES) return null;
  // Validate magic bytes so disguised payloads cannot pass as images
  const isPng = data[0] === 0x89 && data[1] === 0x50 && data[2] === 0x4e && data[3] === 0x47;
  const isJpeg = data[0] === 0xff && data[1] === 0xd8;
  if (mimeType === "image/png" && !isPng) return null;
  if (mimeType === "image/jpeg" && !isJpeg) return null;
  return { mimeType, data };
}

export function sanitizeBrandKit(raw: unknown): BrandKit | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const obj = raw as Record<string, unknown>;
  const enabled = Boolean(obj.enabled);
  const rawName = typeof obj.brandName === "string"
    ? obj.brandName.replace(/[\u0000-\u001F<>`]/g, "").replace(/\s+/g, " ").trim().slice(0, 72)
    : "";
  const primaryHex = typeof obj.primaryHex === "string" && isValidHexColor(obj.primaryHex)
    ? obj.primaryHex.trim().toUpperCase()
    : "#B45309";
  const secondaryHex = typeof obj.secondaryHex === "string" && isValidHexColor(obj.secondaryHex)
    ? obj.secondaryHex.trim().toUpperCase()
    : "#0F766E";
  const canvasHex = typeof obj.canvasHex === "string" && isValidHexColor(obj.canvasHex)
    ? obj.canvasHex.trim().toUpperCase()
    : undefined;
  const decodedLogo = typeof obj.logoDataUrl === "string" ? decodeBrandLogoDataUrl(obj.logoDataUrl) : null;
  const logoDataUrl = decodedLogo ? `data:${decodedLogo.mimeType};base64,${decodedLogo.data.toString("base64")}` : undefined;
  const defaultDeckMode = typeof obj.defaultDeckMode === "string" && VALID_DECK_MODES.has(obj.defaultDeckMode as SlideDeckMode)
    ? (obj.defaultDeckMode as SlideDeckMode)
    : undefined;
  const fontPreset = typeof obj.fontPreset === "string" && Object.prototype.hasOwnProperty.call(BRAND_FONT_PRESETS, obj.fontPreset)
    ? obj.fontPreset
    : undefined;

  return {
    enabled,
    brandName: rawName || "Meeker Research",
    primaryHex,
    secondaryHex,
    ...(canvasHex ? { canvasHex } : {}),
    ...(logoDataUrl ? { logoDataUrl } : {}),
    ...(defaultDeckMode ? { defaultDeckMode } : {}),
    ...(fontPreset ? { fontPreset } : {}),
  };
}

/**
 * Computes a soft pastel tint (mix 88% white + 12% hex) for highlight badges and callout backgrounds.
 */
export function mixWithWhiteHex(hex: string, tintRatio = 0.12): string {
  if (!isValidHexColor(hex)) return "#F1F5F9";
  const n = parseInt(hex.slice(1), 16);
  const r = (n >> 16) & 255;
  const g = (n >> 8) & 255;
  const b = n & 255;
  const mix = (c: number) => Math.max(0, Math.min(255, Math.round(255 * (1 - tintRatio) + c * tintRatio)));
  const toHex = (c: number) => c.toString(16).padStart(2, "0").toUpperCase();
  return `#${toHex(mix(r))}${toHex(mix(g))}${toHex(mix(b))}`;
}

export function darkenHex(hex: string, factor = 0.28): string {
  if (!isValidHexColor(hex)) return "#111827";
  const n = parseInt(hex.slice(1), 16);
  const r = Math.round(((n >> 16) & 255) * factor);
  const g = Math.round(((n >> 8) & 255) * factor);
  const b = Math.round((n & 255) * factor);
  const toHex = (c: number) => Math.max(0, Math.min(255, c)).toString(16).padStart(2, "0").toUpperCase();
  return `#${toHex(r)}${toHex(g)}${toHex(b)}`;
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const clean = sanitizeBrandKit({
    enabled: true,
    brandName: "Acme <script> Labs",
    primaryHex: "#1d4ed8",
    secondaryHex: "javascript:alert(1)",
    canvasHex: "#f8fafc",
    defaultDeckMode: "executive",
    fontPreset: "swiss",
    logoDataUrl: "data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=", // rejected SVG XSS vector!
  });
  assert.ok(clean);
  assert.equal(clean.brandName, "Acme script Labs");
  assert.equal(clean.primaryHex, "#1D4ED8");
  assert.equal(clean.secondaryHex, "#0F766E"); // fell back cleanly
  assert.equal(clean.logoDataUrl, undefined); // SVG data URL strictly rejected!
  assert.equal(clean.defaultDeckMode, "executive");
  assert.equal(clean.fontPreset, "swiss");

  // Valid PNG magic-header logo passes cleanly
  const pngHeader = Buffer.alloc(64);
  pngHeader[0] = 0x89; pngHeader[1] = 0x50; pngHeader[2] = 0x4e; pngHeader[3] = 0x47;
  const withLogo = sanitizeBrandKit({
    enabled: true,
    brandName: "Northstar Strategy",
    primaryHex: "#0F2942",
    secondaryHex: "#0284C7",
    logoDataUrl: `data:image/png;base64,${pngHeader.toString("base64")}`,
  });
  assert.ok(withLogo?.logoDataUrl?.startsWith("data:image/png;base64,"));
  assert.ok(mixWithWhiteHex("#0F2942").startsWith("#"));
  assert.ok(darkenHex("#0F2942").startsWith("#"));
  console.log("brand-kit self-check ✓");
}
