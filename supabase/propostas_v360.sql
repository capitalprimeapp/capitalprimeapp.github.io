-- v3.60 · Propostas: o vendedor envia, o Advisor ou o Diretor autoriza, recusa ou manda contraproposta.
-- SÓ ACRESCENTA uma tabela e funções novas: não altera nem apaga nada do que já existe. Pode rodar mais de uma vez.
-- Ninguém lê nem grava na tabela direto: tudo passa pelas funções abaixo, que conferem quem é a pessoa.
-- Para desfazer: drop das funções cp_prop_* / cp_push_prop / cp_push_aguardando e da tabela propostas.

create table if not exists public.propostas (
  id            uuid primary key default gen_random_uuid(),
  por           uuid not null,
  un            text not null,
  cli           text not null,
  cond          jsonb not null,
  status        text not null default 'analise' check (status in ('analise','contra','autorizada','recusada')),
  validade      date,
  hist          jsonb not null default '[]'::jsonb,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists propostas_por_idx on public.propostas (por, atualizado_em desc);
alter table public.propostas enable row level security;
revoke all on public.propostas from public, anon, authenticated;

-- quem responde: Advisor (dono/admin) e Diretor
create or replace function public.cp_prop_gestor() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null
     and (public.cp_is_owner() or coalesce(public.cp_perfil(),'') in ('dono','admin') or public.cp_diretor())
$$;

create or replace function public.cp_prop_nome(p_uid uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select nullif(trim(d.data->>'nome'),'') from public.docs d where d.path = 'perfis/' || p_uid::text),
                  (select nullif(trim(pe.nome),'') from public.pessoas pe where pe.uid = p_uid), 'Alguém da equipe')
$$;

-- condições enviadas pelo app: confere tamanho e números básicos
create or replace function public.cp_prop_cond_ok(c jsonb) returns boolean
language plpgsql immutable set search_path = public as $$
declare t numeric; e numeric; n numeric;
begin
  if c is null or jsonb_typeof(c) <> 'object' or length(c::text) > 4000 then return false; end if;
  if coalesce(c->>'f','') not in ('parcelado','entrada_parcelada','avista_parcelado','avista') then return false; end if;
  t := (c->>'total')::numeric; if t is null or t <= 0 or t > 100000000 then return false; end if;
  if c->>'f' <> 'avista' then
    e := (c->>'ent')::numeric; n := (c->>'n')::numeric;
    if e is null or n is null or e < 0 or e > t or n < 1 or n > 48 or n <> trunc(n) then return false; end if;
  end if;
  return true;
exception when others then return false;
end $$;

create or replace function public.cp_prop_json(p public.propostas) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', p.id, 'por', p.por, 'nome', public.cp_prop_nome(p.por), 'un', p.un, 'cli', p.cli, 'cond', p.cond,
    'status', p.status, 'validade', p.validade, 'hist', p.hist, 'criado', p.criado_em, 'em', p.atualizado_em)
$$;

-- lista: gestor vê todas; os outros só as próprias
create or replace function public.cp_prop_lista() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare g boolean := public.cp_prop_gestor(); r jsonb;
begin
  if auth.uid() is null or coalesce(public.cp_perfil(),'planta') = 'planta' then return jsonb_build_object('erro','sem_permissao'); end if;
  select coalesce(jsonb_agg(public.cp_prop_json(p) order by p.atualizado_em desc), '[]'::jsonb) into r
    from (select * from public.propostas x where g or x.por = auth.uid() order by x.atualizado_em desc limit 200) p;
  return jsonb_build_object('gestor', g, 'itens', r);
end $$;

create or replace function public.cp_prop_enviar(p_un text, p_cli text, p_cond jsonb, p_msg text, p_validade date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare x public.propostas;
begin
  if auth.uid() is null or coalesce(public.cp_perfil(),'') not in ('dono','admin','gerente','corretor','atendimento') then
    return jsonb_build_object('erro','sem_permissao');
  end if;
  if length(trim(coalesce(p_un,''))) = 0 or length(trim(coalesce(p_cli,''))) = 0 or not public.cp_prop_cond_ok(p_cond) then
    return jsonb_build_object('erro','dados');
  end if;
  if (select count(*) from public.propostas where por = auth.uid() and criado_em > now() - interval '1 hour') >= 30 then
    return jsonb_build_object('erro','muitas');
  end if;
  insert into public.propostas (por, un, cli, cond, validade, hist)
  values (auth.uid(), left(trim(p_un),60), left(trim(p_cli),80), p_cond, p_validade,
    jsonb_build_array(jsonb_build_object('em', now(), 'por', auth.uid(), 'nome', public.cp_prop_nome(auth.uid()), 'acao','enviou',
      'cond', p_cond, 'msg', left(trim(coalesce(p_msg,'')),400))))
  returning * into x;
  return public.cp_prop_json(x);
end $$;

-- resposta: p_passo é quantos passos a pessoa estava vendo (se outro respondeu antes, devolve 'mudou')
create or replace function public.cp_prop_responder(p_id uuid, p_acao text, p_cond jsonb, p_msg text, p_passo int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare x public.propostas; g boolean := public.cp_prop_gestor(); nc jsonb; ns text; rot text;
begin
  if auth.uid() is null or public.cp_perfil() is null then return jsonb_build_object('erro','sem_permissao'); end if;
  select * into x from public.propostas where id = p_id for update;
  if x.id is null or not (g or x.por = auth.uid()) then return jsonb_build_object('erro','nao_achei'); end if;
  if jsonb_array_length(x.hist) <> coalesce(p_passo,-1) then return jsonb_build_object('erro','mudou','item',public.cp_prop_json(x)); end if;
  nc := x.cond;
  if x.status = 'analise' and g then
    if p_acao = 'autorizar' then ns := 'autorizada'; rot := 'autorizou';
    elsif p_acao = 'recusar' then ns := 'recusada'; rot := 'recusou';
    elsif p_acao = 'contra' and public.cp_prop_cond_ok(p_cond) then ns := 'contra'; rot := 'contra'; nc := p_cond;
    end if;
  elsif x.status = 'contra' and x.por = auth.uid() then
    if p_acao = 'aceitar' then ns := 'autorizada'; rot := 'aceitou';
    elsif p_acao = 'recusar' then ns := 'recusada'; rot := 'recusou';
    elsif p_acao = 'contra' and public.cp_prop_cond_ok(p_cond) then ns := 'analise'; rot := 'nova'; nc := p_cond;
    end if;
  end if;
  if ns is null then return jsonb_build_object('erro','acao'); end if;
  if jsonb_array_length(x.hist) >= 60 then return jsonb_build_object('erro','muitas'); end if;
  update public.propostas set status = ns, cond = nc, atualizado_em = now(),
    hist = x.hist || jsonb_build_array(jsonb_build_object('em', now(), 'por', auth.uid(), 'nome', public.cp_prop_nome(auth.uid()),
      'acao', rot, 'cond', nc, 'msg', left(trim(coalesce(p_msg,'')),400)))
    where id = p_id returning * into x;
  return public.cp_prop_json(x);
end $$;

-- aparelhos dos gestores ativos, menos o de quem está agindo
create or replace function public.cp_push_gestores() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'sub', d.data->'sub')), '[]'::jsonb)
    from public.docs d
   where d.col = 'push' and d.data->>'uid' <> auth.uid()::text
     and (exists (select 1 from public.app_owners o where o.uid::text = d.data->>'uid')
       or exists (select 1 from public.docs u where u.path = 'usuarios/' || (d.data->>'uid')
                    and coalesce((u.data->>'ativo')::boolean, true) and u.data->>'perfil' in ('admin','diretor')))
$$;

-- aviso de proposta: só quem fez o último passo, há menos de 2 minutos, dispara
create or replace function public.cp_push_prop(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare x public.propostas; h jsonb; subs jsonb;
begin
  select * into x from public.propostas where id = p_id;
  if auth.uid() is null or x.id is null then return jsonb_build_object('erro','nao_achei'); end if;
  h := x.hist->-1;
  if h->>'por' <> auth.uid()::text or (h->>'em')::timestamptz < now() - interval '2 minutes' then return jsonb_build_object('erro','passo'); end if;
  if x.por = auth.uid() then subs := public.cp_push_gestores();
  else select coalesce(jsonb_agg(jsonb_build_object('id', id, 'sub', data->'sub')), '[]'::jsonb) into subs
         from public.docs where col = 'push' and data->>'uid' = x.por::text;
  end if;
  return jsonb_build_object('subs', subs, 'acao', h->>'acao', 'nome', h->>'nome', 'msg', h->>'msg', 'un', x.un, 'cli', x.cli, 'cond', x.cond);
end $$;

-- aviso de contrato enviado para autorização
create or replace function public.cp_push_aguardando(p_id text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare c jsonb;
begin
  if auth.uid() is null or public.cp_perfil() is null then return jsonb_build_object('erro','sem_permissao'); end if;
  select data into c from public.docs where path = 'contracts/' || p_id and col = 'contracts';
  if c is null or not public.cp_can_read_row('contracts', c) then return jsonb_build_object('erro','sem_contrato'); end if;
  if c->>'status' <> 'Aguardando' or coalesce((c->>'updatedAt')::timestamptz, 'epoch') < now() - interval '2 minutes' then
    return jsonb_build_object('erro','passo');
  end if;
  return jsonb_build_object('subs', public.cp_push_gestores(), 'nome', public.cp_prop_nome(auth.uid()),
    'un', left(coalesce(c->>'unidade',''),12), 'cli', left(coalesce(c->>'nome',''),60));
end $$;

revoke execute on function public.cp_prop_gestor(), public.cp_prop_nome(uuid), public.cp_prop_cond_ok(jsonb), public.cp_prop_json(public.propostas),
  public.cp_push_gestores() from public, anon, authenticated;
revoke execute on function public.cp_prop_lista(), public.cp_prop_enviar(text,text,jsonb,text,date), public.cp_prop_responder(uuid,text,jsonb,text,int),
  public.cp_push_prop(uuid), public.cp_push_aguardando(text) from public, anon;
grant execute on function public.cp_prop_lista(), public.cp_prop_enviar(text,text,jsonb,text,date), public.cp_prop_responder(uuid,text,jsonb,text,int),
  public.cp_push_prop(uuid), public.cp_push_aguardando(text) to authenticated;
