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
