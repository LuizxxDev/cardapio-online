// Função "pix": cobra o pedido pelo Mercado Pago e confirma o pagamento.
//   POST /pix           cria o pedido (pendente) e a cobrança Pix; devolve QR e copia e cola
//   GET  /pix/status    o site pergunta se já foi pago (?id=&acesso=)
//   POST /pix/webhook   aviso do Mercado Pago; a função confere direto na API antes de marcar como pago
//   GET  /pix/saude     confere se o Access Token funciona e se a conta aceita Pix
// Secrets: MP_ACCESS_TOKEN (obrigatório), MP_PAYER_EMAIL e SITE_URL (opcionais).
import { lerMenu, conferir, Recusado } from "./calculo.js";

const URL_SB = Deno.env.get("SUPABASE_URL")!;
const CHAVE = (() => {
  try { const k = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default; if (k) return k as string } catch { /* usa a legada */ }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
})();
const MP = (Deno.env.get("MP_ACCESS_TOKEN") ?? "").trim();
const SITE = (Deno.env.get("SITE_URL") ?? "https://fabi-burguer.vercel.app").replace(/\/$/, "");
const EMAIL = Deno.env.get("MP_PAYER_EMAIL") ?? "cliente@example.com"; // o Mercado Pago exige um e-mail do pagador; o site não pede
const ORIGENS = new Set([SITE, "http://localhost:5500"]);
const MINUTOS = 30; // validade do Pix

const cors = (req: Request) => {
  const o = req.headers.get("origin") ?? "";
  return { "Access-Control-Allow-Origin": ORIGENS.has(o) ? o : SITE, "Access-Control-Allow-Headers": "apikey, authorization, content-type, x-client-info", "Access-Control-Allow-Methods": "GET, POST, OPTIONS", Vary: "Origin" };
};
const resp = (req: Request, body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors(req), "Content-Type": "application/json", "Cache-Control": "no-store" } });

class ErroDb extends Error { constructor(m: string, public status: number, public code?: string) { super(m) } }
async function db(caminho: string, init: RequestInit = {}) {
  const r = await fetch(`${URL_SB}/rest/v1/${caminho}`, { ...init, headers: { apikey: CHAVE, "Content-Type": "application/json", Prefer: "return=representation", ...(init.headers ?? {}) } });
  const t = await r.text(); const d = t ? JSON.parse(t) : null;
  if (!r.ok) throw new ErroDb(d?.message ?? r.statusText, r.status, d?.code);
  return d;
}
async function mp(caminho: string, init: RequestInit = {}) {
  const r = await fetch(`https://api.mercadopago.com${caminho}`, { ...init, headers: { Authorization: `Bearer ${MP}`, "Content-Type": "application/json", ...(init.headers ?? {}) } });
  const d = await r.json().catch(() => null);
  if (!r.ok) { console.error("Mercado Pago", r.status, JSON.stringify(d)?.slice(0, 500)); throw new Error(`Mercado Pago ${r.status}`) }
  return d;
}

let cacheMenu: { t: number; v: ReturnType<typeof lerMenu> | null } = { t: 0, v: null };
async function menu() {
  if (cacheMenu.v && Date.now() - cacheMenu.t < 5 * 60_000) return cacheMenu.v;
  const r = await fetch(`${SITE}/?menu=${Date.now()}`, { headers: { "Cache-Control": "no-cache" } });
  if (!r.ok) throw new Error(`site ${r.status}`);
  cacheMenu = { t: Date.now(), v: lerMenu(await r.text()) };
  return cacheMenu.v;
}

const hora = (d: Date) => new Date(d.getTime() - 3 * 3600_000).toISOString().replace("Z", "-03:00"); // formato do Mercado Pago, em Belém
const txt = (v: unknown, max: number) => (typeof v === "string" && v.trim() ? v.trim().slice(0, max) : null);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type Linha = { id: number; pix_status: string; mp_id: string | null; pix_expira: string | null; total: number };
// aplica o estado real do pagamento (lido da API do Mercado Pago) ao pedido
async function aplicar(p: Linha, pag: { status: string; transaction_amount: number; date_approved?: string }) {
  if (p.pix_status === "pago") return "pago";
  let novo: string | null = null; const extra: Record<string, unknown> = {};
  if (pag.status === "approved" && Number(pag.transaction_amount) + 0.001 >= Number(p.total)) { novo = "pago"; extra.pago_em = pag.date_approved ?? new Date().toISOString() }
  else if (["cancelled", "rejected", "refunded", "charged_back"].includes(pag.status)) novo = p.pix_status === "pendente" ? (pag.status === "cancelled" ? "expirado" : "cancelado") : null;
  else if (p.pix_status === "pendente" && p.pix_expira && Date.now() > new Date(p.pix_expira).getTime() + 2 * 60_000) novo = "expirado";
  if (!novo || novo === p.pix_status) return p.pix_status;
  const filtro = novo === "pago" ? "pix_status=in.(pendente,expirado)" : "pix_status=eq.pendente";
  await db(`pedidos?id=eq.${p.id}&${filtro}`, { method: "PATCH", body: JSON.stringify({ pix_status: novo, ...extra }), headers: { Prefer: "return=minimal" } });
  return novo;
}

async function criar(req: Request) {
  if (!MP) return resp(req, { erro: "Pix pelo site indisponível no momento. Escolha outra forma de pagamento." }, 503);
  const b = await req.json().catch(() => null);
  if (!b || typeof b !== "object") return resp(req, { erro: "Pedido inválido." }, 400);
  let c;
  try { c = conferir(b, await menu()) } catch (e) {
    if (e instanceof Recusado) return resp(req, { erro: e.message }, 400);
    console.error("cardápio", String(e)); return resp(req, { erro: "Não foi possível conferir o cardápio agora. Tente de novo." }, 503);
  }
  const numero = Number.isInteger(b.numero) && b.numero >= 1000 && b.numero <= 9999 ? b.numero : 1000 + Math.floor(Math.random() * 9000);
  const nome = txt(b.nome, 80), telefone = txt(b.telefone, 20);
  if (!nome || !telefone) return resp(req, { erro: "Informe nome e telefone." }, 400);
  // entrega sem localização não tem como conferir a taxa: obrigatória, como no site
  if (b.tipo === "entrega" && !(typeof b.mapa === "string" && /^https:\/\/www\.google\.com\/maps\?q=-?[0-9.]+,-?[0-9.]+$/.test(b.mapa)))
    return resp(req, { erro: "Para entrega, compartilhe sua localização. Se preferir não compartilhar, escolha Retirar no balcão." }, 400);
  const acesso = crypto.randomUUID(), expira = new Date(Date.now() + MINUTOS * 60_000);
  let ped: { id: number };
  try {
    [ped] = await db("pedidos", { method: "POST", body: JSON.stringify({
      numero, teste: b.teste === true, tipo: b.tipo, nome, telefone,
      endereco: b.tipo === "entrega" ? txt(b.endereco, 300) : null, referencia: b.tipo === "entrega" ? txt(b.referencia, 140) : null,
      mapa: typeof b.mapa === "string" && /^https:\/\/www\.google\.com\/maps\?q=-?[0-9.]+,-?[0-9.]+$/.test(b.mapa) ? b.mapa : null,
      itens: c.itens, observacao: txt(b.observacao, 300), subtotal: c.subtotal, taxa: c.taxa, total: c.total,
      pagamento: "Pix", pix_status: "pendente", pix_expira: expira.toISOString(), acesso,
    }) });
  } catch (e) {
    if (e instanceof ErroDb && e.code === "P0001") return resp(req, { erro: "Muitos pedidos em pouco tempo. Aguarde alguns minutos." }, 429);
    console.error("banco", String(e)); return resp(req, { erro: "Confira os dados do pedido e tente de novo." }, 400);
  }
  let pag;
  try {
    pag = await mp("/v1/payments", { method: "POST", headers: { "X-Idempotency-Key": acesso }, body: JSON.stringify({
      transaction_amount: c.total, description: `Fabi Burguer - pedido #${numero}`, payment_method_id: "pix",
      external_reference: String(ped.id), notification_url: `${URL_SB}/functions/v1/pix/webhook`, date_of_expiration: hora(expira),
      payer: { email: EMAIL, first_name: nome.split(/\s+/)[0].slice(0, 40) },
    }) });
  } catch {
    await db(`pedidos?id=eq.${ped.id}`, { method: "PATCH", body: JSON.stringify({ pix_status: "cancelado" }), headers: { Prefer: "return=minimal" } }).catch(() => {});
    return resp(req, { erro: "Não foi possível gerar o Pix agora. Tente de novo ou escolha outra forma de pagamento." }, 502);
  }
  const td = pag?.point_of_interaction?.transaction_data ?? {};
  await db(`pedidos?id=eq.${ped.id}`, { method: "PATCH", body: JSON.stringify({ mp_id: String(pag.id) }), headers: { Prefer: "return=minimal" } });
  return resp(req, { id: ped.id, numero, acesso, subtotal: c.subtotal, taxa: c.taxa, total: c.total, qr: td.qr_code ?? "", qr64: td.qr_code_base64 ?? "", expira: expira.toISOString() });
}

async function status(req: Request, u: URL) {
  const id = u.searchParams.get("id") ?? "", acesso = u.searchParams.get("acesso") ?? "";
  if (!/^\d{1,12}$/.test(id) || !UUID.test(acesso)) return resp(req, { erro: "Consulta inválida." }, 400);
  const [p] = await db(`pedidos?id=eq.${id}&acesso=eq.${acesso}&select=id,pix_status,mp_id,pix_expira,total`) as Linha[];
  if (!p) return resp(req, { erro: "Pedido não encontrado." }, 404);
  let st = p.pix_status;
  if (st === "pendente" && p.mp_id && MP) { try { st = await aplicar(p, await mp(`/v1/payments/${p.mp_id}`)) } catch { /* tenta de novo na próxima consulta */ } }
  return resp(req, { status: st });
}

async function webhook(req: Request, u: URL) {
  const b = await req.json().catch(() => ({}));
  const tipo = b?.type ?? u.searchParams.get("type") ?? u.searchParams.get("topic");
  const id = String(b?.data?.id ?? u.searchParams.get("data.id") ?? u.searchParams.get("id") ?? "");
  if (tipo !== "payment" || !/^\d{1,20}$/.test(id) || !MP) return resp(req, { ok: true });
  const pag = await mp(`/v1/payments/${id}`); // nunca confia no corpo do aviso: lê o pagamento direto no Mercado Pago
  const ref = String(pag?.external_reference ?? "");
  if (!/^\d{1,12}$/.test(ref)) return resp(req, { ok: true });
  const [p] = await db(`pedidos?id=eq.${ref}&mp_id=eq.${id}&select=id,pix_status,mp_id,pix_expira,total`) as Linha[];
  if (p) await aplicar(p, pag);
  return resp(req, { ok: true });
}

async function saude(req: Request) {
  if (!MP) return resp(req, { mp: "sem MP_ACCESS_TOKEN" }, 503);
  try { const m = await mp("/v1/payment_methods"); return resp(req, { mp: "ok", pix: Array.isArray(m) && m.some((x: { id: string }) => x.id === "pix"), producao: MP.startsWith("APP_USR-") }) }
  catch { return resp(req, { mp: "token recusado" }, 502) }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors(req) });
  const u = new URL(req.url), p = u.pathname.replace(/\/+$/, "");
  try {
    if (p.endsWith("/webhook") && req.method === "POST") return await webhook(req, u);
    if (p.endsWith("/status") && req.method === "GET") return await status(req, u);
    if (p.endsWith("/saude") && req.method === "GET") return await saude(req);
    if (req.method === "POST") return await criar(req);
    return resp(req, { erro: "Rota não encontrada." }, 404);
  } catch (e) {
    console.error("pix", String(e));
    return resp(req, { erro: "Falha temporária. Tente de novo." }, 500); // 500 faz o Mercado Pago reenviar o aviso
  }
});
