-- 20/12/2026: cada restaurante escolhe nome, cor e setores; gerência cria os logins da equipe.
-- Rodar no SQL Editor do projeto rhiza-sistemas (qmshgtqzxdyahsgruhyn).

-- ---------- colunas novas ----------
alter table public.restaurantes add column if not exists setores text[] not null default '{}';
alter table public.restaurantes add column if not exists cor text;
alter table public.restaurantes add column if not exists configurado boolean not null default false;
alter table public.membros add column if not exists setor text;

-- ---------- o que o app recebe ao entrar ----------
create or replace function public.minha_conta() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'restaurante_id', r.id, 'nome', r.nome, 'slug', r.slug, 'modulos', r.modulos,
    'status', r.status, 'teste_ate', r.teste_ate,
    'ativo', (r.status = 'ativa' or (r.status = 'teste' and r.teste_ate > now())),
    'papel', m.papel, 'posto', m.posto, 'setor', m.setor,
    'setores', r.setores, 'cor', r.cor, 'configurado', r.configurado)
  from public.membros m join public.restaurantes r on r.id = m.restaurante_id
  where m.user_id = auth.uid();
$$;

-- ---------- boas-vindas / ajustes do restaurante ----------
create or replace function public.configurar_restaurante(p_nome text, p_cor text, p_setores text[], p_slug text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  rid uuid := public.meu_restaurante();
  lista text[] := '{}';
  s text;
  removidos text[];
  novo_slug text := nullif(lower(trim(coalesce(p_slug, ''))), '');
begin
  if rid is null or not public.is_admin() then raise exception 'Sem permissão: só a gerência muda os dados do restaurante.'; end if;
  if length(trim(coalesce(p_nome, ''))) < 2 or length(trim(p_nome)) > 60 then raise exception 'Digite o nome do restaurante (até 60 letras).'; end if;
  if p_cor is not null and p_cor not in ('seiva','tomate','oliva','mar','vinho','ameixa') then raise exception 'Cor inválida.'; end if;
  foreach s in array coalesce(p_setores, '{}') loop
    s := regexp_replace(trim(s), '\s+', ' ', 'g');
    if s <> '' and not (lower(s) = any (select lower(x) from unnest(lista) x)) then
      if length(s) > 30 then raise exception 'Nome de setor muito comprido: %', s; end if;
      lista := lista || s;
    end if;
  end loop;
  if array_length(lista, 1) is null then raise exception 'Escolha pelo menos um setor.'; end if;
  if array_length(lista, 1) > 12 then raise exception 'No máximo 12 setores.'; end if;

  -- setor que saiu não pode ter itens
  select array_agg(distinct i.sector) into removidos from public.items i
   where i.restaurante_id = rid and i.sector is not null and not (i.sector = any (lista));
  if removidos is not null and (select setores from public.restaurantes where id = rid) <> '{}' then
    raise exception 'O setor % ainda tem itens. Mude os itens de setor antes de tirar.', array_to_string(removidos, ', ');
  end if;

  if novo_slug is not null and novo_slug <> (select slug from public.restaurantes where id = rid) then
    if novo_slug !~ '^[a-z0-9-]{3,40}$' then raise exception 'O código da equipe usa só letras sem acento, números e hífen (3 a 40).'; end if;
    if exists (select 1 from public.membros where restaurante_id = rid and papel = 'posto') then
      raise exception 'O código não pode mudar depois que a equipe já tem login.';
    end if;
    if exists (select 1 from public.restaurantes where slug = novo_slug) then raise exception 'Esse código já está em uso. Tente outro.'; end if;
    update public.restaurantes set slug = novo_slug where id = rid;
  end if;

  update public.restaurantes
     set nome = trim(p_nome), cor = coalesce(p_cor, cor), setores = lista, configurado = true
   where id = rid;
  return public.minha_conta();
end $$;

-- renomear um setor leva junto itens, contagens e logins da equipe
create or replace function public.renomear_setor(antigo text, novo text)
returns void
language plpgsql security definer set search_path = public as $$
declare rid uuid := public.meu_restaurante();
begin
  if rid is null or not public.is_admin() then raise exception 'Sem permissão.'; end if;
  novo := regexp_replace(trim(coalesce(novo, '')), '\s+', ' ', 'g');
  if novo = '' or length(novo) > 30 then raise exception 'Nome de setor inválido.'; end if;
  if antigo = novo then return; end if;
  if lower(novo) = any (select lower(x) from unnest((select setores from public.restaurantes where id = rid)) x) and lower(novo) <> lower(antigo) then
    raise exception 'Já existe um setor chamado %.', novo;
  end if;
  update public.restaurantes set setores = array_replace(setores, antigo, novo) where id = rid;
  update public.items set sector = novo where restaurante_id = rid and sector = antigo;
  update public.sessions set sector = novo where restaurante_id = rid and sector = antigo;
  update public.membros set setor = novo where restaurante_id = rid and setor = antigo;
end $$;

-- ---------- logins da equipe ----------
drop function if exists public.list_postos();
create or replace function public.list_postos()
returns table (email text, ultimo_acesso timestamptz, criado_em timestamptz, posto text, setor text)
language plpgsql security definer set search_path = public, auth as $$
begin
  if not public.is_admin() then raise exception 'Sem permissão: só a gerência vê os acessos.'; end if;
  return query
    select u.email::text, u.last_sign_in_at, u.created_at, m.posto, m.setor
      from public.membros m join auth.users u on u.id = m.user_id
     where m.restaurante_id = public.meu_restaurante() and m.papel = 'posto'
     order by u.email;
end $$;

create or replace function public.criar_posto(p_posto text, p_setor text, p_senha text)
returns text
language plpgsql security definer set search_path = public, auth, extensions as $$
declare
  rid uuid := public.meu_restaurante();
  rslug text;
  uid uuid := gen_random_uuid();
  em text;
begin
  if rid is null or not public.is_admin() then raise exception 'Sem permissão: só a gerência cria acessos.'; end if;
  p_posto := lower(trim(coalesce(p_posto, '')));
  if p_posto !~ '^[a-z0-9-]{2,20}$' then raise exception 'Nome do login: só letras sem acento, números e hífen (2 a 20).'; end if;
  if length(coalesce(p_senha, '')) < 8 then raise exception 'A senha precisa ter pelo menos 8 caracteres.'; end if;
  if p_setor is not null and not (p_setor = any ((select setores from public.restaurantes where id = rid))) then
    raise exception 'Setor não encontrado: %', p_setor;
  end if;
  if (select count(*) from public.membros where restaurante_id = rid and papel = 'posto') >= 20 then
    raise exception 'Limite de 20 logins da equipe.';
  end if;
  select slug into rslug from public.restaurantes where id = rid;
  em := p_posto || '.' || rslug || '@postos.rhizagestao.com.br';
  if exists (select 1 from auth.users where lower(email) = em) then raise exception 'Esse login já existe.'; end if;

  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, email_change_token_new, email_change,
    email_change_token_current, phone_change, phone_change_token, reauthentication_token)
  values ('00000000-0000-0000-0000-000000000000', uid, 'authenticated', 'authenticated', em,
    extensions.crypt(p_senha, extensions.gen_salt('bf')), now(),
    '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now(),
    '', '', '', '', '', '', '', '');
  insert into auth.identities (id, user_id, provider_id, provider, identity_data, last_sign_in_at, created_at, updated_at)
  values (gen_random_uuid(), uid, uid::text, 'email',
    jsonb_build_object('sub', uid::text, 'email', em, 'email_verified', true), null, now(), now());
  insert into public.membros (user_id, restaurante_id, papel, posto, setor)
  values (uid, rid, 'posto', p_posto, p_setor);
  return p_posto || '.' || rslug;
end $$;

create or replace function public.excluir_posto(p_posto text)
returns void
language plpgsql security definer set search_path = public, auth as $$
declare rid uuid := public.meu_restaurante(); n int;
begin
  if rid is null or not public.is_admin() then raise exception 'Sem permissão.'; end if;
  delete from auth.users u using public.membros m
   where m.user_id = u.id and m.restaurante_id = rid and m.papel = 'posto' and lower(m.posto) = lower(trim(p_posto));
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Login não encontrado: %', p_posto; end if;
end $$;

revoke all on function public.configurar_restaurante(text, text, text[], text) from public, anon;
revoke all on function public.renomear_setor(text, text) from public, anon;
revoke all on function public.list_postos() from public, anon;
revoke all on function public.criar_posto(text, text, text) from public, anon;
revoke all on function public.excluir_posto(text) from public, anon;
grant execute on function public.configurar_restaurante(text, text, text[], text) to authenticated;
grant execute on function public.renomear_setor(text, text) to authenticated;
grant execute on function public.list_postos() to authenticated;
grant execute on function public.criar_posto(text, text, text) to authenticated;
grant execute on function public.excluir_posto(text) to authenticated;
