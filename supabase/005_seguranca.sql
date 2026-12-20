-- 20/12/2026: ajustes de segurança (revisão)
-- Rodar no SQL Editor do projeto rhiza-sistemas (qmshgtqzxdyahsgruhyn).

-- 1) Postos só salvam contagem se o plano tiver o módulo "contagem"
drop policy if exists items_contagem on public.items;
create policy items_contagem on public.items for update to authenticated
  using (restaurante_id = (select public.meu_restaurante()) and (select public.tem_modulo('contagem')))
  with check (restaurante_id = (select public.meu_restaurante()) and (select public.tem_modulo('contagem')));

-- 2) Senha dos postos: mínimo 8 caracteres
create or replace function public.set_posto_password(posto text, nova_senha text)
returns void
language plpgsql security definer set search_path = public, auth, extensions as $$
declare n int;
begin
  if not public.is_admin() then raise exception 'Sem permissão: só a gerência troca senhas.'; end if;
  if length(coalesce(nova_senha, '')) < 8 then raise exception 'A senha precisa ter pelo menos 8 caracteres.'; end if;
  update auth.users u
     set encrypted_password = extensions.crypt(nova_senha, extensions.gen_salt('bf')), updated_at = now()
    from public.membros m
   where m.user_id = u.id and m.papel = 'posto'
     and m.restaurante_id = public.meu_restaurante()
     and (lower(u.email) = lower(trim(posto)) or lower(m.posto) = lower(trim(posto)));
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Posto não encontrado: %', posto; end if;
end $$;
revoke all on function public.set_posto_password(text, text) from public, anon;
grant execute on function public.set_posto_password(text, text) to authenticated;

-- 3) Porta de teste antiga do aviso da Hotmart: apagar qualquer hottok de teste guardado
delete from public.config_privada where chave = 'hottok_teste';
