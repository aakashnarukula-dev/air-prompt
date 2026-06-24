// Single source of truth for developer/stack vocabulary.
//
// - KEYTERMS / CUSTOM_TERMS / loadLocalTerms() feed Deepgram nova-3 `keyterm`
//   prompting (stt-deepgram.ts) so the STT engine favors canonical dev spellings
//   instead of mangling them ("GitHub" -> "Geeetha").
// - CORRECTIONS feeds the deterministic post-fixups (corrections.ts) that
//   guarantee a fix when STT + Gemini still get a predictable word wrong.

import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

// Boosted recognition vocabulary. Canonical spellings only.
export const KEYTERMS: string[] = [
  // languages
  "TypeScript", "JavaScript", "Python", "Go", "Rust", "Ruby", "Kotlin", "Swift",
  "Java", "C++", "C#", "PHP", "Scala", "Elixir", "Dart", "SQL",
  // runtimes / package managers
  "Node.js", "Deno", "Bun", "npm", "pnpm", "yarn", "pip", "Poetry", "Cargo",
  "Gradle", "Maven", "Homebrew",
  // frontend
  "React", "Next.js", "Vue", "Nuxt", "Angular", "Svelte", "SvelteKit", "Solid",
  "Remix", "Astro", "Vite", "Webpack", "Turbopack", "Tailwind", "CSS", "HTML",
  "SCSS", "shadcn",
  // backend / api
  "Express", "Fastify", "NestJS", "Django", "Flask", "FastAPI", "Rails",
  "Spring", "Laravel", "tRPC", "GraphQL", "REST", "gRPC", "WebSocket", "webhook",
  // databases / data layer
  "Postgres", "PostgreSQL", "MySQL", "SQLite", "MongoDB", "Redis", "DynamoDB",
  "Cassandra", "Supabase", "Prisma", "Drizzle", "pgvector",
  // cloud / infra / devops
  "AWS", "GCP", "Azure", "Vercel", "Netlify", "Cloudflare", "Heroku", "Render",
  "DigitalOcean", "Docker", "Kubernetes", "kubectl", "Helm", "Terraform",
  "Ansible", "nginx", "Caddy", "ngrok", "GitHub Actions", "Jenkins", "CircleCI",
  // version control
  "GitHub", "GitLab", "Bitbucket", "Git", "repo", "repository", "commit",
  "branch", "rebase", "merge", "pull request", "monorepo", "cherry-pick",
  // auth / security
  "OAuth", "JWT", "SSO", "SAML", "OIDC", "TLS", "SSH", "CORS", "CSRF", "XSS",
  // ai / llm
  "LLM", "OpenAI", "Anthropic", "Claude", "Gemini", "Deepgram", "Whisper",
  "embedding", "RAG", "prompt", "token", "tokenizer", "fine-tune", "vector",
  // general dev / tooling
  "API", "CLI", "SDK", "JSON", "YAML", "TOML", "Markdown", "regex", "async",
  "localhost", "endpoint", "middleware", "schema", "migration", "ESLint",
  "Prettier", "Vitest", "Jest", "Playwright", "Cypress", "Storybook", "VS Code",
  "Xcode", "Stripe", "Firebase", "Twilio", "Sentry", "Datadog", "Grafana",
  "Kafka", "RabbitMQ", "Elasticsearch",
];

// Speaker / project / personal vocabulary. EDIT THIS for your own stack:
// products you build, internal repo names, teammates, services you say often.
// (Terms already in KEYTERMS don't need repeating — duplicates are dropped.)
export const CUSTOM_TERMS: string[] = [
  "Air Prompt",
  "Aakash Narukula", "Aakash", "Narukula",
];

// Predictable, unambiguous mishears. Conservative: word-boundary anchored and
// idempotent (applying to already-correct text is a no-op).
export const CORRECTIONS: Array<[RegExp, string]> = [
  [/\bsuper\s?base\b/gi, "Supabase"],
  [/\b(?:get|git)\s?hub\b/gi, "GitHub"],
  [/\bgit\s?lab\b/gi, "GitLab"],
  [/\bbit\s?bucket\b/gi, "Bitbucket"],
  [/\bnext\.?\s?js\b/gi, "Next.js"],
  [/\bnode\.?\s?js\b/gi, "Node.js"],
  [/\bnuxt\s?js\b/gi, "Nuxt"],
  [/\btype\s?script\b/gi, "TypeScript"],
  [/\bjava\s?script\b/gi, "JavaScript"],
  [/\btail\s?wind\b/gi, "Tailwind"],
  [/\bpost\s?(?:gres|grease|grass)(?:\s?ql)?\b/gi, "Postgres"],
  [/\bmy\s?sequel\b/gi, "MySQL"],
  [/\bmongo\s?d\.?\s?b\.?\b/gi, "MongoDB"],
  [/\bgraph\s?q\s?l\b/gi, "GraphQL"],
  [/\b(?:oh|o)\s?auth\b/gi, "OAuth"],
  [/\bweb\s?hook\b/gi, "webhook"],
  [/\blocal\s?host\b/gi, "localhost"],
  [/\bengine\s?x\b/gi, "nginx"],
  [/\bk(?:ube)?\s?control\b/gi, "kubectl"],
  [/\bcube\s?(?:control|cuttle)\b/gi, "kubectl"],
  [/\bkoober\s?netties\b/gi, "Kubernetes"],
  [/\bp\s?n\s?p\s?m\b/gi, "pnpm"],
  [/\bv\s?s\s?code\b/gi, "VS Code"],
  [/\bdev\s?ops\b/gi, "DevOps"],
];

// Optional per-machine additions: backend/vocab.local.txt, one term per line,
// '#' comments and blanks ignored. Absent file -> no-op.
export function loadLocalTerms(): string[] {
  try {
    const here = dirname(fileURLToPath(import.meta.url));
    const file = join(here, "..", "vocab.local.txt");
    return readFileSync(file, "utf8")
      .split(/\r?\n/)
      .map((l) => l.trim())
      .filter((l) => l.length > 0 && !l.startsWith("#"));
  } catch {
    return [];
  }
}

// Deepgram rejects the listen connection with HTTP 400 ("Bad Request") when too
// many `keyterm` params are sent — nova-3's documented cap is 100. We therefore
// limit the list. Personal/local + custom stack terms lead so they always survive
// the cap (they matter most for this speaker); generic terms fill the remainder.
export const MAX_KEYTERMS = 100;

// Deduped (case-insensitive) keyterm list for STT boosting, capped for Deepgram.
export function keyterms(): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const t of [...loadLocalTerms(), ...CUSTOM_TERMS, ...KEYTERMS]) {
    const k = t.toLowerCase();
    if (seen.has(k)) continue;
    seen.add(k);
    out.push(t);
    if (out.length >= MAX_KEYTERMS) break;
  }
  return out;
}
