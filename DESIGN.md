# Design: Fabi Burguer

Status: aprovada e implementada em 5 de novembro de 2026.

## Direção: "Acesa às 19h"

Base: direção *The dark room* (tasteskill, seed 280516157). Um campo escuro único, sem faixas, em que a comida é a coisa mais iluminada de cada tela.

**Ideia:** a loja só funciona à noite, das 19h à meia-noite, e fecha na quarta. Na página, esse horário real vira a luz. Com a loja aberta, as fotos ficam acesas. Com a loja fechada, ficam um pouco mais escuras, e o topo mostra quanto falta para abrir.

**Item interativo:** uma contagem real até a abertura ("Abre em 2 h 15 min"), calculada a partir de `CFG.horarios`. Sem JavaScript, aparecem os horários normais do rodapé.

**Modo:** a página continua sendo uma ferramenta de pedido. O objetivo é escolher e pedir rápido no celular. A expressão fica no topo e nas fotos; carrinho e formulário seguem discretos.

## Mantido

- Vermelho da marca, fundo carvão quente, Bricolage Grotesque e Inter.
- Fotos atuais. Nenhuma foto de banco de imagens ou conteúdo inventado.

Fora da direção sorteada, de propósito: a dupla Imbue/Albert Sans. É uma serifa de fachada de restaurante fino e não combina com hamburgueria de bairro. Bricolage já foi aprovada pelo dono.

## Tokens

```css
:root {
  /* cor */
  --ground: #0c0a09;      /* fundo único */
  --surface: #1c1917;     /* degrau de tom, sem borda */
  --surface-2: #292524;   /* controles */
  --ink: #fafaf9;         /* texto principal */
  --ink-2: #d6d3d1;       /* texto corrido secundário */
  --ink-3: #a8a29e;       /* notas */
  --accent: #c12612;      /* ação principal, uma por tela */
  --accent-ink: #e5604d;  /* acento em texto sobre fundo escuro */
  --confirm: #15803d;     /* só para enviar o pedido */
  --pix: #32bcad;         /* só no Pix */
  --danger: #fb7185;      /* erros */

  /* tipografia: 5 tamanhos, mínimo de 12 px */
  --text-xs: 0.75rem;     /* 12: notas */
  --text-sm: 0.875rem;    /* 14: apoio */
  --text-md: 1rem;        /* 16: corpo e campos */
  --text-lg: 1.375rem;    /* 22: nome do item, preço */
  --text-xl: clamp(2.25rem, 1.4rem + 4vw, 4.5rem); /* título */

  /* espaço: base 4 */
  --s-1: 4px; --s-2: 8px; --s-3: 12px; --s-4: 16px;
  --s-6: 24px; --s-8: 32px; --s-12: 48px; --s-16: 64px;

  /* forma */
  --radius-control: 12px; /* botões, campos */
  --radius-media: 16px;   /* fotos e cards */
  --radius-round: 999px;  /* contadores */
  --touch: 44px;

  /* profundidade: só o que flutua tem sombra */
  --shadow-float: 0 12px 32px rgb(0 0 0 / .5);

  /* movimento */
  --ease: cubic-bezier(.23, 1, .32, 1);
  --dur-fast: 150ms;
  --dur-base: 220ms;
}
```

## Regras

- Uma ação principal por tela.
- Superfícies separadas por degrau de tom. Sem cards dentro de cards.
- Sem emojis como ícones: categorias usam ícones SVG do mesmo conjunto, ou só texto.
- Texto de interface com 12 px ou mais; campos com 16 px; toque de 44 px.
- Títulos com até duas linhas, sem selo acima do título.
- Movimento só em `transform` e `opacity`, curto, interrompível e com `prefers-reduced-motion`.
