// Deterministic transcript fixups applied to EVERY transcript (raw + cleaned),
// before Gemini runs. STT (even with keyterm boosting) routinely mangles dev
// terms and the speaker's name; these regexes force the canonical spelling.
import { CORRECTIONS } from "./vocabulary.js";

const NAME_FIXES: Array<[RegExp, string]> = [
  // Last name: Narukula, Nakula, Narukala, Narakula, Narokula, ...
  [/\bna(?:r[uao])?k[uao]?la\b/gi, "Narukula"],
  // First name: Aakash, Akash, Aakaash, Akaash
  [/\baa?kaa?sh\b/gi, "Aakash"],
];

export function applyCorrections(text: string): string {
  let out = text;
  for (const [re, to] of [...CORRECTIONS, ...NAME_FIXES]) out = out.replace(re, to);
  return out;
}
