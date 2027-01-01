// Deterministic Organic Chemistry Vector Renderer (zero external dependencies)
// 1. Deterministic SMILES-to-2D molecular graph parser & layout generator
// 2. Cyclohexane chair conformation geometry generator
// 3. Publication-grade skeletal bond-line SVG renderer (wedges, dashes, aromatic rings, curved arrows, reactions)
// 4. Pure core-TikZ XeLaTeX renderer (zero extra TeX packages / zero \usetikzlibrary required)
// Self-check: npx tsx src/services/organic-chem.ts
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";

// ---- 1. Public Schema ------------------------------------------------------

export interface OrganicAtomNode {
  id: string;
  element: string; // "C", "O", "N", "H", "Cl", "Br", "I", "F", "S", "P", "R", etc.
  x: number;       // normalized coordinate units (bond length ~1.0)
  y: number;
  charge?: string; // e.g. "+", "-", "2+", "δ+", "δ-"
  lonePairs?: number;
  explicitCarbon?: boolean;
  label?: string;  // e.g. "OH", "NH2", "COOH", "CH3", "Nu:"
}

export interface OrganicBondEdge {
  from: string;
  to: string;
  order?: 1 | 2 | 3 | "aromatic";
  stereo?: "none" | "wedge" | "dash";
}

export interface OrganicCurvedArrow {
  fromAtomId?: string;
  toAtomId?: string;
  fromPoint?: [number, number];
  toPoint?: [number, number];
  bend?: number; // curvature offset, default 0.45
  label?: string;
}

export interface OrganicChairSpec {
  caption?: string;
  /** Substituents keyed by chair carbon 1..6 (`axial` and/or `equatorial`). */
  substituents?: Array<{
    carbon: 1 | 2 | 3 | 4 | 5 | 6;
    axial?: string;
    equatorial?: string;
    highlight?: boolean;
  }>;
}

export interface OrganicStructureSpec {
  kind?: "skeletal" | "chair" | "reaction";
  smiles?: string; // optional SMILES string parsed deterministically when atoms/bonds omitted
  title?: string;
  caption?: string;
  atoms?: OrganicAtomNode[];
  bonds?: OrganicBondEdge[];
  aromaticRings?: Array<{ atomIds: string[] }>;
  curvedArrows?: OrganicCurvedArrow[];
  chair?: OrganicChairSpec;
  /** Optional multi-step reaction / mechanism panels (reactants -> reagents/conditions -> products). */
  reaction?: {
    reactants: Array<{
      smiles?: string;
      label?: string;
      atoms?: OrganicAtomNode[];
      bonds?: OrganicBondEdge[];
    }>;
    reagentAbove?: string;
    reagentBelow?: string;
    equilibrium?: boolean;
    products: Array<{
      smiles?: string;
      label?: string;
      atoms?: OrganicAtomNode[];
      bonds?: OrganicBondEdge[];
    }>;
    curvedArrows?: OrganicCurvedArrow[];
  };
}

export interface ParsedOrganicGraph {
  atoms: OrganicAtomNode[];
  bonds: OrganicBondEdge[];
  aromaticRings: Array<{ atomIds: string[] }>;
}

export interface ChairGeometryResult {
  atoms: OrganicAtomNode[];
  bonds: OrganicBondEdge[];
  highlightedAtomIds: Set<string>;
  highlightedBondKeys: Set<string>;
  ringAtomIds: string[];
  frontBondKeys: Set<string>;
}

// ---- 2. Internal Graph Types & Helpers -------------------------------------

interface RawSmilesAtom {
  idx: number;
  id: string;
  element: string;
  aromatic: boolean;
  bracketed: boolean;
  explicitH: number | null;
  charge?: string;
  chirality?: "@" | "@@";
  parentIdx: number | null;
  childrenOrder: number[];
}

interface RawSmilesBond {
  u: number;
  v: number;
  order: 1 | 2 | 3 | "aromatic";
  explicitOrder: boolean;
  stereo: "none" | "wedge" | "dash";
}

interface SceneReactionArrow {
  x1: number;
  x2: number;
  y: number;
  reagentAbove?: string;
  reagentBelow?: string;
  equilibrium?: boolean;
}

interface SceneTextSymbol {
  x: number;
  y: number;
  text: string;
  kind: "plus" | "species";
}

interface ComposedOrganicScene {
  atoms: OrganicAtomNode[];
  bonds: OrganicBondEdge[];
  aromaticRings: Array<{ atomIds: string[] }>;
  curvedArrows: OrganicCurvedArrow[];
  reactionArrows: SceneReactionArrow[];
  textSymbols: SceneTextSymbol[];
  highlightedAtomIds: Set<string>;
  highlightedBondKeys: Set<string>;
  frontBondKeys: Set<string>;
  title?: string;
  caption?: string;
  isChair: boolean;
}

const BOND_LEN = 1.0;

const STANDARD_VALENCE: Record<string, number[]> = {
  H: [1],
  B: [3],
  C: [4],
  N: [3],
  O: [2],
  F: [1],
  Si: [4],
  P: [3, 5],
  S: [2, 4, 6],
  Cl: [1],
  Br: [1],
  I: [1],
};

function bondKey(a: string, b: string): string {
  return a < b ? `${a}::${b}` : `${b}::${a}`;
}

function normalizeAngle(a: number): number {
  let r = a % (2 * Math.PI);
  if (r <= -Math.PI) r += 2 * Math.PI;
  if (r > Math.PI) r -= 2 * Math.PI;
  return r;
}

function escapeXml(raw: string): string {
  return String(raw ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function hashId(s: string): string {
  let h = 2166136261;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return Math.abs(h).toString(36);
}

const SUBSCRIPT_MAP: Record<string, string> = {
  "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
  "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
};

const SUPERSCRIPT_MAP: Record<string, string> = {
  "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
  "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
  "+": "⁺", "-": "⁻",
};

function formatChemUnicodeSvg(raw: string): string {
  // Format chemical formulas like NH2, CH3, COOH, H2O with Unicode subscripts (avoid touching delta/charge words)
  return String(raw || "").replace(/([A-Za-z)\]])([0-9]+)/g, (_m, pre: string, digits: string) => {
    const sub = digits.split("").map(d => SUBSCRIPT_MAP[d] || d).join("");
    return `${pre}${sub}`;
  });
}

function formatChargeSvg(charge?: string): string {
  if (!charge) return "";
  const s = charge.trim();
  if (s === "δ+" || s === "d+") return "δ⁺";
  if (s === "δ-" || s === "d-") return "δ⁻";
  return s
    .replace(/−/g, "-")
    .split("")
    .map(ch => SUPERSCRIPT_MAP[ch] || ch)
    .join("");
}

function escapeTexPlain(raw: string): string {
  return String(raw ?? "")
    .replace(/[\u0000-\u001F\u007F]/g, " ")
    .replace(/\\/g, "\\textbackslash{}")
    .replace(/([#$%&_{}])/g, "\\$1")
    .replace(/\^/g, "\\textasciicircum{}")
    .replace(/~/g, "\\textasciitilde{}")
    .replace(/δ\+/g, "$\\delta^{+}$")
    .replace(/δ-/g, "$\\delta^{-}$")
    .replace(/δ⁻/g, "$\\delta^{-}$")
    .replace(/δ⁺/g, "$\\delta^{+}$")
    .replace(/→/g, "$\\rightarrow$")
    .replace(/⇌/g, "$\\rightleftharpoons$")
    .replace(/°/g, "$^{\\circ}$")
    .replace(/−/g, "$-$")
    .replace(/₀/g, "$_{0}$")
    .replace(/₁/g, "$_{1}$")
    .replace(/₂/g, "$_{2}$")
    .replace(/₃/g, "$_{3}$")
    .replace(/₄/g, "$_{4}$")
    .replace(/₅/g, "$_{5}$")
    .replace(/₆/g, "$_{6}$")
    .replace(/₇/g, "$_{7}$")
    .replace(/₈/g, "$_{8}$")
    .replace(/₉/g, "$_{9}$")
    .replace(/⁺/g, "$^{+}$")
    .replace(/⁻/g, "$^{-}$")
    .replace(/²/g, "$^{2}$")
    .replace(/³/g, "$^{3}$");
}

function formatChemLabelTex(raw: string, charge?: string): string {
  const clean = String(raw || "").trim();
  if (!clean && !charge) return "";
  // Escape plain text, then upgrade chemical digit subscripts like NH2 -> NH$_{2}$
  let body = escapeTexPlain(clean).replace(/([A-Za-z)\]])([0-9]+)/g, "$1$_{$2}$");
  if (charge) {
    const ch = charge.trim();
    if (ch === "δ+" || ch === "d+") body += "$^{\\delta+}$";
    else if (ch === "δ-" || ch === "d-") body += "$^{\\delta-}$";
    else {
      const safeCh = ch.replace(/[^0-9+\-]/g, "");
      if (safeCh) body += `$^{${safeCh}}$`;
    }
  }
  return body;
}

// ---- 3. Deterministic SMILES-to-2D Layout Engine ---------------------------

function parseBracketAtom(inner: string): {
  element: string;
  aromatic: boolean;
  explicitH: number;
  charge?: string;
  chirality?: "@" | "@@";
} {
  let pos = 0;
  // Optional isotope digits
  while (pos < inner.length && /[0-9]/.test(inner[pos])) pos++;

  let element = "C";
  let aromatic = false;
  if (pos < inner.length) {
    if (/[a-z]/.test(inner[pos])) {
      aromatic = true;
      element = inner[pos].toUpperCase();
      pos++;
      if (pos < inner.length && inner[pos] === "e" && element === "S") {
        element = "Se";
        pos++;
      } else if (pos < inner.length && inner[pos] === "s" && element === "A") {
        element = "As";
        pos++;
      }
    } else if (/[A-Z]/.test(inner[pos])) {
      element = inner[pos];
      pos++;
      if (pos < inner.length && /[a-z]/.test(inner[pos])) {
        element += inner[pos];
        pos++;
      }
    }
  }

  let chirality: "@" | "@@" | undefined;
  if (inner.slice(pos, pos + 2) === "@@") {
    chirality = "@@";
    pos += 2;
  } else if (inner[pos] === "@") {
    chirality = "@";
    pos += 1;
  }

  let explicitH = 0;
  if (inner[pos] === "H") {
    pos++;
    let numStr = "";
    while (pos < inner.length && /[0-9]/.test(inner[pos])) {
      numStr += inner[pos++];
    }
    explicitH = numStr ? parseInt(numStr, 10) : 1;
  }

  let charge: string | undefined;
  if (inner[pos] === "+" || inner[pos] === "-") {
    const sign = inner[pos];
    pos++;
    let mag = 1;
    if (inner[pos] === sign) {
      while (inner[pos] === sign) {
        mag++;
        pos++;
      }
    } else {
      let digits = "";
      while (pos < inner.length && /[0-9]/.test(inner[pos])) {
        digits += inner[pos++];
      }
      if (digits) mag = parseInt(digits, 10);
    }
    charge = mag > 1 ? `${mag}${sign}` : sign;
  }

  return { element, aromatic, explicitH, charge, chirality };
}

function parseSmilesTopology(smiles: string): {
  atoms: RawSmilesAtom[];
  bonds: RawSmilesBond[];
} {
  const s = String(smiles || "").trim();
  const atoms: RawSmilesAtom[] = [];
  const bonds: RawSmilesBond[] = [];
  const branchStack: Array<number | null> = [];
  const openRings = new Map<
    string,
    { atomIdx: number; order: 1 | 2 | 3 | "aromatic" | null; explicitOrder: boolean }
  >();

  let prevAtomIdx: number | null = null;
  let pendingOrder: 1 | 2 | 3 | "aromatic" | null = null;
  let pendingExplicit = false;

  const addAtom = (
    element: string,
    aromatic: boolean,
    bracketed: boolean,
    explicitH: number | null,
    charge?: string,
    chirality?: "@" | "@@",
  ): number => {
    const idx = atoms.length;
    const node: RawSmilesAtom = {
      idx,
      id: `a${idx}`,
      element,
      aromatic,
      bracketed,
      explicitH,
      charge,
      chirality,
      parentIdx: prevAtomIdx,
      childrenOrder: [],
    };
    atoms.push(node);

    if (prevAtomIdx !== null) {
      const parent = atoms[prevAtomIdx];
      parent.childrenOrder.push(idx);
      const order: 1 | 2 | 3 | "aromatic" =
        pendingOrder ?? (parent.aromatic && aromatic ? "aromatic" : 1);
      bonds.push({
        u: prevAtomIdx,
        v: idx,
        order,
        explicitOrder: pendingExplicit,
        stereo: "none",
      });
    }
    pendingOrder = null;
    pendingExplicit = false;
    prevAtomIdx = idx;
    return idx;
  };

  let i = 0;
  while (i < s.length) {
    const ch = s[i];
    if (/\s/.test(ch)) {
      i++;
      continue;
    }
    if (ch === "(") {
      branchStack.push(prevAtomIdx);
      i++;
      continue;
    }
    if (ch === ")") {
      prevAtomIdx = branchStack.length > 0 ? branchStack.pop()! : null;
      pendingOrder = null;
      pendingExplicit = false;
      i++;
      continue;
    }
    if (ch === ".") {
      prevAtomIdx = null;
      pendingOrder = null;
      pendingExplicit = false;
      i++;
      continue;
    }
    if (ch === "-") {
      pendingOrder = 1;
      pendingExplicit = true;
      i++;
      continue;
    }
    if (ch === "=") {
      pendingOrder = 2;
      pendingExplicit = true;
      i++;
      continue;
    }
    if (ch === "#") {
      pendingOrder = 3;
      pendingExplicit = true;
      i++;
      continue;
    }
    if (ch === ":") {
      pendingOrder = "aromatic";
      pendingExplicit = true;
      i++;
      continue;
    }
    if (ch === "/" || ch === "\\") {
      pendingOrder = 1;
      pendingExplicit = false;
      i++;
      continue;
    }
    if (ch === "[") {
      const end = s.indexOf("]", i + 1);
      if (end === -1) break;
      const parsed = parseBracketAtom(s.slice(i + 1, end));
      addAtom(
        parsed.element,
        parsed.aromatic,
        true,
        parsed.explicitH,
        parsed.charge,
        parsed.chirality,
      );
      i = end + 1;
      continue;
    }
    // Ring closure digits: single digit or %NN
    if (/[0-9]/.test(ch) || (ch === "%" && /[0-9]{2}/.test(s.slice(i + 1, i + 3)))) {
      let tag = ch;
      if (ch === "%") {
        tag = s.slice(i + 1, i + 3);
        i += 3;
      } else {
        i += 1;
      }
      if (prevAtomIdx !== null) {
        const existing = openRings.get(tag);
        if (existing) {
          openRings.delete(tag);
          const a1 = atoms[existing.atomIdx];
          const a2 = atoms[prevAtomIdx];
          if (existing.atomIdx !== prevAtomIdx) {
            const explicitOrder = existing.explicitOrder || pendingExplicit;
            const order: 1 | 2 | 3 | "aromatic" =
              pendingOrder ??
              existing.order ??
              (a1.aromatic && a2.aromatic ? "aromatic" : 1);
            bonds.push({
              u: existing.atomIdx,
              v: prevAtomIdx,
              order,
              explicitOrder,
              stereo: "none",
            });
          }
        } else {
          openRings.set(tag, {
            atomIdx: prevAtomIdx,
            order: pendingOrder,
            explicitOrder: pendingExplicit,
          });
        }
      }
      pendingOrder = null;
      pendingExplicit = false;
      continue;
    }
    // Two-letter organic subset atoms
    const two = s.slice(i, i + 2);
    if (two === "Cl" || two === "Br") {
      addAtom(two, false, false, null);
      i += 2;
      continue;
    }
    // One-letter organic subset aliphatic atoms
    if ("BCNOPSFI".includes(ch)) {
      addAtom(ch, false, false, null);
      i += 1;
      continue;
    }
    // Aromatic lowercase atoms
    if ("bcnops".includes(ch)) {
      addAtom(ch.toUpperCase(), true, false, null);
      i += 1;
      continue;
    }
    // Unknown token: skip safely
    i++;
  }

  return { atoms, bonds };
}

/**
 * Finds the Smallest Set of Smallest Rings (minimal cycle basis) using BFS shortest paths
 * + GF(2) linear independence over bond indices so fused systems (naphthalene, indole, decalin)
 * always decompose cleanly into their exact elementary rings.
 */
function findElementaryRings(atomCount: number, bonds: RawSmilesBond[]): number[][] {
  if (atomCount < 3 || bonds.length < 3) return [];

  const adj: Array<Array<{ to: number; bondIdx: number }>> = Array.from({ length: atomCount }, () => []);
  bonds.forEach((b, bIdx) => {
    adj[b.u].push({ to: b.v, bondIdx: bIdx });
    adj[b.v].push({ to: b.u, bondIdx: bIdx });
  });

  // Compute connected components count for cyclomatic number
  const seenComp = new Uint8Array(atomCount);
  let components = 0;
  for (let start = 0; start < atomCount; start++) {
    if (seenComp[start]) continue;
    components++;
    const q = [start];
    seenComp[start] = 1;
    while (q.length > 0) {
      const cur = q.shift()!;
      for (const nb of adj[cur]) {
        if (!seenComp[nb.to]) {
          seenComp[nb.to] = 1;
          q.push(nb.to);
        }
      }
    }
  }
  const cyclomatic = bonds.length - atomCount + components;
  if (cyclomatic <= 0) return [];

  // Candidate shortest cycle for each edge (u, v)
  const candidates: Array<{ verts: number[]; edgeMask: bigint }> = [];
  const seenCanon = new Set<string>();

  for (let skipIdx = 0; skipIdx < bonds.length; skipIdx++) {
    const { u, v } = bonds[skipIdx];
    const parent = new Int32Array(atomCount).fill(-1);
    const parentBond = new Int32Array(atomCount).fill(-1);
    const dist = new Int32Array(atomCount).fill(-1);
    const queue = [u];
    dist[u] = 0;

    let found = false;
    while (queue.length > 0) {
      const cur = queue.shift()!;
      if (dist[cur] >= 9) continue; // cap elementary rings at size <= 10
      for (const nb of adj[cur]) {
        if (nb.bondIdx === skipIdx) continue;
        if (dist[nb.to] !== -1) continue;
        dist[nb.to] = dist[cur] + 1;
        parent[nb.to] = cur;
        parentBond[nb.to] = nb.bondIdx;
        if (nb.to === v) {
          found = true;
          break;
        }
        queue.push(nb.to);
      }
      if (found) break;
    }

    if (!found) continue;
    const verts: number[] = [];
    let edgeMask = 1n << BigInt(skipIdx);
    let walk = v;
    while (walk !== -1) {
      verts.push(walk);
      const pb = parentBond[walk];
      if (pb !== -1) edgeMask |= 1n << BigInt(pb);
      walk = parent[walk];
    }
    const canon = [...verts].sort((a, b) => a - b).join(",");
    if (!seenCanon.has(canon)) {
      seenCanon.add(canon);
      candidates.push({ verts, edgeMask });
    }
  }

  candidates.sort((a, b) => a.verts.length - b.verts.length);

  // GF(2) basis reduction on edge bitmasks
  const basis: bigint[] = [];
  const selectedRings: number[][] = [];
  for (const cand of candidates) {
    let vec = cand.edgeMask;
    for (const b of basis) {
      const msb = b.toString(2).length;
      if ((vec >> BigInt(msb - 1)) & 1n) {
        vec ^= b;
      }
    }
    if (vec !== 0n) {
      basis.push(vec);
      // Keep basis sorted by highest bit descending for clean elimination
      basis.sort((a, b) => (a > b ? -1 : a < b ? 1 : 0));
      selectedRings.push(cand.verts);
      if (selectedRings.length >= cyclomatic) break;
    }
  }

  return selectedRings;
}

function layoutConnectedComponent(
  compAtoms: number[],
  adj: Array<Array<{ to: number; bond: RawSmilesBond }>>,
  rings: number[][],
  aromaticRingIndices: Set<number>,
): Map<number, { x: number; y: number }> {
  const coords = new Map<number, { x: number; y: number }>();
  const compSet = new Set(compAtoms);
  const compRings = rings
    .map((r, idx) => ({ verts: r, origIdx: idx, isAromatic: aromaticRingIndices.has(idx) }))
    .filter(r => r.verts.length > 0 && compSet.has(r.verts[0]));

  if (compAtoms.length === 1) {
    coords.set(compAtoms[0], { x: 0, y: 0 });
    return coords;
  }

  // Group rings into fused/spiro ring systems (sharing >= 1 atom)
  const ringSystems: Array<Array<{ verts: number[]; origIdx: number; isAromatic: boolean }>> = [];
  const ringVisited = new Uint8Array(compRings.length);
  for (let i = 0; i < compRings.length; i++) {
    if (ringVisited[i]) continue;
    const sys: typeof compRings = [];
    const q = [i];
    ringVisited[i] = 1;
    while (q.length > 0) {
      const ri = q.shift()!;
      sys.push(compRings[ri]);
      const setA = new Set(compRings[ri].verts);
      for (let j = 0; j < compRings.length; j++) {
        if (ringVisited[j]) continue;
        if (compRings[j].verts.some(v => setA.has(v))) {
          ringVisited[j] = 1;
          q.push(j);
        }
      }
    }
    ringSystems.push(sys);
  }

  // Map atomIdx -> ring system index
  const atomToRingSys = new Map<number, number>();
  ringSystems.forEach((sys, sIdx) => {
    for (const r of sys) {
      for (const v of r.verts) atomToRingSys.set(v, sIdx);
    }
  });

  const placedRingSys = new Set<number>();

  const placeRingSystem = (
    sysIdx: number,
    anchorAtom?: number,
    anchorDir?: number,
  ): void => {
    if (placedRingSys.has(sysIdx)) return;
    placedRingSys.add(sysIdx);
    const sys = ringSystems[sysIdx];
    const placedRingsInSys = new Set<number>();

    // Choose seed ring: if anchorAtom given, pick a ring containing anchorAtom; else prefer 6-membered aromatic
    let seedIdx = 0;
    if (anchorAtom !== undefined) {
      const found = sys.findIndex(r => r.verts.includes(anchorAtom));
      if (found >= 0) seedIdx = found;
    } else {
      const scored = sys.map((r, idx) => ({
        idx,
        score: (r.isAromatic ? 20 : 0) + (r.verts.length === 6 ? 10 : r.verts.length),
      }));
      scored.sort((a, b) => b.score - a.score);
      seedIdx = scored[0].idx;
    }

    const seed = sys[seedIdx];
    const n = seed.verts.length;
    const radius = BOND_LEN / (2 * Math.sin(Math.PI / n));

    if (anchorAtom !== undefined && coords.has(anchorAtom)) {
      // Place ring center outward along anchorDir from already-placed anchorAtom
      const ap = coords.get(anchorAtom)!;
      const dir = anchorDir ?? 0;
      const cx = ap.x + Math.cos(dir) * radius;
      const cy = ap.y + Math.sin(dir) * radius;
      const aPos = seed.verts.indexOf(anchorAtom);
      const startAngle = dir + Math.PI; // angle from center back to anchorAtom
      for (let k = 0; k < n; k++) {
        const v = seed.verts[(aPos + k) % n];
        if (!coords.has(v)) {
          const ang = startAngle - (k * 2 * Math.PI) / n;
          coords.set(v, {
            x: cx + Math.cos(ang) * radius,
            y: cy + Math.sin(ang) * radius,
          });
        }
      }
    } else {
      // Standalone seed ring centered at origin; for 6-gon use vertical left/right sides (90°, 30°, -30°, ...)
      const startAngle =
        n === 6 ? Math.PI / 2 : n === 4 ? Math.PI / 4 : Math.PI / 2;
      for (let k = 0; k < n; k++) {
        const ang = startAngle - (k * 2 * Math.PI) / n;
        coords.set(seed.verts[k], {
          x: Math.cos(ang) * radius,
          y: Math.sin(ang) * radius,
        });
      }
    }
    placedRingsInSys.add(seedIdx);

    // Place remaining rings in this ring system via BFS across shared atoms
    let progressed = true;
    while (placedRingsInSys.size < sys.length && progressed) {
      progressed = false;
      for (let ri = 0; ri < sys.length; ri++) {
        if (placedRingsInSys.has(ri)) continue;
        const ring = sys[ri].verts;
        const placedVerts = ring.filter(v => coords.has(v));
        if (placedVerts.length === 0) continue;

        const k = ring.length;
        if (placedVerts.length === 2) {
          // Fused ring sharing one bond (most common: naphthalene, indole, decalin)
          const idxA = ring.indexOf(placedVerts[0]);
          const idxB = ring.indexOf(placedVerts[1]);
          // Ensure A and B are adjacent along the ring
          let aPos = idxA;
          let bPos = idxB;
          let step = 1;
          if ((idxA + 1) % k === idxB) {
            aPos = idxA;
            bPos = idxB;
            step = 1;
          } else if ((idxB + 1) % k === idxA) {
            aPos = idxB;
            bPos = idxA;
            step = 1;
          }
          const pA = coords.get(ring[aPos])!;
          const pB = coords.get(ring[bPos])!;
          const dx = pB.x - pA.x;
          const dy = pB.y - pA.y;
          const edgeLen = Math.max(0.2, Math.hypot(dx, dy));
          const mx = (pA.x + pB.x) / 2;
          const my = (pA.y + pB.y) / 2;
          const ux = dx / edgeLen;
          const uy = dy / edgeLen;
          const n1 = { x: -uy, y: ux };
          const n2 = { x: uy, y: -ux };

          // Pick normal pointing away from existing placed centroid
          let sumX = 0;
          let sumY = 0;
          let cnt = 0;
          for (const [aid, pt] of coords.entries()) {
            if (aid === ring[aPos] || aid === ring[bPos]) continue;
            sumX += pt.x;
            sumY += pt.y;
            cnt++;
          }
          const refX = cnt > 0 ? sumX / cnt : 0;
          const refY = cnt > 0 ? sumY / cnt : 0;
          const d1 = Math.hypot(mx + n1.x - refX, my + n1.y - refY);
          const d2 = Math.hypot(mx + n2.x - refX, my + n2.y - refY);
          const normal = d1 >= d2 ? n1 : n2;

          const apothem = (edgeLen / 2) / Math.tan(Math.PI / k);
          const cx = mx + normal.x * apothem;
          const cy = my + normal.y * apothem;
          const rCirc = (edgeLen / 2) / Math.sin(Math.PI / k);

          const angA = Math.atan2(pA.y - cy, pA.x - cx);
          const angB = Math.atan2(pB.y - cy, pB.x - cx);
          const deltaAB = normalizeAngle(angB - angA);
          const angStep = deltaAB >= 0 ? (2 * Math.PI) / k : -(2 * Math.PI) / k;

          for (let m = 2; m < k; m++) {
            const v = ring[(aPos + m * step + k) % k];
            if (!coords.has(v)) {
              const ang = angA + m * angStep;
              coords.set(v, {
                x: cx + Math.cos(ang) * rCirc,
                y: cy + Math.sin(ang) * rCirc,
              });
            }
          }
          placedRingsInSys.add(ri);
          progressed = true;
        } else if (placedVerts.length === 1) {
          // Spiro ring sharing a single atom
          const shared = placedVerts[0];
          const pS = coords.get(shared)!;
          // Outward direction away from placed neighbors of shared
          let vx = 0;
          let vy = 0;
          for (const nb of adj[shared]) {
            const p = coords.get(nb.to);
            if (p) {
              vx += pS.x - p.x;
              vy += pS.y - p.y;
            }
          }
          const dir = Math.hypot(vx, vy) > 1e-4 ? Math.atan2(vy, vx) : 0;
          const rCirc = BOND_LEN / (2 * Math.sin(Math.PI / k));
          const cx = pS.x + Math.cos(dir) * rCirc;
          const cy = pS.y + Math.sin(dir) * rCirc;
          const sPos = ring.indexOf(shared);
          const startAng = dir + Math.PI;
          for (let m = 1; m < k; m++) {
            const v = ring[(sPos + m) % k];
            if (!coords.has(v)) {
              const ang = startAng - (m * 2 * Math.PI) / k;
              coords.set(v, {
                x: cx + Math.cos(ang) * rCirc,
                y: cy + Math.sin(ang) * rCirc,
              });
            }
          }
          placedRingsInSys.add(ri);
          progressed = true;
        } else {
          // Bridged ring (>= 3 atoms already placed): place remaining bridge atoms gracefully
          let cx = 0;
          let cy = 0;
          for (const v of placedVerts) {
            const p = coords.get(v)!;
            cx += p.x;
            cy += p.y;
          }
          cx /= placedVerts.length;
          cy /= placedVerts.length;
          const unplaced = ring.filter(v => !coords.has(v));
          unplaced.forEach((v, idx) => {
            const ang = (idx * 2 * Math.PI) / Math.max(1, unplaced.length) + Math.PI / 3;
            coords.set(v, {
              x: cx + Math.cos(ang) * 0.72,
              y: cy + Math.sin(ang) * 0.72,
            });
          });
          placedRingsInSys.add(ri);
          progressed = true;
        }
      }
    }
  };

  // Helper: check if atom is linear sp-hybridized (triple bond or two double bonds)
  const isLinearAtom = (u: number): boolean => {
    let doubleCnt = 0;
    for (const nb of adj[u]) {
      if (nb.bond.order === 3) return true;
      if (nb.bond.order === 2) doubleCnt++;
    }
    return doubleCnt >= 2 && adj[u].length === 2;
  };

  // Subtree size helper (for placing main chain horizontally and short substituents cleanly on branches)
  const subtreeSize = (start: number, forbidden: number): number => {
    const visited = new Set<number>([forbidden, start]);
    const q = [start];
    let count = 0;
    while (q.length > 0 && count < 40) {
      const cur = q.shift()!;
      count++;
      for (const nb of adj[cur]) {
        if (!visited.has(nb.to) && !coords.has(nb.to)) {
          visited.add(nb.to);
          q.push(nb.to);
        }
      }
    }
    return count;
  };

  // Collision-aware placement nudger
  const pickBestNonCollidingPos = (
    ux: number,
    uy: number,
    desiredAngle: number,
    uIdx: number,
  ): { x: number; y: number; angle: number } => {
    const offsets = [0, 0.22, -0.22, 0.45, -0.45, 0.75, -0.75];
    let best = {
      x: ux + Math.cos(desiredAngle) * BOND_LEN,
      y: uy + Math.sin(desiredAngle) * BOND_LEN,
      angle: desiredAngle,
      score: -Infinity,
    };
    for (const off of offsets) {
      const ang = desiredAngle + off;
      const cx = ux + Math.cos(ang) * BOND_LEN;
      const cy = uy + Math.sin(ang) * BOND_LEN;
      let minDist = Infinity;
      for (const [aid, pt] of coords.entries()) {
        if (aid === uIdx) continue;
        const d = Math.hypot(cx - pt.x, cy - pt.y);
        if (d < minDist) minDist = d;
      }
      // Prefer desired angle (off=0) strongly unless there is an actual collision (< 0.52)
      const score = (minDist >= 0.55 ? 2.0 : minDist * 3.0) - Math.abs(off) * 0.9;
      if (score > best.score) {
        best = { x: cx, y: cy, angle: ang, score };
      }
      if (off === 0 && minDist >= 0.55) break;
    }
    return { x: best.x, y: best.y, angle: best.angle };
  };

  // Seed placement: largest ring system OR acyclic chain start
  if (ringSystems.length > 0) {
    let bestSys = 0;
    for (let s = 1; s < ringSystems.length; s++) {
      if (ringSystems[s].length > ringSystems[bestSys].length) bestSys = s;
    }
    placeRingSystem(bestSys);
  } else {
    // Acyclic component: find a terminal atom of the longest path (tree diameter) for balanced horizontal zig-zag
    const bfsFarthest = (start: number): { node: number; parent: Map<number, number> } => {
      const parent = new Map<number, number>();
      const visited = new Set<number>([start]);
      const q = [start];
      let last = start;
      while (q.length > 0) {
        const cur = q.shift()!;
        last = cur;
        for (const nb of adj[cur]) {
          if (!visited.has(nb.to)) {
            visited.add(nb.to);
            parent.set(nb.to, cur);
            q.push(nb.to);
          }
        }
      }
      return { node: last, parent };
    };
    const p1 = bfsFarthest(compAtoms[0]);
    const p2 = bfsFarthest(p1.node);
    // Start at p1.node (or compAtoms[0] if diameter is very short so SMILES reading order is natural)
    const diamPath: number[] = [];
    let walk: number | undefined = p2.node;
    while (walk !== undefined) {
      diamPath.push(walk);
      walk = p2.parent.get(walk);
    }
    diamPath.reverse();
    // Keep left-to-right SMILES reading order when endpoints are symmetric
    if (diamPath[0] > diamPath[diamPath.length - 1]) diamPath.reverse();

    // Lay out main chain cleanly with 120° zig-zag (and 180° straight across sp triple bonds!)
    let curX = 0;
    let curY = 0;
    let curAngle = Math.PI / 6; // +30°
    coords.set(diamPath[0], { x: curX, y: curY });
    for (let k = 1; k < diamPath.length; k++) {
      const prev = diamPath[k - 1];
      const curr = diamPath[k];
      if (k === 1) {
        const b = adj[prev].find(nb => nb.to === curr)?.bond;
        curAngle = b?.order === 3 || isLinearAtom(prev) ? 0 : Math.PI / 6;
      } else {
        const linear = isLinearAtom(prev);
        if (!linear) {
          // Alternate +30° and -30° for clean horizontal zig-zag
          curAngle = curAngle > 0 ? -Math.PI / 6 : Math.PI / 6;
        }
      }
      curX += Math.cos(curAngle) * BOND_LEN;
      curY += Math.sin(curAngle) * BOND_LEN;
      coords.set(curr, { x: curX, y: curY });
    }
  }

  // BFS outward from placed atoms to lay out all branches, substituents, and linked ring systems
  const queue = Array.from(coords.keys());
  const inQueue = new Set<number>(queue);

  while (queue.length > 0) {
    const u = queue.shift()!;
    const pu = coords.get(u)!;
    const placedNbs = adj[u].filter(nb => coords.has(nb.to));
    const unplacedNbs = adj[u].filter(nb => !coords.has(nb.to));
    if (unplacedNbs.length === 0) continue;

    // Sort unplaced neighbors: larger subtrees / main chain continuation get primary angles
    const sortedUnplaced = [...unplacedNbs].sort((a, b) => {
      const sa = subtreeSize(a.to, u);
      const sb = subtreeSize(b.to, u);
      if (sb !== sa) return sb - sa;
      // Prefer double-bond =O on vertical peak/trough, single-bond continuation horizontally
      return (a.bond.order === 2 ? 1 : 0) - (b.bond.order === 2 ? 1 : 0);
    });

    const candidateAngles: number[] = [];

    if (placedNbs.length === 0) {
      const m = sortedUnplaced.length;
      if (m === 1) candidateAngles.push(Math.PI / 6);
      else if (m === 2) candidateAngles.push(Math.PI / 6, (5 * Math.PI) / 6);
      else if (m === 3) candidateAngles.push(Math.PI / 2, -Math.PI / 6, (-5 * Math.PI) / 6);
      else {
        for (let k = 0; k < m; k++) candidateAngles.push((k * 2 * Math.PI) / m);
      }
    } else if (placedNbs.length === 1) {
      const p0 = coords.get(placedNbs[0].to)!;
      const angIn = Math.atan2(p0.y - pu.y, p0.x - pu.x);
      const angFwd = normalizeAngle(angIn + Math.PI);
      const m = sortedUnplaced.length;

      if (m === 1) {
        if (isLinearAtom(u)) {
          candidateAngles.push(angFwd);
        } else {
          // Choose zig-zag continuation keeping horizontal progression
          const aPlus = normalizeAngle(angIn + (2 * Math.PI) / 3);
          const aMinus = normalizeAngle(angIn - (2 * Math.PI) / 3);
          const chosen = Math.sin(angIn) < -0.05
            ? aPlus
            : Math.sin(angIn) > 0.05
              ? aMinus
              : Math.cos(aPlus) >= Math.cos(aMinus)
                ? aPlus
                : aMinus;
          candidateAngles.push(chosen);
        }
      } else if (m === 2) {
        const aPlus = normalizeAngle(angIn + (2 * Math.PI) / 3);
        const aMinus = normalizeAngle(angIn - (2 * Math.PI) / 3);
        // Put the more horizontal angle first (for larger subtree / continuation), vertical angle second (for =O / branch)
        if (Math.abs(Math.cos(aPlus)) >= Math.abs(Math.cos(aMinus))) {
          candidateAngles.push(aPlus, aMinus);
        } else {
          candidateAngles.push(aMinus, aPlus);
        }
      } else {
        // 3+ unplaced substituents (e.g. tert-butyl): spread evenly across 270°
        const step = (2 * Math.PI) / (m + 1);
        for (let k = 1; k <= m; k++) {
          candidateAngles.push(normalizeAngle(angIn + k * step));
        }
      }
    } else if (placedNbs.length === 2) {
      const p1 = coords.get(placedNbs[0].to)!;
      const p2 = coords.get(placedNbs[1].to)!;
      const a1 = Math.atan2(p1.y - pu.y, p1.x - pu.x);
      const a2 = Math.atan2(p2.y - pu.y, p2.x - pu.x);
      const diff = ((a2 - a1) % (2 * Math.PI) + 2 * Math.PI) % (2 * Math.PI);
      const bisector = diff > Math.PI
        ? normalizeAngle(a1 + diff / 2)
        : normalizeAngle(a2 + (2 * Math.PI - diff) / 2);

      const m = sortedUnplaced.length;
      if (m === 1) {
        candidateAngles.push(bisector);
      } else if (m === 2) {
        candidateAngles.push(normalizeAngle(bisector - Math.PI / 6), normalizeAngle(bisector + Math.PI / 6));
      } else {
        const spread = Math.min(Math.PI * 0.75, (m - 1) * (Math.PI / 4));
        for (let k = 0; k < m; k++) {
          candidateAngles.push(normalizeAngle(bisector - spread / 2 + (k * spread) / Math.max(1, m - 1)));
        }
      }
    } else {
      // >= 3 placed neighbors: subdivide largest angular gap
      const angles = placedNbs
        .map(nb => {
          const p = coords.get(nb.to)!;
          return Math.atan2(p.y - pu.y, p.x - pu.x);
        })
        .sort((a, b) => a - b);
      let bestGap = -1;
      let bestStart = 0;
      for (let k = 0; k < angles.length; k++) {
        const next = k + 1 < angles.length ? angles[k + 1] : angles[0] + 2 * Math.PI;
        const gap = next - angles[k];
        if (gap > bestGap) {
          bestGap = gap;
          bestStart = angles[k];
        }
      }
      const m = sortedUnplaced.length;
      for (let k = 1; k <= m; k++) {
        candidateAngles.push(normalizeAngle(bestStart + (k * bestGap) / (m + 1)));
      }
    }

    sortedUnplaced.forEach((nb, idx) => {
      if (coords.has(nb.to)) return;
      const desiredAng = candidateAngles[idx % candidateAngles.length];
      const placed = pickBestNonCollidingPos(pu.x, pu.y, desiredAng, u);
      coords.set(nb.to, { x: placed.x, y: placed.y });

      const targetSys = atomToRingSys.get(nb.to);
      if (targetSys !== undefined && !placedRingSys.has(targetSys)) {
        placeRingSystem(targetSys, nb.to, placed.angle);
        for (const r of ringSystems[targetSys]) {
          for (const rv of r.verts) {
            if (!inQueue.has(rv)) {
              inQueue.add(rv);
              queue.push(rv);
            }
          }
        }
      } else if (!inQueue.has(nb.to)) {
        inQueue.add(nb.to);
        queue.push(nb.to);
      }
    });
  }

  return coords;
}

export function parseSmilesToOrganicGraph(smiles: string): ParsedOrganicGraph {
  const { atoms: rawAtoms, bonds: rawBonds } = parseSmilesTopology(smiles);
  if (rawAtoms.length === 0) {
    return { atoms: [], bonds: [], aromaticRings: [] };
  }

  // 1. Detect elementary rings & identify true aromatic rings
  const rings = findElementaryRings(rawAtoms.length, rawBonds);
  const aromaticRingIndices = new Set<number>();
  const aromaticEdgeSet = new Set<string>();
  const aromaticRings: Array<{ atomIds: string[] }> = [];

  rings.forEach((ringVerts, rIdx) => {
    const allAromatic = ringVerts.every(v => rawAtoms[v].aromatic);
    if (allAromatic) {
      aromaticRingIndices.add(rIdx);
      aromaticRings.push({ atomIds: ringVerts.map(v => rawAtoms[v].id) });
      for (let k = 0; k < ringVerts.length; k++) {
        const a = rawAtoms[ringVerts[k]].id;
        const b = rawAtoms[ringVerts[(k + 1) % ringVerts.length]].id;
        aromaticEdgeSet.add(bondKey(a, b));
      }
    }
  });

  // Refine aromatic vs single bond order for aromatic-to-aromatic links (e.g., biphenyl bridge is single!)
  for (const b of rawBonds) {
    const key = bondKey(rawAtoms[b.u].id, rawAtoms[b.v].id);
    if (aromaticEdgeSet.has(key) && !b.explicitOrder) {
      b.order = "aromatic";
    } else if (b.order === "aromatic" && !b.explicitOrder && !aromaticEdgeSet.has(key)) {
      b.order = 1;
    }
  }

  // Build adjacency list
  const adj: Array<Array<{ to: number; bond: RawSmilesBond }>> = Array.from(
    { length: rawAtoms.length },
    () => [],
  );
  for (const b of rawBonds) {
    adj[b.u].push({ to: b.v, bond: b });
    adj[b.v].push({ to: b.u, bond: b });
  }

  // 2. Apply stereochemistry hints from `@` (wedge) and `@@` (dash) on first substituent
  for (const atom of rawAtoms) {
    if (!atom.chirality) continue;
    const primaryStereo: "wedge" | "dash" = atom.chirality === "@" ? "wedge" : "dash";
    const secondaryStereo: "wedge" | "dash" = atom.chirality === "@" ? "dash" : "wedge";
    // Pick first single-bond child substituent (prefer heteroatom or branch substituent over backbone)
    const childBonds = atom.childrenOrder
      .map(cid => adj[atom.idx].find(nb => nb.to === cid)?.bond)
      .filter((b): b is RawSmilesBond => Boolean(b && b.order === 1));
    if (childBonds.length === 0) {
      const anySingle = adj[atom.idx].find(nb => nb.bond.order === 1)?.bond;
      if (anySingle) {
        if (anySingle.u !== atom.idx) {
          const tmp = anySingle.u;
          anySingle.u = anySingle.v;
          anySingle.v = tmp;
        }
        anySingle.stereo = primaryStereo;
      }
      continue;
    }
    const firstBond = childBonds[0];
    // Orient stereo bond outward from chiral center (`from` = chiral atom, `to` = substituent)
    if (firstBond.u !== atom.idx) {
      const tmp = firstBond.u;
      firstBond.u = firstBond.v;
      firstBond.v = tmp;
    }
    firstBond.stereo = primaryStereo;
    // For quaternary chiral center without implicit H (3 child single bonds), give second substituent opposite stereo
    if ((atom.explicitH ?? 0) === 0 && childBonds.length >= 3) {
      const secondBond = childBonds[1];
      if (secondBond.u !== atom.idx) {
        const tmp = secondBond.u;
        secondBond.u = secondBond.v;
        secondBond.v = tmp;
      }
      secondBond.stereo = secondaryStereo;
    }
  }

  // 3. Find connected components and lay each out cleanly
  const seen = new Uint8Array(rawAtoms.length);
  const components: number[][] = [];
  for (let i = 0; i < rawAtoms.length; i++) {
    if (seen[i]) continue;
    const comp: number[] = [];
    const q = [i];
    seen[i] = 1;
    while (q.length > 0) {
      const cur = q.shift()!;
      comp.push(cur);
      for (const nb of adj[cur]) {
        if (!seen[nb.to]) {
          seen[nb.to] = 1;
          q.push(nb.to);
        }
      }
    }
    components.push(comp);
  }

  const allCoords = new Map<number, { x: number; y: number }>();
  let cursorX = 0;

  for (let ci = 0; ci < components.length; ci++) {
    const comp = components[ci];
    const compCoords = layoutConnectedComponent(
      comp,
      adj,
      rings,
      aromaticRingIndices,
    );
    let minX = Infinity;
    let maxX = -Infinity;
    let minY = Infinity;
    let maxY = -Infinity;
    for (const pt of compCoords.values()) {
      if (pt.x < minX) minX = pt.x;
      if (pt.x > maxX) maxX = pt.x;
      if (pt.y < minY) minY = pt.y;
      if (pt.y > maxY) maxY = pt.y;
    }
    const midY = (minY + maxY) / 2;
    const shiftX = ci === 0 ? -minX : cursorX - minX;
    for (const [aid, pt] of compCoords.entries()) {
      allCoords.set(aid, {
        x: Number((pt.x + shiftX).toFixed(4)),
        y: Number((pt.y - midY).toFixed(4)),
      });
    }
    cursorX = (ci === 0 ? maxX - minX : cursorX + (maxX - minX)) + 1.5;
  }

  // 4. Compute implicit H counts and clean heteroatom labels (direction-aware HO vs OH)
  const outAtoms: OrganicAtomNode[] = rawAtoms.map(raw => {
    const pt = allCoords.get(raw.idx) || { x: 0, y: 0 };
    const inc = adj[raw.idx];
    let bondOrderSum = 0;
    for (const nb of inc) {
      bondOrderSum += nb.bond.order === "aromatic" ? 1.5 : nb.bond.order;
    }

    let implicitH = 0;
    if (raw.bracketed && raw.explicitH !== null) {
      implicitH = raw.explicitH;
    } else {
      const valences = STANDARD_VALENCE[raw.element];
      if (valences) {
        const target = valences.find(v => v >= bondOrderSum) ?? valences[valences.length - 1];
        implicitH = Math.max(0, Math.round(target - bondOrderSum));
      }
    }

    let label: string | undefined;
    let explicitCarbon = false;
    if (raw.element === "C") {
      if (inc.length === 0) {
        explicitCarbon = true;
        label = implicitH > 1 ? `CH${implicitH}` : implicitH === 1 ? "CH" : "C";
      } else if (raw.charge) {
        explicitCarbon = true;
        label = implicitH > 1 ? `CH${implicitH}` : implicitH === 1 ? "CH" : "C";
      }
    } else {
      // Heteroatom: attach implicit H's cleanly (HO / H2N when bonded only from the right!)
      if (implicitH > 0) {
        const hStr = implicitH === 1 ? "H" : `H${implicitH}`;
        let bondFromRight = false;
        if (inc.length === 1) {
          const nbPt = allCoords.get(inc[0].to);
          if (nbPt && nbPt.x - pt.x > 0.35) bondFromRight = true;
        }
        label = bondFromRight ? `${hStr}${raw.element}` : `${raw.element}${hStr}`;
      } else {
        label = raw.element;
      }
    }

    const node: OrganicAtomNode = {
      id: raw.id,
      element: raw.element,
      x: pt.x,
      y: pt.y,
    };
    if (raw.charge) node.charge = raw.charge;
    if (explicitCarbon) node.explicitCarbon = true;
    if (label) node.label = label;
    return node;
  });

  const outBonds: OrganicBondEdge[] = rawBonds.map(b => {
    const edge: OrganicBondEdge = {
      from: rawAtoms[b.u].id,
      to: rawAtoms[b.v].id,
      order: b.order,
    };
    if (b.stereo !== "none") edge.stereo = b.stereo;
    return edge;
  });

  return { atoms: outAtoms, bonds: outBonds, aromaticRings };
}

// ---- 4. Cyclohexane Chair Conformation Geometry ----------------------------

export function buildChairGeometry(chair: OrganicChairSpec): ChairGeometryResult {
  // Exact inversion-symmetric cyclohexane chair coordinates (3 pairs of strictly parallel bonds):
  // C1 (UP), C2 (DOWN), C3 (UP), C4 (DOWN), C5 (UP), C6 (DOWN)
  const ringCoords: Record<1 | 2 | 3 | 4 | 5 | 6, { x: number; y: number; up: boolean; eqDx: number; eqDy: number }> = {
    1: { x: 1.48, y: 0.42, up: true, eqDx: 0.957, eqDy: -0.289 },
    2: { x: 0.62, y: -0.44, up: false, eqDx: 0.919, eqDy: 0.394 },
    3: { x: -0.64, y: -0.06, up: true, eqDx: -0.707, eqDy: -0.707 },
    4: { x: -1.48, y: -0.42, up: false, eqDx: -0.957, eqDy: 0.289 },
    5: { x: -0.62, y: 0.44, up: true, eqDx: -0.919, eqDy: -0.394 },
    6: { x: 0.64, y: 0.06, up: false, eqDx: 0.707, eqDy: 0.707 },
  };

  const atoms: OrganicAtomNode[] = [];
  const bonds: OrganicBondEdge[] = [];
  const highlightedAtomIds = new Set<string>();
  const highlightedBondKeys = new Set<string>();
  const ringAtomIds: string[] = [];

  for (let c = 1 as 1 | 2 | 3 | 4 | 5 | 6; c <= 6; c = (c + 1) as any) {
    const info = ringCoords[c];
    const cid = `c${c}`;
    ringAtomIds.push(cid);
    atoms.push({
      id: cid,
      element: "C",
      x: info.x,
      y: info.y,
    });
  }

  for (let c = 1; c <= 6; c++) {
    const next = c === 6 ? 1 : c + 1;
    bonds.push({ from: `c${c}`, to: `c${next}`, order: 1 });
  }

  // Front edges of the chair (drawn slightly heavier for 3D depth perception)
  const frontBondKeys = new Set<string>([
    bondKey("c1", "c2"),
    bondKey("c2", "c3"),
    bondKey("c3", "c4"),
  ]);

  const subs = chair.substituents && chair.substituents.length > 0
    ? chair.substituents
    : [
        { carbon: 1 as const, axial: "H (ax)", equatorial: "H (eq)", highlight: true },
        { carbon: 2 as const, axial: "H", equatorial: "H" },
        { carbon: 4 as const, axial: "H", equatorial: "H" },
      ];

  const axialLen = 0.88;
  const eqLen = 0.86;

  for (const sub of subs) {
    const cNum = sub.carbon;
    if (!(cNum in ringCoords)) continue;
    const info = ringCoords[cNum];
    const cid = `c${cNum}`;

    if (sub.axial && sub.axial.trim()) {
      const aid = `c${cNum}_ax`;
      const lbl = sub.axial.trim();
      const elem = extractLeadElement(lbl);
      atoms.push({
        id: aid,
        element: elem,
        x: Number(info.x.toFixed(4)),
        y: Number((info.y + (info.up ? axialLen : -axialLen)).toFixed(4)),
        label: lbl,
      });
      bonds.push({ from: cid, to: aid, order: 1 });
      if (sub.highlight) {
        highlightedAtomIds.add(aid);
        highlightedBondKeys.add(bondKey(cid, aid));
      }
    }

    if (sub.equatorial && sub.equatorial.trim()) {
      const eid = `c${cNum}_eq`;
      const lbl = sub.equatorial.trim();
      const elem = extractLeadElement(lbl);
      atoms.push({
        id: eid,
        element: elem,
        x: Number((info.x + info.eqDx * eqLen).toFixed(4)),
        y: Number((info.y + info.eqDy * eqLen).toFixed(4)),
        label: lbl,
      });
      bonds.push({ from: cid, to: eid, order: 1 });
      if (sub.highlight) {
        highlightedAtomIds.add(eid);
        highlightedBondKeys.add(bondKey(cid, eid));
      }
    }
  }

  return {
    atoms,
    bonds,
    highlightedAtomIds,
    highlightedBondKeys,
    ringAtomIds,
    frontBondKeys,
  };
}

function extractLeadElement(label: string): string {
  const trimmed = label.trim();
  if (/^(OH|OR|OEt|OMe|OAc|O-)/i.test(trimmed)) return "O";
  if (/^(NH|NMe|NEt|NO2|CN|N3)/i.test(trimmed)) return "N";
  if (/^Cl\b/i.test(trimmed)) return "Cl";
  if (/^Br\b/i.test(trimmed)) return "Br";
  if (/^F\b/i.test(trimmed)) return "F";
  if (/^I\b/i.test(trimmed)) return "I";
  if (/^(SH|SR|SO)/i.test(trimmed)) return "S";
  if (/^(PPh|PO)/i.test(trimmed)) return "P";
  if (/^(CH|Me|Et|Pr|Bu|t-Bu|i-Pr|Ph|R\b)/i.test(trimmed)) return "C";
  const m = trimmed.match(/^([A-Z][a-z]?)/);
  return m ? m[1] : "C";
}

// ---- 5. Scene Composition (Skeletal, Chair, or Reaction) -------------------

function resolveSpeciesGraph(species: {
  smiles?: string;
  label?: string;
  atoms?: OrganicAtomNode[];
  bonds?: OrganicBondEdge[];
}): {
  atoms: OrganicAtomNode[];
  bonds: OrganicBondEdge[];
  aromaticRings: Array<{ atomIds: string[] }>;
  fallbackLabel?: string;
} {
  if (Array.isArray(species.atoms) && species.atoms.length > 0) {
    return {
      atoms: species.atoms.map(a => ({ ...a })),
      bonds: (species.bonds || []).map(b => ({ ...b })),
      aromaticRings: [],
    };
  }
  if (species.smiles && species.smiles.trim()) {
    const parsed = parseSmilesToOrganicGraph(species.smiles);
    if (parsed.atoms.length > 0) {
      return parsed;
    }
  }
  return {
    atoms: [],
    bonds: [],
    aromaticRings: [],
    fallbackLabel: species.label || species.smiles || "?",
  };
}

function composeOrganicScene(spec: OrganicStructureSpec): ComposedOrganicScene {
  const effectiveKind =
    spec.kind ||
    (spec.reaction ? "reaction" : spec.chair && !spec.atoms?.length && !spec.smiles ? "chair" : "skeletal");

  // Mode A: Cyclohexane Chair
  if (effectiveKind === "chair" || (spec.chair && !spec.reaction && !spec.atoms?.length && !spec.smiles)) {
    const chairGeom = buildChairGeometry(spec.chair || {});
    return {
      atoms: chairGeom.atoms,
      bonds: chairGeom.bonds,
      aromaticRings: [],
      curvedArrows: spec.curvedArrows || [],
      reactionArrows: [],
      textSymbols: [],
      highlightedAtomIds: chairGeom.highlightedAtomIds,
      highlightedBondKeys: chairGeom.highlightedBondKeys,
      frontBondKeys: chairGeom.frontBondKeys,
      title: spec.title,
      caption: spec.caption || spec.chair?.caption,
      isChair: true,
    };
  }

  // Mode B: Reaction Scheme
  if (effectiveKind === "reaction" && spec.reaction) {
    const rxn = spec.reaction;
    const atoms: OrganicAtomNode[] = [];
    const bonds: OrganicBondEdge[] = [];
    const aromaticRings: Array<{ atomIds: string[] }> = [];
    const reactionArrows: SceneReactionArrow[] = [];
    const textSymbols: SceneTextSymbol[] = [];
    const usedIds = new Set<string>();

    let cursorX = 0;

    const placePanelList = (
      items: Array<{ smiles?: string; label?: string; atoms?: OrganicAtomNode[]; bonds?: OrganicBondEdge[] }>,
      prefix: string,
    ) => {
      items.forEach((item, idx) => {
        if (idx > 0) {
          textSymbols.push({ x: cursorX + 0.48, y: 0, text: "+", kind: "plus" });
          cursorX += 0.96;
        }
        const g = resolveSpeciesGraph(item);
        if (g.atoms.length === 0) {
          const lbl = g.fallbackLabel || item.label || "";
          const w = Math.max(0.85, lbl.length * 0.22);
          textSymbols.push({ x: cursorX + w / 2, y: 0, text: lbl, kind: "species" });
          cursorX += w + 0.4;
          return;
        }
        let minX = Infinity;
        let maxX = -Infinity;
        let minY = Infinity;
        let maxY = -Infinity;
        for (const a of g.atoms) {
          if (a.x < minX) minX = a.x;
          if (a.x > maxX) maxX = a.x;
          if (a.y < minY) minY = a.y;
          if (a.y > maxY) maxY = a.y;
        }
        const midY = (minY + maxY) / 2;
        const shiftX = cursorX - minX + 0.2;
        const idMap = new Map<string, string>();
        for (const a of g.atoms) {
          const newId = usedIds.has(a.id) ? `${prefix}${idx}_${a.id}` : a.id;
          usedIds.add(newId);
          idMap.set(a.id, newId);
          atoms.push({
            ...a,
            id: newId,
            x: Number((a.x + shiftX).toFixed(4)),
            y: Number((a.y - midY).toFixed(4)),
          });
        }
        for (const b of g.bonds) {
          bonds.push({
            ...b,
            from: idMap.get(b.from) || b.from,
            to: idMap.get(b.to) || b.to,
          });
        }
        for (const ring of g.aromaticRings) {
          aromaticRings.push({
            atomIds: ring.atomIds.map(id => idMap.get(id) || id),
          });
        }
        // Optional under-species label if both structure and label are given
        if (item.label && g.atoms.length > 0) {
          const centerX = shiftX + (minX + maxX) / 2;
          textSymbols.push({
            x: Number(centerX.toFixed(4)),
            y: Number((minY - midY - 0.65).toFixed(4)),
            text: item.label,
            kind: "species",
          });
        }
        cursorX = shiftX + maxX + 0.45;
      });
    };

    placePanelList(rxn.reactants || [], "r");

    const reagentMaxLen = Math.max(
      (rxn.reagentAbove || "").length,
      (rxn.reagentBelow || "").length,
    );
    const arrowLen = Math.max(1.8, Math.min(3.4, 1.35 + reagentMaxLen * 0.13));
    const arrStart = cursorX + 0.25;
    const arrEnd = arrStart + arrowLen;
    reactionArrows.push({
      x1: arrStart,
      x2: arrEnd,
      y: 0,
      reagentAbove: rxn.reagentAbove,
      reagentBelow: rxn.reagentBelow,
      equilibrium: rxn.equilibrium,
    });
    cursorX = arrEnd + 0.45;

    placePanelList(rxn.products || [], "p");

    return {
      atoms,
      bonds,
      aromaticRings,
      curvedArrows: [...(rxn.curvedArrows || []), ...(spec.curvedArrows || [])],
      reactionArrows,
      textSymbols,
      highlightedAtomIds: new Set(),
      highlightedBondKeys: new Set(),
      frontBondKeys: new Set(),
      title: spec.title,
      caption: spec.caption,
      isChair: false,
    };
  }

  // Mode C: Standard Skeletal Structure (explicit atoms/bonds OR parsed SMILES)
  if (Array.isArray(spec.atoms) && spec.atoms.length > 0) {
    return {
      atoms: spec.atoms.map(a => ({ ...a })),
      bonds: (spec.bonds || []).map(b => ({ ...b })),
      aromaticRings: (spec.aromaticRings || []).map(r => ({ atomIds: [...r.atomIds] })),
      curvedArrows: spec.curvedArrows || [],
      reactionArrows: [],
      textSymbols: [],
      highlightedAtomIds: new Set(),
      highlightedBondKeys: new Set(),
      frontBondKeys: new Set(),
      title: spec.title,
      caption: spec.caption,
      isChair: false,
    };
  }

  if (spec.smiles && spec.smiles.trim()) {
    const parsed = parseSmilesToOrganicGraph(spec.smiles);
    return {
      atoms: parsed.atoms,
      bonds: parsed.bonds,
      aromaticRings: [...parsed.aromaticRings, ...(spec.aromaticRings || [])],
      curvedArrows: spec.curvedArrows || [],
      reactionArrows: [],
      textSymbols: [],
      highlightedAtomIds: new Set(),
      highlightedBondKeys: new Set(),
      frontBondKeys: new Set(),
      title: spec.title,
      caption: spec.caption,
      isChair: false,
    };
  }

  return {
    atoms: [],
    bonds: [],
    aromaticRings: [],
    curvedArrows: spec.curvedArrows || [],
    reactionArrows: [],
    textSymbols: [],
    highlightedAtomIds: new Set(),
    highlightedBondKeys: new Set(),
    frontBondKeys: new Set(),
    title: spec.title,
    caption: spec.caption,
    isChair: false,
  };
}

// ---- 6. Shared Geometry Calculations for Bonds & Curved Arrows -------------

function isAtomVisiblyLabeled(atom: OrganicAtomNode): boolean {
  if (atom.label && atom.label.trim().length > 0) return true;
  if (atom.explicitCarbon) return true;
  if (atom.charge && atom.charge.trim().length > 0) return true;
  return atom.element !== "C";
}

function atomDisplayTextRaw(atom: OrganicAtomNode): string {
  if (atom.label && atom.label.trim().length > 0) return atom.label.trim();
  if (atom.element === "C" && !atom.explicitCarbon && !atom.charge) return "";
  return atom.element;
}

function atomTrimRadius(atom: OrganicAtomNode): number {
  if (!isAtomVisiblyLabeled(atom)) return 0;
  const txt = atomDisplayTextRaw(atom);
  if (txt.length <= 1) return 0.24;
  if (txt.length === 2) return 0.29;
  return Math.min(0.42, 0.24 + txt.length * 0.045);
}

interface ResolvedCurvedArrowGeom {
  x1: number;
  y1: number;
  cx: number;
  cy: number;
  x2: number;
  y2: number;
  labelX: number;
  labelY: number;
  bend: number;
  label?: string;
}

function resolveCurvedArrowGeometry(
  arrow: OrganicCurvedArrow,
  atomMap: Map<string, OrganicAtomNode>,
): ResolvedCurvedArrowGeom | null {
  let rawX1: number | undefined;
  let rawY1: number | undefined;
  let rawX2: number | undefined;
  let rawY2: number | undefined;
  let fromIsAtom = false;
  let toIsAtom = false;

  if (arrow.fromPoint && arrow.fromPoint.length >= 2) {
    rawX1 = arrow.fromPoint[0];
    rawY1 = arrow.fromPoint[1];
  } else if (arrow.fromAtomId && atomMap.has(arrow.fromAtomId)) {
    const a = atomMap.get(arrow.fromAtomId)!;
    rawX1 = a.x;
    rawY1 = a.y;
    fromIsAtom = true;
  }

  if (arrow.toPoint && arrow.toPoint.length >= 2) {
    rawX2 = arrow.toPoint[0];
    rawY2 = arrow.toPoint[1];
  } else if (arrow.toAtomId && atomMap.has(arrow.toAtomId)) {
    const a = atomMap.get(arrow.toAtomId)!;
    rawX2 = a.x;
    rawY2 = a.y;
    toIsAtom = true;
  }

  if (
    rawX1 === undefined ||
    rawY1 === undefined ||
    rawX2 === undefined ||
    rawY2 === undefined ||
    !Number.isFinite(rawX1) ||
    !Number.isFinite(rawY1) ||
    !Number.isFinite(rawX2) ||
    !Number.isFinite(rawY2)
  ) {
    return null;
  }

  const dx = rawX2 - rawX1;
  const dy = rawY2 - rawY1;
  const dist = Math.hypot(dx, dy);
  if (dist < 0.05) return null;

  const ux = dx / dist;
  const uy = dy / dist;
  const bend = typeof arrow.bend === "number" && Number.isFinite(arrow.bend) ? arrow.bend : 0.45;
  const nx = -uy;
  const ny = ux;

  // Offset endpoints slightly away from atom centers along arc tangent so labels stay crisp
  const trimStart = fromIsAtom ? Math.min(0.26, dist * 0.22) : 0.06;
  const trimEnd = toIsAtom ? Math.min(0.29, dist * 0.24) : 0.06;
  const bendSign = bend >= 0 ? 1 : -1;

  const x1 = rawX1 + ux * trimStart + nx * bendSign * (fromIsAtom ? 0.1 : 0.03);
  const y1 = rawY1 + uy * trimStart + ny * bendSign * (fromIsAtom ? 0.1 : 0.03);
  const x2 = rawX2 - ux * trimEnd + nx * bendSign * (toIsAtom ? 0.1 : 0.03);
  const y2 = rawY2 - uy * trimEnd + ny * bendSign * (toIsAtom ? 0.1 : 0.03);

  const mx = (x1 + x2) / 2;
  const my = (y1 + y2) / 2;
  const ctrlOffset = bend * Math.max(0.85, dist * 0.65);
  const cx = mx + nx * ctrlOffset;
  const cy = my + ny * ctrlOffset;

  // Quadratic Bezier apex at t = 0.5
  const apexX = 0.25 * x1 + 0.5 * cx + 0.25 * x2;
  const apexY = 0.25 * y1 + 0.5 * cy + 0.25 * y2;
  const labelX = apexX + nx * bendSign * 0.22;
  const labelY = apexY + ny * bendSign * 0.22;

  return { x1, y1, cx, cy, x2, y2, labelX, labelY, bend, label: arrow.label };
}

function computeRingCentroidsForBonds(
  atoms: OrganicAtomNode[],
  bonds: OrganicBondEdge[],
  aromaticRings: Array<{ atomIds: string[] }>,
): Map<string, { x: number; y: number }> {
  const atomMap = new Map(atoms.map(a => [a.id, a]));
  const result = new Map<string, { x: number; y: number }>();

  const registerCycle = (ids: string[]) => {
    const pts = ids.map(id => atomMap.get(id)).filter((a): a is OrganicAtomNode => Boolean(a));
    if (pts.length < 3) return;
    const cx = pts.reduce((s, p) => s + p.x, 0) / pts.length;
    const cy = pts.reduce((s, p) => s + p.y, 0) / pts.length;
    for (let i = 0; i < ids.length; i++) {
      const k = bondKey(ids[i], ids[(i + 1) % ids.length]);
      if (!result.has(k)) result.set(k, { x: cx, y: cy });
    }
  };

  for (const ar of aromaticRings) {
    registerCycle(ar.atomIds);
  }

  // Also detect non-aromatic rings from bonds so cyclohexene/cyclopentadiene double bonds offset inward
  const idxMap = new Map<string, number>();
  atoms.forEach((a, i) => idxMap.set(a.id, i));
  const rawBonds: RawSmilesBond[] = [];
  for (const b of bonds) {
    const u = idxMap.get(b.from);
    const v = idxMap.get(b.to);
    if (u !== undefined && v !== undefined) {
      rawBonds.push({ u, v, order: b.order ?? 1, explicitOrder: true, stereo: b.stereo ?? "none" });
    }
  }
  const detected = findElementaryRings(atoms.length, rawBonds);
  for (const ring of detected) {
    registerCycle(ring.map(i => atoms[i].id));
  }

  return result;
}

function computeSceneBounds(
  scene: ComposedOrganicScene,
  resolvedArrows: ResolvedCurvedArrowGeom[],
): { minX: number; maxX: number; minY: number; maxY: number } {
  let minX = Infinity;
  let maxX = -Infinity;
  let minY = Infinity;
  let maxY = -Infinity;

  const include = (x: number, y: number, pad = 0) => {
    if (!Number.isFinite(x) || !Number.isFinite(y)) return;
    if (x - pad < minX) minX = x - pad;
    if (x + pad > maxX) maxX = x + pad;
    if (y - pad < minY) minY = y - pad;
    if (y + pad > maxY) maxY = y + pad;
  };

  for (const a of scene.atoms) {
    const extra = isAtomVisiblyLabeled(a) ? 0.45 : 0.2;
    include(a.x, a.y, extra);
  }
  for (const ra of scene.reactionArrows) {
    include(ra.x1, ra.y, 0.45);
    include(ra.x2, ra.y, 0.45);
  }
  for (const ts of scene.textSymbols) {
    include(ts.x, ts.y, Math.max(0.4, ts.text.length * 0.14));
  }
  for (const arr of resolvedArrows) {
    include(arr.x1, arr.y1, 0.18);
    include(arr.x2, arr.y2, 0.18);
    // Include Bezier apex (0.5*C + 0.25*(P0+P2)) and slightly beyond for label
    const apexX = 0.25 * arr.x1 + 0.5 * arr.cx + 0.25 * arr.x2;
    const apexY = 0.25 * arr.y1 + 0.5 * arr.cy + 0.25 * arr.y2;
    include(apexX, apexY, arr.label ? 0.4 : 0.2);
  }

  if (!Number.isFinite(minX)) {
    return { minX: -1.5, maxX: 1.5, minY: -1.0, maxY: 1.0 };
  }
  return {
    minX: minX - 0.55,
    maxX: maxX + 0.55,
    minY: minY - 0.55,
    maxY: maxY + 0.55,
  };
}

// ---- 7. Crisp Skeletal Bond-Line SVG Renderer ------------------------------

function svgElementColor(element: string, isDark: boolean, ink: string): string {
  switch (element) {
    case "O": return isDark ? "#F87171" : "#DC2626"; // crimson
    case "N": return isDark ? "#60A5FA" : "#2563EB"; // cobalt
    case "F":
    case "Cl": return isDark ? "#34D399" : "#059669"; // emerald
    case "Br": return isDark ? "#FBBF24" : "#B45309"; // amber
    case "I": return isDark ? "#A78BFA" : "#7C3AED"; // violet
    case "S": return isDark ? "#FACC15" : "#CA8A04"; // gold
    case "P": return isDark ? "#C084FC" : "#7C3AED"; // violet
    default: return ink;
  }
}

export function renderOrganicStructureSvg(
  spec: OrganicStructureSpec,
  opts?: { theme?: "light" | "dark"; accentHex?: string; width?: number; height?: number },
): string {
  const isDark = opts?.theme === "dark";
  const canvasBg = isDark ? "#0F172A" : "#FFFFFF";
  const ink = isDark ? "#F1F5F9" : "#1E293B";
  const border = isDark ? "#334155" : "#CBD5E1";
  const muted = isDark ? "#94A3B8" : "#64748B";
  const accent = opts?.accentHex && /^#[0-9a-fA-F]{6}$/.test(opts.accentHex)
    ? opts.accentHex
    : isDark
      ? "#38BDF8"
      : "#176D73";
  const arrowRed = isDark ? "#FB7185" : "#DC2626";
  const highlightBg = isDark ? "rgba(56, 189, 248, 0.16)" : "rgba(23, 109, 115, 0.11)";

  const scene = composeOrganicScene(spec);
  const atomMap = new Map(scene.atoms.map(a => [a.id, a]));
  const ringCentroids = computeRingCentroidsForBonds(scene.atoms, scene.bonds, scene.aromaticRings);

  const aromaticBondKeys = new Set<string>();
  for (const ar of scene.aromaticRings) {
    for (let i = 0; i < ar.atomIds.length; i++) {
      aromaticBondKeys.add(bondKey(ar.atomIds[i], ar.atomIds[(i + 1) % ar.atomIds.length]));
    }
  }

  const resolvedArrows = scene.curvedArrows
    .map(a => resolveCurvedArrowGeometry(a, atomMap))
    .filter((g): g is ResolvedCurvedArrowGeom => Boolean(g));

  const bounds = computeSceneBounds(scene, resolvedArrows);
  const dataW = Math.max(1.2, bounds.maxX - bounds.minX);
  const dataH = Math.max(1.0, bounds.maxY - bounds.minY);

  const titleH = scene.title ? 30 : 0;
  const captionH = scene.caption ? 24 : 0;
  const padX = 28;
  const padY = 20;

  const targetScale = 46; // px per normalized bond length
  const width = opts?.width ?? Math.max(360, Math.min(760, Math.round(dataW * targetScale + padX * 2)));
  const availW = Math.max(120, width - padX * 2);
  const naturalH = Math.round(dataH * Math.min(targetScale, availW / dataW) + padY * 2 + titleH + captionH);
  const height = opts?.height ?? Math.max(200, Math.min(480, naturalH));
  const availH = Math.max(90, height - padY * 2 - titleH - captionH);

  const scale = Math.min(availW / dataW, availH / dataH, 62);
  const drawnW = dataW * scale;
  const drawnH = dataH * scale;
  const offsetX = padX + (availW - drawnW) / 2;
  const offsetY = padY + titleH + (availH - drawnH) / 2;

  // Map Y-up chemistry coords -> Y-down SVG pixels
  const toX = (x: number) => offsetX + (x - bounds.minX) * scale;
  const toY = (y: number) => offsetY + (bounds.maxY - y) * scale;

  const uid = hashId(`${spec.title || ""}|${spec.smiles || ""}|${scene.atoms.length}|${scene.bonds.length}`);
  const curveMarkerId = `org-curve-arr-${uid}`;
  const rxnMarkerId = `org-rxn-arr-${uid}`;

  const parts: string[] = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="100%" role="img" aria-label="${escapeXml(scene.title || spec.smiles || "Organic chemistry structure")}" style="display:block;max-width:${width}px;margin:0 auto;font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text','Inter',sans-serif;">`,
    `<defs>`,
    `<marker id="${curveMarkerId}" viewBox="0 0 10 10" refX="8.2" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto"><path d="M 0 1.4 L 9.5 5 L 0 8.6 L 2.2 5 z" fill="${arrowRed}"/></marker>`,
    `<marker id="${rxnMarkerId}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path d="M 0 1.5 L 10 5 L 0 8.5 z" fill="${ink}"/></marker>`,
    `</defs>`,
    `<rect x="0" y="0" width="${width}" height="${height}" rx="10" fill="${canvasBg}" stroke="${border}" stroke-width="1"/>`,
  ];

  if (scene.title) {
    parts.push(
      `<text x="${(width / 2).toFixed(1)}" y="24" text-anchor="middle" font-size="13.5" font-weight="750" fill="${ink}">${escapeXml(scene.title)}</text>`,
    );
  }

  // 1. Aromatic inner delocalized circles
  for (const ar of scene.aromaticRings) {
    const pts = ar.atomIds.map(id => atomMap.get(id)).filter((a): a is OrganicAtomNode => Boolean(a));
    if (pts.length < 3) continue;
    const cx = pts.reduce((s, p) => s + p.x, 0) / pts.length;
    const cy = pts.reduce((s, p) => s + p.y, 0) / pts.length;
    let avgDist = 0;
    for (const p of pts) avgDist += Math.hypot(p.x - cx, p.y - cy);
    avgDist /= pts.length;
    const rRing = avgDist * 0.56 * scale;
    parts.push(
      `<circle cx="${toX(cx).toFixed(1)}" cy="${toY(cy).toFixed(1)}" r="${rRing.toFixed(1)}" fill="none" stroke="${ink}" stroke-width="1.65" stroke-opacity="0.82"/>`,
    );
  }

  // 2. Bonds (single, double, triple, aromatic, solid wedge, dashed wedge)
  for (const bond of scene.bonds) {
    const a1 = atomMap.get(bond.from);
    const a2 = atomMap.get(bond.to);
    if (!a1 || !a2) continue;

    const dx = a2.x - a1.x;
    const dy = a2.y - a1.y;
    const dist = Math.hypot(dx, dy);
    if (dist < 1e-4) continue;

    const ux = dx / dist;
    const uy = dy / dist;
    const trim1 = Math.min(atomTrimRadius(a1), dist * 0.36);
    const trim2 = Math.min(atomTrimRadius(a2), dist * 0.36);

    const x1 = a1.x + ux * trim1;
    const y1 = a1.y + uy * trim1;
    const x2 = a2.x - ux * trim2;
    const y2 = a2.y - uy * trim2;

    const sx1 = toX(x1);
    const sy1 = toY(y1);
    const sx2 = toX(x2);
    const sy2 = toY(y2);

    // Perpendicular unit vector in SVG pixel space
    const pdx = sx2 - sx1;
    const pdy = sy2 - sy1;
    const plen = Math.max(1, Math.hypot(pdx, pdy));
    const px = -pdy / plen;
    const py = pdx / plen;

    const key = bondKey(bond.from, bond.to);
    const isHighlighted = scene.highlightedBondKeys.has(key);
    const isFrontChair = scene.frontBondKeys.has(key);
    const strokeCol = isHighlighted ? accent : ink;
    const baseStrokeW = isHighlighted ? 2.8 : isFrontChair ? 2.7 : 2.1;

    if (bond.stereo === "wedge") {
      const wStart = 1.2;
      const wEnd = Math.max(4.8, Math.min(7.5, scale * 0.145));
      const p1 = `${(sx1 + px * wStart).toFixed(1)},${(sy1 + py * wStart).toFixed(1)}`;
      const p2 = `${(sx2 + px * wEnd).toFixed(1)},${(sy2 + py * wEnd).toFixed(1)}`;
      const p3 = `${(sx2 - px * wEnd).toFixed(1)},${(sy2 - py * wEnd).toFixed(1)}`;
      const p4 = `${(sx1 - px * wStart).toFixed(1)},${(sy1 - py * wStart).toFixed(1)}`;
      parts.push(`<polygon points="${p1} ${p2} ${p3} ${p4}" fill="${strokeCol}"/>`);
      continue;
    }

    if (bond.stereo === "dash") {
      const steps = 6;
      const maxHalf = Math.max(4.6, Math.min(7.2, scale * 0.14));
      for (let s = 1; s <= steps; s++) {
        const f = s / (steps + 0.45);
        const mx = sx1 + (sx2 - sx1) * f;
        const my = sy1 + (sy2 - sy1) * f;
        const hw = 1.3 + f * maxHalf;
        parts.push(
          `<line x1="${(mx - px * hw).toFixed(1)}" y1="${(my - py * hw).toFixed(1)}" x2="${(mx + px * hw).toFixed(1)}" y2="${(my + py * hw).toFixed(1)}" stroke="${strokeCol}" stroke-width="1.85" stroke-linecap="round"/>`,
        );
      }
      continue;
    }

    const order = bond.order ?? 1;
    if (order === 2) {
      const ringCenter = ringCentroids.get(key);
      if (ringCenter) {
        // Ring double bond: outer bond on axis + shorter inner line offset toward ring center
        parts.push(
          `<line x1="${sx1.toFixed(1)}" y1="${sy1.toFixed(1)}" x2="${sx2.toFixed(1)}" y2="${sy2.toFixed(1)}" stroke="${strokeCol}" stroke-width="${baseStrokeW}" stroke-linecap="round"/>`,
        );
        const rcx = toX(ringCenter.x);
        const rcy = toY(ringCenter.y);
        const midX = (sx1 + sx2) / 2;
        const midY = (sy1 + sy2) / 2;
        const dot = (rcx - midX) * px + (rcy - midY) * py;
        const side = dot >= 0 ? 1 : -1;
        const off = Math.max(4.4, Math.min(6.4, scale * 0.125)) * side;
        const shrink = 0.14;
        const ix1 = sx1 + (sx2 - sx1) * shrink + px * off;
        const iy1 = sy1 + (sy2 - sy1) * shrink + py * off;
        const ix2 = sx2 - (sx2 - sx1) * shrink + px * off;
        const iy2 = sy2 - (sy2 - sy1) * shrink + py * off;
        parts.push(
          `<line x1="${ix1.toFixed(1)}" y1="${iy1.toFixed(1)}" x2="${ix2.toFixed(1)}" y2="${iy2.toFixed(1)}" stroke="${strokeCol}" stroke-width="${(baseStrokeW * 0.92).toFixed(2)}" stroke-linecap="round"/>`,
        );
      } else {
        // Symmetric parallel double bond
        const off = Math.max(2.6, Math.min(3.8, scale * 0.075));
        for (const sgn of [-1, 1]) {
          parts.push(
            `<line x1="${(sx1 + px * off * sgn).toFixed(1)}" y1="${(sy1 + py * off * sgn).toFixed(1)}" x2="${(sx2 + px * off * sgn).toFixed(1)}" y2="${(sy2 + py * off * sgn).toFixed(1)}" stroke="${strokeCol}" stroke-width="${(baseStrokeW * 0.92).toFixed(2)}" stroke-linecap="round"/>`,
          );
        }
      }
      continue;
    }

    if (order === 3) {
      const off = Math.max(4.0, Math.min(5.5, scale * 0.108));
      parts.push(
        `<line x1="${sx1.toFixed(1)}" y1="${sy1.toFixed(1)}" x2="${sx2.toFixed(1)}" y2="${sy2.toFixed(1)}" stroke="${strokeCol}" stroke-width="${(baseStrokeW * 0.92).toFixed(2)}" stroke-linecap="round"/>`,
      );
      for (const sgn of [-1, 1]) {
        const shrink = 0.08;
        const ix1 = sx1 + (sx2 - sx1) * shrink + px * off * sgn;
        const iy1 = sy1 + (sy2 - sy1) * shrink + py * off * sgn;
        const ix2 = sx2 - (sx2 - sx1) * shrink + px * off * sgn;
        const iy2 = sy2 - (sy2 - sy1) * shrink + py * off * sgn;
        parts.push(
          `<line x1="${ix1.toFixed(1)}" y1="${iy1.toFixed(1)}" x2="${ix2.toFixed(1)}" y2="${iy2.toFixed(1)}" stroke="${strokeCol}" stroke-width="${(baseStrokeW * 0.85).toFixed(2)}" stroke-linecap="round"/>`,
        );
      }
      continue;
    }

    if (order === "aromatic" && !aromaticBondKeys.has(key)) {
      // Standalone aromatic bond outside a registered delocalized circle: solid + parallel dashed
      const off = Math.max(2.6, Math.min(3.6, scale * 0.072));
      parts.push(
        `<line x1="${(sx1 + px * off).toFixed(1)}" y1="${(sy1 + py * off).toFixed(1)}" x2="${(sx2 + px * off).toFixed(1)}" y2="${(sy2 + py * off).toFixed(1)}" stroke="${strokeCol}" stroke-width="${(baseStrokeW * 0.92).toFixed(2)}" stroke-linecap="round"/>`,
      );
      parts.push(
        `<line x1="${(sx1 - px * off).toFixed(1)}" y1="${(sy1 - py * off).toFixed(1)}" x2="${(sx2 - px * off).toFixed(1)}" y2="${(sy2 - py * off).toFixed(1)}" stroke="${strokeCol}" stroke-width="${(baseStrokeW * 0.82).toFixed(2)}" stroke-dasharray="4,3" stroke-linecap="round"/>`,
      );
      continue;
    }

    // Standard single bond (or perimeter bond of an aromatic ring with inner circle)
    parts.push(
      `<line x1="${sx1.toFixed(1)}" y1="${sy1.toFixed(1)}" x2="${sx2.toFixed(1)}" y2="${sy2.toFixed(1)}" stroke="${strokeCol}" stroke-width="${baseStrokeW}" stroke-linecap="round"/>`,
    );
  }

  // 3. Reaction Arrows & Plus / Text Symbols
  for (const ra of scene.reactionArrows) {
    const sx1 = toX(ra.x1);
    const sx2 = toX(ra.x2);
    const sy = toY(ra.y);
    const midX = (sx1 + sx2) / 2;
    if (ra.equilibrium) {
      // Forward & reverse harpoons
      parts.push(
        `<path d="M ${sx1.toFixed(1)},${(sy - 3.2).toFixed(1)} L ${sx2.toFixed(1)},${(sy - 3.2).toFixed(1)} L ${(sx2 - 7.5).toFixed(1)},${(sy - 7.8).toFixed(1)}" fill="none" stroke="${ink}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>`,
      );
      parts.push(
        `<path d="M ${sx2.toFixed(1)},${(sy + 3.2).toFixed(1)} L ${sx1.toFixed(1)},${(sy + 3.2).toFixed(1)} L ${(sx1 + 7.5).toFixed(1)},${(sy + 7.8).toFixed(1)}" fill="none" stroke="${ink}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>`,
      );
    } else {
      parts.push(
        `<line x1="${sx1.toFixed(1)}" y1="${sy.toFixed(1)}" x2="${(sx2 - 2).toFixed(1)}" y2="${sy.toFixed(1)}" stroke="${ink}" stroke-width="2.1" stroke-linecap="round" marker-end="url(#${rxnMarkerId})"/>`,
      );
    }
    if (ra.reagentAbove) {
      parts.push(
        `<text x="${midX.toFixed(1)}" y="${(sy - 12).toFixed(1)}" text-anchor="middle" font-size="11.5" font-weight="650" fill="${accent}">${escapeXml(formatChemUnicodeSvg(ra.reagentAbove))}</text>`,
      );
    }
    if (ra.reagentBelow) {
      parts.push(
        `<text x="${midX.toFixed(1)}" y="${(sy + 20).toFixed(1)}" text-anchor="middle" font-size="11" font-weight="600" fill="${muted}">${escapeXml(formatChemUnicodeSvg(ra.reagentBelow))}</text>`,
      );
    }
  }

  for (const ts of scene.textSymbols) {
    const sx = toX(ts.x);
    const sy = toY(ts.y);
    if (ts.kind === "plus") {
      parts.push(
        `<text x="${sx.toFixed(1)}" y="${(sy + 5).toFixed(1)}" text-anchor="middle" font-size="17" font-weight="700" fill="${muted}">+</text>`,
      );
    } else {
      parts.push(
        `<text x="${sx.toFixed(1)}" y="${(sy + 4.5).toFixed(1)}" text-anchor="middle" font-size="13" font-weight="700" fill="${ink}">${escapeXml(formatChemUnicodeSvg(ts.text))}</text>`,
      );
    }
  }

  // 4. Atom Labels, Charges, Lone Pairs & Chair Highlights
  const atomFontSize = Math.max(12, Math.min(15.5, scale * 0.31));
  for (const atom of scene.atoms) {
    if (!isAtomVisiblyLabeled(atom)) continue;
    const sx = toX(atom.x);
    const sy = toY(atom.y);
    const rawText = formatChemUnicodeSvg(atomDisplayTextRaw(atom));
    const chargeText = formatChargeSvg(atom.charge);
    const col = scene.highlightedAtomIds.has(atom.id)
      ? accent
      : svgElementColor(atom.element, isDark, ink);

    const estW = Math.max(16, (rawText.length + chargeText.length * 0.65) * atomFontSize * 0.64 + 8);
    const estH = atomFontSize + 6;
    if (scene.highlightedAtomIds.has(atom.id)) {
      parts.push(
        `<rect x="${(sx - estW / 2 - 2).toFixed(1)}" y="${(sy - estH / 2 - 1).toFixed(1)}" width="${(estW + 4).toFixed(1)}" height="${(estH + 2).toFixed(1)}" rx="6" fill="${highlightBg}" stroke="${accent}" stroke-width="1.1"/>`,
      );
    } else {
      // Clean background halo so text stays razor sharp over any nearby geometry
      parts.push(
        `<rect x="${(sx - estW / 2).toFixed(1)}" y="${(sy - estH / 2).toFixed(1)}" width="${estW.toFixed(1)}" height="${estH.toFixed(1)}" rx="4" fill="${canvasBg}" fill-opacity="0.92"/>`,
      );
    }

    const labelSpan = chargeText
      ? `${escapeXml(rawText)}<tspan font-size="${(atomFontSize * 0.78).toFixed(1)}" dy="${(-atomFontSize * 0.28).toFixed(1)}">${escapeXml(chargeText)}</tspan>`
      : escapeXml(rawText);

    parts.push(
      `<text x="${sx.toFixed(1)}" y="${(sy + atomFontSize * 0.35).toFixed(1)}" text-anchor="middle" font-size="${atomFontSize.toFixed(1)}" font-weight="750" fill="${col}">${labelSpan}</text>`,
    );

    // Optional lone-pair electron dots
    if (typeof atom.lonePairs === "number" && atom.lonePairs > 0) {
      const lpCount = Math.min(4, Math.round(atom.lonePairs));
      // Place lone pairs opposite average bond vector
      let bx = 0;
      let by = 0;
      for (const b of scene.bonds) {
        const nbId = b.from === atom.id ? b.to : b.to === atom.id ? b.from : null;
        if (!nbId) continue;
        const nb = atomMap.get(nbId);
        if (nb) {
          bx += toX(nb.x) - sx;
          by += toY(nb.y) - sy;
        }
      }
      const baseAng = Math.hypot(bx, by) > 1 ? Math.atan2(-by, -bx) : -Math.PI / 2;
      const spreadDeg = lpCount === 1 ? [0] : lpCount === 2 ? [-58, 58] : lpCount === 3 ? [-88, 0, 88] : [-120, -40, 40, 120];
      const lpR = estH * 0.68 + 3.5;
      for (const deg of spreadDeg) {
        const a = baseAng + (deg * Math.PI) / 180;
        const ux = Math.cos(a);
        const uy = Math.sin(a);
        const px = -uy;
        const py = ux;
        const d1x = sx + ux * lpR + px * 2.8;
        const d1y = sy + uy * lpR + py * 2.8;
        const d2x = sx + ux * lpR - px * 2.8;
        const d2y = sy + uy * lpR - py * 2.8;
        parts.push(`<circle cx="${d1x.toFixed(1)}" cy="${d1y.toFixed(1)}" r="1.9" fill="${col}"/>`);
        parts.push(`<circle cx="${d2x.toFixed(1)}" cy="${d2y.toFixed(1)}" r="1.9" fill="${col}"/>`);
      }
    }
  }

  // 5. Curved Electron-Pushing Arrows (SN2, SN1, E2, carbonyl addition)
  for (const arr of resolvedArrows) {
    const sx1 = toX(arr.x1);
    const sy1 = toY(arr.y1);
    const scx = toX(arr.cx);
    const scy = toY(arr.cy);
    const sx2 = toX(arr.x2);
    const sy2 = toY(arr.y2);

    parts.push(
      `<path d="M ${sx1.toFixed(1)},${sy1.toFixed(1)} Q ${scx.toFixed(1)},${scy.toFixed(1)} ${sx2.toFixed(1)},${sy2.toFixed(1)}" fill="none" stroke="${arrowRed}" stroke-width="1.9" stroke-linecap="round" marker-end="url(#${curveMarkerId})"/>`,
    );
    if (arr.label) {
      parts.push(
        `<text x="${toX(arr.labelX).toFixed(1)}" y="${toY(arr.labelY).toFixed(1)}" text-anchor="middle" font-size="10.5" font-weight="700" fill="${arrowRed}">${escapeXml(arr.label)}</text>`,
      );
    }
  }

  if (scene.caption) {
    parts.push(
      `<text x="${(width / 2).toFixed(1)}" y="${(height - 9).toFixed(1)}" text-anchor="middle" font-size="11" fill="${muted}">${escapeXml(scene.caption)}</text>`,
    );
  }

  parts.push(`</svg>`);
  return parts.join("");
}

// ---- 8. Pure Core-TikZ XeLaTeX Renderer ------------------------------------

function texElementColor(element: string): string {
  switch (element) {
    case "O": return "red!75!black";
    case "N": return "blue!75!black";
    case "F":
    case "Cl": return "green!50!black";
    case "Br": return "orange!75!black";
    case "I": return "violet!75!black";
    case "S": return "yellow!55!black";
    case "P": return "violet!75!black";
    default: return "black!85";
  }
}

export function renderOrganicStructureTex(spec: OrganicStructureSpec): string {
  const scene = composeOrganicScene(spec);
  const atomMap = new Map(scene.atoms.map(a => [a.id, a]));
  const ringCentroids = computeRingCentroidsForBonds(scene.atoms, scene.bonds, scene.aromaticRings);

  const aromaticBondKeys = new Set<string>();
  for (const ar of scene.aromaticRings) {
    for (let i = 0; i < ar.atomIds.length; i++) {
      aromaticBondKeys.add(bondKey(ar.atomIds[i], ar.atomIds[(i + 1) % ar.atomIds.length]));
    }
  }

  const resolvedArrows = scene.curvedArrows
    .map(a => resolveCurvedArrowGeometry(a, atomMap))
    .filter((g): g is ResolvedCurvedArrowGeom => Boolean(g));

  const bounds = computeSceneBounds(scene, resolvedArrows);
  const dataW = Math.max(1.2, bounds.maxX - bounds.minX);
  const dataH = Math.max(1.0, bounds.maxY - bounds.minY);

  // Target comfortable print width <= 13.0 cm and height <= 6.8 cm with ~1.15 cm bond length
  const scale = Number(Math.min(1.18, 13.0 / dataW, 6.8 / dataH).toFixed(3));
  const f = (n: number) => Number(n.toFixed(3));

  const lines: string[] = [
    "\\begin{center}",
    "\\begin{minipage}{\\linewidth}\\centering",
  ];

  if (scene.title) {
    lines.push(`{\\small\\bfseries\\color{black!85}${escapeTexPlain(scene.title)}}\\par\\vspace{4pt}`);
  }

  lines.push(`\\begin{tikzpicture}[scale=${scale}, line cap=round, line join=round]`);

  // 1. Aromatic inner circles
  for (const ar of scene.aromaticRings) {
    const pts = ar.atomIds.map(id => atomMap.get(id)).filter((a): a is OrganicAtomNode => Boolean(a));
    if (pts.length < 3) continue;
    const cx = pts.reduce((s, p) => s + p.x, 0) / pts.length;
    const cy = pts.reduce((s, p) => s + p.y, 0) / pts.length;
    let avgDist = 0;
    for (const p of pts) avgDist += Math.hypot(p.x - cx, p.y - cy);
    avgDist /= pts.length;
    const rRing = avgDist * 0.56;
    lines.push(`\\draw[black!80, line width=0.8pt] (${f(cx)},${f(cy)}) circle (${f(rRing)});`);
  }

  // 2. Bonds
  for (const bond of scene.bonds) {
    const a1 = atomMap.get(bond.from);
    const a2 = atomMap.get(bond.to);
    if (!a1 || !a2) continue;

    const dx = a2.x - a1.x;
    const dy = a2.y - a1.y;
    const dist = Math.hypot(dx, dy);
    if (dist < 1e-4) continue;

    const ux = dx / dist;
    const uy = dy / dist;
    const px = -uy;
    const py = ux;

    const trim1 = Math.min(atomTrimRadius(a1), dist * 0.36);
    const trim2 = Math.min(atomTrimRadius(a2), dist * 0.36);
    const x1 = a1.x + ux * trim1;
    const y1 = a1.y + uy * trim1;
    const x2 = a2.x - ux * trim2;
    const y2 = a2.y - uy * trim2;

    const key = bondKey(bond.from, bond.to);
    const isHighlighted = scene.highlightedBondKeys.has(key);
    const isFrontChair = scene.frontBondKeys.has(key);
    const col = isHighlighted ? "teal!75!black" : "black!85";
    const lw = isHighlighted ? "1.35pt" : isFrontChair ? "1.3pt" : "0.95pt";

    if (bond.stereo === "wedge") {
      const wStart = 0.025;
      const wEnd = 0.135;
      lines.push(
        `\\fill[${col}] (${f(x1 + px * wStart)},${f(y1 + py * wStart)}) -- (${f(x2 + px * wEnd)},${f(y2 + py * wEnd)}) -- (${f(x2 - px * wEnd)},${f(y2 - py * wEnd)}) -- (${f(x1 - px * wStart)},${f(y1 - py * wStart)}) -- cycle;`,
      );
      continue;
    }

    if (bond.stereo === "dash") {
      const steps = 6;
      for (let s = 1; s <= steps; s++) {
        const frac = s / (steps + 0.45);
        const mx = x1 + (x2 - x1) * frac;
        const my = y1 + (y2 - y1) * frac;
        const hw = 0.03 + frac * 0.11;
        lines.push(
          `\\draw[${col}, line width=0.85pt] (${f(mx - px * hw)},${f(my - py * hw)}) -- (${f(mx + px * hw)},${f(my + py * hw)});`,
        );
      }
      continue;
    }

    const order = bond.order ?? 1;
    if (order === 2) {
      const ringCenter = ringCentroids.get(key);
      if (ringCenter) {
        lines.push(`\\draw[${col}, line width=${lw}] (${f(x1)},${f(y1)}) -- (${f(x2)},${f(y2)});`);
        const midX = (x1 + x2) / 2;
        const midY = (y1 + y2) / 2;
        const dot = (ringCenter.x - midX) * px + (ringCenter.y - midY) * py;
        const side = dot >= 0 ? 1 : -1;
        const off = 0.115 * side;
        const sh = 0.14;
        const ix1 = x1 + (x2 - x1) * sh + px * off;
        const iy1 = y1 + (y2 - y1) * sh + py * off;
        const ix2 = x2 - (x2 - x1) * sh + px * off;
        const iy2 = y2 - (y2 - y1) * sh + py * off;
        lines.push(`\\draw[${col}, line width=0.85pt] (${f(ix1)},${f(iy1)}) -- (${f(ix2)},${f(iy2)});`);
      } else {
        const off = 0.072;
        for (const sgn of [-1, 1]) {
          lines.push(
            `\\draw[${col}, line width=0.85pt] (${f(x1 + px * off * sgn)},${f(y1 + py * off * sgn)}) -- (${f(x2 + px * off * sgn)},${f(y2 + py * off * sgn)});`,
          );
        }
      }
      continue;
    }

    if (order === 3) {
      const off = 0.105;
      lines.push(`\\draw[${col}, line width=0.85pt] (${f(x1)},${f(y1)}) -- (${f(x2)},${f(y2)});`);
      for (const sgn of [-1, 1]) {
        const sh = 0.08;
        const ix1 = x1 + (x2 - x1) * sh + px * off * sgn;
        const iy1 = y1 + (y2 - y1) * sh + py * off * sgn;
        const ix2 = x2 - (x2 - x1) * sh + px * off * sgn;
        const iy2 = y2 - (y2 - y1) * sh + py * off * sgn;
        lines.push(`\\draw[${col}, line width=0.8pt] (${f(ix1)},${f(iy1)}) -- (${f(ix2)},${f(iy2)});`);
      }
      continue;
    }

    if (order === "aromatic" && !aromaticBondKeys.has(key)) {
      const off = 0.07;
      lines.push(
        `\\draw[${col}, line width=0.85pt] (${f(x1 + px * off)},${f(y1 + py * off)}) -- (${f(x2 + px * off)},${f(y2 + py * off)});`,
      );
      lines.push(
        `\\draw[${col}, dashed, line width=0.75pt] (${f(x1 - px * off)},${f(y1 - py * off)}) -- (${f(x2 - px * off)},${f(y2 - py * off)});`,
      );
      continue;
    }

    lines.push(`\\draw[${col}, line width=${lw}] (${f(x1)},${f(y1)}) -- (${f(x2)},${f(y2)});`);
  }

  // 3. Reaction Arrows & Plus / Species Labels
  for (const ra of scene.reactionArrows) {
    const midX = (ra.x1 + ra.x2) / 2;
    if (ra.equilibrium) {
      lines.push(`\\draw[->, >=stealth, black!85, line width=0.9pt] (${f(ra.x1)},${f(ra.y + 0.06)}) -- (${f(ra.x2)},${f(ra.y + 0.06)});`);
      lines.push(`\\draw[->, >=stealth, black!85, line width=0.9pt] (${f(ra.x2)},${f(ra.y - 0.06)}) -- (${f(ra.x1)},${f(ra.y - 0.06)});`);
    } else {
      lines.push(`\\draw[->, >=stealth, black!85, line width=1.0pt] (${f(ra.x1)},${f(ra.y)}) -- (${f(ra.x2)},${f(ra.y)});`);
    }
    if (ra.reagentAbove) {
      lines.push(`\\node[above=4pt, font=\\scriptsize\\bfseries, text=teal!75!black] at (${f(midX)},${f(ra.y)}) {${formatChemLabelTex(ra.reagentAbove)}};`);
    }
    if (ra.reagentBelow) {
      lines.push(`\\node[below=4pt, font=\\scriptsize, text=black!65] at (${f(midX)},${f(ra.y)}) {${formatChemLabelTex(ra.reagentBelow)}};`);
    }
  }

  for (const ts of scene.textSymbols) {
    if (ts.kind === "plus") {
      lines.push(`\\node[font=\\small\\bfseries, text=black!65] at (${f(ts.x)},${f(ts.y)}) {$+$};`);
    } else {
      lines.push(`\\node[font=\\footnotesize\\bfseries, text=black!85] at (${f(ts.x)},${f(ts.y)}) {${formatChemLabelTex(ts.text)}};`);
    }
  }

  // 4. Atom Labels, Lone Pairs & Chair Highlights
  for (const atom of scene.atoms) {
    if (!isAtomVisiblyLabeled(atom)) continue;
    const isHi = scene.highlightedAtomIds.has(atom.id);
    const col = isHi ? "teal!75!black" : texElementColor(atom.element);
    const texLbl = formatChemLabelTex(atomDisplayTextRaw(atom), atom.charge);
    const boxStyle = isHi
      ? `fill=teal!8, draw=teal!70!black, rounded corners=2.5pt, line width=0.55pt, inner sep=1.8pt`
      : `fill=white, inner sep=1.4pt`;
    lines.push(
      `\\node[font=\\footnotesize\\bfseries, text=${col}, ${boxStyle}] at (${f(atom.x)},${f(atom.y)}) {${texLbl}};`,
    );

    if (typeof atom.lonePairs === "number" && atom.lonePairs > 0) {
      const lpCount = Math.min(4, Math.round(atom.lonePairs));
      let bx = 0;
      let by = 0;
      for (const b of scene.bonds) {
        const nbId = b.from === atom.id ? b.to : b.to === atom.id ? b.from : null;
        if (!nbId) continue;
        const nb = atomMap.get(nbId);
        if (nb) {
          bx += nb.x - atom.x;
          by += nb.y - atom.y;
        }
      }
      const baseAng = Math.hypot(bx, by) > 1e-4 ? Math.atan2(-by, -bx) : Math.PI / 2;
      const spreadDeg = lpCount === 1 ? [0] : lpCount === 2 ? [-58, 58] : lpCount === 3 ? [-88, 0, 88] : [-120, -40, 40, 120];
      const lpR = 0.34;
      for (const deg of spreadDeg) {
        const a = baseAng + (deg * Math.PI) / 180;
        const ux = Math.cos(a);
        const uy = Math.sin(a);
        const px = -uy;
        const py = ux;
        lines.push(`\\fill[${col}] (${f(atom.x + ux * lpR + px * 0.065)},${f(atom.y + uy * lpR + py * 0.065)}) circle (1.1pt);`);
        lines.push(`\\fill[${col}] (${f(atom.x + ux * lpR - px * 0.065)},${f(atom.y + uy * lpR - py * 0.065)}) circle (1.1pt);`);
      }
    }
  }

  // 5. Curved Electron-Pushing Arrows (pure core TikZ — zero \usetikzlibrary needed!)
  for (const arr of resolvedArrows) {
    const bendDeg = Math.round(Math.max(16, Math.min(72, Math.abs(arr.bend) * 75)));
    const bendDir = arr.bend >= 0 ? `bend left=${bendDeg}` : `bend right=${bendDeg}`;
    lines.push(
      `\\draw[->, >=stealth, red!75!black, line width=0.95pt] (${f(arr.x1)},${f(arr.y1)}) to[${bendDir}] (${f(arr.x2)},${f(arr.y2)});`,
    );
    if (arr.label) {
      lines.push(
        `\\node[font=\\tiny\\bfseries, text=red!75!black] at (${f(arr.labelX)},${f(arr.labelY)}) {${escapeTexPlain(arr.label)}};`,
      );
    }
  }

  lines.push("\\end{tikzpicture}");
  if (scene.caption) {
    lines.push(`\\par\\vspace{3pt}{\\footnotesize\\color{black!60}${escapeTexPlain(scene.caption)}}`);
  }
  lines.push("\\end{minipage}");
  lines.push("\\end{center}");
  return lines.join("\n");
}

// ---- 9. Offline CJS-Safe Self-Check ----------------------------------------

if (import.meta.url && process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  // 1. SMILES parsing: Benzene, Pyridine, Naphthalene, Cyclohexane, Acetic Acid, Chiral center
  const benzene = parseSmilesToOrganicGraph("c1ccccc1");
  assert.equal(benzene.atoms.length, 6, "Benzene must have 6 carbons");
  assert.equal(benzene.bonds.length, 6, "Benzene must have 6 bonds");
  assert.equal(benzene.aromaticRings.length, 1, "Benzene must detect 1 aromatic ring");
  const benzeneSvg = renderOrganicStructureSvg({ smiles: "c1ccccc1", title: "Benzene" });
  const benzeneTex = renderOrganicStructureTex({ smiles: "c1ccccc1", title: "Benzene" });
  assert.ok(benzeneSvg.startsWith("<svg") && benzeneSvg.includes("<circle") && !benzeneSvg.includes("<script"), "Benzene SVG must render aromatic inner circle cleanly");
  assert.ok(benzeneTex.includes("\\begin{tikzpicture}") && benzeneTex.includes("\\end{tikzpicture}") && benzeneTex.includes("circle ("), "Benzene TikZ must render aromatic inner circle");

  const pyridine = parseSmilesToOrganicGraph("c1ccncc1");
  assert.equal(pyridine.atoms.length, 6);
  assert.ok(pyridine.atoms.some(a => a.element === "N" && a.label === "N"), "Pyridine N must have 0 implicit H");
  assert.equal(pyridine.aromaticRings.length, 1);

  const naphthalene = parseSmilesToOrganicGraph("c1ccc2ccccc2c1");
  assert.equal(naphthalene.atoms.length, 10, "Naphthalene must have 10 carbons");
  assert.equal(naphthalene.bonds.length, 11, "Naphthalene must have 11 bonds");
  assert.equal(naphthalene.aromaticRings.length, 2, "Naphthalene must decompose into exactly 2 fused 6-rings");

  const acetic = parseSmilesToOrganicGraph("CC(=O)O");
  assert.equal(acetic.atoms.length, 4, "Acetic acid has 4 heavy atoms");
  assert.ok(acetic.bonds.some(b => b.order === 2), "Acetic acid must have a C=O double bond");
  assert.ok(acetic.atoms.some(a => a.label === "OH" || a.label === "HO"), "Acetic acid must label hydroxyl OH");
  const aceticSvg = renderOrganicStructureSvg({ smiles: "CC(=O)O", title: "Acetic Acid <script>x</script>" });
  assert.ok(aceticSvg.includes("OH") && !aceticSvg.includes("<script>"), "Acetic acid SVG must escape XSS and show OH");

  // Aliphatic rings (cyclohexane, cyclopentane, cyclobutane, cyclopropane), branched chains, alkynes & ions
  for (const [sm, expectedAtoms] of [
    ["C1CCCCC1", 6],
    ["C1CCCC1", 5],
    ["C1CCC1", 4],
    ["C1CC1", 3],
    ["CC(C)O", 4],
    ["CC(N)C(=O)O", 6],
    ["CC(Cl)CC", 5],
    ["CC#CC", 4],
    ["[NH3+]CC(=O)[O-]", 5],
  ] as const) {
    const g = parseSmilesToOrganicGraph(sm);
    assert.equal(g.atoms.length, expectedAtoms, `SMILES ${sm} atom count mismatch`);
    for (let i = 0; i < g.atoms.length; i++) {
      for (let j = i + 1; j < g.atoms.length; j++) {
        const d = Math.hypot(g.atoms[i].x - g.atoms[j].x, g.atoms[i].y - g.atoms[j].y);
        assert.ok(d > 0.45, `SMILES ${sm} atoms ${g.atoms[i].id} & ${g.atoms[j].id} collided (d=${d.toFixed(3)})`);
      }
    }
  }
  const zwitterion = parseSmilesToOrganicGraph("[NH3+]CC(=O)[O-]");
  assert.ok(zwitterion.atoms.some(a => a.element === "N" && a.charge === "+" && (a.label === "NH3" || a.label === "H3N")), "Zwitterion must preserve [NH3+] charge & hydrogens");
  assert.ok(zwitterion.atoms.some(a => a.element === "O" && a.charge === "-"), "Zwitterion must preserve [O-] charge");

  // 2. Stereochemistry (@ -> wedge, @@ -> dash)
  const chiralR = parseSmilesToOrganicGraph("C[C@H](O)Cl");
  assert.ok(chiralR.bonds.some(b => b.stereo === "wedge"), "@ chiral center must produce a wedge bond");
  const chiralS = parseSmilesToOrganicGraph("C[C@@H](O)Cl");
  assert.ok(chiralS.bonds.some(b => b.stereo === "dash"), "@@ chiral center must produce a dash bond");
  const chiralSvg = renderOrganicStructureSvg({ smiles: "C[C@H](O)Cl", title: "(R)-1-Chloroethanol" });
  const chiralTex = renderOrganicStructureTex({ smiles: "C[C@H](O)Cl", title: "(R)-1-Chloroethanol" });
  assert.ok(chiralSvg.includes("<polygon"), "Wedge bond must render filled SVG <polygon>");
  assert.ok(chiralTex.includes("\\fill["), "Wedge bond must render TikZ \\fill");

  // 3. Cyclohexane chair conformation
  const chairSpec: OrganicStructureSpec = {
    kind: "chair",
    title: "trans-1,2-Dimethylcyclohexane Chair",
    chair: {
      caption: "Diequatorial conformer avoids 1,3-diaxial steric clash",
      substituents: [
        { carbon: 1, equatorial: "CH3", axial: "H", highlight: true },
        { carbon: 2, equatorial: "CH3", axial: "H", highlight: true },
        { carbon: 4, axial: "H" },
      ],
    },
  };
  const chairSvg = renderOrganicStructureSvg(chairSpec);
  const chairTex = renderOrganicStructureTex(chairSpec);
  assert.ok(chairSvg.startsWith("<svg") && chairSvg.includes("CH₃"), "Chair SVG must render methyl substituents with Unicode subscripts");
  assert.ok(chairTex.includes("\\begin{tikzpicture}") && chairTex.includes("CH$_{3}$"), "Chair TikZ must render formatted substituents");

  // 4. Curved-arrow SN2 mechanism + reaction panel
  const sn2Spec: OrganicStructureSpec = {
    kind: "skeletal",
    title: "SN2 Backside Attack Mechanism",
    atoms: [
      { id: "nu", element: "O", x: -1.8, y: 0, charge: "-", lonePairs: 3, label: "HO" },
      { id: "c1", element: "C", x: 0, y: 0, explicitCarbon: true },
      { id: "h1", element: "H", x: 0, y: 1.0, label: "H" },
      { id: "h2", element: "H", x: -0.55, y: -0.82, label: "H" },
      { id: "h3", element: "H", x: 0.55, y: -0.82, label: "H" },
      { id: "br", element: "Br", x: 1.35, y: 0, charge: "δ-", label: "Br" },
    ],
    bonds: [
      { from: "c1", to: "h1", order: 1 },
      { from: "c1", to: "h2", order: 1, stereo: "wedge" },
      { from: "c1", to: "h3", order: 1, stereo: "dash" },
      { from: "c1", to: "br", order: 1 },
    ],
    curvedArrows: [
      { fromAtomId: "nu", toAtomId: "c1", bend: 0.55, label: "attack" },
      { fromPoint: [0.68, 0.0], toAtomId: "br", bend: 0.55 },
    ],
  };
  const sn2Svg = renderOrganicStructureSvg(sn2Spec);
  const sn2Tex = renderOrganicStructureTex(sn2Spec);
  assert.ok(sn2Svg.includes("<marker") && sn2Svg.includes("<polygon") && sn2Svg.includes("Q "), "SN2 SVG must include arrowhead marker, wedge polygon, and quadratic curved arrows");
  assert.ok(sn2Tex.includes("\\begin{tikzpicture}") && sn2Tex.includes("bend left=") && sn2Tex.includes("red!75!black") && !sn2Tex.includes("\\usetikzlibrary"), "SN2 TikZ must render pure core-TikZ curved red arrows");

  const rxnSpec: OrganicStructureSpec = {
    kind: "reaction",
    title: "Fischer Esterification",
    reaction: {
      reactants: [{ smiles: "CC(=O)O", label: "Acetic acid" }, { smiles: "CCO", label: "Ethanol" }],
      reagentAbove: "H2SO4 (cat.)",
      reagentBelow: "heat",
      equilibrium: true,
      products: [{ smiles: "CC(=O)OCC", label: "Ethyl acetate" }, { label: "H2O" }],
    },
  };
  const rxnSvg = renderOrganicStructureSvg(rxnSpec, { theme: "dark" });
  const rxnTex = renderOrganicStructureTex(rxnSpec);
  assert.ok(rxnSvg.startsWith("<svg") && rxnSvg.includes("H₂SO₄") && rxnSvg.includes("+"), "Reaction SVG must render equilibrium arrows, reagents, and dark theme");
  assert.ok(rxnTex.includes("\\begin{tikzpicture}") && rxnTex.includes("H$_{2}$SO$_{4}$"), "Reaction TikZ must render reagents and equilibrium arrows");

  console.log("organic-chem self-check ✓ (SMILES 2D layout, aromatic/fused rings, @/@@ wedges/dashes, cyclohexane chair, SN2 curved arrows, reaction panels, SVG + pure-TikZ verified)");
}
