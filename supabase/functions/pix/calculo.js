// Confere o pedido com os preços do cardápio guardado no banco (editado pelo painel). O valor do pedido sai daqui, nunca do navegador.

const BUR = ["Tradicionais", "Especiais", "Frango & Cia"]; // categorias que aceitam adicionais (igual ao site)
// promoção: itens a partir de PROMO_MIN reais ganham PROMO_PCT% de desconto (a entrega não entra). Igual a CFG.promoMin/promoPct no index.html
// PROMO_PCT = 0 desliga (a promoção de Natal, de 10%, acabou)
export const PROMO_MIN = 50, PROMO_PCT = 0;
export const TAXA_MAX = 30; // teto da taxa de entrega aceita (5 km × R$ 3 = R$ 15, com folga)

// entrega: igual a lojaLat, lojaLng, porKm, gratisAteKm, raioMaxKm e arredondar no CFG do index.html
export const ENTREGA = { lat: -1.3890947, lng: -48.4254632, porKm: 3, gratisKm: 0.6, raioKm: 5, arredondar: 0.5 };
export const MAPA = /^https:\/\/www\.google\.com\/maps\?q=(-?[0-9.]+),(-?[0-9.]+)$/;

const r2 = (v) => Math.round(v * 100) / 100;

// linhas da tabela public.cardapio
export function lerMenu(linhas) {
  if (!Array.isArray(linhas) || !linhas.length) throw new Error("cardápio vazio");
  const itens = new Map(), adicionais = new Map();
  for (const l of linhas) {
    const i = { p: Number(l.preco), e: !!l.esgotado, comAdicional: BUR.includes(l.categoria), op: new Map((l.opcoes ?? []).map((o) => [o.n, { p: Number(o.p) || 0, e: !!o.e }])) };
    if (!isFinite(i.p) || i.p < 0) throw new Error("preço inválido no cardápio");
    if (l.categoria === "Adicionais") adicionais.set(l.nome, i); else itens.set(l.nome, i);
  }
  return { itens, adicionais };
}

export class Recusado extends Error {}

// menor taxa possível para o ponto enviado: o caminho pelas ruas nunca é mais curto que a linha reta (5 m de folga para o arredondamento do GPS)
export function taxaMinima(mapa) {
  const m = MAPA.exec(typeof mapa === "string" ? mapa : "");
  if (!m) throw new Recusado("Para entrega, compartilhe sua localização. Se preferir não compartilhar, escolha Retirar no balcão.");
  const g = Math.PI / 180, la = +m[1], lo = +m[2], s1 = Math.sin((la - ENTREGA.lat) * g / 2), s2 = Math.sin((lo - ENTREGA.lng) * g / 2);
  const d = Math.max(0, 2 * 6371 * Math.asin(Math.sqrt(s1 * s1 + Math.cos(ENTREGA.lat * g) * Math.cos(la * g) * s2 * s2)) - 0.005);
  if (!(d <= ENTREGA.raioKm)) throw new Recusado("Endereço fora da área de entrega. Escolha Retirar no balcão.");
  return d < ENTREGA.gratisKm ? 0 : r2(Math.ceil(d * ENTREGA.porKm / ENTREGA.arredondar - 1e-9) * ENTREGA.arredondar);
}

// loja: linha da tabela public.loja (com painel_ok). Horário de Belém = UTC-3, sem horário de verão
export function lojaAberta(loja, agora = Date.now()) {
  const vale = loja.modo !== "auto" && (!loja.ate || new Date(loja.ate).getTime() > agora);
  if (vale && loja.modo !== "aberta") return false;
  if (loja.painel_ok === false) return false;
  if (vale) return true;
  const b = new Date(agora - 3 * 3600_000), dia = b.getUTCDay(), m = b.getUTCHours() * 60 + b.getUTCMinutes(), H = loja.horarios ?? {};
  const min = (x) => { const [h, n] = x.split(":"); return +h * 60 + +n };
  const ontem = H[(dia + 6) % 7], hoje = H[dia];
  if (ontem && min(ontem[1]) <= min(ontem[0]) && m < min(ontem[1])) return true;
  if (!hoje) return false;
  const abre = min(hoje[0]), fecha = min(hoje[1]);
  return m >= abre && (fecha <= abre || m < fecha);
}

export function conferir(pedido, menu) {
  const itens = pedido && pedido.itens;
  if (!Array.isArray(itens) || itens.length < 1 || itens.length > 60) throw new Recusado("Pedido sem itens.");
  const saida = itens.map((i) => {
    const q = i && i.q;
    if (!Number.isInteger(q) || q < 1 || q > 50) throw new Recusado("Quantidade inválida.");
    const it = menu.itens.get(i.n);
    if (!it) throw new Recusado("O cardápio mudou. Recarregue a página e monte o pedido de novo.");
    if (it.e) throw new Recusado(`${i.n} esgotou. Tire do pedido e tente de novo.`);
    let unit = it.p, nome = i.n;
    if (it.op.size || i.op) {
      const o = it.op.get(i.op);
      if (!o) throw new Recusado("O cardápio mudou. Recarregue a página e monte o pedido de novo.");
      if (o.e) throw new Recusado(`${i.n} (${i.op}) esgotou. Escolha outra opção.`);
      unit += o.p; nome = `${i.n} (${i.op})`;
    }
    const ad = Array.isArray(i.ad) ? i.ad : [];
    if (ad.length && !it.comAdicional) throw new Recusado("Adicional inválido.");
    if (ad.length > 10) throw new Recusado("Adicional inválido.");
    for (const a of ad) {
      const m = /^(\d{1,2})x (.+)$/.exec(String(a));
      if (!m || !menu.adicionais.has(m[2]) || +m[1] < 1 || +m[1] > 10) throw new Recusado("O cardápio mudou. Recarregue a página e monte o pedido de novo.");
      if (menu.adicionais.get(m[2]).e) throw new Recusado(`O adicional ${m[2]} esgotou. Tire do pedido e tente de novo.`);
      unit += menu.adicionais.get(m[2]).p * +m[1];
    }
    const obs = typeof i.obs === "string" ? i.obs.slice(0, 140) : "";
    return { q, n: nome, ad: ad.map(String), obs, t: r2(unit * q) };
  });
  const subtotal = r2(saida.reduce((s, i) => s + i.t, 0));
  let taxa = 0;
  if (pedido.tipo === "entrega") {
    taxa = pedido.taxa;
    if (typeof taxa !== "number" || !isFinite(taxa) || taxa < 0 || taxa > TAXA_MAX) throw new Recusado("A taxa de entrega precisa estar calculada. Compartilhe sua localização ou escolha Retirar no balcão.");
    taxa = r2(taxa);
    if (taxa + 0.009 < taxaMinima(pedido.mapa)) throw new Recusado("A taxa de entrega não confere com a sua localização. Toque na localização para atualizar e confira o pedido.");
  } else if (pedido.tipo !== "retirada") throw new Recusado("Escolha entrega ou retirada.");
  // conta em centavos, igual ao site, para o desconto bater até o último centavo
  const cent = Math.round(subtotal * 100);
  const desconto = PROMO_PCT > 0 && cent >= Math.round(PROMO_MIN * 100) ? Math.round(cent * PROMO_PCT / 100) / 100 : 0;
  const total = r2(subtotal - desconto + taxa);
  // o cliente só paga o valor que viu: se o preço mudou com a página aberta, pede para conferir
  if (typeof pedido.total === "number" && Math.abs(pedido.total - total) > 0.009) throw new Recusado("Os preços do cardápio mudaram. Recarregue a página e confira o pedido.");
  return { itens: saida, subtotal, desconto, taxa, total };
}
