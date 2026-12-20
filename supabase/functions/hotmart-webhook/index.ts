// Porteiro da Hotmart: recebe os avisos (webhook 2.0) e libera ou bloqueia o restaurante.
import { createClient } from "npm:@supabase/supabase-js@2";

const APP_URL = "https://sistemas.rhizagestao.com.br";
const LIBERA = new Set(["PURCHASE_APPROVED", "PURCHASE_COMPLETE", "SWITCH_PLAN"]);
const BLOQUEIA = new Set(["PURCHASE_CANCELED", "PURCHASE_REFUNDED", "PURCHASE_CHARGEBACK", "PURCHASE_PROTEST"]);
const ATRASO = new Set(["PURCHASE_DELAYED", "PURCHASE_EXPIRED"]);
const DIAS_TOLERANCIA = 3;

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});

function pick(o: any, paths: string[]): any {
  for (const p of paths) {
    const v = p.split(".").reduce((a, k) => (a == null ? undefined : a[k]), o);
    if (v !== undefined && v !== null && v !== "") return v;
  }
  return undefined;
}

function slugify(s: string): string {
  return s.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase()
    .replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 30) || "restaurante";
}

async function slugLivre(base: string): Promise<string> {
  let s = base, i = 2;
  while (true) {
    const { data } = await sb.from("restaurantes").select("id").eq("slug", s).maybeSingle();
    if (!data) return s;
    s = `${base}-${i++}`;
  }
}

async function planoDe(chaves: (string | undefined)[]): Promise<{ modulos: string[]; tipo: string } | null> {
  const ks = chaves.filter(Boolean).map((k) => String(k).trim().toLowerCase());
  if (!ks.length) return null;
  const { data } = await sb.from("planos_hotmart").select("chave, modulos, tipo").in("chave", ks);
  if (!data || !data.length) return null;
  for (const k of ks) { const m = data.find((d) => d.chave === k); if (m) return { modulos: m.modulos, tipo: m.tipo ?? "plano" }; }
  return null;
}
async function modulosDoPlano(chaves: (string | undefined)[]): Promise<string[] | null> {
  const p = await planoDe(chaves);
  return p && p.tipo !== "extra" ? p.modulos : null;
}
const uniao = (...ls: (string[] | null | undefined)[]) => Array.from(new Set(ls.flatMap((l) => l ?? [])));

async function registrar(evento: string, email: string | undefined, restaurante_id: string | null, resultado: string, payload: unknown) {
  await sb.from("hotmart_eventos").insert({ evento, email, restaurante_id, resultado, payload });
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("ok", { status: 200 });
  const esperado = Deno.env.get("HOTMART_HOTTOK");
  let body: any;
  try { body = await req.json(); } catch { return new Response("json inválido", { status: 400 }); }
  const hottok = req.headers.get("x-hotmart-hottok") ?? body?.hottok;
  const ok = !!esperado && !!hottok && hottok === esperado;
  if (!ok) {
    await registrar(String(body?.event ?? "?"), undefined, null, "recusado: hottok inválido", null);
    return new Response("não autorizado", { status: 401 });
  }

  const evento = String(body?.event ?? "").toUpperCase();
  const d = body?.data ?? {};
  const email = String(pick(d, ["buyer.email", "subscriber.email", "subscription.subscriber.email", "subscription.user.email", "user.email"]) ?? "").trim().toLowerCase() || undefined;
  const nome = String(pick(d, ["buyer.name", "subscriber.name", "user.name"]) ?? "");
  const assinante = pick(d, ["subscription.subscriber.code", "subscriber.code", "subscription.subscriber_code"]);
  const planoAtual = Array.isArray(d?.plans) ? d.plans.find((p: any) => p?.current) : undefined;
  const planoChaves = [
    planoAtual?.name,
    pick(d, ["subscription.plan.name", "plan.name", "new_plan.name"]),
    pick(d, ["purchase.offer.code", "offer.code"]),
    pick(d, ["subscription.plan.id", "plan.id", "new_plan.id"])?.toString(),
    pick(d, ["product.id"])?.toString(),
  ];

  if (!email) { await registrar(evento, undefined, null, "ignorado: sem e-mail", body); return Response.json({ ok: true }); }

  // Venda avulsa (ex.: Kit Ficha Técnica + CMV): não é assinatura e não tem plano do sistema.
  // Só anota para o Painel Rhíza; nunca cria nem mexe em restaurante.
  const ehAssinatura = !!(d?.subscription || assinante || planoAtual || pick(d, ["subscriber.code", "plan.name", "new_plan.name"]));
  const plano = await planoDe(planoChaves);
  if (!ehAssinatura && !plano) {
    await registrar(evento, email, null, "venda avulsa: nada a liberar no sistema", body);
    return Response.json({ ok: true });
  }

  const { data: rest } = await sb.from("restaurantes").select("*").ilike("hotmart_email", email).maybeSingle();

  try {
    // Extra avulso (Inclusão, Etiquetas, Financeiro...): soma ou tira só aquele módulo, sem mexer no plano.
    if (plano?.tipo === "extra") {
      if (!rest) { await registrar(evento, email, null, "extra sem restaurante com esse e-mail: nada liberado", body); return Response.json({ ok: true }); }
      const extras: string[] = rest.extras ?? [];
      const base: string[] = rest.modulos_plano ?? (rest.modulos ?? []).filter((m: string) => !extras.includes(m));
      if (LIBERA.has(evento)) {
        const novosExtras = uniao(extras, plano.modulos);
        await sb.from("restaurantes").update({ extras: novosExtras, modulos_plano: base, modulos: uniao(base, novosExtras) }).eq("id", rest.id);
        await registrar(evento, email, rest.id, "extra liberado (" + plano.modulos.join(",") + ")", body);
      } else if (BLOQUEIA.has(evento) || evento === "SUBSCRIPTION_CANCELLATION") {
        const novosExtras = extras.filter((m) => !plano.modulos.includes(m));
        await sb.from("restaurantes").update({ extras: novosExtras, modulos_plano: base, modulos: uniao(base, novosExtras) }).eq("id", rest.id);
        await registrar(evento, email, rest.id, "extra retirado (" + plano.modulos.join(",") + ")", body);
      } else {
        await registrar(evento, email, rest.id, "extra: sem ação", body);
      }
      return Response.json({ ok: true });
    }

    if (LIBERA.has(evento)) {
      const modulos = await modulosDoPlano(planoChaves);
      if (rest) {
        const upd: any = { status: "ativa", teste_ate: null };
        if (evento !== "SWITCH_PLAN") upd.ultimo_pagamento = new Date().toISOString();
        if (modulos) { upd.modulos_plano = modulos; upd.modulos = uniao(modulos, rest.extras); }
        if (assinante) upd.hotmart_assinante = assinante;
        await sb.from("restaurantes").update(upd).eq("id", rest.id);
        await registrar(evento, email, rest.id, "liberado" + (modulos ? " (" + modulos.join(",") + ")" : " (plano não reconhecido: módulos mantidos)"), body);
        return Response.json({ ok: true });
      }
      if (evento !== "PURCHASE_APPROVED") {
        await registrar(evento, email, null, "ignorado: só a compra aprovada cria restaurante novo", body);
        return Response.json({ ok: true });
      }
      // Cliente novo: cria o restaurante e o login da gerência (convite por e-mail)
      let novo: any = null, e1: any = null;
      for (let tentativa = 0; tentativa < 3 && !novo; tentativa++) {
        const slug = await slugLivre(slugify(nome || email.split("@")[0]));
        const r = await sb.from("restaurantes").insert({
          nome: nome ? `Restaurante de ${nome.split(" ")[0]}` : "Meu restaurante",
          slug, modulos: modulos ?? [], modulos_plano: modulos ?? [], status: "ativa", teste_ate: null, ultimo_pagamento: new Date().toISOString(),
          hotmart_email: email, hotmart_assinante: assinante ?? null,
        }).select("id").single();
        novo = r.data; e1 = r.error;
        if (e1 && !String(e1.message).includes("slug")) break;
      }
      if (!novo) throw e1;
      let userId: string | undefined;
      const inv = await sb.auth.admin.inviteUserByEmail(email, { redirectTo: APP_URL });
      if (inv.error) {
        // já tem conta (ex.: comprou antes): reaproveita
        const { data: lista } = await sb.auth.admin.listUsers({ page: 1, perPage: 1000 });
        userId = lista?.users.find((u) => (u.email ?? "").toLowerCase() === email)?.id;
        if (!userId) {
          await sb.from("restaurantes").delete().eq("id", novo.id);
          throw inv.error;
        }
      } else userId = inv.data.user?.id;
      const { error: e2 } = await sb.from("membros").upsert({ user_id: userId, restaurante_id: novo.id, papel: "gerencia" });
      if (e2) throw e2;
      await registrar(evento, email, novo.id, "restaurante criado (login: convite ou conta já existente)" + (modulos ? "" : " (ATENÇÃO: plano não reconhecido, sem módulos)"), body);
      return Response.json({ ok: true });
    }

    if (!rest) { await registrar(evento, email, null, "ignorado: restaurante não encontrado", body); return Response.json({ ok: true }); }

    if (evento === "SUBSCRIPTION_CANCELLATION") {
      // Cancelou: usa até completar 1 mês do último pagamento
      const base = rest.ultimo_pagamento ? new Date(rest.ultimo_pagamento) : new Date();
      const ate = new Date(base); ate.setMonth(ate.getMonth() + 1);
      if (ate.getTime() > Date.now()) {
        await sb.from("restaurantes").update({ status: "teste", teste_ate: ate.toISOString() }).eq("id", rest.id);
        await registrar(evento, email, rest.id, `cancelado: acesso até ${ate.toISOString()}`, body);
      } else {
        await sb.from("restaurantes").update({ status: "bloqueada" }).eq("id", rest.id);
        await registrar(evento, email, rest.id, "cancelado: bloqueado (mês pago já acabou)", body);
      }
    } else if (BLOQUEIA.has(evento)) {
      await sb.from("restaurantes").update({ status: "bloqueada" }).eq("id", rest.id);
      await registrar(evento, email, rest.id, "bloqueado", body);
    } else if (ATRASO.has(evento)) {
      const ate = new Date(Date.now() + DIAS_TOLERANCIA * 86400000).toISOString();
      await sb.from("restaurantes").update({ status: "teste", teste_ate: ate }).eq("id", rest.id);
      await registrar(evento, email, rest.id, `pagamento atrasado: acesso até ${ate}`, body);
    } else {
      await registrar(evento, email, rest.id, "sem ação", body);
    }
    return Response.json({ ok: true });
  } catch (e) {
    await registrar(evento, email, rest?.id ?? null, "ERRO: " + ((e as Error)?.message ?? String(e)), body);
    return new Response("erro", { status: 500 });
  }
});
