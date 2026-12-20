-- 20/12/2026: extras avulsos (Inclusão R$ 10,90, Etiquetas R$ 27,90) e Essencial novo
-- Rodar no SQL Editor do projeto rhiza-sistemas (qmshgtqzxdyahsgruhyn).
alter table public.planos_hotmart add column if not exists tipo text not null default 'plano';
alter table public.restaurantes add column if not exists extras text[] not null default '{}';
alter table public.restaurantes add column if not exists modulos_plano text[];

-- Essencial: contagem + pedido separado por fornecedor (etiqueta virou extra)
update public.planos_hotmart set modulos = '{contagem,fornecedores,pedido}',
  descricao = 'Essencial: contagem + pedido por fornecedor' where chave = 'essencial';

-- Extras: a chave é o NOME DO PLANO na Hotmart, em minúsculas
insert into public.planos_hotmart (chave, modulos, descricao, tipo) values
  ('extra inclusão',  '{inclusao}', 'Extra Inclusão R$ 10,90/mês', 'extra'),
  ('extra inclusao',  '{inclusao}', 'Extra Inclusão R$ 10,90/mês', 'extra'),
  ('extra etiquetas', '{etiqueta}', 'Extra Etiquetas R$ 27,90/mês', 'extra')
on conflict (chave) do update set modulos = excluded.modulos, descricao = excluded.descricao, tipo = 'extra';

-- guarda o plano de cada restaurante separado dos extras
update public.restaurantes set modulos_plano = modulos where modulos_plano is null;
