// Confere o pedido com os preços do cardápio publicado no site. O valor cobrado no Pix sai daqui, nunca do navegador.

const BUR = ["Tradicionais", "Especiais", "Frango & Cia"]; // categorias que aceitam adicionais (igual ao site)
export const TAXA_MAX = 30; // teto da taxa de entrega aceita (5 km × R$ 3 = R$ 15, com folga)

const r2 = (v) => Math.round(v * 100) / 100;

export function lerMenu(html) {
  const m = String(html).match(/<script type="application\/json" id="menu-dados">([\s\S]*?)<\/script>/);
  if (!m) throw new Error("cardápio não encontrado no site");
  const menu = JSON.parse(m[1]);
  const precos = new Map(), adicionais = new Map(), comAdicional = new Set();
  for (const g of menu) {
    for (const [n, , p] of g.items) {
      precos.set(n, p);
      if (g.c === "Adicionais") adicionais.set(n, p);
      if (BUR.includes(g.c)) comAdicional.add(n);
    }
  }
  return { precos, adicionais, comAdicional };
}

export class Recusado extends Error {}

export function conferir(pedido, menu) {
  const itens = pedido && pedido.itens;
  if (!Array.isArray(itens) || itens.length < 1 || itens.length > 60) throw new Recusado("Pedido sem itens.");
  const saida = itens.map((i) => {
    const q = i && i.q;
    if (!Number.isInteger(q) || q < 1 || q > 50) throw new Recusado("Quantidade inválida.");
    if (!menu.precos.has(i.n)) throw new Recusado("O cardápio mudou. Recarregue a página e monte o pedido de novo.");
    let unit = menu.precos.get(i.n);
    const ad = Array.isArray(i.ad) ? i.ad : [];
    if (ad.length && !menu.comAdicional.has(i.n)) throw new Recusado("Adicional inválido.");
    if (ad.length > 10) throw new Recusado("Adicional inválido.");
    for (const a of ad) {
      const m = /^(\d{1,2})x (.+)$/.exec(String(a));
      if (!m || !menu.adicionais.has(m[2]) || +m[1] < 1 || +m[1] > 10) throw new Recusado("O cardápio mudou. Recarregue a página e monte o pedido de novo.");
      unit += menu.adicionais.get(m[2]) * +m[1];
    }
    const obs = typeof i.obs === "string" ? i.obs.slice(0, 140) : "";
    return { q, n: i.n, ad: ad.map(String), obs, t: r2(unit * q) };
  });
  const subtotal = r2(saida.reduce((s, i) => s + i.t, 0));
  let taxa = 0;
  if (pedido.tipo === "entrega") {
    taxa = pedido.taxa;
    if (typeof taxa !== "number" || !isFinite(taxa) || taxa < 0 || taxa > TAXA_MAX) throw new Recusado("Para pagar com Pix pelo site, a taxa de entrega precisa estar calculada. Compartilhe sua localização ou escolha outra forma de pagamento.");
    taxa = r2(taxa);
  } else if (pedido.tipo !== "retirada") throw new Recusado("Escolha entrega ou retirada.");
  return { itens: saida, subtotal, taxa, total: r2(subtotal + taxa) };
}
