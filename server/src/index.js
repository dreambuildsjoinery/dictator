import { DurableObject } from "cloudflare:workers";

// Lends the shared Gemini key to people with an access code. The key never leaves this service.
// What people say or write is passed on and never stored or logged.

const MODELS = new Set(["gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite"]);
const LIVE = new Set(["models/gemini-transcribe-live-1", "models/gemini-3.5-transcribe-live"]);
const MAX_BODY = 20 * 1024 * 1024;
const MAX_LIVE_MS = 10 * 60 * 1000;

const say = (status, code, message) => Response.json({ error: { status: code, message } }, { status });
const google = (env) => env.TEST_GOOGLE || "https://generativelanguage.googleapis.com";
const googleLive = (env) => env.TEST_LIVE ||
  "https://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent";

async function who(code, env) {
  const enc = new TextEncoder(), hash = (s) => crypto.subtle.digest("SHA-256", enc.encode(s));
  const given = await hash(code.trim());
  let found = null;
  for (const entry of (env.ACCESS_CODES || "").split(",")) {
    const i = entry.indexOf(":"), name = i < 0 ? "Everyone" : entry.slice(0, i).trim(), real = entry.slice(i + 1).trim();
    if (real.length >= 8 && crypto.subtle.timingSafeEqual(given, await hash(real))) found = name;
  }
  return found;
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (url.pathname === "/") return new Response("Dictator is running.");
    const live = url.pathname === "/live";
    const model = url.pathname.match(/^\/v1beta\/models\/([\w.-]+):generateContent$/)?.[1];
    if (!live && !model) return say(404, "NOT_FOUND", "Nothing here.");
    if (!env.GEMINI_API_KEY) return say(503, "NOT_READY", "The shared key is not set yet.");

    const meter = env.METER.get(env.METER.idFromName("all"));
    const ip = request.headers.get("CF-Connecting-IP") || "unknown";
    const name = await who(request.headers.get("x-dictator-code") || "", env);
    if (!name) {
      const ok = await meter.wrongCode(ip);
      return ok ? say(401, "BAD_CODE", "That access code is not right.") : say(429, "TOO_MANY_TRIES", "Too many wrong codes. Try again in an hour.");
    }
    const allowed = await meter.use(name, ip);
    if (allowed === "blocked") return say(429, "TOO_MANY_TRIES", "Too many wrong codes. Try again in an hour.");
    if (!allowed) return say(429, "DAILY_LIMIT", "Today's limit is used up.");

    if (live) return relay(request, env, ctx, meter, name);

    if (request.method !== "POST") return say(405, "POST_ONLY", "Use POST.");
    if (!MODELS.has(model)) return say(404, "NOT_FOUND", "This model is not offered with the shared key.");
    if (!(Number(request.headers.get("content-length")) <= MAX_BODY)) return say(413, "TOO_BIG", "That recording is too long.");
    const res = await fetch(`${google(env)}/v1beta/models/${model}:generateContent`, {
      method: "POST", body: request.body,
      headers: { "content-type": "application/json", "x-goog-api-key": env.GEMINI_API_KEY },
    });
    // A problem with the shared key is ours, not the person's code.
    if (res.status === 401 || res.status === 403) { console.error(JSON.stringify({ event: "key_refused", status: res.status })); return say(503, "KEY_REFUSED", "The shared key needs attention."); }
    return new Response(res.body, { status: res.status, headers: { "content-type": "application/json" } });
  },
};

// Passes live speech on to Google and the words back.
async function relay(request, env, ctx, meter, name) {
  if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return say(426, "UPGRADE", "Live speech only.");
  const up = await fetch(googleLive(env), { headers: { Upgrade: "websocket", "x-goog-api-key": env.GEMINI_API_KEY } });
  const far = up.webSocket;
  if (!far) return say(502, "NO_LIVE", "Google did not open a live line.");
  const [client, near] = Object.values(new WebSocketPair());
  near.binaryType = "arraybuffer"; far.binaryType = "arraybuffer";
  far.accept({ allowHalfOpen: true }); near.accept({ allowHalfOpen: true });

  const began = Date.now(); let first = true, over = false, finish;
  const finished = new Promise((r) => (finish = r));
  const end = (code = 1000, reason = "") => {
    if (over) return; over = true; clearTimeout(clock);
    const c = code >= 1000 && ![1004, 1005, 1006, 1015].includes(code) ? code : 1000;
    for (const s of [near, far]) try { s.close(c, reason.slice(0, 60)); } catch {}
    finish();
  };
  const clock = setTimeout(() => end(1000, "ten minutes"), MAX_LIVE_MS);
  near.addEventListener("message", (e) => {
    if (first) {        // only the speech models, so the key cannot be used for other live things
      first = false;
      let m; try { m = JSON.parse(typeof e.data === "string" ? e.data : new TextDecoder().decode(e.data)); } catch {}
      if (!LIVE.has(m?.setup?.model)) return end(1008, "model not offered");
    }
    try { far.send(e.data); } catch { end(1011); }
  });
  far.addEventListener("message", (e) => { try { near.send(e.data); } catch { end(1011); } });
  near.addEventListener("close", (e) => end(e.code)); far.addEventListener("close", (e) => end(e.code, e.reason));
  near.addEventListener("error", () => end(1011)); far.addEventListener("error", () => end(1011));
  ctx.waitUntil(finished.then(() => meter.talked(name, Math.ceil((Date.now() - began) / 1000))));
  return new Response(null, { status: 101, webSocket: client });
}

// Counts use per person per day. Only names and numbers are kept, and old days are deleted.
export class Meter extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec("CREATE TABLE IF NOT EXISTS used(day TEXT, name TEXT, requests INT DEFAULT 0, seconds INT DEFAULT 0, PRIMARY KEY(day,name))");
    this.sql.exec("CREATE TABLE IF NOT EXISTS wrong(ip TEXT PRIMARY KEY, tries INT, since INT)");
  }
  today() { return new Date().toISOString().slice(0, 10); }
  add(name, requests, seconds) {
    this.sql.exec("INSERT INTO used VALUES(?,?,?,?) ON CONFLICT DO UPDATE SET requests=requests+excluded.requests, seconds=seconds+excluded.seconds", this.today(), name, requests, seconds);
  }
  use(name, ip) {
    // guessing codes locks that connection out, even when a later guess is right
    if (this.sql.exec("SELECT 1 FROM wrong WHERE ip=? AND tries>10 AND since>?", ip, Date.now() - 3600_000).toArray().length) return "blocked";
    const day = this.today(), e = this.env;
    this.sql.exec("DELETE FROM used WHERE day < date(?, '-60 days')", day);
    const p = this.sql.exec("SELECT * FROM used WHERE day=? AND name=?", day, name).toArray()[0] || { requests: 0, seconds: 0 };
    const t = this.sql.exec("SELECT COALESCE(SUM(requests),0) r, COALESCE(SUM(seconds),0) s FROM used WHERE day=?", day).one();
    if (p.requests >= +e.PERSON_REQUESTS || p.seconds >= +e.PERSON_SECONDS || t.r >= +e.TOTAL_REQUESTS || t.s >= +e.TOTAL_SECONDS) return false;
    this.add(name, 1, 0); return true;
  }
  talked(name, seconds) { this.add(name, 0, seconds); }
  wrongCode(ip) {
    const now = Date.now(); this.sql.exec("DELETE FROM wrong WHERE since < ?", now - 3600_000);
    this.sql.exec("INSERT INTO wrong VALUES(?,1,?) ON CONFLICT DO UPDATE SET tries=tries+1", ip, now);
    return this.sql.exec("SELECT tries FROM wrong WHERE ip=?", ip).one().tries <= 10;
  }
}
