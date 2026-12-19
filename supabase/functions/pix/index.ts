// Função "pix": recebe todos os pedidos do site, cobra o Pix pelo Mercado Pago e confirma o pagamento.
//   POST /pix/pedido    pedido em dinheiro ou cartão: confere preço, taxa e loja aberta, e manda para o painel
//   POST /pix           pedido em Pix: cria o pedido (pendente) e a cobrança; devolve QR e copia e cola
//   GET  /pix/status    o site pergunta se já foi pago (?id=&acesso=)
//   POST /pix/cancelar  o cliente desistiu do Pix para pagar de outro jeito (id, acesso)
//   POST /pix/webhook   aviso do Mercado Pago; a função confere direto na API antes de marcar como pago ou devolvido
//   GET  /pix/saude     confere se o Access Token funciona e se a conta aceita Pix
// Secrets: MP_ACCESS_TOKEN (obrigatório), MP_PAYER_EMAIL e SITE_URL (opcionais).
import { lerMenu, conferir, lojaAberta, Recusado } from "./calculo.js";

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

class ErroDb extends Error {
  code?: string;
  constructor(m: string, code?: string) { super(m); this.code = code }
}
async function db(caminho: string, init: RequestInit = {}) {
  const r = await fetch(`${URL_SB}/rest/v1/${caminho}`, { ...init, headers: { apikey: CHAVE, "Content-Type": "application/json", Prefer: "return=representation", ...(init.headers ?? {}) } });
  const t = await r.text(); const d = t ? JSON.parse(t) : null;
  if (!r.ok) throw new ErroDb(d?.message ?? r.statusText, d?.code);
  return d;
}
async function mp(caminho: string, init: RequestInit = {}) {
  const r = await fetch(`https://api.mercadopago.com${caminho}`, { ...init, headers: { Authorization: `Bearer ${MP}`, "Content-Type": "application/json", ...(init.headers ?? {}) } });
  const d = await r.json().catch(() => null);
  if (!r.ok) { console.error("Mercado Pago", r.status, JSON.stringify(d)?.slice(0, 500)); throw new Error(`Mercado Pago ${r.status}`) }
  return d;
}

// sempre do banco e sem cache: esgotado e preço novo valem na hora
const menu = async () => lerMenu(await db("cardapio?select=categoria,nome,preco,esgotado,opcoes&limit=500"));

const hora = (d: Date) => new Date(d.getTime() - 3 * 3600_000).toISOString().replace("Z", "-03:00"); // formato do Mercado Pago, em Belém
const txt = (v: unknown, max: number) => (typeof v === "string" && v.trim() ? v.trim().slice(0, max) : null);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type Linha = { id: number; pix_status: string; mp_id: string | null; pix_expira: string | null; total: number };
// aplica o estado real do pagamento (lido da API do Mercado Pago) ao pedido
async function aplicar(p: Linha, pag: { status: string; transaction_amount: number; date_approved?: string }) {
  if (p.pix_status === "pago") {
    if (!["refunded", "charged_back"].includes(pag.status)) return "pago";
    // Pix devolvido: sai do total vendido e aparece como cancelado no painel
    await db(`pedidos?id=eq.${p.id}&pix_status=eq.pago`, { method: "PATCH", body: JSON.stringify({ pix_status: "cancelado", cancelado_em: new Date().toISOString() }), headers: { Prefer: "return=minimal" } });
    return "cancelado";
  }
  let novo: string | null = null; const extra: Record<string, unknown> = {};
  if (pag.status === "approved" && Number(pag.transaction_amount) + 0.001 >= Number(p.total)) { novo = "pago"; extra.pago_em = pag.date_approved ?? new Date().toISOString() }
  else if (["cancelled", "rejected", "refunded", "charged_back"].includes(pag.status)) novo = p.pix_status === "pendente" ? (pag.status === "cancelled" ? "expirado" : "cancelado") : null;
  else if (p.pix_status === "pendente" && p.pix_expira && Date.now() > new Date(p.pix_expira).getTime() + 2 * 60_000) novo = "expirado";
  if (!novo || novo === p.pix_status) return p.pix_status;
  const filtro = novo === "pago" ? "pix_status=in.(pendente,expirado,cancelado)" : "pix_status=eq.pendente";
  await db(`pedidos?id=eq.${p.id}&${filtro}`, { method: "PATCH", body: JSON.stringify({ pix_status: novo, ...extra }), headers: { Prefer: "return=minimal" } });
  return novo;
}

// código da conexão para conter pedidos falsos: embaralhado com segredo e data, não dá para voltar ao IP nem ligar um dia ao outro
function ipDe(req: Request) { return (req.headers.get("cf-connecting-ip") ?? req.headers.get("x-forwarded-for")?.split(",")[0] ?? "").trim() }
async function redeDe(req: Request) {
  let ip = ipDe(req); if (!ip) return null;
  if (ip.includes(":")) { const [a, b] = ip.split("::"), x = a.split(":"); if (b !== undefined) while (x.length < 4) x.push("0"); ip = x.slice(0, 4).join(":") } // IPv6: o aparelho todo é um /64
  const h = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${CHAVE}|${new Date().toISOString().slice(0, 10)}|${ip}`));
  return [...new Uint8Array(h)].slice(0, 12).map((x) => x.toString(16).padStart(2, "0")).join("");
}

type Pedido = { id: number; numero: number; nome: string; acesso: string; subtotal: number; taxa: number; total: number; pagamento: string; pix_status: string | null; mp_id: string | null; pix_expira: string };
const COLS = "id,numero,nome,acesso,subtotal,taxa,total,pagamento,pix_status,mp_id,pix_expira";
const NA_ENTREGA = ["Dinheiro", "Cartão de crédito", "Cartão de débito"];

async function criar(req: Request, pix: boolean) {
  if (pix && !MP) return resp(req, { erro: "Pix pelo site indisponível no momento. Escolha outra forma de pagamento." }, 503);
  const b = await req.json().catch(() => null);
  if (!b || typeof b !== "object") return resp(req, { erro: "Pedido inválido." }, 400);
  // o mesmo envio de novo (internet caiu na resposta): devolve o pedido que já existe, sem duplicar
  const envio = typeof b.envio === "string" && UUID.test(b.envio) ? b.envio : null;
  const jaVeio = async () => (envio ? (await db(`pedidos?envio=eq.${envio}&select=${COLS}`) as Pedido[])[0] : undefined);
  const antes = await jaVeio();
  if (antes) return responder(req, antes);

  const pagamento = pix ? "Pix" : b.pagamento;
  if (!pix && !NA_ENTREGA.includes(pagamento)) return resp(req, { erro: "Escolha a forma de pagamento." }, 400);
  let c;
  try {
    const [m, [loja]] = await Promise.all([menu(), db("loja?id=eq.1&select=modo,ate,horarios,painel_ok")]);
    // 3 minutos de folga para quem tocou em enviar na hora de fechar
    if (b.teste !== true && !lojaAberta(loja) && !lojaAberta(loja, Date.now() - 3 * 60_000)) return resp(req, { erro: "A loja não está recebendo pedidos agora. Seu carrinho fica guardado para quando abrir.", fechada: true }, 409);
    c = conferir(b, m);
  } catch (e) {
    if (e instanceof Recusado) return resp(req, { erro: e.message }, 400);
    console.error("cardápio", String(e)); return resp(req, { erro: "Não foi possível conferir o cardápio agora. Tente de novo." }, 503);
  }
  const numero = Number.isInteger(b.numero) && b.numero >= 1000 && b.numero <= 9999 ? b.numero : 1000 + Math.floor(Math.random() * 9000);
  const nome = txt(b.nome, 80), telefone = txt(b.telefone, 20), entrega = b.tipo === "entrega";
  if (!nome || !telefone) return resp(req, { erro: "Informe nome e telefone." }, 400);
  if (entrega && !txt(b.endereco, 300)) return resp(req, { erro: "Informe o endereço de entrega." }, 400);
  let troco = null;
  if (pagamento === "Dinheiro" && b.troco_para != null) {
    troco = Number(b.troco_para);
    if (!(troco >= c.total && troco < 100000)) return resp(req, { erro: "O valor do troco deve ser igual ou maior que o total." }, 400);
  }
  let ped: Pedido;
  try {
    [ped] = await db(`pedidos?select=${COLS}`, { method: "POST", body: JSON.stringify({
      numero, teste: b.teste === true, tipo: b.tipo, nome, telefone,
      endereco: entrega ? txt(b.endereco, 300) : null, referencia: entrega ? txt(b.referencia, 140) : null, mapa: entrega ? b.mapa : null,
      itens: c.itens, observacao: txt(b.observacao, 300), subtotal: c.subtotal, taxa: c.taxa, total: c.total,
      pagamento, troco_para: troco, envio, rede: await redeDe(req), acesso: crypto.randomUUID(),
      ...(pix ? { pix_status: "pendente", pix_expira: new Date(Date.now() + MINUTOS * 60_000).toISOString() } : {}),
    }) });
  } catch (e) {
    if (e instanceof ErroDb && e.code === "23505") { const p = await jaVeio(); if (p) return responder(req, p) } // dois envios iguais ao mesmo tempo
    if (e instanceof ErroDb && e.code === "P0001") return resp(req, { erro: "Recebemos muitos pedidos seguidos. Aguarde alguns minutos e tente de novo, ou envie pelo WhatsApp." }, 429);
    console.error("banco", String(e)); return resp(req, { erro: "Confira os dados do pedido e tente de novo." }, 400);
  }
  return responder(req, ped);
}

async function responder(req: Request, p: Pedido) {
  const r = { id: p.id, numero: p.numero, acesso: p.acesso, subtotal: Number(p.subtotal), taxa: Number(p.taxa), total: Number(p.total) };
  if (p.pagamento !== "Pix") return resp(req, r);
  if (p.pix_status !== "pendente") return resp(req, { ...r, status: p.pix_status, expira: p.pix_expira });
  let pag;
  try {
    pag = p.mp_id ? await mp(`/v1/payments/${p.mp_id}`) : await mp("/v1/payments", { method: "POST", headers: { "X-Idempotency-Key": p.acesso }, body: JSON.stringify({
      transaction_amount: r.total, description: `Fabi Burguer - pedido #${p.numero}`, payment_method_id: "pix",
      external_reference: String(p.id), notification_url: `${URL_SB}/functions/v1/pix/webhook`, date_of_expiration: hora(new Date(p.pix_expira)),
      payer: { email: EMAIL, first_name: p.nome.split(/\s+/)[0].slice(0, 40) },
    }) });
  } catch {
    if (!p.mp_id) await db(`pedidos?id=eq.${p.id}`, { method: "PATCH", body: JSON.stringify({ pix_status: "cancelado" }), headers: { Prefer: "return=minimal" } }).catch(() => {});
    return resp(req, { erro: "Não foi possível gerar o Pix agora. Tente de novo ou escolha outra forma de pagamento." }, 502);
  }
  const td = pag?.point_of_interaction?.transaction_data ?? {};
  if (!p.mp_id) await db(`pedidos?id=eq.${p.id}`, { method: "PATCH", body: JSON.stringify({ mp_id: String(pag.id) }), headers: { Prefer: "return=minimal" } });
  return resp(req, { ...r, status: "pendente", qr: td.qr_code ?? "", qr64: td.qr_code_base64 ?? "", expira: p.pix_expira });
}

const acharPix = async (id: string, acesso: string) =>
  /^\d{1,12}$/.test(id) && UUID.test(acesso) ? (await db(`pedidos?id=eq.${id}&acesso=eq.${acesso}&pagamento=eq.Pix&select=id,pix_status,mp_id,pix_expira,total`) as Linha[])[0] : undefined;

// o cliente trocou a forma de pagamento: cancela a cobrança no Mercado Pago, para não pagar duas vezes. Se já pagou, avisa
async function cancelar(req: Request) {
  const b = await req.json().catch(() => ({}));
  const p = await acharPix(String(b?.id ?? ""), String(b?.acesso ?? ""));
  if (!p) return resp(req, { erro: "Pedido não encontrado." }, 404);
  if (p.pix_status !== "pendente" || !p.mp_id) return resp(req, { status: p.pix_status });
  let pag;
  try { pag = await mp(`/v1/payments/${p.mp_id}`, { method: "PUT", body: JSON.stringify({ status: "cancelled" }) }) }
  catch { pag = await mp(`/v1/payments/${p.mp_id}`) }
  return resp(req, { status: await aplicar(p, pag) });
}

async function status(req: Request, u: URL) {
  const p = await acharPix(u.searchParams.get("id") ?? "", u.searchParams.get("acesso") ?? "");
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
  try { const m = await mp("/v1/payment_methods"); return resp(req, { mp: "ok", pix: Array.isArray(m) && m.some((x: { id: string }) => x.id === "pix"), producao: MP.startsWith("APP_USR-"), rede: !!ipDe(req) }) }
  catch { return resp(req, { mp: "token recusado" }, 502) }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors(req) });
  const u = new URL(req.url), p = u.pathname.replace(/\/+$/, "");
  try {
    if (p.endsWith("/webhook") && req.method === "POST") return await webhook(req, u);
    if (p.endsWith("/status") && req.method === "GET") return await status(req, u);
    if (p.endsWith("/saude") && req.method === "GET") return await saude(req);
    if (p.endsWith("/cancelar") && req.method === "POST") return await cancelar(req);
    if (req.method === "POST") return await criar(req, !p.endsWith("/pedido"));
    return resp(req, { erro: "Rota não encontrada." }, 404);
  } catch (e) {
    console.error("pix", String(e));
    return resp(req, { erro: "Falha temporária. Tente de novo." }, 500); // 500 faz o Mercado Pago reenviar o aviso
  }
});
