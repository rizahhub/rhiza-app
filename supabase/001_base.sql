-- Rhíza Sistemas: base multi-restaurante (estoque)
create extension if not exists pgcrypto with schema extensions;

-- ---------- restaurantes e membros ----------
create table public.restaurantes (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  slug text not null unique check (slug ~ '^[a-z0-9-]+$'),
  modulos text[] not null default '{}',   -- contagem, fornecedores, pedido, inclusao, etiqueta, financas
  status text not null default 'teste' check (status in ('teste','ativa','bloqueada')),
  teste_ate timestamptz default (now() + interval '7 days'),
  hotmart_email text,                      -- e-mail do comprador (liga a assinatura)
  criado_em timestamptz not null default now()
);

create table public.membros (
  user_id uuid primary key references auth.users(id) on delete cascade,
  restaurante_id uuid not null references public.restaurantes(id) on delete cascade,
  papel text not null check (papel in ('gerencia','posto')),
  posto text,                               -- bar, cozinha... (só para papel posto)
  criado_em timestamptz not null default now()
);
create index membros_restaurante_idx on public.membros (restaurante_id);

-- Restaurante do usuário logado (só se a assinatura estiver valendo)
create or replace function public.meu_restaurante() returns uuid
language sql stable security definer set search_path = public as $$
  select r.id from public.membros m join public.restaurantes r on r.id = m.restaurante_id
   where m.user_id = auth.uid()
     and (r.status = 'ativa' or (r.status = 'teste' and r.teste_ate > now()));
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.membros m
                  where m.user_id = auth.uid() and m.papel = 'gerencia'
                    and m.restaurante_id = public.meu_restaurante());
$$;

create or replace function public.tem_modulo(mod text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select mod = any(r.modulos) from public.restaurantes r
                    where r.id = public.meu_restaurante()), false);
$$;

-- O que o app precisa saber ao entrar
create or replace function public.minha_conta() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'restaurante_id', r.id, 'nome', r.nome, 'slug', r.slug, 'modulos', r.modulos,
    'status', r.status, 'teste_ate', r.teste_ate,
    'ativo', (r.status = 'ativa' or (r.status = 'teste' and r.teste_ate > now())),
    'papel', m.papel, 'posto', m.posto)
  from public.membros m join public.restaurantes r on r.id = m.restaurante_id
  where m.user_id = auth.uid();
$$;

alter table public.restaurantes enable row level security;
alter table public.membros enable row level security;
create policy restaurantes_ler on public.restaurantes for select to authenticated
  using (id = (select public.meu_restaurante()));
create policy membros_ler on public.membros for select to authenticated
  using (restaurante_id = (select public.meu_restaurante()));
-- escrita em restaurantes/membros: só a Rhíza (service role / painel)

-- ---------- tabelas do estoque (iguais às do Cedro + restaurante_id) ----------
create table public.items (
  restaurante_id uuid not null default public.meu_restaurante() references public.restaurantes(id) on delete cascade,
  id text not null,
  sector text, category text, ordem integer, product text, unit text,
  min_stock numeric, supplier_id text, supplier_name text, notes text,
  current_count numeric, last_counted_at timestamptz, last_skipped_at timestamptz,
  last_session_id text, barcodes text[], daily boolean default false,
  pack_size integer check (pack_size is null or pack_size > 1),
  created_at timestamptz default now(), updated_at timestamptz default now(),
  primary key (restaurante_id, id)
);

create table public.suppliers (
  restaurante_id uuid not null default public.meu_restaurante() references public.restaurantes(id) on delete cascade,
  id text not null,
  name text, contact text, cnpj text, notes text,
  created_at timestamptz default now(),
  primary key (restaurante_id, id)
);

create table public.sessions (
  id uuid primary key default gen_random_uuid(),
  restaurante_id uuid not null default public.meu_restaurante() references public.restaurantes(id) on delete cascade,
  sector text, kind text, date text, responsavel text,
  counts jsonb default '{}'::jsonb, skipped jsonb default '[]'::jsonb,
  created_at timestamptz not null default now()
);
create index sessions_rest_idx on public.sessions (restaurante_id, created_at desc);

create table public.settings (
  restaurante_id uuid not null default public.meu_restaurante() references public.restaurantes(id) on delete cascade,
  key text not null,
  value jsonb,
  primary key (restaurante_id, key)
);

create table public.stock_moves (
  id uuid primary key default gen_random_uuid(),
  restaurante_id uuid not null default public.meu_restaurante() references public.restaurantes(id) on delete cascade,
  item_id text not null,
  qty numeric not null,
  responsavel text, posto text,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index stock_moves_rest_idx on public.stock_moves (restaurante_id, created_at desc);

create table public.label_docs (
  restaurante_id uuid not null default public.meu_restaurante() references public.restaurantes(id) on delete cascade,
  coll text not null,
  id text not null,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (restaurante_id, coll, id)
);

create table public.extra_requests (
  id uuid primary key default gen_random_uuid(),
  restaurante_id uuid not null default public.meu_restaurante() references public.restaurantes(id) on delete cascade,
  texto text not null check (length(trim(texto)) > 0),
  posto text, responsavel text,
  criado_por uuid default auth.uid() references auth.users(id) on delete set null,
  criado_em timestamptz not null default now(),
  status text not null default 'aberto' check (status in ('aberto','comprado')),
  comprado_em timestamptz, comprado_por text
);
create index extra_requests_rest_idx on public.extra_requests (restaurante_id, status, criado_em desc);

-- ---------- segurança: cada restaurante só vê o que é dele ----------
alter table public.items enable row level security;
alter table public.suppliers enable row level security;
alter table public.sessions enable row level security;
alter table public.settings enable row level security;
alter table public.stock_moves enable row level security;
alter table public.label_docs enable row level security;
alter table public.extra_requests enable row level security;

-- items: todos do restaurante leem; equipe atualiza só campos da contagem (trigger); gerência tudo
create policy items_ler on public.items for select to authenticated
  using (restaurante_id = (select public.meu_restaurante()));
create policy items_contagem on public.items for update to authenticated
  using (restaurante_id = (select public.meu_restaurante()))
  with check (restaurante_id = (select public.meu_restaurante()));
create policy items_gerencia on public.items for all to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()))
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()));

create or replace function public.items_guard() returns trigger
language plpgsql set search_path = public as $$
declare livres text[] := array['current_count','last_counted_at','last_skipped_at','last_session_id','barcodes','daily','updated_at'];
begin
  if new.restaurante_id is distinct from old.restaurante_id then
    raise exception 'Não é possível mudar o restaurante do item.';
  end if;
  if public.is_admin() then return new; end if;
  if (to_jsonb(new) - livres) is distinct from (to_jsonb(old) - livres) then
    raise exception 'Sem permissão: só a gerência altera o cadastro do item.';
  end if;
  return new;
end $$;
create trigger items_guard before update on public.items for each row execute function public.items_guard();

-- suppliers: leitura para todos do restaurante; escrita da gerência com módulo fornecedores
create policy suppliers_ler on public.suppliers for select to authenticated
  using (restaurante_id = (select public.meu_restaurante()));
create policy suppliers_gerencia on public.suppliers for all to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()) and (select public.tem_modulo('fornecedores')))
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()) and (select public.tem_modulo('fornecedores')));

-- sessions (contagens): módulo contagem
create policy sessions_ler on public.sessions for select to authenticated
  using (restaurante_id = (select public.meu_restaurante()));
create policy sessions_gravar on public.sessions for insert to authenticated
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.tem_modulo('contagem')));
create policy sessions_apagar on public.sessions for delete to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()));

-- settings: leitura todos; escrita gerência
create policy settings_ler on public.settings for select to authenticated
  using (restaurante_id = (select public.meu_restaurante()));
create policy settings_gerencia on public.settings for all to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()))
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()));

-- stock_moves (inclusão): módulo inclusao
create policy moves_ler on public.stock_moves for select to authenticated
  using (restaurante_id = (select public.meu_restaurante()));
create policy moves_gravar on public.stock_moves for insert to authenticated
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.tem_modulo('inclusao')) and created_by = (select auth.uid()));
create policy moves_apagar on public.stock_moves for delete to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and ((select public.is_admin()) or created_by = (select auth.uid())));

-- label_docs (etiquetas): módulo etiqueta
create policy etiquetas_ler on public.label_docs for select to authenticated
  using (restaurante_id = (select public.meu_restaurante()));
create policy etiquetas_gerar on public.label_docs for all to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and (select public.tem_modulo('etiqueta')) and coll in ('labelItems','labelQueue'))
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.tem_modulo('etiqueta')) and coll in ('labelItems','labelQueue'));
create policy etiquetas_gerencia on public.label_docs for all to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()) and (select public.tem_modulo('etiqueta')))
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()) and (select public.tem_modulo('etiqueta')));

-- extra_requests (pedidos fora da lista): módulo pedido
create policy extras_ler on public.extra_requests for select to authenticated
  using (restaurante_id = (select public.meu_restaurante()));
create policy extras_criar on public.extra_requests for insert to authenticated
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.tem_modulo('pedido')) and criado_por = (select auth.uid()) and status = 'aberto');
create policy extras_gerencia on public.extra_requests for update to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()))
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()));
create policy extras_apagar on public.extra_requests for delete to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and (select public.is_admin()));

-- ---------- logins dos postos (só do próprio restaurante) ----------
create or replace function public.list_postos()
returns table (email text, ultimo_acesso timestamptz, criado_em timestamptz)
language plpgsql security definer set search_path = public, auth as $$
begin
  if not public.is_admin() then raise exception 'Sem permissão: só a gerência vê os acessos.'; end if;
  return query
    select u.email::text, u.last_sign_in_at, u.created_at
      from public.membros m join auth.users u on u.id = m.user_id
     where m.restaurante_id = public.meu_restaurante() and m.papel = 'posto'
     order by u.email;
end $$;

create or replace function public.set_posto_password(posto text, nova_senha text)
returns void
language plpgsql security definer set search_path = public, auth, extensions as $$
declare n int;
begin
  if not public.is_admin() then raise exception 'Sem permissão: só a gerência troca senhas.'; end if;
  if length(coalesce(nova_senha, '')) < 6 then raise exception 'A senha precisa ter pelo menos 6 caracteres.'; end if;
  update auth.users u
     set encrypted_password = extensions.crypt(nova_senha, extensions.gen_salt('bf')), updated_at = now()
    from public.membros m
   where m.user_id = u.id and m.papel = 'posto'
     and m.restaurante_id = public.meu_restaurante()
     and (lower(u.email) = lower(trim(posto)) or lower(m.posto) = lower(trim(posto)));
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Posto não encontrado: %', posto; end if;
end $$;

revoke all on function public.list_postos() from public, anon;
revoke all on function public.set_posto_password(text, text) from public, anon;
revoke all on function public.minha_conta() from public, anon;
grant execute on function public.list_postos() to authenticated;
grant execute on function public.set_posto_password(text, text) to authenticated;
grant execute on function public.minha_conta() to authenticated;

-- tempo real
alter publication supabase_realtime add table public.items, public.suppliers, public.sessions,
  public.settings, public.stock_moves, public.label_docs, public.extra_requests;
