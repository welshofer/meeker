// Curated Visual Theme & Art-Direction Catalog shared across Infographic Studio,
// Google Slides Studio, and Google Docs Export.
// Provides 20 visually distinct design systems across 5 categories, combining cohesive
// hex palettes, typographic moods, infographic layout cues, and selective art-direction
// prompts (while keeping Google Slides 100% native editable vector/text/chart layouts).
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { ReportStyle, VisualThemeCategory } from "../types";

export interface VisualThemeDefinition {
  id: string;
  name: string;
  shortName: string;
  category: VisualThemeCategory;
  tagline: string;
  isDark: boolean;
  /** Default base ReportStyle structural rhythm paired with this theme. */
  baseStyle: ReportStyle;
  /** Primary visual palette tokens used across Infographics, Slides, and Docs. */
  canvasBgHex: string;
  surfaceBgHex: string;
  darkBgHex: string;
  accentHex: string;
  secondaryHex: string;
  inkHex: string;
  mutedInkHex: string;
  /** Typography family pairing (Google Slides & Google Docs safe). */
  displayFont: string;
  bodyFont: string;
  monoFont: string;
  docsFontFamily: string;
  /** SF Symbol icon mirrored on iOS picker cards. */
  iconName: string;
  /** Concise layout & art-direction prompt for Infographic Studio rendering. */
  infographicDirection: string;
  /** Art-direction medium for selective supporting visuals in Google Slides Studio. */
  slidesArtDirection: string;
  /** Short cue for Google Docs header/callout framing. */
  docsStyleLabel: string;
}

export const VISUAL_THEMES: readonly VisualThemeDefinition[] = [
  // ---- 1. Executive & Boardroom --------------------------------------------
  {
    id: "executive_summary",
    name: "Executive Summary",
    shortName: "Executive",
    category: "executive",
    tagline: "Crisp boardroom hierarchy with deep navy authority and ice-blue KPI highlights.",
    isDark: false,
    baseStyle: "consulting",
    canvasBgHex: "#FFFFFF",
    surfaceBgHex: "#F1F5F9",
    darkBgHex: "#0F2942",
    accentHex: "#0F2942",
    secondaryHex: "#0284C7",
    inkHex: "#0F172A",
    mutedInkHex: "#475569",
    displayFont: "Plus Jakarta Sans",
    bodyFont: "Inter",
    monoFont: "JetBrains Mono",
    docsFontFamily: "Arial, Helvetica, sans-serif",
    iconName: "briefcase.fill",
    infographicDirection:
      "Clean McKinsey/BCG boardroom infographic aesthetic: pure white canvas, deep navy masthead banner (#0F2942), crisp ice-blue signal metrics (#0284C7), razor-sharp hairline card grid, zero decorative clutter, bold KPI callouts.",
    slidesArtDirection:
      "Crisp editorial product photography and clean geometric vector diagrams in a cool slate-and-navy studio palette (#0F2942, #0284C7) on airy white; authoritative, uncluttered, boardroom-ready.",
    docsStyleLabel: "Executive Brief",
  },
  {
    id: "xsf_blueprint",
    name: "Architectural White",
    shortName: "Architectural",
    category: "executive",
    tagline: "Luxury off-white paper, expansive negative space, and architectural precision.",
    isDark: false,
    baseStyle: "minimalist",
    canvasBgHex: "#FAF9F6",
    surfaceBgHex: "#F2EFE9",
    darkBgHex: "#18181B",
    accentHex: "#1E3A5F",
    secondaryHex: "#B45309",
    inkHex: "#18181B",
    mutedInkHex: "#52525B",
    displayFont: "DM Sans",
    bodyFont: "Inter",
    monoFont: "Roboto Mono",
    docsFontFamily: "Georgia, 'Times New Roman', serif",
    iconName: "square.grid.3x3.topleft.filled",
    infographicDirection:
      "Corporate-modern architectural minimalism: warm luxury cotton paper (#FAF9F6), generous macro negative space, hairline structural grid rules, deep architectural slate (#1E3A5F) paired with a single burnished brass accent (#B45309).",
    slidesArtDirection:
      "Architectural plaster-relief and minimalist studio photography under raking gallery light on warm ivory (#FAF9F6), razor-clean geometry, slate shadow, and one warm bronze highlight (#B45309).",
    docsStyleLabel: "Architectural Monograph",
  },
  {
    id: "aurora_indigo",
    name: "Aurora Indigo",
    shortName: "Aurora",
    category: "executive",
    tagline: "Fintech clarity with deep navy ink and electric violet signal accents.",
    isDark: false,
    baseStyle: "consulting",
    canvasBgHex: "#FFFFFF",
    surfaceBgHex: "#F5F3FF",
    darkBgHex: "#1C1E54",
    accentHex: "#533AFD",
    secondaryHex: "#0D253D",
    inkHex: "#0D253D",
    mutedInkHex: "#475569",
    displayFont: "Plus Jakarta Sans",
    bodyFont: "Inter",
    monoFont: "JetBrains Mono",
    docsFontFamily: "Trebuchet MS, Arial, sans-serif",
    iconName: "sparkles",
    infographicDirection:
      "Modern financial-infrastructure visual language: bright white canvas, deep indigo-navy typography (#0D253D), signature electric violet accent (#533AFD) with soft periwinkle data panels (#F5F3FF), tabular numerals, pill badges.",
    slidesArtDirection:
      "Sleek duotone photography mapped into deep indigo-navy (#1C1E54), electric violet midtones (#533AFD), and soft periwinkle highlights on clean white; confident fintech polish with smooth tonal depth.",
    docsStyleLabel: "Aurora Strategy",
  },
  {
    id: "carbon_mono",
    name: "Carbon Mono",
    shortName: "Carbon",
    category: "executive",
    tagline: "Stark monochrome developer polish with a single electric-blue signal.",
    isDark: false,
    baseStyle: "minimalist",
    canvasBgHex: "#FAFAFA",
    surfaceBgHex: "#F4F4F5",
    darkBgHex: "#171717",
    accentHex: "#171717",
    secondaryHex: "#0070F3",
    inkHex: "#171717",
    mutedInkHex: "#525252",
    displayFont: "Inter",
    bodyFont: "Inter",
    monoFont: "JetBrains Mono",
    docsFontFamily: "Arial, Helvetica, sans-serif",
    iconName: "square.stack.3d.up.fill",
    infographicDirection:
      "Stark high-contrast developer documentation aesthetic: near-white canvas (#FAFAFA), crisp obsidian ink (#171717), subtle 1px hairline borders, monospaced metric captions, and one deliberate electric blue (#0070F3) accent.",
    slidesArtDirection:
      "Confident single-weight black ink linework (#171717) on bright white paper with spare grayscale hatching and one deliberate stroke or fill of electric blue (#0070F3); structured, minimal, zero clutter.",
    docsStyleLabel: "Carbon Spec",
  },

  // ---- 2. Editorial & Print ------------------------------------------------
  {
    id: "editorial_magazine",
    name: "Editorial Magazine",
    shortName: "Editorial",
    category: "editorial",
    tagline: "Warm cream newsprint, classic serif authority, burnished amber and teal.",
    isDark: false,
    baseStyle: "editorial",
    canvasBgHex: "#FAF7F2",
    surfaceBgHex: "#F3EDE2",
    darkBgHex: "#292524",
    accentHex: "#B45309",
    secondaryHex: "#0F766E",
    inkHex: "#1C1917",
    mutedInkHex: "#57534E",
    displayFont: "Playfair Display",
    bodyFont: "DM Sans",
    monoFont: "Roboto Mono",
    docsFontFamily: "Georgia, 'Times New Roman', serif",
    iconName: "newspaper.fill",
    infographicDirection:
      "The Economist / Financial Times Weekend print infographic: warm archival cream paper (#FAF7F2), charcoal serif headlines, burnished amber (#B45309) and muted teal (#0F766E) data series, thin editorial divider rules, refined marginalia.",
    slidesArtDirection:
      "Warm editorial magazine photography and refined ink-and-wash illustrations on cream paper (#FAF7F2), accented with burnished amber (#B45309) and deep teal (#0F766E); literate, authoritative, timeless.",
    docsStyleLabel: "Editorial Feature",
  },
  {
    id: "swiss_modernism",
    name: "Swiss Modernism",
    shortName: "Swiss",
    category: "editorial",
    tagline: "International Typographic Style: stark grids, bold grotesque type, primary red.",
    isDark: false,
    baseStyle: "minimalist",
    canvasBgHex: "#FFFFFF",
    surfaceBgHex: "#F5F5F5",
    darkBgHex: "#111111",
    accentHex: "#DC2626",
    secondaryHex: "#1D4ED8",
    inkHex: "#111111",
    mutedInkHex: "#525252",
    displayFont: "Inter",
    bodyFont: "Inter",
    monoFont: "Roboto Mono",
    docsFontFamily: "Helvetica, Arial, sans-serif",
    iconName: "rectangle.split.3x3",
    infographicDirection:
      "Classic Swiss International Typographic Style poster: bold oversized neo-grotesque headlines, strict mathematical grid columns, razor-sharp primary red (#DC2626), cobalt blue (#1D4ED8), and stark black on pure white, zero drop shadows, crisp horizontal rules, expansive macro whitespace.",
    slidesArtDirection:
      "Bold flat Swiss poster graphic built from hard-edged geometric shapes in stark black, signal red (#DC2626), and cobalt (#1D4ED8) on pure white, zero gradients, billboard-scale reductive clarity.",
    docsStyleLabel: "Swiss Grid",
  },
  {
    id: "illustrated_editorial",
    name: "Illustrated Editorial",
    shortName: "Illustrated",
    category: "editorial",
    tagline: "Story-driven magazine spread blending custom spot illustration with crisp copy.",
    isDark: false,
    baseStyle: "editorial",
    canvasBgHex: "#FBF8F3",
    surfaceBgHex: "#F4ECE1",
    darkBgHex: "#1F2937",
    accentHex: "#C2410C",
    secondaryHex: "#0D9488",
    inkHex: "#1F2937",
    mutedInkHex: "#57534E",
    displayFont: "Playfair Display",
    bodyFont: "DM Sans",
    monoFont: "Roboto Mono",
    docsFontFamily: "Georgia, 'Times New Roman', serif",
    iconName: "book.pages.fill",
    infographicDirection:
      "New Yorker / Atlantic illustrated feature infographic: warm editorial paper (#FBF8F3), expressive hand-drawn spot illustrations integrated beside crisp data panels, burnt rust (#C2410C) and deep teal (#0D9488) ink accents, narrative flow.",
    slidesArtDirection:
      "Expressive magazine editorial spot illustration in textured ink and matte color fills of terracotta rust (#C2410C), deep teal (#0D9488), and charcoal on warm off-white (#FBF8F3); clever visual metaphor, human craft.",
    docsStyleLabel: "Illustrated Essay",
  },
  {
    id: "mathematical_zen",
    name: "Mathematical Zen",
    shortName: "Zen Grid",
    category: "editorial",
    tagline: "Ultra-sparse golden-ratio geometry, calm organic olive, museum-catalogue poise.",
    isDark: false,
    baseStyle: "academic",
    canvasBgHex: "#F8F6F1",
    surfaceBgHex: "#EFECE4",
    darkBgHex: "#1C1917",
    accentHex: "#3F6212",
    secondaryHex: "#78716C",
    inkHex: "#1C1917",
    mutedInkHex: "#57534E",
    displayFont: "Merriweather",
    bodyFont: "Source Sans 3",
    monoFont: "Roboto Mono",
    docsFontFamily: "Georgia, 'Times New Roman', serif",
    iconName: "circle.grid.cross",
    infographicDirection:
      "Mathematical Zen infographic: extraordinarily calm, symmetrical layout guided by golden-ratio proportions, fine concentric rings and thin intersecting grid lines, smooth stone-like data nodes on rice-paper cream (#F8F6F1) with deep moss olive (#3F6212) and warm stone gray (#78716C).",
    slidesArtDirection:
      "Serene fine-art watercolor wash and delicate graphite geometry on warm rice paper (#F8F6F1), soft olive-moss (#3F6212) and warm stone tones, sparse museum-catalogue negative space.",
    docsStyleLabel: "Zen Monograph",
  },
  {
    id: "tufte_evidence",
    name: "Crispy",
    shortName: "Crispy",
    category: "editorial",
    tagline: "Crisp white paper, refined serif typography, dense data visuals & zero chartjunk.",
    isDark: false,
    baseStyle: "tufte",
    canvasBgHex: "#FFFFFF",
    surfaceBgHex: "#F7F7F5",
    darkBgHex: "#262320",
    accentHex: "#A62C2B",
    secondaryHex: "#355C7D",
    inkHex: "#111111",
    mutedInkHex: "#555555",
    displayFont: "EB Garamond",
    bodyFont: "EB Garamond",
    monoFont: "IBM Plex Mono",
    docsFontFamily: "Georgia, 'Palatino Linotype', Palatino, serif",
    iconName: "text.book.closed.fill",
    infographicDirection:
      "Authentic Edward Tufte / Charles Minard archival broadsheet infographic: crisp pure white paper (#FFFFFF), classical Bembo/EB Garamond serif typography, charcoal ink (#111111), restrained vermilion-crimson (#A62C2B) focal trajectories and muted slate-blue (#355C7D) comparisons, dense micro/macro layering with direct inline labels, small multiples, slopegraphs, sparklines, and borderless booktabs tables; ZERO dark header banners, ZERO boxed cards, ZERO tinted paper boxes, ZERO decorative icons, ZERO figure numbers, ZERO chartjunk.",
    slidesArtDirection:
      "Museum-grade Edward Tufte analytical illustration and fine technical ink engraving on pure flat white (#FFFFFF), crisp charcoal linework (#111111), delicate direct hairline annotations, and a single disciplined vermilion-crimson (#A62C2B) or slate-blue (#355C7D) data highlight; zero boxes, zero cream tint, zero drop shadows, zero chartjunk.",
    docsStyleLabel: "Crispy Monograph",
  },

  // ---- 3. Data, Systems & Technical ----------------------------------------
  {
    id: "data_dashboard",
    name: "Data Dashboard",
    shortName: "Dashboard",
    category: "technical",
    tagline: "Multi-panel analytical telemetry with crisp KPI tiles, sparklines, and charts.",
    isDark: false,
    baseStyle: "technical",
    canvasBgHex: "#F8FAFC",
    surfaceBgHex: "#FFFFFF",
    darkBgHex: "#0F172A",
    accentHex: "#1D4ED8",
    secondaryHex: "#0891B2",
    inkHex: "#0F172A",
    mutedInkHex: "#475569",
    displayFont: "Space Grotesk",
    bodyFont: "Inter",
    monoFont: "JetBrains Mono",
    docsFontFamily: "Arial, Helvetica, sans-serif",
    iconName: "chart.xyaxis.line",
    infographicDirection:
      "Executive analytics command dashboard: cool ice-slate canvas (#F8FAFC) with crisp white rounded KPI cards, tabular big-number deltas, mini bar/line charts, cobalt blue (#1D4ED8) and cyan (#0891B2) visual series, tight scannable hierarchy.",
    slidesArtDirection:
      "Clean geometric vector systems visualization and precision studio lighting in cobalt blue (#1D4ED8), cyan (#0891B2), and slate gray on crisp white; high-clarity analytical tone.",
    docsStyleLabel: "Analytics Report",
  },
  {
    id: "vintage_blueprint",
    name: "Vintage Blueprint",
    shortName: "Blueprint",
    category: "technical",
    tagline: "Cyanotype engineering drafting sheet with crisp white technical callouts.",
    isDark: true,
    baseStyle: "technical",
    canvasBgHex: "#0B2545",
    surfaceBgHex: "#13315C",
    darkBgHex: "#061529",
    accentHex: "#38BDF8",
    secondaryHex: "#FDE047",
    inkHex: "#F0F9FF",
    mutedInkHex: "#93C5FD",
    displayFont: "Space Grotesk",
    bodyFont: "Inter",
    monoFont: "JetBrains Mono",
    docsFontFamily: "'Courier New', Courier, monospace",
    iconName: "ruler.fill",
    infographicDirection:
      "Authentic cyanotype architectural blueprint infographic: deep Prussian blueprint blue background (#0B2545) with subtle drafting grid lines, crisp white and sky-cyan (#38BDF8) technical linework, dimension ticks, cross-section callouts, monospaced annotations, and warm chalk-yellow (#FDE047) focal highlights.",
    slidesArtDirection:
      "Precision technical blueprint drafting illustration in crisp white and luminous cyan (#38BDF8) linework over deep Prussian cyanotype blue (#0B2545), architectural cross-sections, hatched shading, measurement leaders.",
    docsStyleLabel: "Technical Blueprint",
  },
  {
    id: "isometric_3d",
    name: "Isometric 3D",
    shortName: "Isometric",
    category: "technical",
    tagline: "Crisp 30-degree isometric modular blocks, connected flows, and vibrant cobalt.",
    isDark: false,
    baseStyle: "technical",
    canvasBgHex: "#F6F8FC",
    surfaceBgHex: "#FFFFFF",
    darkBgHex: "#1E1B4B",
    accentHex: "#4F46E5",
    secondaryHex: "#06B6D4",
    inkHex: "#1E1B4B",
    mutedInkHex: "#475569",
    displayFont: "Space Grotesk",
    bodyFont: "Inter",
    monoFont: "JetBrains Mono",
    docsFontFamily: "Trebuchet MS, Arial, sans-serif",
    iconName: "cube.transparent.fill",
    infographicDirection:
      "Clean Isometric 3D process infographic: precise 30-degree isometric architectural platforms and modular 3D blocks connected by glowing pathways on an airy pale canvas (#F6F8FC), deep indigo (#4F46E5) and crisp cyan (#06B6D4) gradients, subtle soft floor shadows, spotless geometric labels.",
    slidesArtDirection:
      "Clean isometric 3D illustration with exact 30-degree matte planes, modular architectural blocks and crisp pathways in indigo (#4F46E5), cyan (#06B6D4), and cool slate on bright white; structured, buildable, zero clutter.",
    docsStyleLabel: "Systems Architecture",
  },
  {
    id: "compilers_canvas",
    name: "Compiler's Canvas",
    shortName: "IDE Dark",
    category: "technical",
    tagline: "Dark-mode IDE aesthetic with matte midnight panels and syntax-highlighted data.",
    isDark: true,
    baseStyle: "technical",
    canvasBgHex: "#0D1117",
    surfaceBgHex: "#161B22",
    darkBgHex: "#010409",
    accentHex: "#58A6FF",
    secondaryHex: "#3FB950",
    inkHex: "#F0F6FC",
    mutedInkHex: "#8B949E",
    displayFont: "Space Grotesk",
    bodyFont: "Inter",
    monoFont: "JetBrains Mono",
    docsFontFamily: "'Courier New', Courier, monospace",
    iconName: "chevron.left.forwardslash.chevron.right",
    infographicDirection:
      "Dark-mode developer IDE infographic: matte midnight-navy canvas (#0D1117) with lifted terminal cards (#161B22) and hairline borders, syntax-highlighting palette of electric blue (#58A6FF), emerald green (#3FB950), and warm amber tokens, monospaced badges and crisp node-graph connectors.",
    slidesArtDirection:
      "Clean low-key isometric and wireframe technical art on deep obsidian midnight (#0D1117), glowing syntax-highlight accents in electric blue (#58A6FF) and terminal emerald (#3FB950); engineered, razor-sharp.",
    docsStyleLabel: "Engineering Spec",
  },

  // ---- 4. Illustrated, Tactile & Artisanal ---------------------------------
  {
    id: "risograph_print",
    name: "Risograph Print",
    shortName: "Risograph",
    category: "illustrated",
    tagline: "Tactile two-to-three-color spot-ink print with halftone grain and zine charm.",
    isDark: false,
    baseStyle: "editorial",
    canvasBgHex: "#F7F5EE",
    surfaceBgHex: "#EFECE1",
    darkBgHex: "#1E293B",
    accentHex: "#E11D48",
    secondaryHex: "#1658B3",
    inkHex: "#1E293B",
    mutedInkHex: "#475569",
    displayFont: "DM Sans",
    bodyFont: "DM Sans",
    monoFont: "Roboto Mono",
    docsFontFamily: "Trebuchet MS, Arial, sans-serif",
    iconName: "paintpalette.fill",
    infographicDirection:
      "Hand-pulled Risograph screen-print infographic: warm uncoated cream stock (#F7F5EE) overprinted in flat matte spot inks — vibrant rose-crimson (#E11D48), cobalt blue (#1658B3), and deep slate black — subtle intentional ink grain, coarse halftone shading, crisp tactile editorial charm.",
    slidesArtDirection:
      "Grainy two-to-three-color risograph print on warm off-white stock (#F7F5EE) with slight ink misregistration and halftone grain, flat matte spot inks in crimson (#E11D48), cobalt (#1658B3), and charcoal black; analog and editorial.",
    docsStyleLabel: "Small-Press Edition",
  },
  {
    id: "cypress_gouache",
    name: "Cypress Gouache",
    shortName: "Gouache",
    category: "illustrated",
    tagline: "Heritage botanical matte gouache in deep forest pine, warm cream, and gold.",
    isDark: false,
    baseStyle: "editorial",
    canvasBgHex: "#F8F2DE",
    surfaceBgHex: "#EFE7CE",
    darkBgHex: "#143930",
    accentHex: "#1B5E3B",
    secondaryHex: "#B08D57",
    inkHex: "#143930",
    mutedInkHex: "#456859",
    displayFont: "Playfair Display",
    bodyFont: "Source Sans 3",
    monoFont: "Roboto Mono",
    docsFontFamily: "Georgia, 'Times New Roman', serif",
    iconName: "leaf.fill",
    infographicDirection:
      "Heritage botanical matte gouache infographic: toasted cream paper canvas (#F8F2DE), rich forest pine (#143930) and sage (#456859) frames, warm antique gold (#B08D57) accents, opaque hand-painted editorial spot illustrations, refined bookplate serif headlines.",
    slidesArtDirection:
      "Matte opaque gouache painting in a heritage forest palette of deep pine (#143930), soft sage (#456859), warm cream (#F8F2DE), and brushed antique gold (#B08D57); earthy, tactile, fine-art stillness.",
    docsStyleLabel: "Naturalist Folio",
  },
  {
    id: "cut_paper_collage",
    name: "Cut-Paper Collage",
    shortName: "Collage",
    category: "illustrated",
    tagline: "Playful layered construction-paper shapes with soft shadows and bold craft.",
    isDark: false,
    baseStyle: "editorial",
    canvasBgHex: "#FFFDF7",
    surfaceBgHex: "#F5F2EA",
    darkBgHex: "#0A1530",
    accentHex: "#5645D4",
    secondaryHex: "#DD5B00",
    inkHex: "#0A1530",
    mutedInkHex: "#475569",
    displayFont: "Plus Jakarta Sans",
    bodyFont: "DM Sans",
    monoFont: "Roboto Mono",
    docsFontFamily: "Trebuchet MS, Arial, sans-serif",
    iconName: "scissors",
    infographicDirection:
      "Tactile cut-paper collage infographic: layered matte construction-paper panels and icons with subtle physical paper drop shadows on warm white (#FFFDF7), cheerful royal violet (#5645D4), warm tangerine (#DD5B00), and deep navy (#0A1530) typography, friendly geometric craft.",
    slidesArtDirection:
      "Playful cut-paper collage of layered construction-paper shapes with visible crisp scissor edges and soft cast shadows on clean warm white (#FFFDF7), vivid violet (#5645D4), warm orange (#DD5B00), and deep navy (#0A1530).",
    docsStyleLabel: "Creative Brief",
  },
  {
    id: "terracotta_linocut",
    name: "Terracotta Linocut",
    shortName: "Linocut",
    category: "illustrated",
    tagline: "Bold hand-carved relief block print with fiery terracotta and rich ink.",
    isDark: false,
    baseStyle: "editorial",
    canvasBgHex: "#F9F4EC",
    surfaceBgHex: "#EFE6D8",
    darkBgHex: "#1C1410",
    accentHex: "#C2410C",
    secondaryHex: "#7C2D12",
    inkHex: "#1C1410",
    mutedInkHex: "#57534E",
    displayFont: "Playfair Display",
    bodyFont: "DM Sans",
    monoFont: "Roboto Mono",
    docsFontFamily: "Georgia, 'Times New Roman', serif",
    iconName: "flame.fill",
    infographicDirection:
      "Artisanal linocut relief-print infographic: warm unbleached cream stock (#F9F4EC), bold hand-carved espresso black (#1C1410) woodblock borders and iconography, fiery terracotta-red (#C2410C) color fields, expressive printmaker contrast, crisp readable headings.",
    slidesArtDirection:
      "Bold linocut relief print stamped on warm off-white stock (#F9F4EC) with visible hand-carved gouge marks, solid espresso black ink (#1C1410), and rich terracotta-red (#C2410C) blocks; rugged, high-contrast, timeless.",
    docsStyleLabel: "Woodblock Press",
  },

  // ---- 5. Dark, Cinematic & Bold -------------------------------------------
  {
    id: "eclipse_dark",
    name: "Eclipse Dark",
    shortName: "Eclipse",
    category: "dark",
    tagline: "Obsidian dark surfaces, hairline borders, and a luminous lavender-blue accent.",
    isDark: true,
    baseStyle: "technical",
    canvasBgHex: "#090A0D",
    surfaceBgHex: "#14161B",
    darkBgHex: "#010102",
    accentHex: "#5E6AD2",
    secondaryHex: "#828FFF",
    inkHex: "#F7F8F8",
    mutedInkHex: "#9CA3AF",
    displayFont: "Inter",
    bodyFont: "Inter",
    monoFont: "JetBrains Mono",
    docsFontFamily: "Arial, Helvetica, sans-serif",
    iconName: "moon.stars.fill",
    infographicDirection:
      "Linear-inspired dark-mode software craft infographic: obsidian near-black canvas (#090A0D), charcoal elevated cards (#14161B) with crisp 1px hairline edges, luminous white typography (#F7F8F8), and a single refined lavender-blue glow (#5E6AD2 / #828FFF) as the chromatic hero.",
    slidesArtDirection:
      "Moody low-key cinematic 3D render of smooth matte obsidian forms floating in near-black void (#010102), lit by soft studio bounce and a single luminous lavender-blue rim light (#5E6AD2 / #828FFF); quietly luxurious.",
    docsStyleLabel: "Eclipse Brief",
  },
  {
    id: "cyber_galactic",
    name: "Cyber-Galactic",
    shortName: "Cyber HUD",
    category: "dark",
    tagline: "Futuristic glass HUD telemetry over deep indigo space with cyan-violet glow.",
    isDark: true,
    baseStyle: "technical",
    canvasBgHex: "#060B19",
    surfaceBgHex: "#0F172A",
    darkBgHex: "#020617",
    accentHex: "#00E5FF",
    secondaryHex: "#A855F7",
    inkHex: "#F8FAFC",
    mutedInkHex: "#94A3B8",
    displayFont: "Space Grotesk",
    bodyFont: "Inter",
    monoFont: "JetBrains Mono",
    docsFontFamily: "Trebuchet MS, Arial, sans-serif",
    iconName: "rays",
    infographicDirection:
      "Futuristic Cyber-Galactic HUD infographic: deep indigo-black space canvas (#060B19), sleek translucent glass telemetry panels with hairline glowing borders, radiant electric cyan (#00E5FF) and neon violet (#A855F7) data streams, crisp geometric readouts, zero muddy clutter.",
    slidesArtDirection:
      "Luminous neon-glow artwork on deep midnight space (#020617) with radiant electric cyan (#00E5FF) and amethyst violet (#A855F7) light contours, soft atmospheric bloom, sleek futuristic minimalism.",
    docsStyleLabel: "Future Systems",
  },
  {
    id: "noir_monochrome",
    name: "Noir Editorial",
    shortName: "Noir",
    category: "dark",
    tagline: "High-contrast monochrome studio drama punctuated by one vermilion slash.",
    isDark: true,
    baseStyle: "minimalist",
    canvasBgHex: "#0E0E10",
    surfaceBgHex: "#1A1A1E",
    darkBgHex: "#000000",
    accentHex: "#DA291C",
    secondaryHex: "#E5E5E5",
    inkHex: "#FAFAFA",
    mutedInkHex: "#A1A1AA",
    displayFont: "Playfair Display",
    bodyFont: "Inter",
    monoFont: "Roboto Mono",
    docsFontFamily: "Georgia, 'Times New Roman', serif",
    iconName: "camera.aperture",
    infographicDirection:
      "High-contrast monochrome gallery editorial infographic: deep obsidian charcoal background (#0E0E10), stark pure-white display headlines, silvery grayscale data bars, dramatic editorial spacing, and a single decisive vermilion-red (#DA291C) highlight accent.",
    slidesArtDirection:
      "Dramatic high-contrast black-and-white editorial photography and charcoal brushwork on dark ground (#0E0E10), crisp specular light, subtle film grain, and a single searing vermilion-red accent (#DA291C).",
    docsStyleLabel: "Noir Dossier",
  },
  {
    id: "vesper_luxe",
    name: "Vesper Plum & Gold",
    shortName: "Vesper",
    category: "dark",
    tagline: "Velvet aubergine dark canvas illuminated by antique gold leaf and soft lilac.",
    isDark: true,
    baseStyle: "editorial",
    canvasBgHex: "#1A102B",
    surfaceBgHex: "#26183D",
    darkBgHex: "#110A1E",
    accentHex: "#D4AF37",
    secondaryHex: "#C4B5FD",
    inkHex: "#F8F5FF",
    mutedInkHex: "#C4B5FD",
    displayFont: "Playfair Display",
    bodyFont: "DM Sans",
    monoFont: "Roboto Mono",
    docsFontFamily: "Georgia, 'Times New Roman', serif",
    iconName: "crown.fill",
    infographicDirection:
      "Opulent twilight editorial infographic: velvety deep aubergine-plum canvas (#1A102B), lifted dark-violet cards (#26183D) framed with fine antique gold hairlines (#D4AF37), luminous cream typography (#F8F5FF), and soft lilac (#C4B5FD) secondary chart series.",
    slidesArtDirection:
      "Rich atmospheric watercolor blooms over deep aubergine plum (#1A102B), soft drifting lilac washes (#C4B5FD), and veins of luminous antique gold (#D4AF37); romantic, stately, gallery-grade.",
    docsStyleLabel: "Vesper Prestige",
  },
] as const;

const THEME_BY_ID = new Map<string, VisualThemeDefinition>(
  VISUAL_THEMES.map(t => [t.id, t]),
);

const STYLE_DEFAULT_THEME: Record<ReportStyle, string> = {
  editorial: "editorial_magazine",
  consulting: "executive_summary",
  academic: "mathematical_zen",
  technical: "data_dashboard",
  minimalist: "swiss_modernism",
  tufte: "tufte_evidence",
};

const ALIAS_MAP: Record<string, string> = {
  // Omaha aliases
  "executive-summary": "executive_summary",
  "executive": "executive_summary",
  "xsf-collective-blueprint": "xsf_blueprint",
  "xsf": "xsf_blueprint",
  "architectural": "xsf_blueprint",
  "architectural-white": "xsf_blueprint",
  "aurora": "aurora_indigo",
  "stripe": "aurora_indigo",
  "carbon": "carbon_mono",
  "vercel": "carbon_mono",
  "editorial": "editorial_magazine",
  "magazine": "editorial_magazine",
  "swiss-modernism": "swiss_modernism",
  "swiss": "swiss_modernism",
  "illustrated-editorial": "illustrated_editorial",
  "illustrated": "illustrated_editorial",
  "mathematical-zen": "mathematical_zen",
  "zen": "mathematical_zen",
  "tufte": "tufte_evidence",
  "tufte-evidence": "tufte_evidence",
  "edward-tufte": "tufte_evidence",
  "tufte-monograph": "tufte_evidence",
  "evidence-broadsheet": "tufte_evidence",
  "crispy": "tufte_evidence",
  "crispy-evidence": "tufte_evidence",
  "crispy-monograph": "tufte_evidence",
  "data-dashboard": "data_dashboard",
  "dashboard": "data_dashboard",
  "vintage-blueprint": "vintage_blueprint",
  "blueprint": "vintage_blueprint",
  "isometric-3d": "isometric_3d",
  "isometric": "isometric_3d",
  "compilers-canvas": "compilers_canvas",
  "compiler": "compilers_canvas",
  "ide": "compilers_canvas",
  "risograph": "risograph_print",
  "riso": "risograph_print",
  "collage": "cut_paper_collage",
  "cut-paper-collage": "cut_paper_collage",
  "confetti": "cut_paper_collage",
  "cypress": "cypress_gouache",
  "gouache": "cypress_gouache",
  "botanical": "cypress_gouache",
  "terracotta": "terracotta_linocut",
  "linocut": "terracotta_linocut",
  "woodcut": "terracotta_linocut",
  "eclipse": "eclipse_dark",
  "linear": "eclipse_dark",
  "dark": "eclipse_dark",
  "cyber-galactic": "cyber_galactic",
  "cyber": "cyber_galactic",
  "hud": "cyber_galactic",
  "neon": "cyber_galactic",
  "noir": "noir_monochrome",
  "monochrome": "noir_monochrome",
  "vesper": "vesper_luxe",
  "plum": "vesper_luxe",
  "luxe": "vesper_luxe",
};

/**
 * Normalizes a raw theme identifier (snake_case, kebab-case, or common alias).
 * Returns undefined if unset or unrecognized so callers can safely fall back.
 */
export function normalizeVisualThemeId(raw?: string | null): string | undefined {
  const clean = String(raw || "").trim().toLowerCase();
  if (!clean) return undefined;
  if (THEME_BY_ID.has(clean)) return clean;
  const underscored = clean.replace(/[\s-]+/g, "_");
  if (THEME_BY_ID.has(underscored)) return underscored;
  const dashed = clean.replace(/[\s_]+/g, "-");
  if (ALIAS_MAP[clean]) return ALIAS_MAP[clean];
  if (ALIAS_MAP[dashed]) return ALIAS_MAP[dashed];
  if (ALIAS_MAP[underscored]) return ALIAS_MAP[underscored];
  // Fuzzy substring match on theme name or id for natural voice requests ("Swiss style", "blueprint theme")
  for (const theme of VISUAL_THEMES) {
    const tName = theme.name.toLowerCase();
    const tShort = theme.shortName.toLowerCase();
    if (clean.includes(tName) || clean.includes(tShort) || clean.includes(theme.id.replace(/_/g, " "))) {
      return theme.id;
    }
  }
  return undefined;
}

export function getVisualThemeById(raw?: string | null): VisualThemeDefinition | undefined {
  const id = normalizeVisualThemeId(raw);
  return id ? THEME_BY_ID.get(id) : undefined;
}

export function defaultVisualThemeForStyle(style: ReportStyle): VisualThemeDefinition {
  const id = STYLE_DEFAULT_THEME[style] || "editorial_magazine";
  return THEME_BY_ID.get(id)!;
}

/**
 * Resolves an explicit visualThemeId if provided, otherwise derives a default theme
 * from the base ReportStyle.
 */
export function resolveVisualTheme(
  visualThemeId?: string | null,
  fallbackStyle: ReportStyle = "editorial",
): VisualThemeDefinition {
  return getVisualThemeById(visualThemeId) || defaultVisualThemeForStyle(fallbackStyle);
}

export function listVisualThemeSummaries() {
  return VISUAL_THEMES.map(t => ({
    id: t.id,
    name: t.name,
    shortName: t.shortName,
    category: t.category,
    tagline: t.tagline,
    isDark: t.isDark,
    baseStyle: t.baseStyle,
    canvasBgHex: t.canvasBgHex,
    surfaceBgHex: t.surfaceBgHex,
    darkBgHex: t.darkBgHex,
    accentHex: t.accentHex,
    secondaryHex: t.secondaryHex,
    iconName: t.iconName,
  }));
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  assert.equal(VISUAL_THEMES.length, 21);
  assert.equal(new Set(VISUAL_THEMES.map(t => t.id)).size, 21);
  assert.equal(normalizeVisualThemeId("swiss-modernism"), "swiss_modernism");
  assert.equal(normalizeVisualThemeId("tufte"), "tufte_evidence");
  assert.equal(normalizeVisualThemeId("crispy"), "tufte_evidence");
  assert.equal(normalizeVisualThemeId("Crispy"), "tufte_evidence");
  assert.equal(normalizeVisualThemeId("Edward Tufte"), "tufte_evidence");
  assert.equal(resolveVisualTheme(undefined, "tufte").id, "tufte_evidence");
  assert.equal(normalizeVisualThemeId("Isometric 3D"), "isometric_3d");
  assert.equal(normalizeVisualThemeId("vintage blueprint"), "vintage_blueprint");
  assert.equal(normalizeVisualThemeId("eclipse"), "eclipse_dark");
  assert.equal(normalizeVisualThemeId("risograph"), "risograph_print");
  assert.equal(normalizeVisualThemeId("unknown_nonsense"), undefined);
  assert.equal(resolveVisualTheme(undefined, "consulting").id, "executive_summary");
  assert.equal(resolveVisualTheme("cyber-galactic", "editorial").isDark, true);
  assert.equal(listVisualThemeSummaries().length, 21);
  console.log(`visual-themes self-check ✓ (${VISUAL_THEMES.length} curated themes across 5 categories)`);
}
