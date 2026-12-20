# Rhíza · sistemas para restaurantes

Sistema de estoque por assinatura (contagem guiada, fornecedores, pedido, inclusão, etiqueta).
Endereço: https://sistemas.rhizagestao.com.br (GitHub Pages).

- `index.html`: o app inteiro (adaptado do Estoque O Cedro para vários restaurantes).
- `supabase/`: scripts do banco (projeto Supabase `rhiza-sistemas`), já aplicados.

Cada restaurante tem seu login; os dados ficam separados pelo banco (RLS). Os módulos liberados vêm da tabela `restaurantes.modulos`.

## Painel Rhíza (só a dona)
- `painel/index.html`: https://sistemas.rhizagestao.com.br/painel/ — vendas (avisos da Hotmart), clientes, visitas e cliques do site, e-mails deixados.
- Banco: `supabase/006_painel.sql` (tabelas `site_eventos`, `leads`, `donos_rhiza`; funções `is_dona`, `painel_clientes`, `painel_site`).
- O site rhizagestao.com.br grava visitas, cliques e e-mails direto nessas tabelas (só inserir; ler é só da dona).
