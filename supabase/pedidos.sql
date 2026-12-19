-- Fabi Burguer: banco de pedidos para impressão automática.
-- Rode uma vez no projeto Supabase da loja: painel do Supabase > SQL Editor > cole tudo > Run.
-- Pode rodar de novo sem problema: os comandos são idempotentes.

-- 1. Pedidos -----------------------------------------------------------------
create table if not exists public.pedidos (
  id          bigint generated always as identity primary key,
  numero      int         not null check (numero between 1000 and 9999),
  criado_em   timestamptz not null default now(),
  teste       boolean     not null default false,
  tipo        text        not null check (tipo in ('entrega', 'retirada')),
  nome        text        not null check (char_length(nome) between 1 and 80),
  telefone    text        not null check (char_length(telefone) between 8 and 20),
  endereco    text                 check (char_length(endereco) <= 300),
  referencia  text                 check (char_length(referencia) <= 140),
  mapa        text                 check (mapa is null or mapa ~ '^https://www\.google\.com/maps\?q=-?[0-9.]+,-?[0-9.]+$'),
  itens       jsonb       not null check (jsonb_typeof(itens) = 'array' and jsonb_array_length(itens) between 1 and 60 and pg_column_size(itens) < 20000),
  observacao  text                 check (char_length(observacao) <= 300),
  subtotal    numeric(10,2) not null check (subtotal >= 0 and subtotal < 100000),
  taxa        numeric(10,2)        check (taxa >= 0 and taxa < 1000),
  total       numeric(10,2) not null check (total >= 0 and total < 100000),
  pagamento   text        not null check (char_length(pagamento) <= 40),
  troco_para  numeric(10,2)        check (troco_para >= 0 and troco_para < 100000),
  impresso_em timestamptz
);

create index if not exists pedidos_criado_em_idx on public.pedidos (criado_em desc);

-- 2. Equipe da loja: só quem estiver aqui vê os pedidos ------------------------
create table if not exists public.equipe (
  user_id uuid primary key references auth.users (id) on delete cascade,
  criado_em timestamptz not null default now()
);

create or replace function public.eh_equipe()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.equipe where user_id = (select auth.uid()));
$$;

revoke all on function public.eh_equipe() from public, anon;
grant execute on function public.eh_equipe() to authenticated;

-- 3. Permissões ---------------------------------------------------------------
alter table public.pedidos enable row level security;
alter table public.equipe  enable row level security;

revoke all on public.pedidos from anon, authenticated;
revoke all on public.equipe  from anon, authenticated;

-- o site (anon) só pode inserir, e só estas colunas: nunca lê, nunca altera
grant insert (numero, teste, tipo, nome, telefone, endereco, referencia, mapa, itens, observacao, subtotal, taxa, total, pagamento, troco_para)
  on public.pedidos to anon;
-- a equipe lê e marca como impresso
grant select on public.pedidos to authenticated;
grant update (impresso_em) on public.pedidos to authenticated;
grant select on public.equipe to authenticated;

drop policy if exists "site cria pedido" on public.pedidos;
create policy "site cria pedido" on public.pedidos
  for insert to anon
  with check (impresso_em is null);

drop policy if exists "equipe le pedidos" on public.pedidos;
create policy "equipe le pedidos" on public.pedidos
  for select to authenticated
  using ((select public.eh_equipe()));

drop policy if exists "equipe marca impresso" on public.pedidos;
create policy "equipe marca impresso" on public.pedidos
  for update to authenticated
  using ((select public.eh_equipe()))
  with check ((select public.eh_equipe()));

drop policy if exists "equipe ve a si mesma" on public.equipe;
create policy "equipe ve a si mesma" on public.equipe
  for select to authenticated
  using (user_id = (select auth.uid()));

-- 4. Freio contra abuso: evita que alguém encha a impressora de pedidos falsos --
create or replace function public.limitar_pedidos()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select count(*) from public.pedidos where criado_em > now() - interval '10 minutes') >= 40 then
    raise exception 'muitos pedidos em pouco tempo' using errcode = 'P0001';
  end if;
  if (select count(*) from public.pedidos
      where telefone = new.telefone and criado_em > now() - interval '10 minutes') >= 4 then
    raise exception 'muitos pedidos do mesmo telefone' using errcode = 'P0001';
  end if;
  new.criado_em := now();
  new.impresso_em := null;
  return new;
end;
$$;

revoke all on function public.limitar_pedidos() from public, anon, authenticated;

drop trigger if exists limitar_pedidos on public.pedidos;
create trigger limitar_pedidos
  before insert on public.pedidos
  for each row execute function public.limitar_pedidos();

-- 5. Tempo real: o painel recebe o pedido na hora -------------------------------
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'pedidos') then
    alter publication supabase_realtime add table public.pedidos;
  end if;
end;
$$;

-- 6. Guarda por 30 dias e apaga sozinho -----------------------------------------
-- Prazo definido para a impressão e conferência dos pedidos. Se mudar aqui, mude também na Política de Privacidade.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.unschedule(jobid) from cron.job where jobname = 'apagar-pedidos-antigos';
    perform cron.schedule('apagar-pedidos-antigos', '15 6 * * *',
      $job$delete from public.pedidos where criado_em < now() - interval '30 days'$job$);
  end if;
end;
$$;

-- 7. Status da loja: o painel abre, fecha ou pausa; o site obedece ------------
-- auto = segue o horário do site · aberta/fechada = manual, até voltar ao auto
-- pausada = sem pedidos até "ate" (ou até retomar, se "ate" for vazio)
create table if not exists public.loja (
  id            int         primary key default 1 check (id = 1),
  modo          text        not null default 'auto' check (modo in ('auto', 'aberta', 'fechada', 'pausada')),
  ate           timestamptz,
  atualizado_em timestamptz not null default now()
);
insert into public.loja (id) values (1) on conflict do nothing;

alter table public.loja enable row level security;
revoke all on public.loja from anon, authenticated;
grant select (id, modo, ate, atualizado_em) on public.loja to anon, authenticated;
grant update (modo, ate) on public.loja to authenticated;

drop policy if exists "todos veem o status" on public.loja;
create policy "todos veem o status" on public.loja
  for select to anon, authenticated
  using (true);

drop policy if exists "equipe muda o status" on public.loja;
create policy "equipe muda o status" on public.loja
  for update to authenticated
  using ((select public.eh_equipe()))
  with check ((select public.eh_equipe()));

create or replace function public.ajustar_loja()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.modo <> 'pausada' then new.ate := null; end if;
  if new.ate is not null and new.ate > now() + interval '12 hours' then
    raise exception 'pausa de no máximo 12 horas' using errcode = 'P0001';
  end if;
  new.atualizado_em := now();
  return new;
end;
$$;

revoke all on function public.ajustar_loja() from public, anon, authenticated;

drop trigger if exists ajustar_loja on public.loja;
create trigger ajustar_loja
  before update on public.loja
  for each row execute function public.ajustar_loja();

-- 8. Pix pelo Mercado Pago ----------------------------------------------------
-- O pedido em Pix é criado só pela função "pix" (servidor), que recalcula o valor e gera a cobrança.
-- O painel só imprime quando pix_status = 'pago'. Dinheiro e cartão continuam como antes.
alter table public.pedidos add column if not exists pix_status text check (pix_status in ('pendente', 'pago', 'expirado', 'cancelado'));
alter table public.pedidos add column if not exists mp_id      text;
alter table public.pedidos add column if not exists pix_expira timestamptz;
alter table public.pedidos add column if not exists pago_em    timestamptz;
alter table public.pedidos add column if not exists acesso     uuid;
create index if not exists pedidos_pix_pago_idx on public.pedidos (pago_em desc) where pix_status = 'pago';

-- o site (anon) não cria pedido em Pix direto no banco: Pix passa sempre pela função
drop policy if exists "site cria pedido" on public.pedidos;
create policy "site cria pedido" on public.pedidos
  for insert to anon
  with check (impresso_em is null and pagamento <> 'Pix');

-- 9. Depois de rodar este arquivo --------------------------------------------
-- a) Authentication > Users > Add user: crie o login da loja (e-mail e senha forte).
-- b) Authentication > Sign In / Providers: desligue "Allow new users to sign up".
-- c) Rode a linha abaixo trocando o e-mail pelo do login criado:
--    insert into public.equipe (user_id) select id from auth.users where email = 'email-da-loja@exemplo.com' on conflict do nothing;

-- 10. Localização obrigatória na entrega (14/12/2026) --------------------------
-- Sem localização não dá para calcular a taxa pela distância. Retirada continua sem.
drop policy if exists "site cria pedido" on public.pedidos;
create policy "site cria pedido" on public.pedidos
  for insert to anon
  with check (
    impresso_em is null and pagamento <> 'Pix'
    and (tipo = 'retirada' or (taxa is not null and mapa ~ '^https://www\.google\.com/maps\?q=-?[0-9.]+,-?[0-9.]+$'))
  );

-- 11. Cardápio editado pelo painel (17/12/2026) --------------------------------
-- O site e a função do Pix leem esta tabela. "chave" guarda o nome original, para a foto não se perder se o item mudar de nome.
-- opcoes: escolha obrigatória de um sabor ou tipo, ex.: [{"n": "Sabor A", "p": 0, "e": false}] (p = acréscimo em R$, e = esgotado)
create table if not exists public.cardapio (
  id            bigint generated always as identity primary key,
  ordem         int           not null default 100000,
  categoria     text          not null check (categoria in ('Tradicionais', 'Especiais', 'Frango & Cia', 'Adicionais', 'Porções', 'Combos', 'Bebidas')),
  chave         text,
  nome          text          not null check (char_length(nome) between 1 and 60 and nome = btrim(nome)),
  descricao     text          not null default '' check (char_length(descricao) <= 300),
  preco         numeric(10,2) not null check (preco >= 0 and preco <= 1000),
  esgotado      boolean       not null default false,
  opcoes_titulo text          not null default '' check (char_length(opcoes_titulo) <= 60),
  opcoes        jsonb         not null default '[]',
  atualizado_em timestamptz   not null default now()
);
create unique index if not exists cardapio_nome_idx on public.cardapio (lower(nome));

alter table public.cardapio enable row level security;
revoke all on public.cardapio from anon, authenticated;
grant select on public.cardapio to anon, authenticated, service_role;
grant insert (ordem, categoria, nome, descricao, preco, esgotado, opcoes_titulo, opcoes) on public.cardapio to authenticated;
grant update (ordem, categoria, nome, descricao, preco, esgotado, opcoes_titulo, opcoes) on public.cardapio to authenticated;
grant delete on public.cardapio to authenticated;

drop policy if exists "todos veem o cardapio" on public.cardapio;
create policy "todos veem o cardapio" on public.cardapio
  for select to anon, authenticated
  using (true);

drop policy if exists "equipe cria item" on public.cardapio;
create policy "equipe cria item" on public.cardapio
  for insert to authenticated
  with check ((select public.eh_equipe()));

drop policy if exists "equipe edita item" on public.cardapio;
create policy "equipe edita item" on public.cardapio
  for update to authenticated
  using ((select public.eh_equipe()))
  with check ((select public.eh_equipe()));

drop policy if exists "equipe exclui item" on public.cardapio;
create policy "equipe exclui item" on public.cardapio
  for delete to authenticated
  using ((select public.eh_equipe()));

-- confere as opções e protege a chave
create or replace function public.ajustar_cardapio()
returns trigger
language plpgsql
set search_path = ''
as $$
declare o jsonb; nomes text[] := '{}';
begin
  if jsonb_typeof(new.opcoes) <> 'array' or jsonb_array_length(new.opcoes) > 30 then
    raise exception 'opções inválidas' using errcode = 'P0001';
  end if;
  for o in select * from jsonb_array_elements(new.opcoes) loop
    if jsonb_typeof(o) <> 'object' or jsonb_typeof(o->'n') is distinct from 'string' or jsonb_typeof(o->'p') is distinct from 'number'
       or jsonb_typeof(o->'e') is distinct from 'boolean' then
      raise exception 'opções inválidas' using errcode = 'P0001';
    end if;
    if char_length(btrim(o->>'n')) not between 1 and 40 or (o->>'p')::numeric not between 0 and 200 or lower(btrim(o->>'n')) = any (nomes) then
      raise exception 'opções inválidas' using errcode = 'P0001';
    end if;
    nomes := nomes || lower(btrim(o->>'n'));
  end loop;
  if new.categoria = 'Adicionais' and jsonb_array_length(new.opcoes) > 0 then
    raise exception 'adicional não tem opções' using errcode = 'P0001';
  end if;
  new.chave := case when tg_op = 'UPDATE' then old.chave else new.nome end;
  new.atualizado_em := now();
  return new;
end;
$$;
revoke all on function public.ajustar_cardapio() from public, anon, authenticated;

drop trigger if exists ajustar_cardapio on public.cardapio;
create trigger ajustar_cardapio
  before insert or update on public.cardapio
  for each row execute function public.ajustar_cardapio();

-- avisa o site, pela tabela loja, que o cardápio mudou: ele só baixa a lista de novo quando precisa
alter table public.loja add column if not exists cardapio_em timestamptz not null default now();
grant select (cardapio_em) on public.loja to anon, authenticated;

create or replace function public.avisar_cardapio()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.loja set cardapio_em = clock_timestamp() where id = 1;
  return null;
end;
$$;
revoke all on function public.avisar_cardapio() from public, anon, authenticated;

drop trigger if exists avisar_cardapio on public.cardapio;
create trigger avisar_cardapio
  after insert or update or delete on public.cardapio
  for each statement execute function public.avisar_cardapio();

-- primeira carga: os mesmos itens e preços que estavam no site. Só entra se a tabela estiver vazia.
insert into public.cardapio (ordem, categoria, nome, descricao, preco)
select * from (values
  (10, 'Tradicionais', 'Hambúrguer', 'Pão, carne, molho da casa, alface, tomate e repolho', 15),
  (20, 'Tradicionais', 'X Burguer', 'Pão, carne, queijo, molho da casa, alface, tomate e repolho', 16),
  (30, 'Tradicionais', 'X Egg Burguer', 'Pão, carne, ovo, queijo, molho da casa, alface, tomate e repolho', 17),
  (40, 'Tradicionais', 'X Calabresa', 'Pão, carne, queijo, calabresa, molho da casa, alface, tomate e repolho', 18),
  (50, 'Tradicionais', 'X Egg Calabresa', 'Pão, carne, ovo, queijo, calabresa, molho da casa, alface, tomate e repolho', 19),
  (60, 'Tradicionais', 'X Bacon', 'Pão, carne, queijo, bacon, molho da casa, alface, tomate e repolho', 20),
  (70, 'Tradicionais', 'X Egg Bacon', 'Pão, carne, ovo, queijo, bacon, molho da casa, alface, tomate e repolho', 21),
  (80, 'Tradicionais', 'X Tudo da Casa', 'Pão, carne, ovo, queijo, bacon, calabresa, presunto, frango, salsicha, molho da casa, alface, tomate e repolho', 25),
  (90, 'Tradicionais', 'X Dog', 'Pão, carne, salsicha, queijo, ovo, molho da casa, alface, tomate e repolho', 15),
  (100, 'Especiais', 'X Cheddar', 'Pão, 2 carnes 90g, molho cheddar, queijo, bacon, cebola caramelizada, molho da casa, alface, tomate e repolho. Acompanha batata chips', 25),
  (110, 'Especiais', 'X Bacon Duplo', 'Pão, 2 carnes 90g, 2 queijos, 2 bacon, molho da casa, alface, tomate e repolho. Acompanha batata chips', 28),
  (120, 'Especiais', 'Black Angus', 'Pão, carne 90g, queijo, cebola caramelizada, anel de cebola, redução de costela, molho da casa, alface, tomate e repolho. Acompanha batata chips', 26),
  (130, 'Especiais', 'Big Calabresa', 'Pão, 2x carne 90g, queijo, 2x calabresa, molho da casa, alface, tomate e repolho. Acompanha batata chips', 24),
  (140, 'Frango & Cia', 'KFC da Casa', 'Pão, frango empanado, queijo, presunto, creme 4 queijos, alface, tomate e repolho', 23),
  (150, 'Frango & Cia', 'Franbacon', 'Pão, frango, ovo, queijo, bacon, molho da casa, alface, tomate e repolho', 19),
  (160, 'Frango & Cia', 'X Frango', 'Pão, frango, queijo, presunto, molho da casa, alface, tomate e repolho', 16),
  (170, 'Adicionais', 'Carne 90g', '', 7),
  (180, 'Adicionais', 'Bacon', '', 5),
  (190, 'Adicionais', 'Calabresa', '', 4),
  (200, 'Adicionais', 'Queijo', '', 3),
  (210, 'Adicionais', 'Frango', '', 5),
  (220, 'Adicionais', 'Ovo', '', 2),
  (230, 'Porções', 'Batata Chips', '', 10),
  (240, 'Porções', 'Batata Palito', '', 10),
  (250, 'Porções', 'Batata com Cheddar', '', 16),
  (260, 'Porções', 'Batata com Calabresa', '', 17),
  (270, 'Porções', 'Batata com Cheddar e Bacon', '', 20),
  (280, 'Porções', 'Batata com Nuggets', '', 23),
  (290, 'Combos', 'Rústico', 'X-Bacon Cheddar Crocante + batata rústica 150g + refrigerante lata', 37),
  (300, 'Combos', 'Super Combo', 'X-Burguer + batata frita 250g + refrigerante lata', 30),
  (310, 'Combos', 'Combo Família', 'X-Burguer + X Calabresa + X Bacon + batata frita 250g + Guaraná 1L', 70),
  (320, 'Combos', 'Casal Premium', 'X-Bacon + X Calabresa + batata frita 250g + Guaraná 1L', 55),
  (330, 'Combos', 'Combo Casal', 'X Calabresa + X Bacon + Guaraná 1L', 45),
  (340, 'Bebidas', 'Coca Cola 1L', '', 10),
  (350, 'Bebidas', 'Guaraná 1L', '', 10),
  (360, 'Bebidas', 'Refrigerante Lata', '', 6),
  (370, 'Bebidas', 'Suco de Frutas', '', 6)
) as v (ordem, categoria, nome, descricao, preco)
where not exists (select 1 from public.cardapio);

-- 12. Pedidos conferidos no servidor e loja que se ajusta sozinha (19/12/2026) --
-- Todo pedido passa pela função "pix", que confere preço, taxa, desconto e se a loja está aberta. O site não grava mais direto no banco.
alter table public.pedidos add column if not exists envio        uuid;        -- código do envio: tentar de novo não duplica o pedido
alter table public.pedidos add column if not exists rede         text;        -- código embaralhado da conexão, muda todo dia: só serve para conter pedidos falsos
alter table public.pedidos add column if not exists cancelado_em timestamptz; -- cancelado pela loja, ou Pix devolvido: sai do total vendido
alter table public.pedidos add column if not exists conferido_em timestamptz; -- pedido atrasado que a loja resolveu sem imprimir
create unique index if not exists pedidos_envio_idx on public.pedidos (envio);

revoke insert on public.pedidos from anon;
do $$
declare c text;
begin
  for c in select column_name from information_schema.columns where table_schema = 'public' and table_name = 'pedidos' loop
    execute format('revoke insert (%I) on public.pedidos from anon', c);
  end loop;
end;
$$;
drop policy if exists "site cria pedido" on public.pedidos;
grant update (cancelado_em, conferido_em) on public.pedidos to authenticated;

-- freio: 10 pedidos por conexão, 4 por telefone e 120 no total, a cada 10 minutos. Pedidos de teste contam à parte.
create or replace function public.limitar_pedidos()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare desde timestamptz := now() - interval '10 minutes';
begin
  if new.rede is not null and (select count(*) from public.pedidos where rede = new.rede and criado_em > desde) >= 10 then
    raise exception 'muitos pedidos da mesma conexão' using errcode = 'P0001';
  end if;
  if (select count(*) from public.pedidos where telefone = new.telefone and criado_em > desde) >= 4 then
    raise exception 'muitos pedidos do mesmo telefone' using errcode = 'P0001';
  end if;
  if (select count(*) from public.pedidos where teste = new.teste and criado_em > desde) >= 120 then
    raise exception 'muitos pedidos em pouco tempo' using errcode = 'P0001';
  end if;
  new.criado_em := now();
  new.impresso_em := null;
  return new;
end;
$$;
revoke all on function public.limitar_pedidos() from public, anon, authenticated;

-- horário de funcionamento: o site e a função leem daqui. 0 = domingo … 6 = sábado; dia sem horário = fechado
alter table public.loja add column if not exists horarios jsonb not null default
  '{"0":["19:00","00:00"],"1":["19:00","00:00"],"2":["19:00","00:00"],"4":["19:00","00:00"],"5":["19:00","00:00"],"6":["19:00","00:00"]}';
-- sinal do painel: se ele ficar 10 minutos fechado, o site para de aceitar pedidos, porque ninguém os imprimiria
alter table public.loja add column if not exists painel_em     timestamptz;
alter table public.loja add column if not exists exigir_painel boolean not null default true;
grant select on public.loja to anon, authenticated, service_role;
grant update (painel_em, exigir_painel) on public.loja to authenticated;

create or replace function public.painel_ok(l public.loja)
returns boolean
language sql
stable
set search_path = ''
as $$
  select not l.exigir_painel or l.painel_em is null or l.painel_em > now() - interval '10 minutes';
$$;
revoke all on function public.painel_ok(public.loja) from public;
grant execute on function public.painel_ok(public.loja) to anon, authenticated, service_role;

-- "Abrir agora" e "Fechar agora" têm prazo e voltam sozinhos ao horário automático:
-- fechada vale até as 6h da manhã seguinte; aberta, até meia-noite (ou por 3 horas, se faltar menos de 1 hora ou já for madrugada)
create or replace function public.ajustar_loja()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  belem timestamp := now() at time zone 'America/Belem';
  dia   timestamp := date_trunc('day', belem);
begin
  if new.painel_em is distinct from old.painel_em then new.painel_em := now(); end if;
  if new.modo is not distinct from old.modo and new.ate is not distinct from old.ate then return new; end if;
  if new.modo = 'auto' then
    new.ate := null;
  elsif new.modo = 'fechada' then
    new.ate := (case when belem < dia + interval '6 hours' then dia else dia + interval '1 day' end + interval '6 hours') at time zone 'America/Belem';
  elsif new.modo = 'aberta' then
    new.ate := case when belem < dia + interval '6 hours' or belem > dia + interval '23 hours' then now() + interval '3 hours'
                    else (dia + interval '1 day') at time zone 'America/Belem' end;
  elsif new.ate is not null and new.ate > now() + interval '12 hours' then
    raise exception 'pausa de no máximo 12 horas' using errcode = 'P0001';
  end if;
  new.atualizado_em := now();
  return new;
end;
$$;
revoke all on function public.ajustar_loja() from public, anon, authenticated;
