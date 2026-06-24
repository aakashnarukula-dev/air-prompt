export interface AppConfig {
  port: number;
  appBaseUrl: string;
  geminiApiKey: string;
  geminiModel: string;
  deepgramApiKey: string;
  deepgramModel: string;
  sessionTtlMs: number;
  allowedOrigins: string[];
}

const REQUIRED = [
  "GEMINI_API_KEY",
  "DEEPGRAM_API_KEY",
] as const;

export function loadConfig(env: Record<string, string | undefined> = process.env): AppConfig {
  for (const key of REQUIRED) {
    if (!env[key]) throw new Error(`Missing required env: ${key}`);
  }
  return {
    port: Number(env.PORT ?? 8787),
    appBaseUrl: env.APP_BASE_URL ?? "http://localhost:5173",
    geminiApiKey: env.GEMINI_API_KEY!,
    geminiModel: env.GEMINI_MODEL ?? "gemini-2.5-flash-lite",
    deepgramApiKey: env.DEEPGRAM_API_KEY!,
    deepgramModel: env.DEEPGRAM_MODEL ?? "nova-3",
    sessionTtlMs: Number(env.SESSION_TTL_MS ?? 30 * 60 * 1000),
    allowedOrigins: (env.ALLOWED_ORIGINS ?? "http://localhost:5173,http://localhost:8787").split(","),
  };
}
