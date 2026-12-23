// Escala 5x2 · função "news"
// Lê os feeds públicos de g1, UOL, Estadão, R7 e TMC e devolve título, resumo, imagem, link e horário.
// Não usa segredo, token nem banco de dados. Só aceita os endereços desta lista.
const FEEDS: Record<string, { hosts: string[]; urls: string[] }> = {
  g1: { hosts: ["globo.com"], urls: ["https://g1.globo.com/rss/g1/"] },
  uol: { hosts: ["uol.com.br"], urls: ["https://rss.uol.com.br/feed/noticias.xml"] },
  est: {
    hosts: ["estadao.com.br"],
    urls: [
      "https://www.estadao.com.br/arc/outboundfeeds/feeds/rss/sections/brasil/",
      "https://www.estadao.com.br/arc/outboundfeeds/feeds/rss/sections/politica/",
    ],
  },
  r7: { hosts: ["r7.com"], urls: ["https://noticias.r7.com/feed.xml", "https://www.r7.com/arc/outboundfeeds/rss/?outputType=xml"] },
  tmc: { hosts: ["tmc.com.br"], urls: ["https://tmc.com.br/feed/"] },
};
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const UA = { "User-Agent": "Mozilla/5.0 (compatible; Escala5x2-News/1.0)", "Accept": "application/rss+xml, application/xml, text/xml, text/html;q=0.8" };
const TTL = 4 * 60_000;
type Item = { src: string; title: string; url: string; img: string; sum: string; at: number; pos: number };
let cache: { at: number; items: Item[]; status: Record<string, number> } | null = null;
let running: Promise<void> | null = null;
let retryAfter = 0;

async function get(url: string, ms: number, max = 1_500_000): Promise<string> {
  const c = new AbortController();
  const t = setTimeout(() => c.abort(), ms);
  try {
    const hosts = Object.values(FEEDS).flatMap(f => f.hosts);
    let u = url, r: Response | undefined;
    for (let hop = 0; hop <= 3; hop++) {
      const x = new URL(u);
      if (x.protocol !== "https:" || x.username || x.password || x.port || !hostOk(u, hosts)) return "";
      r = await fetch(u, { headers: UA, signal: c.signal, redirect: "manual" });
      if (![301, 302, 303, 307, 308].includes(r.status)) break;
      const next = r.headers.get("location"); await r.body?.cancel().catch(() => {});
      if (!next || hop === 3) return "";
      u = new URL(next, u).href;
    }
    if (!r) return "";
    if (!r.ok || !r.body) return "";
    const rd = r.body.getReader();
    const parts: Uint8Array[] = [];
    let n = 0;
    while (n < max) {
      const { done, value } = await rd.read();
      if (done) break;
      const part = value.subarray(0, max - n);
      parts.push(part);
      n += part.length;
    }
    rd.cancel().catch(() => {});
    const buf = new Uint8Array(n);
    let o = 0;
    for (const p of parts) { buf.set(p, o); o += p.length; }
    const head = new TextDecoder("latin1").decode(buf.slice(0, 400));
    const cs = (/encoding=["']([\w-]+)/i.exec(head) || /charset=([\w-]+)/i.exec(r.headers.get("content-type") || "") || [])[1] || "utf-8";
    try { return new TextDecoder(cs).decode(buf); } catch { return new TextDecoder().decode(buf); }
  } catch {
    return "";
  } finally {
    clearTimeout(t);
  }
}
const ENT: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " " };
const ent = (s: string) =>
  s.replace(/&(#x?[\da-f]+|\w+);/gi, (m, e) => {
    if (e[0] === "#") { const n = /^#x/i.test(e) ? parseInt(e.slice(2), 16) : +e.slice(1); return n > 0 && n < 0x110000 ? String.fromCodePoint(n) : m; }
    return ENT[e.toLowerCase()] ?? m;
  });
const raw = (s: string) => s.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, "$1").trim();
const text = (s: string) => ent(ent(raw(s)).replace(/<[^>]*>/g, " ")).replace(/\s+/g, " ").trim();
const tag = (x: string, n: string) => (new RegExp(`<${n}(?:\\s[^>]*)?>([\\s\\S]*?)</${n}>`, "i").exec(x) || [])[1] || "";
const hostOk = (u: string, hosts: string[]) => {
  try { const h = new URL(u); return /^https?:$/.test(h.protocol) && hosts.some((d) => h.hostname === d || h.hostname.endsWith("." + d)); } catch { return false; }
};
const https = (u: string) => { try { const x = new URL(ent(u.trim())); return /^https?:$/.test(x.protocol) ? x.href.replace(/^http:/, "https:") : ""; } catch { return ""; } };
function image(x: string): string {
  const m = /<media:(?:content|thumbnail)\b[^>]*\burl=["']([^"']+)/i.exec(x) ||
    /<enclosure\b(?=[^>]*type=["']image)[^>]*\burl=["']([^"']+)/i.exec(x) ||
    /<img\b[^>]*\bsrc=["']([^"']+)/i.exec(ent(raw(x)));
  return m ? https(m[1]) : "";
}
function parse(src: string, xml: string): Item[] {
  const out: Item[] = [];
  for (const m of xml.matchAll(/<item\b[\s\S]*?<\/item>/gi)) {
    const x = m[0], title = text(tag(x, "title")), url = https(raw(tag(x, "link")) || raw(tag(x, "guid")));
    if (!title || !hostOk(url, FEEDS[src].hosts)) continue;
    const at = Date.parse(raw(tag(x, "pubDate") || tag(x, "dc:date")));
    out.push({ src, title: title.slice(0, 200), url, img: image(x), sum: text(tag(x, "description")).slice(0, 260), at: Number.isFinite(at) ? Math.min(at, Date.now()) : Date.now(), pos: out.length });
    if (out.length >= 20) break;
  }
  return out;
}
async function source(src: string): Promise<Item[]> {
  for (const u of FEEDS[src].urls) { const L = parse(src, await get(u, 8000)); if (L.length) return L; }
  return [];
}
// feed sem foto: pega a imagem de compartilhamento da própria matéria
async function og(n: Item) {
  const h = await get(n.url, 5000, 320_000);
  const m = /<meta\b(?=[^>]*(?:property|name)=["'](?:og:image|twitter:image)["'])[^>]*\bcontent=["']([^"']+)/i.exec(h);
  if (m) n.img = https(m[1]);
}
async function refresh() {
  const keys = Object.keys(FEEDS), L = await Promise.all(keys.map(source));
  const status = Object.fromEntries(keys.map((k, i) => [k, L[i].length]));
  const items = L.flatMap((x) => x.slice(0, 12));
  await Promise.all(items.filter((n) => !n.img).map(og));
  if (items.length) { cache = { at: Date.now(), items, status }; retryAfter = 0; }
  else retryAfter = Date.now() + 60_000;
}
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (!["GET", "POST"].includes(req.method)) return new Response("Method not allowed", { status: 405, headers: CORS });
  if ((!cache || Date.now() - cache.at > TTL) && Date.now() >= retryAfter) { running ??= refresh().finally(() => { running = null; }); await running; }
  const ok = !!cache;
  return new Response(JSON.stringify(ok ? { at: cache!.at, stale: Date.now() - cache!.at > TTL, status: cache!.status, items: cache!.items } : { error: "Nenhuma fonte respondeu agora." }), {
    status: ok ? 200 : 503, headers: { ...CORS, "Content-Type": "application/json; charset=utf-8", "Cache-Control": "private, max-age=120" },
  });
});
