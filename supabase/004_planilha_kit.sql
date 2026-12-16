-- Planilha da Rhíza (Kit Ficha Técnica + CMV, em branco) para quem assina o sistema.
-- O arquivo fica num bucket PRIVADO do Supabase Storage (fora do repositório público).
-- Só baixa quem está logado e com assinatura ativa (teste válido ou ativa).
insert into storage.buckets (id, name, public)
values ('kit-rhiza', 'kit-rhiza', false)
on conflict (id) do update set public = false;

drop policy if exists kit_rhiza_assinantes on storage.objects;
create policy kit_rhiza_assinantes on storage.objects for select to authenticated
  using (bucket_id = 'kit-rhiza' and coalesce((public.minha_conta()->>'ativo')::boolean, false));
-- Envio do arquivo: pelo painel do Supabase (Storage > kit-rhiza > Upload), com o nome
-- Planilha-Rhiza-Kit-Ficha-Tecnica-CMV.xlsx
