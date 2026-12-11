-- Aplicado em 11/12/2026: planos da Hotmart, registro de avisos, config privada
create table public.planos_hotmart (chave text primary key, modulos text[] not null, descricao text);
alter table public.planos_hotmart enable row level security;
insert into public.planos_hotmart (chave, modulos, descricao) values
 ('estoque completo', '{contagem,fornecedores,pedido,inclusao,etiqueta}', 'Pacote Estoque completo'),
 ('contagem + etiqueta', '{contagem,etiqueta}', 'Plano de entrada');
create table public.hotmart_eventos (
  id bigint generated always as identity primary key, recebido_em timestamptz not null default now(),
  evento text, email text, restaurante_id uuid references public.restaurantes(id) on delete set null,
  resultado text, payload jsonb);
alter table public.hotmart_eventos enable row level security;
create index hotmart_eventos_email_idx on public.hotmart_eventos (email);
alter table public.restaurantes add column if not exists hotmart_assinante text;
create index if not exists restaurantes_hotmart_email_idx on public.restaurantes (lower(hotmart_email));
create table public.config_privada (chave text primary key, valor text);
alter table public.config_privada enable row level security;
