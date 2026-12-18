// Confere o pedido com os preços do cardápio guardado no banco (editado pelo painel). O valor cobrado no Pix sai daqui, nunca do navegador.

const BUR = ["Tradicionais", "Especiais", "Frango & Cia"]; // categorias que aceitam adicionais (igual ao site)
// promoção: itens a partir de PROMO_MIN reais ganham PROMO_PCT% de desconto (a entrega não entra). Igual a CFG.promoMin/promoPct no index.html
export const PROMO_MIN = 50, PROMO_PCT = 10;
export const TAXA_MAX = 30; // teto da taxa de entrega aceita (5 km × R$ 3 = R$ 15, com folga)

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
    if (typeof taxa !== "number" || !isFinite(taxa) || taxa < 0 || taxa > TAXA_MAX) throw new Recusado("Para pagar com Pix pelo site, a taxa de entrega precisa estar calculada. Compartilhe sua localização ou escolha outra forma de pagamento.");
    taxa = r2(taxa);
  } else if (pedido.tipo !== "retirada") throw new Recusado("Escolha entrega ou retirada.");
  // conta em centavos, igual ao site, para o desconto bater até o último centavo
  const cent = Math.round(subtotal * 100);
  const desconto = PROMO_PCT > 0 && cent >= Math.round(PROMO_MIN * 100) ? Math.round(cent * PROMO_PCT / 100) / 100 : 0;
  const total = r2(subtotal - desconto + taxa);
  // o cliente só paga o valor que viu: se o preço mudou com a página aberta, pede para conferir
  if (typeof pedido.total === "number" && Math.abs(pedido.total - total) > 0.009) throw new Recusado("Os preços do cardápio mudaram. Recarregue a página e confira o pedido.");
  return { itens: saida, subtotal, desconto, taxa, total };
}
