-- 006: Painel Rhíza (só a dona vê): visitas e cliques do site, e-mails deixados, clientes e vendas.
-- Rodar uma vez no SQL Editor do projeto rhiza-sistemas.

-- ---------- quem é dona da Rhíza (vê o painel) ----------
create table if not exists public.donos_rhiza (email text primary key);
alter table public.donos_rhiza enable row level security;
insert into public.donos_rhiza (email) values ('rizahhub@gmail.com') on conflict do nothing;

create or replace function public.is_dona() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from auth.users u join public.donos_rhiza d on lower(d.email) = lower(u.email)
                  where u.id = auth.uid() and u.email_confirmed_at is not null);
$$;
revoke all on function public.is_dona() from public, anon;
grant execute on function public.is_dona() to authenticated;

-- ---------- visitas e cliques no site (rhizagestao.com.br) ----------
create table if not exists public.site_eventos (
  id bigint generated always as identity primary key,
  criado_em timestamptz not null default now(),
  tipo text not null check (tipo in ('visita','whatsapp','checkout','email')),
  pagina text check (char_length(pagina) <= 200),
  alvo text check (char_length(alvo) <= 200),          -- qual botão / qual plano
  origem text check (char_length(origem) <= 200),      -- de onde veio (site anterior)
  utm_source text check (char_length(utm_source) <= 100),
  utm_medium text check (char_length(utm_medium) <= 100),
  utm_campaign text check (char_length(utm_campaign) <= 150),
  visitante text check (char_length(visitante) <= 40)  -- número aleatório do navegador, sem dado pessoal
);
create index if not exists site_eventos_data_idx on public.site_eventos (criado_em desc);
alter table public.site_eventos enable row level security;
drop policy if exists "site anota evento" on public.site_eventos;
create policy "site anota evento" on public.site_eventos for insert to anon, authenticated with check (true);
drop policy if exists "dona le eventos" on public.site_eventos;
create policy "dona le eventos" on public.site_eventos for select to authenticated using (public.is_dona());
grant insert on public.site_eventos to anon, authenticated;
grant select on public.site_eventos to authenticated;

-- ---------- e-mails deixados no site ----------
create table if not exists public.leads (
  id bigint generated always as identity primary key,
  criado_em timestamptz not null default now(),
  email text not null check (char_length(email) <= 200 and email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  nome text check (char_length(nome) <= 120),
  whatsapp text check (char_length(whatsapp) <= 30),
  quer_contato boolean not null default false,
  pagina text check (char_length(pagina) <= 200),
  utm_source text check (char_length(utm_source) <= 100),
  utm_campaign text check (char_length(utm_campaign) <= 150),
  respondido boolean not null default false
);
create index if not exists leads_data_idx on public.leads (criado_em desc);
alter table public.leads enable row level security;
drop policy if exists "site anota lead" on public.leads;
create policy "site anota lead" on public.leads for insert to anon, authenticated with check (respondido = false);
drop policy if exists "dona le leads" on public.leads;
create policy "dona le leads" on public.leads for select to authenticated using (public.is_dona());
drop policy if exists "dona marca lead" on public.leads;
create policy "dona marca lead" on public.leads for update to authenticated using (public.is_dona()) with check (public.is_dona());
drop policy if exists "dona apaga lead" on public.leads;
create policy "dona apaga lead" on public.leads for delete to authenticated using (public.is_dona());
grant insert on public.leads to anon, authenticated;
grant select, update, delete on public.leads to authenticated;

-- ---------- vendas (avisos da Hotmart) ----------
drop policy if exists "dona le vendas" on public.hotmart_eventos;
create policy "dona le vendas" on public.hotmart_eventos for select to authenticated using (public.is_dona());
grant select on public.hotmart_eventos to authenticated;

-- ---------- clientes do sistema ----------
create or replace function public.painel_clientes() returns table (
  id uuid, nome text, slug text, modulos text[], status text, teste_ate timestamptz,
  criado_em timestamptz, ultimo_pagamento timestamptz, email text,
  usuarios int, ultimo_acesso timestamptz, produtos int)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_dona() then raise exception 'sem permissão'; end if;
  return query
  select r.id, r.nome, r.slug, r.modulos, r.status, r.teste_ate, r.criado_em, r.ultimo_pagamento, r.hotmart_email,
         (select count(*)::int from public.membros m where m.restaurante_id = r.id),
         (select max(u.last_sign_in_at) from public.membros m join auth.users u on u.id = m.user_id where m.restaurante_id = r.id),
         (select count(*)::int from public.items i where i.restaurante_id = r.id)
    from public.restaurantes r order by r.criado_em desc;
end $$;
revoke all on function public.painel_clientes() from public, anon;
grant execute on function public.painel_clientes() to authenticated;

-- ---------- resumo do site (contas feitas no banco, sem limite de linhas) ----------
create or replace function public.painel_site(desde timestamptz) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.is_dona() then raise exception 'sem permissão'; end if;
  with e as (select * from public.site_eventos where criado_em >= desde)
  select jsonb_build_object(
    'visitas', (select count(*) from e where tipo = 'visita'),
    'pessoas', (select count(distinct visitante) from e where tipo = 'visita'),
    'whatsapp', (select count(*) from e where tipo = 'whatsapp'),
    'checkout', (select count(*) from e where tipo = 'checkout'),
    'por_dia', coalesce((select jsonb_agg(x order by x->>'dia') from (
        select jsonb_build_object('dia', to_char(date_trunc('day', criado_em at time zone 'America/Sao_Paulo'), 'YYYY-MM-DD'),
               'visitas', count(*) filter (where tipo = 'visita'),
               'pessoas', count(distinct visitante) filter (where tipo = 'visita')) x
          from e group by date_trunc('day', criado_em at time zone 'America/Sao_Paulo')) t), '[]'::jsonb),
    'origens', coalesce((select jsonb_agg(jsonb_build_object('nome', nome, 'n', n) order by n desc) from (
        select coalesce(nullif(utm_source, ''), nullif(origem, ''), 'direto') nome, count(distinct visitante) n
          from e where tipo = 'visita' group by 1 order by 2 desc limit 12) t), '[]'::jsonb),
    'paginas', coalesce((select jsonb_agg(jsonb_build_object('nome', nome, 'n', n) order by n desc) from (
        select coalesce(pagina, '/') nome, count(*) n from e where tipo = 'visita' group by 1 order by 2 desc limit 12) t), '[]'::jsonb),
    'campanhas', coalesce((select jsonb_agg(jsonb_build_object('nome', nome, 'n', n) order by n desc) from (
        select utm_campaign nome, count(distinct visitante) n from e where tipo = 'visita' and coalesce(utm_campaign, '') <> ''
         group by 1 order by 2 desc limit 12) t), '[]'::jsonb),
    'cliques', coalesce((select jsonb_agg(jsonb_build_object('tipo', tipo, 'nome', nome, 'n', n) order by n desc) from (
        select tipo, coalesce(alvo, '?') nome, count(*) n from e where tipo in ('whatsapp','checkout') group by 1, 2 order by 3 desc limit 20) t), '[]'::jsonb)
  ) into r;
  return r;
end $$;
revoke all on function public.painel_site(timestamptz) from public, anon;
grant execute on function public.painel_site(timestamptz) to authenticated;
