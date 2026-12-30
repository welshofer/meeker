// Verified CHEM 110 reference engine for Meeker Tutorial Studio:
// 1. Complete 118-element IUPAC periodic table, 28 polyatomic ions, solubility rules,
//    strong acids & bases, 13 VSEPR geometries (SN 2-6), and fundamental constants
// 2. Deterministic chemical formula & hydrate molar mass calculator
// 3. Zero-JS CSP-safe HTML5 collapsible reference sheet (<details class="tut-chem-ref">)
// 4. Compact XeLaTeX exam cram sheet reference appendix (booktabs / tabularx / \ce{})
// 5. Python verification preamble (ATOMIC_MASS, molar_mass, sigfigs)
// Self-check: tsx src/services/chemistry-reference.ts
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";

// ---- 1. Verified IUPAC Periodic Table (Z = 1 through Z = 118) --------------

export interface ElementEntry {
  z: number;
  symbol: string;
  name: string;
  atomicMass: number;
  group: number;
  period: number;
  category: string;
}

export const PERIODIC_TABLE: ReadonlyArray<ElementEntry> = [
  { z: 1, symbol: "H", name: "Hydrogen", atomicMass: 1.008, group: 1, period: 1, category: "nonmetal" },
  { z: 2, symbol: "He", name: "Helium", atomicMass: 4.0026, group: 18, period: 1, category: "noble_gas" },

  { z: 3, symbol: "Li", name: "Lithium", atomicMass: 6.94, group: 1, period: 2, category: "alkali_metal" },
  { z: 4, symbol: "Be", name: "Beryllium", atomicMass: 9.0122, group: 2, period: 2, category: "alkaline_earth" },
  { z: 5, symbol: "B", name: "Boron", atomicMass: 10.81, group: 13, period: 2, category: "metalloid" },
  { z: 6, symbol: "C", name: "Carbon", atomicMass: 12.011, group: 14, period: 2, category: "nonmetal" },
  { z: 7, symbol: "N", name: "Nitrogen", atomicMass: 14.007, group: 15, period: 2, category: "nonmetal" },
  { z: 8, symbol: "O", name: "Oxygen", atomicMass: 15.999, group: 16, period: 2, category: "nonmetal" },
  { z: 9, symbol: "F", name: "Fluorine", atomicMass: 18.998, group: 17, period: 2, category: "halogen" },
  { z: 10, symbol: "Ne", name: "Neon", atomicMass: 20.180, group: 18, period: 2, category: "noble_gas" },

  { z: 11, symbol: "Na", name: "Sodium", atomicMass: 22.990, group: 1, period: 3, category: "alkali_metal" },
  { z: 12, symbol: "Mg", name: "Magnesium", atomicMass: 24.305, group: 2, period: 3, category: "alkaline_earth" },
  { z: 13, symbol: "Al", name: "Aluminum", atomicMass: 26.982, group: 13, period: 3, category: "post_transition" },
  { z: 14, symbol: "Si", name: "Silicon", atomicMass: 28.085, group: 14, period: 3, category: "metalloid" },
  { z: 15, symbol: "P", name: "Phosphorus", atomicMass: 30.974, group: 15, period: 3, category: "nonmetal" },
  { z: 16, symbol: "S", name: "Sulfur", atomicMass: 32.06, group: 16, period: 3, category: "nonmetal" },
  { z: 17, symbol: "Cl", name: "Chlorine", atomicMass: 35.45, group: 17, period: 3, category: "halogen" },
  { z: 18, symbol: "Ar", name: "Argon", atomicMass: 39.948, group: 18, period: 3, category: "noble_gas" },

  { z: 19, symbol: "K", name: "Potassium", atomicMass: 39.098, group: 1, period: 4, category: "alkali_metal" },
  { z: 20, symbol: "Ca", name: "Calcium", atomicMass: 40.078, group: 2, period: 4, category: "alkaline_earth" },
  { z: 21, symbol: "Sc", name: "Scandium", atomicMass: 44.956, group: 3, period: 4, category: "transition_metal" },
  { z: 22, symbol: "Ti", name: "Titanium", atomicMass: 47.867, group: 4, period: 4, category: "transition_metal" },
  { z: 23, symbol: "V", name: "Vanadium", atomicMass: 50.942, group: 5, period: 4, category: "transition_metal" },
  { z: 24, symbol: "Cr", name: "Chromium", atomicMass: 51.996, group: 6, period: 4, category: "transition_metal" },
  { z: 25, symbol: "Mn", name: "Manganese", atomicMass: 54.938, group: 7, period: 4, category: "transition_metal" },
  { z: 26, symbol: "Fe", name: "Iron", atomicMass: 55.845, group: 8, period: 4, category: "transition_metal" },
  { z: 27, symbol: "Co", name: "Cobalt", atomicMass: 58.933, group: 9, period: 4, category: "transition_metal" },
  { z: 28, symbol: "Ni", name: "Nickel", atomicMass: 58.693, group: 10, period: 4, category: "transition_metal" },
  { z: 29, symbol: "Cu", name: "Copper", atomicMass: 63.546, group: 11, period: 4, category: "transition_metal" },
  { z: 30, symbol: "Zn", name: "Zinc", atomicMass: 65.38, group: 12, period: 4, category: "transition_metal" },
  { z: 31, symbol: "Ga", name: "Gallium", atomicMass: 69.723, group: 13, period: 4, category: "post_transition" },
  { z: 32, symbol: "Ge", name: "Germanium", atomicMass: 72.630, group: 14, period: 4, category: "metalloid" },
  { z: 33, symbol: "As", name: "Arsenic", atomicMass: 74.922, group: 15, period: 4, category: "metalloid" },
  { z: 34, symbol: "Se", name: "Selenium", atomicMass: 78.971, group: 16, period: 4, category: "nonmetal" },
  { z: 35, symbol: "Br", name: "Bromine", atomicMass: 79.904, group: 17, period: 4, category: "halogen" },
  { z: 36, symbol: "Kr", name: "Krypton", atomicMass: 83.798, group: 18, period: 4, category: "noble_gas" },

  { z: 37, symbol: "Rb", name: "Rubidium", atomicMass: 85.468, group: 1, period: 5, category: "alkali_metal" },
  { z: 38, symbol: "Sr", name: "Strontium", atomicMass: 87.62, group: 2, period: 5, category: "alkaline_earth" },
  { z: 39, symbol: "Y", name: "Yttrium", atomicMass: 88.906, group: 3, period: 5, category: "transition_metal" },
  { z: 40, symbol: "Zr", name: "Zirconium", atomicMass: 91.224, group: 4, period: 5, category: "transition_metal" },
  { z: 41, symbol: "Nb", name: "Niobium", atomicMass: 92.906, group: 5, period: 5, category: "transition_metal" },
  { z: 42, symbol: "Mo", name: "Molybdenum", atomicMass: 95.95, group: 6, period: 5, category: "transition_metal" },
  { z: 43, symbol: "Tc", name: "Technetium", atomicMass: 98, group: 7, period: 5, category: "transition_metal" },
  { z: 44, symbol: "Ru", name: "Ruthenium", atomicMass: 101.07, group: 8, period: 5, category: "transition_metal" },
  { z: 45, symbol: "Rh", name: "Rhodium", atomicMass: 102.91, group: 9, period: 5, category: "transition_metal" },
  { z: 46, symbol: "Pd", name: "Palladium", atomicMass: 106.42, group: 10, period: 5, category: "transition_metal" },
  { z: 47, symbol: "Ag", name: "Silver", atomicMass: 107.87, group: 11, period: 5, category: "transition_metal" },
  { z: 48, symbol: "Cd", name: "Cadmium", atomicMass: 112.41, group: 12, period: 5, category: "transition_metal" },
  { z: 49, symbol: "In", name: "Indium", atomicMass: 114.82, group: 13, period: 5, category: "post_transition" },
  { z: 50, symbol: "Sn", name: "Tin", atomicMass: 118.71, group: 14, period: 5, category: "post_transition" },
  { z: 51, symbol: "Sb", name: "Antimony", atomicMass: 121.76, group: 15, period: 5, category: "metalloid" },
  { z: 52, symbol: "Te", name: "Tellurium", atomicMass: 127.60, group: 16, period: 5, category: "metalloid" },
  { z: 53, symbol: "I", name: "Iodine", atomicMass: 126.90, group: 17, period: 5, category: "halogen" },
  { z: 54, symbol: "Xe", name: "Xenon", atomicMass: 131.29, group: 18, period: 5, category: "noble_gas" },

  { z: 55, symbol: "Cs", name: "Cesium", atomicMass: 132.91, group: 1, period: 6, category: "alkali_metal" },
  { z: 56, symbol: "Ba", name: "Barium", atomicMass: 137.33, group: 2, period: 6, category: "alkaline_earth" },
  { z: 57, symbol: "La", name: "Lanthanum", atomicMass: 138.91, group: 3, period: 6, category: "lanthanide" },
  { z: 58, symbol: "Ce", name: "Cerium", atomicMass: 140.12, group: 3, period: 6, category: "lanthanide" },
  { z: 59, symbol: "Pr", name: "Praseodymium", atomicMass: 140.91, group: 3, period: 6, category: "lanthanide" },
  { z: 60, symbol: "Nd", name: "Neodymium", atomicMass: 144.24, group: 3, period: 6, category: "lanthanide" },
  { z: 61, symbol: "Pm", name: "Promethium", atomicMass: 145, group: 3, period: 6, category: "lanthanide" },
  { z: 62, symbol: "Sm", name: "Samarium", atomicMass: 150.36, group: 3, period: 6, category: "lanthanide" },
  { z: 63, symbol: "Eu", name: "Europium", atomicMass: 151.96, group: 3, period: 6, category: "lanthanide" },
  { z: 64, symbol: "Gd", name: "Gadolinium", atomicMass: 157.25, group: 3, period: 6, category: "lanthanide" },
  { z: 65, symbol: "Tb", name: "Terbium", atomicMass: 158.93, group: 3, period: 6, category: "lanthanide" },
  { z: 66, symbol: "Dy", name: "Dysprosium", atomicMass: 162.50, group: 3, period: 6, category: "lanthanide" },
  { z: 67, symbol: "Ho", name: "Holmium", atomicMass: 164.93, group: 3, period: 6, category: "lanthanide" },
  { z: 68, symbol: "Er", name: "Erbium", atomicMass: 167.26, group: 3, period: 6, category: "lanthanide" },
  { z: 69, symbol: "Tm", name: "Thulium", atomicMass: 168.93, group: 3, period: 6, category: "lanthanide" },
  { z: 70, symbol: "Yb", name: "Ytterbium", atomicMass: 173.05, group: 3, period: 6, category: "lanthanide" },
  { z: 71, symbol: "Lu", name: "Lutetium", atomicMass: 174.97, group: 3, period: 6, category: "lanthanide" },
  { z: 72, symbol: "Hf", name: "Hafnium", atomicMass: 178.49, group: 4, period: 6, category: "transition_metal" },
  { z: 73, symbol: "Ta", name: "Tantalum", atomicMass: 180.95, group: 5, period: 6, category: "transition_metal" },
  { z: 74, symbol: "W", name: "Tungsten", atomicMass: 183.84, group: 6, period: 6, category: "transition_metal" },
  { z: 75, symbol: "Re", name: "Rhenium", atomicMass: 186.21, group: 7, period: 6, category: "transition_metal" },
  { z: 76, symbol: "Os", name: "Osmium", atomicMass: 190.23, group: 8, period: 6, category: "transition_metal" },
  { z: 77, symbol: "Ir", name: "Iridium", atomicMass: 192.22, group: 9, period: 6, category: "transition_metal" },
  { z: 78, symbol: "Pt", name: "Platinum", atomicMass: 195.08, group: 10, period: 6, category: "transition_metal" },
  { z: 79, symbol: "Au", name: "Gold", atomicMass: 196.97, group: 11, period: 6, category: "transition_metal" },
  { z: 80, symbol: "Hg", name: "Mercury", atomicMass: 200.59, group: 12, period: 6, category: "transition_metal" },
  { z: 81, symbol: "Tl", name: "Thallium", atomicMass: 204.38, group: 13, period: 6, category: "post_transition" },
  { z: 82, symbol: "Pb", name: "Lead", atomicMass: 207.2, group: 14, period: 6, category: "post_transition" },
  { z: 83, symbol: "Bi", name: "Bismuth", atomicMass: 208.98, group: 15, period: 6, category: "post_transition" },
  { z: 84, symbol: "Po", name: "Polonium", atomicMass: 209, group: 16, period: 6, category: "post_transition" },
  { z: 85, symbol: "At", name: "Astatine", atomicMass: 210, group: 17, period: 6, category: "metalloid" },
  { z: 86, symbol: "Rn", name: "Radon", atomicMass: 222, group: 18, period: 6, category: "noble_gas" },

  { z: 87, symbol: "Fr", name: "Francium", atomicMass: 223, group: 1, period: 7, category: "alkali_metal" },
  { z: 88, symbol: "Ra", name: "Radium", atomicMass: 226, group: 2, period: 7, category: "alkaline_earth" },
  { z: 89, symbol: "Ac", name: "Actinium", atomicMass: 227, group: 3, period: 7, category: "actinide" },
  { z: 90, symbol: "Th", name: "Thorium", atomicMass: 232.04, group: 3, period: 7, category: "actinide" },
  { z: 91, symbol: "Pa", name: "Protactinium", atomicMass: 231.04, group: 3, period: 7, category: "actinide" },
  { z: 92, symbol: "U", name: "Uranium", atomicMass: 238.03, group: 3, period: 7, category: "actinide" },
  { z: 93, symbol: "Np", name: "Neptunium", atomicMass: 237, group: 3, period: 7, category: "actinide" },
  { z: 94, symbol: "Pu", name: "Plutonium", atomicMass: 244, group: 3, period: 7, category: "actinide" },
  { z: 95, symbol: "Am", name: "Americium", atomicMass: 243, group: 3, period: 7, category: "actinide" },
  { z: 96, symbol: "Cm", name: "Curium", atomicMass: 247, group: 3, period: 7, category: "actinide" },
  { z: 97, symbol: "Bk", name: "Berkelium", atomicMass: 247, group: 3, period: 7, category: "actinide" },
  { z: 98, symbol: "Cf", name: "Californium", atomicMass: 251, group: 3, period: 7, category: "actinide" },
  { z: 99, symbol: "Es", name: "Einsteinium", atomicMass: 252, group: 3, period: 7, category: "actinide" },
  { z: 100, symbol: "Fm", name: "Fermium", atomicMass: 257, group: 3, period: 7, category: "actinide" },
  { z: 101, symbol: "Md", name: "Mendelevium", atomicMass: 258, group: 3, period: 7, category: "actinide" },
  { z: 102, symbol: "No", name: "Nobelium", atomicMass: 259, group: 3, period: 7, category: "actinide" },
  { z: 103, symbol: "Lr", name: "Lawrencium", atomicMass: 266, group: 3, period: 7, category: "actinide" },
  { z: 104, symbol: "Rf", name: "Rutherfordium", atomicMass: 267, group: 4, period: 7, category: "transition_metal" },
  { z: 105, symbol: "Db", name: "Dubnium", atomicMass: 268, group: 5, period: 7, category: "transition_metal" },
  { z: 106, symbol: "Sg", name: "Seaborgium", atomicMass: 269, group: 6, period: 7, category: "transition_metal" },
  { z: 107, symbol: "Bh", name: "Bohrium", atomicMass: 270, group: 7, period: 7, category: "transition_metal" },
  { z: 108, symbol: "Hs", name: "Hassium", atomicMass: 277, group: 8, period: 7, category: "transition_metal" },
  { z: 109, symbol: "Mt", name: "Meitnerium", atomicMass: 278, group: 9, period: 7, category: "transition_metal" },
  { z: 110, symbol: "Ds", name: "Darmstadtium", atomicMass: 281, group: 10, period: 7, category: "transition_metal" },
  { z: 111, symbol: "Rg", name: "Roentgenium", atomicMass: 282, group: 11, period: 7, category: "transition_metal" },
  { z: 112, symbol: "Cn", name: "Copernicium", atomicMass: 285, group: 12, period: 7, category: "transition_metal" },
  { z: 113, symbol: "Nh", name: "Nihonium", atomicMass: 286, group: 13, period: 7, category: "post_transition" },
  { z: 114, symbol: "Fl", name: "Flerovium", atomicMass: 289, group: 14, period: 7, category: "post_transition" },
  { z: 115, symbol: "Mc", name: "Moscovium", atomicMass: 290, group: 15, period: 7, category: "post_transition" },
  { z: 116, symbol: "Lv", name: "Livermorium", atomicMass: 293, group: 16, period: 7, category: "post_transition" },
  { z: 117, symbol: "Ts", name: "Tennessine", atomicMass: 294, group: 17, period: 7, category: "halogen" },
  { z: 118, symbol: "Og", name: "Oganesson", atomicMass: 294, group: 18, period: 7, category: "noble_gas" },
];

const ELEMENT_BY_SYMBOL = new Map<string, ElementEntry>(
  PERIODIC_TABLE.map(el => [el.symbol, el]),
);

// ---- 2. Standard General Chemistry Polyatomic Ions (28) --------------------

export const POLYATOMIC_IONS: ReadonlyArray<{
  name: string;
  formula: string;
  latex: string;
  charge: string;
  category: string;
}> = [
  { name: "Ammonium", formula: "NH4+", latex: "\\ce{NH4+}", charge: "+1", category: "cation" },
  { name: "Hydronium", formula: "H3O+", latex: "\\ce{H3O+}", charge: "+1", category: "cation" },
  { name: "Hydroxide", formula: "OH-", latex: "\\ce{OH-}", charge: "-1", category: "oxyanion" },
  { name: "Nitrate", formula: "NO3-", latex: "\\ce{NO3-}", charge: "-1", category: "nitrogen" },
  { name: "Nitrite", formula: "NO2-", latex: "\\ce{NO2-}", charge: "-1", category: "nitrogen" },
  { name: "Sulfate", formula: "SO4^2-", latex: "\\ce{SO4^2-}", charge: "-2", category: "sulfur" },
  { name: "Sulfite", formula: "SO3^2-", latex: "\\ce{SO3^2-}", charge: "-2", category: "sulfur" },
  { name: "Hydrogen sulfate (Bisulfate)", formula: "HSO4-", latex: "\\ce{HSO4-}", charge: "-1", category: "sulfur" },
  { name: "Carbonate", formula: "CO3^2-", latex: "\\ce{CO3^2-}", charge: "-2", category: "carbon" },
  { name: "Bicarbonate (Hydrogen carbonate)", formula: "HCO3-", latex: "\\ce{HCO3-}", charge: "-1", category: "carbon" },
  { name: "Phosphate", formula: "PO4^3-", latex: "\\ce{PO4^3-}", charge: "-3", category: "phosphorus" },
  { name: "Hydrogen phosphate", formula: "HPO4^2-", latex: "\\ce{HPO4^2-}", charge: "-2", category: "phosphorus" },
  { name: "Dihydrogen phosphate", formula: "H2PO4-", latex: "\\ce{H2PO4-}", charge: "-1", category: "phosphorus" },
  { name: "Acetate", formula: "C2H3O2- / CH3COO-", latex: "\\ce{C2H3O2-}", charge: "-1", category: "organic" },
  { name: "Cyanide", formula: "CN-", latex: "\\ce{CN-}", charge: "-1", category: "carbon" },
  { name: "Permanganate", formula: "MnO4-", latex: "\\ce{MnO4-}", charge: "-1", category: "transition_metal" },
  { name: "Chromate", formula: "CrO4^2-", latex: "\\ce{CrO4^2-}", charge: "-2", category: "transition_metal" },
  { name: "Dichromate", formula: "Cr2O7^2-", latex: "\\ce{Cr2O7^2-}", charge: "-2", category: "transition_metal" },
  { name: "Perchlorate", formula: "ClO4-", latex: "\\ce{ClO4-}", charge: "-1", category: "halogen" },
  { name: "Chlorate", formula: "ClO3-", latex: "\\ce{ClO3-}", charge: "-1", category: "halogen" },
  { name: "Chlorite", formula: "ClO2-", latex: "\\ce{ClO2-}", charge: "-1", category: "halogen" },
  { name: "Hypochlorite", formula: "ClO-", latex: "\\ce{ClO-}", charge: "-1", category: "halogen" },
  { name: "Oxalate", formula: "C2O4^2-", latex: "\\ce{C2O4^2-}", charge: "-2", category: "organic" },
  { name: "Peroxide", formula: "O2^2-", latex: "\\ce{O2^2-}", charge: "-2", category: "oxyanion" },
  { name: "Thiosulfate", formula: "S2O3^2-", latex: "\\ce{S2O3^2-}", charge: "-2", category: "sulfur" },
  { name: "Thiocyanate", formula: "SCN-", latex: "\\ce{SCN-}", charge: "-1", category: "sulfur" },
  { name: "Phosphite", formula: "PO3^3-", latex: "\\ce{PO3^3-}", charge: "-3", category: "phosphorus" },
  { name: "Bromate", formula: "BrO3-", latex: "\\ce{BrO3-}", charge: "-1", category: "halogen" },
];

// ---- 3. Aqueous Solubility Rules (CHEM 110) --------------------------------

export const SOLUBILITY_RULES: ReadonlyArray<{
  rule: string;
  soluble: boolean;
  exceptions: string;
}> = [
  {
    rule: "Group 1A cations (Li+, Na+, K+, Rb+, Cs+) and ammonium (NH4+) salts",
    soluble: true,
    exceptions: "None",
  },
  {
    rule: "Nitrates (NO3-), acetates (C2H3O2- / CH3COO-), and perchlorates (ClO4-)",
    soluble: true,
    exceptions: "None (AgC2H3O2 is slightly soluble)",
  },
  {
    rule: "Halides (Cl-, Br-, I-)",
    soluble: true,
    exceptions: "Ag+, Pb2+, and Hg2^2+ (insoluble)",
  },
  {
    rule: "Sulfates (SO4^2-)",
    soluble: true,
    exceptions: "Ba2+, Sr2+, Pb2+ (insoluble); Ca2+, Ag+, Hg2^2+ (slightly soluble)",
  },
  {
    rule: "Carbonates (CO3^2-) and phosphates (PO4^3-)",
    soluble: false,
    exceptions: "Group 1A cations and NH4+ (soluble)",
  },
  {
    rule: "Sulfides (S^2-)",
    soluble: false,
    exceptions: "Group 1A cations, NH4+, and Ca2+, Sr2+, Ba2+ (soluble)",
  },
  {
    rule: "Hydroxides (OH-)",
    soluble: false,
    exceptions: "Group 1A cations, NH4+, Ba2+, Sr2+ (soluble); Ca(OH)2 (slightly soluble)",
  },
];

// ---- 4. Strong Acids & Strong Bases ----------------------------------------

export const STRONG_ACIDS_BASES: { strongAcids: string[]; strongBases: string[] } = {
  strongAcids: ["HCl", "HBr", "HI", "HNO3", "HClO3", "HClO4", "H2SO4"],
  strongBases: ["LiOH", "NaOH", "KOH", "RbOH", "CsOH", "Ca(OH)2", "Sr(OH)2", "Ba(OH)2"],
};

// ---- 5. VSEPR Molecular Geometries (Steric Numbers 2–6, all 13 shapes) -----

export const VSEPR_GEOMETRIES: ReadonlyArray<{
  stericNumber: number;
  bondingPairs: number;
  lonePairs: number;
  electronGeometry: string;
  molecularGeometry: string;
  bondAngle: string;
  hybridization: string;
  example: string;
}> = [
  { stericNumber: 2, bondingPairs: 2, lonePairs: 0, electronGeometry: "Linear", molecularGeometry: "Linear", bondAngle: "180°", hybridization: "sp", example: "CO2, BeCl2" },
  { stericNumber: 3, bondingPairs: 3, lonePairs: 0, electronGeometry: "Trigonal Planar", molecularGeometry: "Trigonal Planar", bondAngle: "120°", hybridization: "sp2", example: "BF3, SO3" },
  { stericNumber: 3, bondingPairs: 2, lonePairs: 1, electronGeometry: "Trigonal Planar", molecularGeometry: "Bent", bondAngle: "<120° (~119°)", hybridization: "sp2", example: "SO2, O3" },
  { stericNumber: 4, bondingPairs: 4, lonePairs: 0, electronGeometry: "Tetrahedral", molecularGeometry: "Tetrahedral", bondAngle: "109.5°", hybridization: "sp3", example: "CH4, NH4+" },
  { stericNumber: 4, bondingPairs: 3, lonePairs: 1, electronGeometry: "Tetrahedral", molecularGeometry: "Trigonal Pyramidal", bondAngle: "~107°", hybridization: "sp3", example: "NH3, PCl3" },
  { stericNumber: 4, bondingPairs: 2, lonePairs: 2, electronGeometry: "Tetrahedral", molecularGeometry: "Bent", bondAngle: "~104.5°", hybridization: "sp3", example: "H2O, OF2" },
  { stericNumber: 5, bondingPairs: 5, lonePairs: 0, electronGeometry: "Trigonal Bipyramidal", molecularGeometry: "Trigonal Bipyramidal", bondAngle: "90°, 120°", hybridization: "sp3d", example: "PCl5" },
  { stericNumber: 5, bondingPairs: 4, lonePairs: 1, electronGeometry: "Trigonal Bipyramidal", molecularGeometry: "Seesaw", bondAngle: "<90°, <120°", hybridization: "sp3d", example: "SF4" },
  { stericNumber: 5, bondingPairs: 3, lonePairs: 2, electronGeometry: "Trigonal Bipyramidal", molecularGeometry: "T-shaped", bondAngle: "<90°", hybridization: "sp3d", example: "ClF3" },
  { stericNumber: 5, bondingPairs: 2, lonePairs: 3, electronGeometry: "Trigonal Bipyramidal", molecularGeometry: "Linear", bondAngle: "180°", hybridization: "sp3d", example: "XeF2, I3-" },
  { stericNumber: 6, bondingPairs: 6, lonePairs: 0, electronGeometry: "Octahedral", molecularGeometry: "Octahedral", bondAngle: "90°", hybridization: "sp3d2", example: "SF6" },
  { stericNumber: 6, bondingPairs: 5, lonePairs: 1, electronGeometry: "Octahedral", molecularGeometry: "Square Pyramidal", bondAngle: "<90° (~89°)", hybridization: "sp3d2", example: "BrF5" },
  { stericNumber: 6, bondingPairs: 4, lonePairs: 2, electronGeometry: "Octahedral", molecularGeometry: "Square Planar", bondAngle: "90°", hybridization: "sp3d2", example: "XeF4" },
];

// ---- 6. Fundamental Physical & General Chemistry Constants -----------------

export const CHEM_CONSTANTS: ReadonlyArray<{
  name: string;
  symbol: string;
  value: string;
  units: string;
}> = [
  { name: "Avogadro's number", symbol: "N_A", value: "6.02214 × 10^23", units: "mol^-1" },
  { name: "Ideal gas constant (pressure-volume)", symbol: "R", value: "0.082057", units: "L·atm/(mol·K)" },
  { name: "Ideal gas constant (energy / SI)", symbol: "R", value: "8.3145", units: "J/(mol·K)" },
  { name: "Planck's constant", symbol: "h", value: "6.6261 × 10^-34", units: "J·s" },
  { name: "Speed of light in vacuum", symbol: "c", value: "2.9979 × 10^8", units: "m/s" },
  { name: "Rydberg constant (energy)", symbol: "R_H", value: "2.1799 × 10^-18", units: "J" },
  { name: "Specific heat of liquid water", symbol: "c_H2O", value: "4.184", units: "J/(g·°C)" },
  { name: "Standard Temperature & Pressure (STP)", symbol: "STP", value: "0 °C (273.15 K), 1 atm", units: "22.414 L/mol ideal gas" },
  { name: "Pressure conversions", symbol: "P", value: "1 atm = 760 torr = 760 mmHg = 101.325 kPa", units: "pressure" },
  { name: "Kelvin temperature offset", symbol: "T(K)", value: "T(°C) + 273.15", units: "K" },
];

// ---- 7. Deterministic Chemical Formula & Hydrate Molar Mass Parser ---------

const SUBSCRIPT_DIGITS_MAP: Record<string, string> = {
  "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4",
  "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9",
};

function sanitizeFormulaInput(raw: string): string {
  let s = String(raw || "").trim();
  if (!s || s.length > 200) return "";
  // Strip optional \ce{...} wrapper
  const ceMatch = s.match(/^\\ce\{([\s\S]+)\}$/);
  if (ceMatch) s = ceMatch[1].trim();
  // Convert Unicode subscript digits to ASCII
  s = s.replace(/[₀-₉]/g, ch => SUBSCRIPT_DIGITS_MAP[ch] ?? ch);
  // Remove whitespace
  s = s.replace(/\s+/g, "");
  // Strip trailing phase annotation (s), (l), (g), (aq)
  s = s.replace(/\((?:aq|s|l|g)\)$/i, "");
  // Strip trailing ionic charge annotations like ^{2+}, ^2-, ^+, ^-, +, -
  s = s.replace(/\^\{?[0-9]*[+-]\}?$/, "");
  s = s.replace(/[+-]+$/, "");
  return s;
}

function parseFormulaSegment(segment: string): Record<string, number> | null {
  if (!segment) return null;

  // Optional leading stoichiometric multiplier for hydrate segments (e.g. "5H2O" -> mult 5)
  let pos = 0;
  let leadingMult = 1;
  const leadMatch = segment.match(/^(\d+(?:\.\d+)?)/);
  if (leadMatch) {
    const parsed = Number(leadMatch[1]);
    if (!Number.isFinite(parsed) || parsed <= 0) return null;
    leadingMult = parsed;
    pos = leadMatch[1].length;
    if (pos >= segment.length) return null;
  }

  const stack: Array<{ counts: Record<string, number>; closeChar: string }> = [
    { counts: {}, closeChar: "" },
  ];

  const addCounts = (target: Record<string, number>, src: Record<string, number>, mult: number) => {
    for (const [el, cnt] of Object.entries(src)) {
      target[el] = (target[el] || 0) + cnt * mult;
    }
  };

  const readMultiplier = (): number => {
    const start = pos;
    let seenDot = false;
    while (pos < segment.length) {
      const ch = segment[pos];
      if (/[0-9]/.test(ch)) {
        pos++;
      } else if (ch === "." && !seenDot && pos + 1 < segment.length && /[0-9]/.test(segment[pos + 1])) {
        seenDot = true;
        pos++;
      } else {
        break;
      }
    }
    if (pos === start) return 1;
    const val = Number(segment.slice(start, pos));
    return Number.isFinite(val) && val > 0 ? val : Number.NaN;
  };

  while (pos < segment.length) {
    const ch = segment[pos];
    if (ch === "(" || ch === "[" || ch === "{") {
      const closeChar = ch === "(" ? ")" : ch === "[" ? "]" : "}";
      stack.push({ counts: {}, closeChar });
      pos++;
      continue;
    }
    if (ch === ")" || ch === "]" || ch === "}") {
      if (stack.length <= 1 || stack[stack.length - 1].closeChar !== ch) {
        return null;
      }
      const popped = stack.pop()!;
      if (Object.keys(popped.counts).length === 0) return null;
      pos++;
      const mult = readMultiplier();
      if (!Number.isFinite(mult)) return null;
      addCounts(stack[stack.length - 1].counts, popped.counts, mult);
      continue;
    }
    if (/[A-Z]/.test(ch)) {
      let sym = ch;
      pos++;
      if (pos < segment.length && /[a-z]/.test(segment[pos])) {
        sym += segment[pos];
        pos++;
      }
      if (!ELEMENT_BY_SYMBOL.has(sym)) {
        return null;
      }
      const mult = readMultiplier();
      if (!Number.isFinite(mult)) return null;
      const top = stack[stack.length - 1].counts;
      top[sym] = (top[sym] || 0) + mult;
      continue;
    }
    // Unexpected token
    return null;
  }

  if (stack.length !== 1) return null;
  const root = stack[0].counts;
  if (Object.keys(root).length === 0) return null;

  if (leadingMult !== 1) {
    const scaled: Record<string, number> = {};
    addCounts(scaled, root, leadingMult);
    return scaled;
  }
  return root;
}

/**
 * Deterministic chemical formula molar mass calculator.
 * Supports nested parentheses/brackets and hydrates (e.g. `Ca(NO3)2`, `CuSO4.5H2O`,
 * `CuSO4·5H2O`, `Fe2(SO4)3`, `Al2(CO3)3`, `K4[Fe(CN)6]`).
 */
export function calculateMolarMass(
  formula: string,
): { molarMass: number; composition: Record<string, number> } | null {
  const cleaned = sanitizeFormulaInput(formula);
  if (!cleaned) return null;

  // Split hydrate parts on dot/middot/bullet/asterisk (never splitting decimal numbers like 0.5H2O)
  const segments = cleaned.split(/(?<=[A-Za-z0-9)\]}])[.·•*](?=[0-9A-Z([{])/);
  if (segments.length === 0 || segments.length > 8) return null;

  const totalComposition: Record<string, number> = {};
  for (const seg of segments) {
    const parsed = parseFormulaSegment(seg);
    if (!parsed) return null;
    for (const [el, cnt] of Object.entries(parsed)) {
      totalComposition[el] = (totalComposition[el] || 0) + cnt;
    }
  }

  let totalMass = 0;
  for (const [sym, count] of Object.entries(totalComposition)) {
    const entry = ELEMENT_BY_SYMBOL.get(sym);
    if (!entry) return null;
    totalMass += entry.atomicMass * count;
  }

  if (!Number.isFinite(totalMass) || totalMass <= 0) return null;
  return {
    molarMass: Number(totalMass.toFixed(4)),
    composition: totalComposition,
  };
}

// ---- 8. Zero-JS CSP-Safe HTML5 Reference Sheet -----------------------------

function escapeHtml(raw: string): string {
  return String(raw || "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function formatFormulaHtml(raw: string): string {
  // Formats simple ASCII chemistry formulas like "SO4^2-", "Ca(OH)2", "NH4+", "sp3d2" into semantic HTML
  const parts = raw.split(/(\s*\/\s*|\s*,\s*)/);
  return parts
    .map((part, idx) => {
      if (idx % 2 === 1) return escapeHtml(part);
      let s = escapeHtml(part);
      // Explicit caret superscripts (e.g. ^2-, ^3+, ^-1, ^23)
      s = s.replace(/\^([0-9]*[+-]|[+-]?[0-9]+)/g, (_m, sup: string) => `<sup>${sup.replace(/-/g, "−")}</sup>`);
      // Trailing single charge without caret (e.g. NH4+, OH-, ClO4-, BrO3-)
      s = s.replace(/([A-Za-z0-9)])([+-])$/g, (_m, lhs: string, chg: string) => `${lhs}<sup>${chg === "-" ? "−" : "+"}</sup>`);
      // Hybridization exponents (sp2, sp3, sp3d, sp3d2)
      if (/^sp[0-9]/.test(part)) {
        return escapeHtml(part)
          .replace(/p([23])/g, "p<sup>$1</sup>")
          .replace(/d([2])/g, "d<sup>$1</sup>");
      }
      // Subscript digits immediately following element symbol or closing paren
      s = s.replace(/([A-Za-z)])(\d+)/g, "$1<sub>$2</sub>");
      return s;
    })
    .join("");
}

function formatProseWithFormulasHtml(raw: string): string {
  // Escape first, then promote formula tokens like NH4+, Pb2+, SO4^2-, Hg2^2+, Ca(OH)2 cleanly
  return escapeHtml(raw)
    // Explicit caret charge: SO4^2-, CO3^2-, PO4^3-, Hg2^2+, S^2-
    .replace(/([A-Z][A-Za-z0-9()]*)\^(\d*[+-])/g, (_m, base: string, chg: string) => {
      const subbed = base.replace(/([A-Za-z)])(\d+)/g, "$1<sub>$2</sub>");
      return `${subbed}<sup>${chg.replace(/-/g, "−")}</sup>`;
    })
    // Single-element multivalent ions without caret: Pb2+, Ba2+, Sr2+, Ca2+, Fe3+
    .replace(/\b([A-Z][a-z]?)([2-4][+-])(?=$|[\s,;)])/g, (_m, sym: string, chg: string) => {
      return `${sym}<sup>${chg.replace(/-/g, "−")}</sup>`;
    })
    // Unit-charge monatomic or polyatomic ions: Li+, Ag+, Cl-, NH4+, NO3-, C2H3O2-, CH3COO-, ClO4-, OH-
    .replace(/\b([A-Z][A-Za-z0-9]*)([+-])(?=$|[\s,;)])/g, (_m, base: string, chg: string) => {
      const subbed = base.replace(/([A-Za-z)])(\d+)/g, "$1<sub>$2</sub>");
      return `${subbed}<sup>${chg === "-" ? "−" : "+"}</sup>`;
    })
    // Neutral formulas with parentheses or subscripts: Ca(OH)2, AgC2H3O2
    .replace(/\b(Ca\(OH\)2|AgC2H3O2)\b/g, m => m.replace(/([A-Za-z)])(\d+)/g, "$1<sub>$2</sub>"));
}

function formatConstantValueHtml(raw: string): string {
  return escapeHtml(raw).replace(/\^([+-]?\d+)/g, (_m, exp: string) => `<sup>${exp.replace(/-/g, "−")}</sup>`);
}

function formatConstantSymbolHtml(raw: string): string {
  return escapeHtml(raw)
    .replace(/_([A-Za-z0-9]+)/g, (_m, sub: string) => `<sub>${sub.replace(/([A-Za-z])(\d+)/g, "$1$2")}</sub>`);
}

const HIGH_FREQ_CHEM110_SYMBOLS = [
  "H", "He", "Li", "Be", "B", "C", "N", "O", "F", "Ne",
  "Na", "Mg", "Al", "Si", "P", "S", "Cl", "Ar", "K", "Ca",
  "Cr", "Mn", "Fe", "Co", "Ni", "Cu", "Zn", "Br", "Ag", "Sn",
  "I", "Ba", "Pt", "Au", "Hg", "Pb",
] as const;

export function renderChemistryReferenceHtml(): string {
  // Build full 18-column Periodic Table (periods 1-7 + lanthanides/actinides rows)
  const mainGrid = new Map<string, ElementEntry>();
  const lanthanides: ElementEntry[] = [];
  const actinides: ElementEntry[] = [];
  for (const el of PERIODIC_TABLE) {
    if (el.z >= 57 && el.z <= 71) {
      lanthanides.push(el);
    } else if (el.z >= 89 && el.z <= 103) {
      actinides.push(el);
    } else {
      mainGrid.set(`${el.period}:${el.group}`, el);
    }
  }

  const renderElementCell = (el: ElementEntry): string => {
    const massTxt = Number.isInteger(el.atomicMass) ? `(${el.atomicMass})` : String(el.atomicMass);
    return `<div class="tut-chem-el tut-chem-cat-${escapeHtml(el.category)}" title="${escapeHtml(`${el.name} (Z=${el.z}, ${el.atomicMass} g/mol)`)}"><span class="tut-chem-el-z">${el.z}</span><strong class="tut-chem-el-sym">${escapeHtml(el.symbol)}</strong><span class="tut-chem-el-m">${escapeHtml(massTxt)}</span></div>`;
  };

  const ptableCells: string[] = [];
  for (let period = 1; period <= 7; period++) {
    for (let group = 1; group <= 18; group++) {
      if (period === 6 && group === 3) {
        ptableCells.push(`<div class="tut-chem-el tut-chem-el-marker"><span>57–71</span><strong>La–Lu</strong></div>`);
        continue;
      }
      if (period === 7 && group === 3) {
        ptableCells.push(`<div class="tut-chem-el tut-chem-el-marker"><span>89–103</span><strong>Ac–Lr</strong></div>`);
        continue;
      }
      const el = mainGrid.get(`${period}:${group}`);
      ptableCells.push(el ? renderElementCell(el) : `<div class="tut-chem-el-empty" aria-hidden="true"></div>`);
    }
  }

  const fBlockRow = (label: string, items: ElementEntry[]): string =>
    `<div class="tut-chem-fblock-row"><div class="tut-chem-fblock-lbl">${escapeHtml(label)}</div>${items.map(renderElementCell).join("")}</div>`;

  const quickMassChips = HIGH_FREQ_CHEM110_SYMBOLS.map(sym => {
    const el = ELEMENT_BY_SYMBOL.get(sym)!;
    return `<span class="tut-chem-mass-chip"><strong>${escapeHtml(el.symbol)}</strong> ${escapeHtml(String(el.atomicMass))}</span>`;
  }).join("");

  const polyRows = POLYATOMIC_IONS.map(
    ion =>
      `<tr><td>${escapeHtml(ion.name)}</td><td class="tut-chem-formula">${formatFormulaHtml(ion.formula)}</td><td class="tut-chem-chg">${escapeHtml(ion.charge.replace(/-/g, "−"))}</td></tr>`,
  ).join("");

  const solRows = SOLUBILITY_RULES.map(
    r =>
      `<tr><td><span class="tut-chem-pill ${r.soluble ? "tut-chem-pill-sol" : "tut-chem-pill-insol"}">${r.soluble ? "Soluble" : "Insoluble"}</span></td><td>${formatProseWithFormulasHtml(r.rule)}</td><td>${formatProseWithFormulasHtml(r.exceptions)}</td></tr>`,
  ).join("");

  const acidPills = STRONG_ACIDS_BASES.strongAcids
    .map(a => `<span class="tut-chem-pill tut-chem-pill-acid">${formatFormulaHtml(a)}</span>`)
    .join(" ");
  const basePills = STRONG_ACIDS_BASES.strongBases
    .map(b => `<span class="tut-chem-pill tut-chem-pill-base">${formatFormulaHtml(b)}</span>`)
    .join(" ");

  const vseprRows = VSEPR_GEOMETRIES.map(
    g =>
      `<tr><td class="tut-chem-num">${g.stericNumber}</td><td class="tut-chem-num">${g.bondingPairs} / ${g.lonePairs}</td><td>${escapeHtml(g.electronGeometry)}</td><td><strong>${escapeHtml(g.molecularGeometry)}</strong></td><td>${escapeHtml(g.bondAngle)}</td><td>${formatFormulaHtml(g.hybridization)}</td><td class="tut-chem-formula">${formatFormulaHtml(g.example)}</td></tr>`,
  ).join("");

  const constRows = CHEM_CONSTANTS.map(
    c =>
      `<tr><td>${escapeHtml(c.name)}</td><td class="tut-chem-formula"><strong>${formatConstantSymbolHtml(c.symbol)}</strong></td><td>${formatConstantValueHtml(c.value)}</td><td>${formatConstantValueHtml(c.units)}</td></tr>`,
  ).join("");

  const scopedStyles = `<style>
.tut-chem-ref{margin:16px 0;border:1px solid var(--border,#C7D8D9);border-radius:14px;background:var(--canvas,#FFFFFF);color:var(--ink,#213743);overflow:hidden}
.tut-chem-ref>summary{list-style:none;cursor:pointer;padding:12px 16px;background:var(--pale,#EDF4F4);font-weight:750;font-size:14px;display:flex;align-items:center;justify-content:space-between;gap:10px;border-bottom:1px solid transparent}
.tut-chem-ref[open]>summary{border-bottom-color:var(--border,#C7D8D9)}
.tut-chem-ref>summary::-webkit-details-marker{display:none}
.tut-chem-ref-tag{font-size:11px;font-weight:700;text-transform:uppercase;letter-spacing:.06em;color:var(--accent,#176D73);background:var(--canvas,#FFFFFF);border:1px solid var(--border,#C7D8D9);border-radius:999px;padding:2px 9px}
.tut-chem-ref-body{padding:14px 16px;display:grid;gap:14px}
.tut-chem-sub{border:1px solid var(--border,#C7D8D9);border-radius:10px;background:var(--canvas,#FFFFFF);overflow:hidden}
.tut-chem-sub>summary{cursor:pointer;padding:9px 12px;font-size:13px;font-weight:700;color:var(--accent,#176D73);background:var(--pale,#EDF4F4)}
.tut-chem-sub-body{padding:10px 12px;overflow-x:auto}
.tut-chem-mass-strip{display:flex;flex-wrap:wrap;gap:5px;margin-bottom:10px}
.tut-chem-mass-chip{font-size:11px;padding:2px 7px;border-radius:6px;background:var(--pale,#EDF4F4);border:1px solid var(--border,#C7D8D9);white-space:nowrap}
.tut-chem-ptable-scroll{overflow-x:auto;padding-bottom:4px}
.tut-chem-ptable{display:grid;grid-template-columns:repeat(18,minmax(36px,1fr));gap:2px;min-width:670px}
.tut-chem-fblock{margin-top:6px;display:grid;gap:2px;min-width:670px}
.tut-chem-fblock-row{display:grid;grid-template-columns:repeat(3,minmax(36px,1fr)) repeat(15,minmax(36px,1fr));gap:2px}
.tut-chem-fblock-lbl{grid-column:1 / span 3;font-size:10px;font-weight:700;color:var(--muted,#516773);display:flex;align-items:center;justify-content:flex-end;padding-right:6px}
.tut-chem-el{border:1px solid var(--border,#C7D8D9);border-radius:4px;padding:2px 2px 3px;text-align:center;line-height:1.1;background:#FFFFFF}
.tut-chem-el-empty{min-height:1px}
.tut-chem-el-marker{background:var(--pale,#EDF4F4);font-size:8.5px;display:flex;flex-direction:column;justify-content:center}
.tut-chem-el-z{display:block;font-size:8px;color:var(--muted,#516773);text-align:left;padding-left:2px}
.tut-chem-el-sym{display:block;font-size:11.5px;font-weight:750;color:var(--ink,#213743)}
.tut-chem-el-m{display:block;font-size:7.8px;color:var(--muted,#516773)}
.tut-chem-cat-alkali_metal{background:#FEF2F2}.tut-chem-cat-alkaline_earth{background:#FFF7ED}.tut-chem-cat-transition_metal{background:#F8FAFC}.tut-chem-cat-post_transition{background:#F0FDF4}.tut-chem-cat-metalloid{background:#ECFDF5}.tut-chem-cat-nonmetal{background:#EFF6FF}.tut-chem-cat-halogen{background:#F0FDFA}.tut-chem-cat-noble_gas{background:#F5F3FF}.tut-chem-cat-lanthanide{background:#FDF4FF}.tut-chem-cat-actinide{background:#FFF1F2}
.tut-chem-table{width:100%;border-collapse:collapse;font-size:12.5px}
.tut-chem-table th{text-align:left;padding:6px 8px;background:var(--pale,#EDF4F4);color:var(--ink,#213743);border-bottom:1.5px solid var(--border,#C7D8D9);font-weight:700;white-space:nowrap}
.tut-chem-table td{padding:5px 8px;border-bottom:1px solid var(--border,#C7D8D9);vertical-align:top}
.tut-chem-formula{font-weight:650;white-space:nowrap}
.tut-chem-num,.tut-chem-chg{text-align:center;white-space:nowrap}
.tut-chem-ab-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:10px}
.tut-chem-ab-box{padding:10px 12px;border:1px solid var(--border,#C7D8D9);border-radius:8px;background:var(--pale,#EDF4F4)}
.tut-chem-ab-box h4{margin:0 0 7px;font-size:12.5px;color:var(--ink,#213743)}
.tut-chem-pill-row{display:flex;flex-wrap:wrap;gap:5px}
.tut-chem-pill{display:inline-block;font-size:11.5px;font-weight:700;padding:2px 8px;border-radius:999px;border:1px solid var(--border,#C7D8D9);background:var(--canvas,#FFFFFF)}
.tut-chem-pill-sol{color:#0F766E;background:#F0FDFA;border-color:#99F6E4}
.tut-chem-pill-insol{color:#B45309;background:#FFFBEB;border-color:#FDE68A}
.tut-chem-pill-acid{color:#991B1B;background:#FEF2F2;border-color:#FECACA}
.tut-chem-pill-base{color:var(--accent,#176D73);background:#FFFFFF;border-color:var(--border,#C7D8D9)}
</style>`;

  return [
    `<details class="tut-chem-ref">`,
    `<summary><span>CHEM 110 Quick Reference Sheet (Periodic Table, Ions, Solubility, VSEPR &amp; Constants)</span><span class="tut-chem-ref-tag">Reference</span></summary>`,
    scopedStyles,
    `<div class="tut-chem-ref-body">`,
    `<details class="tut-chem-sub" open><summary>Periodic Table (All 118 Elements) &amp; Quick Atomic Masses (g/mol)</summary><div class="tut-chem-sub-body">`,
    `<div class="tut-chem-mass-strip">${quickMassChips}</div>`,
    `<div class="tut-chem-ptable-scroll"><div class="tut-chem-ptable">${ptableCells.join("")}</div><div class="tut-chem-fblock">${fBlockRow("Lanthanides", lanthanides)}${fBlockRow("Actinides", actinides)}</div></div>`,
    `</div></details>`,
    `<details class="tut-chem-sub"><summary>Common Polyatomic Ions (28)</summary><div class="tut-chem-sub-body">`,
    `<table class="tut-chem-table"><thead><tr><th>Name</th><th>Formula</th><th class="tut-chem-chg">Charge</th></tr></thead><tbody>${polyRows}</tbody></table>`,
    `</div></details>`,
    `<details class="tut-chem-sub"><summary>Aqueous Solubility Rules &amp; Strong Acids / Bases</summary><div class="tut-chem-sub-body">`,
    `<table class="tut-chem-table"><thead><tr><th>Status</th><th>Ion Group</th><th>Exceptions</th></tr></thead><tbody>${solRows}</tbody></table>`,
    `<div class="tut-chem-ab-grid" style="margin-top:10px">`,
    `<div class="tut-chem-ab-box"><h4>7 Strong Acids (100% ionized)</h4><div class="tut-chem-pill-row">${acidPills}</div></div>`,
    `<div class="tut-chem-ab-box"><h4>Strong Bases (Group 1A &amp; heavy 2A hydroxides)</h4><div class="tut-chem-pill-row">${basePills}</div></div>`,
    `</div></div></details>`,
    `<details class="tut-chem-sub"><summary>VSEPR Molecular Geometries (Steric Numbers 2–6)</summary><div class="tut-chem-sub-body">`,
    `<table class="tut-chem-table"><thead><tr><th class="tut-chem-num">SN</th><th class="tut-chem-num">BP / LP</th><th>Electron Geometry</th><th>Molecular Geometry</th><th>Bond Angle</th><th>Hybrid.</th><th>Examples</th></tr></thead><tbody>${vseprRows}</tbody></table>`,
    `</div></details>`,
    `<details class="tut-chem-sub"><summary>Fundamental Constants &amp; Unit Conversions</summary><div class="tut-chem-sub-body">`,
    `<table class="tut-chem-table"><thead><tr><th>Constant / Conversion</th><th>Symbol</th><th>Value</th><th>Units</th></tr></thead><tbody>${constRows}</tbody></table>`,
    `</div></details>`,
    `</div>`,
    `</details>`,
  ].join("\n");
}

// ---- 9. Compact LaTeX Reference Appendix (Exam Cram Sheet) -----------------

function escapeTexCell(raw: string): string {
  return String(raw || "")
    .replace(/[\\#$%&_{}^~]/g, ch => {
      switch (ch) {
        case "\\": return "\\textbackslash{}";
        case "#": return "\\#";
        case "$": return "\\$";
        case "%": return "\\%";
        case "&": return "\\&";
        case "_": return "\\_";
        case "{": return "\\{";
        case "}": return "\\}";
        case "^": return "\\textasciicircum{}";
        case "~": return "\\textasciitilde{}";
        default: return ch;
      }
    })
    .replace(/×/g, "$\\times$")
    .replace(/·/g, "$\\cdot$")
    .replace(/°/g, "$^{\\circ}$")
    .replace(/–/g, "--")
    .replace(/—/g, "---");
}

function formatHybridizationTex(h: string): string {
  return `$${h.replace(/p([23])/g, "p^{$1}").replace(/d([2])/g, "d^{$1}")}$`;
}

function formatExampleCeTex(ex: string): string {
  return ex
    .split(",")
    .map(item => `\\ce{${item.trim()}}`)
    .join(", ");
}

function formatConstantTex(val: string): string {
  if (/× 10\^/.test(val)) {
    const m = val.match(/^([0-9.]+)\s*×\s*10\^([+-]?\d+)$/);
    if (m) return `$${m[1]} \\times 10^{${m[2]}}$`;
  }
  return escapeTexCell(val);
}

function formatConstantUnitTex(units: string): string {
  if (units === "mol^-1") return "$\\mathrm{mol^{-1}}$";
  return escapeTexCell(units);
}

function formatConstantSymbolTex(sym: string): string {
  if (sym === "N_A") return "$N_A$";
  if (sym === "R_H") return "$R_H$";
  if (sym === "c_H2O") return "$c_{\\ce{H2O}}$";
  if (sym === "T(K)") return "$T(\\mathrm{K})$";
  if (sym === "STP") return "\\textbf{STP}";
  return `$${sym}$`;
}

function formatSolubilityTextTex(raw: string): string {
  // Replace explicit chemical ion/formula patterns with \ce{...} while escaping surrounding prose
  const tokenRe = /(?:Ca\(OH\)2|Hg2\^2\+|C2H3O2-|CH3COO-|ClO4-|SO4\^2-|CO3\^2-|PO4\^3-|NH4\+|NO3-|OH-|S\^2-|Cl-|Br-|I-|Li\+|Na\+|K\+|Rb\+|Cs\+|Ag\+|Pb2\+|Ba2\+|Sr2\+|Ca2\+)/g;
  let out = "";
  let last = 0;
  let m: RegExpExecArray | null;
  while ((m = tokenRe.exec(raw)) !== null) {
    if (m.index > last) out += escapeTexCell(raw.slice(last, m.index));
    const tok = m[0];
    // Ensure mhchem-friendly charge syntax (e.g. Pb2+ -> Pb^{2+}, Hg2^2+ -> Hg2^{2+})
    const ceTok = tok
      .replace(/\^(\d+[+-])$/, "^{$1}")
      .replace(/([A-Za-z])(\d+[+-])$/, "$1^{$2}");
    out += `\\ce{${ceTok}}`;
    last = tokenRe.lastIndex;
  }
  if (last < raw.length) out += escapeTexCell(raw.slice(last));
  return out;
}

export function renderChemistryReferenceTex(): string {
  const lines: string[] = [
    "\\section*{CHEM 110 Quick Reference Sheet}",
    "",
    "\\subsection*{Common Atomic Masses (g/mol, IUPAC)}",
    "{\\scriptsize",
    "\\begin{tabularx}{\\linewidth}{@{}lrlrlrlr@{}}",
    "\\toprule",
    "\\textbf{El.} & \\textbf{Mass} & \\textbf{El.} & \\textbf{Mass} & \\textbf{El.} & \\textbf{Mass} & \\textbf{El.} & \\textbf{Mass} \\\\",
    "\\midrule",
  ];

  // 36 high-frequency CHEM 110 elements packed into 9 dense rows × 4 columns
  const cols = 4;
  const rowCount = Math.ceil(HIGH_FREQ_CHEM110_SYMBOLS.length / cols);
  for (let r = 0; r < rowCount; r++) {
    const cells: string[] = [];
    for (let c = 0; c < cols; c++) {
      const sym = HIGH_FREQ_CHEM110_SYMBOLS[r + c * rowCount];
      if (sym) {
        const el = ELEMENT_BY_SYMBOL.get(sym)!;
        cells.push(`\\textbf{\\ce{${el.symbol}}} (${el.z}) & ${el.atomicMass}`);
      } else {
        cells.push(" & ");
      }
    }
    lines.push(`${cells.join(" & ")} \\\\`);
  }
  lines.push("\\bottomrule");
  lines.push("\\end{tabularx}");
  lines.push("}");
  lines.push("");

  // Polyatomic Ions (28 packed into 14 compact 2-up rows)
  lines.push("\\subsection*{Common Polyatomic Ions (28)}");
  lines.push("{\\scriptsize");
  lines.push("\\begin{tabularx}{\\linewidth}{@{}X l X l@{}}");
  lines.push("\\toprule");
  lines.push("\\textbf{Ion Name} & \\textbf{Formula} & \\textbf{Ion Name} & \\textbf{Formula} \\\\");
  lines.push("\\midrule");
  const halfIons = Math.ceil(POLYATOMIC_IONS.length / 2);
  for (let i = 0; i < halfIons; i++) {
    const left = POLYATOMIC_IONS[i];
    const right = POLYATOMIC_IONS[i + halfIons];
    const leftTxt = `${escapeTexCell(left.name)} & ${left.latex}`;
    const rightTxt = right ? `${escapeTexCell(right.name)} & ${right.latex}` : " & ";
    lines.push(`${leftTxt} & ${rightTxt} \\\\`);
  }
  lines.push("\\bottomrule");
  lines.push("\\end{tabularx}");
  lines.push("}");
  lines.push("");

  // Solubility Rules + Strong Acids & Bases
  lines.push("\\subsection*{Aqueous Solubility Rules \\& Strong Electrolytes}");
  lines.push("{\\scriptsize");
  lines.push("\\begin{tabularx}{\\linewidth}{@{}l X X@{}}");
  lines.push("\\toprule");
  lines.push("\\textbf{Status} & \\textbf{Compounds Containing} & \\textbf{Important Exceptions} \\\\");
  lines.push("\\midrule");
  for (const r of SOLUBILITY_RULES) {
    lines.push(
      `\\textbf{${r.soluble ? "Soluble" : "Insoluble"}} & ${formatSolubilityTextTex(r.rule)} & ${formatSolubilityTextTex(r.exceptions)} \\\\`,
    );
  }
  lines.push("\\bottomrule");
  lines.push("\\end{tabularx}");
  lines.push("}\\par\\vspace{4pt}");
  lines.push(
    `{\\scriptsize\\textbf{7 Strong Acids:} ${STRONG_ACIDS_BASES.strongAcids.map(a => `\\ce{${a}}`).join(", ")} \\quad\\textperiodcentered\\quad \\textbf{Strong Bases:} ${STRONG_ACIDS_BASES.strongBases.map(b => `\\ce{${b}}`).join(", ")}}`,
  );
  lines.push("");

  // VSEPR Geometries
  lines.push("\\subsection*{VSEPR Molecular Geometries (SN 2--6)}");
  lines.push("{\\scriptsize");
  lines.push("\\begin{tabularx}{\\linewidth}{@{}c c l X l c l@{}}");
  lines.push("\\toprule");
  lines.push("\\textbf{SN} & \\textbf{BP/LP} & \\textbf{Electron Geom.} & \\textbf{Molecular Geom.} & \\textbf{Angle} & \\textbf{Hyb.} & \\textbf{Example} \\\\");
  lines.push("\\midrule");
  for (const g of VSEPR_GEOMETRIES) {
    lines.push(
      `${g.stericNumber} & ${g.bondingPairs}/${g.lonePairs} & ${escapeTexCell(g.electronGeometry)} & \\textbf{${escapeTexCell(g.molecularGeometry)}} & ${escapeTexCell(g.bondAngle)} & ${formatHybridizationTex(g.hybridization)} & ${formatExampleCeTex(g.example)} \\\\`,
    );
  }
  lines.push("\\bottomrule");
  lines.push("\\end{tabularx}");
  lines.push("}");
  lines.push("");

  // Constants
  lines.push("\\subsection*{Physical Constants \\& Conversions}");
  lines.push("{\\scriptsize");
  lines.push("\\begin{tabularx}{\\linewidth}{@{}X l l l@{}}");
  lines.push("\\toprule");
  lines.push("\\textbf{Quantity} & \\textbf{Symbol} & \\textbf{Value} & \\textbf{Units} \\\\");
  lines.push("\\midrule");
  for (const c of CHEM_CONSTANTS) {
    lines.push(
      `${escapeTexCell(c.name)} & ${formatConstantSymbolTex(c.symbol)} & ${formatConstantTex(c.value)} & ${formatConstantUnitTex(c.units)} \\\\`,
    );
  }
  lines.push("\\bottomrule");
  lines.push("\\end{tabularx}");
  lines.push("}");

  return lines.join("\n");
}

// ---- 10. Python Verification Preamble (CHEM 110) ---------------------------

const PYTHON_TOP_60_SYMBOLS = [
  "H", "He", "Li", "Be", "B", "C", "N", "O", "F", "Ne",
  "Na", "Mg", "Al", "Si", "P", "S", "Cl", "Ar", "K", "Ca",
  "Sc", "Ti", "V", "Cr", "Mn", "Fe", "Co", "Ni", "Cu", "Zn",
  "Ga", "Ge", "As", "Se", "Br", "Kr", "Rb", "Sr", "Zr", "Mo",
  "Pd", "Ag", "Cd", "In", "Sn", "Sb", "Te", "I", "Xe", "Cs",
  "Ba", "W", "Pt", "Au", "Hg", "Tl", "Pb", "Bi", "Ra", "U",
] as const;

export function buildChemistryVerifierPreamblePython(): string {
  const massPairs = PYTHON_TOP_60_SYMBOLS.map(sym => {
    const el = ELEMENT_BY_SYMBOL.get(sym)!;
    return `"${el.symbol}": ${el.atomicMass}`;
  });
  const dictLines: string[] = [];
  for (let i = 0; i < massPairs.length; i += 6) {
    dictLines.push(`    ${massPairs.slice(i, i + 6).join(", ")},`);
  }

  return [
    "import math, re",
    "",
    "ATOMIC_MASS = {",
    ...dictLines,
    "}",
    "",
    "def molar_mass(formula: str) -> float:",
    "    \"\"\"Deterministic IUPAC molar mass (g/mol) supporting parentheses and hydrates (e.g. CuSO4.5H2O).\"\"\"",
    "    s = re.sub(r'\\s+', '', formula)",
    "    s = re.sub(r'\\((?:aq|s|l|g)\\)$', '', s, flags=re.I)",
    "    s = re.sub(r'\\^\\{?[0-9]*[+-]\\}?$', '', s)",
    "    s = re.sub(r'[+-]+$', '', s)",
    "    total = 0.0",
    "    for seg in re.split(r'(?<=[A-Za-z0-9)\\]}])[.·•*](?=[0-9A-Z([{])', s):",
    "        m_lead = re.match(r'^(\\d+(?:\\.\\d+)?)', seg)",
    "        lead = float(m_lead.group(1)) if m_lead else 1.0",
    "        body = seg[m_lead.end():] if m_lead else seg",
    "        stack = [{}]",
    "        for tok in re.finditer(r'([A-Z][a-z]?)(\\d*(?:\\.\\d+)?)|([(\\[{])|([)\\]}])(\\d*(?:\\.\\d+)?)', body):",
    "            el, cnt, op, cl, gcnt = tok.groups()",
    "            if el:",
    "                if el not in ATOMIC_MASS:",
    "                    raise ValueError(f'Unknown element: {el}')",
    "                stack[-1][el] = stack[-1].get(el, 0.0) + (float(cnt) if cnt else 1.0)",
    "            elif op:",
    "                stack.append({})",
    "            elif cl:",
    "                grp = stack.pop()",
    "                mult = float(gcnt) if gcnt else 1.0",
    "                for k, v in grp.items():",
    "                    stack[-1][k] = stack[-1].get(k, 0.0) + v * mult",
    "        for k, v in stack[0].items():",
    "            total += ATOMIC_MASS[k] * v * lead",
    "    return round(total, 4)",
    "",
    "def sigfigs(val: float, n: int) -> float:",
    "    \"\"\"Round a numeric value to n significant figures.\"\"\"",
    "    if n <= 0 or not math.isfinite(val) or val == 0:",
    "        return 0.0 if val == 0 else val",
    "    exp = math.floor(math.log10(abs(val)))",
    "    return round(val, n - 1 - exp)",
  ].join("\n");
}

// ---- 11. Offline Self-Check ------------------------------------------------

if (import.meta.url && process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  // Periodic table completeness & key IUPAC atomic weights
  assert.equal(PERIODIC_TABLE.length, 118, "Periodic table must contain all 118 elements");
  for (let i = 0; i < 118; i++) {
    assert.equal(PERIODIC_TABLE[i].z, i + 1, `Element at index ${i} must have Z=${i + 1}`);
  }
  assert.equal(PERIODIC_TABLE[0].symbol, "H");
  assert.equal(PERIODIC_TABLE[117].symbol, "Og");
  assert.equal(ELEMENT_BY_SYMBOL.get("H")?.atomicMass, 1.008);
  assert.equal(ELEMENT_BY_SYMBOL.get("C")?.atomicMass, 12.011);
  assert.equal(ELEMENT_BY_SYMBOL.get("O")?.atomicMass, 15.999);
  assert.equal(ELEMENT_BY_SYMBOL.get("Na")?.atomicMass, 22.990);
  assert.equal(ELEMENT_BY_SYMBOL.get("Fe")?.atomicMass, 55.845);
  assert.equal(ELEMENT_BY_SYMBOL.get("U")?.atomicMass, 238.03);

  // Polyatomic ions, VSEPR, strong acids/bases, solubility, constants
  assert.equal(POLYATOMIC_IONS.length, 28, "Must include all 28 standard polyatomic ions");
  assert.equal(VSEPR_GEOMETRIES.length, 13, "Must include all 13 VSEPR geometries (SN 2-6)");
  assert.equal(STRONG_ACIDS_BASES.strongAcids.length, 7, "Must include 7 strong acids");
  assert.equal(STRONG_ACIDS_BASES.strongBases.length, 8, "Must include 8 strong bases");
  assert.ok(SOLUBILITY_RULES.length >= 7, "Must include core solubility rules");
  assert.ok(CHEM_CONSTANTS.length >= 10, "Must include core chemistry constants");

  // Deterministic molar mass parser tests
  const water = calculateMolarMass("H2O");
  assert.ok(water, "H2O must parse");
  assert.ok(Math.abs(water.molarMass - 18.015) < 1e-3, `Expected ~18.015, got ${water.molarMass}`);
  assert.deepEqual(water.composition, { H: 2, O: 1 });

  const caNitrate = calculateMolarMass("Ca(NO3)2");
  assert.ok(caNitrate, "Ca(NO3)2 must parse");
  assert.ok(Math.abs(caNitrate.molarMass - 164.086) < 0.01, `Expected ~164.086, got ${caNitrate.molarMass}`);
  assert.deepEqual(caNitrate.composition, { Ca: 1, N: 2, O: 6 });

  const hydrate = calculateMolarMass("CuSO4.5H2O");
  assert.ok(hydrate, "CuSO4.5H2O must parse");
  assert.ok(Math.abs(hydrate.molarMass - 249.677) < 0.02, `Expected ~249.677, got ${hydrate.molarMass}`);
  assert.deepEqual(hydrate.composition, { Cu: 1, S: 1, O: 9, H: 10 });

  const ironSulfate = calculateMolarMass("Fe2(SO4)3");
  assert.ok(ironSulfate, "Fe2(SO4)3 must parse");
  assert.deepEqual(ironSulfate.composition, { Fe: 2, S: 3, O: 12 });
  assert.ok(Math.abs(ironSulfate.molarMass - 399.858) < 0.02);

  const alCarbonate = calculateMolarMass("Al2(CO3)3");
  assert.ok(alCarbonate, "Al2(CO3)3 must parse");
  assert.deepEqual(alCarbonate.composition, { Al: 2, C: 3, O: 9 });

  assert.equal(calculateMolarMass("Zz2O3"), null, "Unknown element must return null");
  assert.equal(calculateMolarMass("Ca(NO3"), null, "Unbalanced parenthesis must return null");
  assert.equal(calculateMolarMass(""), null, "Empty formula must return null");

  // HTML reference sheet checks
  const html = renderChemistryReferenceHtml();
  assert.ok(html.includes('<details class="tut-chem-ref">'), "HTML must use collapsible <details class='tut-chem-ref'>");
  assert.ok(!html.includes("<script"), "HTML must contain zero JavaScript");
  assert.ok(html.includes("Og") && html.includes("Ammonium") && html.includes("Square Planar") && html.includes("0.082057"));

  // LaTeX reference appendix checks
  const tex = renderChemistryReferenceTex();
  assert.ok(tex.includes("\\begin{tabularx}") && tex.includes("\\toprule") && tex.includes("\\bottomrule"));
  assert.ok(tex.includes("\\ce{NH4+}") && tex.includes("\\ce{H2SO4}") && tex.includes("Trigonal Bipyramidal"));

  // Python preamble checks
  const py = buildChemistryVerifierPreamblePython();
  assert.ok(py.includes("ATOMIC_MASS = {") && py.includes("def molar_mass(") && py.includes("def sigfigs("));
  assert.equal(PYTHON_TOP_60_SYMBOLS.length, 60, "Python ATOMIC_MASS must have 60 elements");

  console.log("chemistry-reference self-check ✓");
}
