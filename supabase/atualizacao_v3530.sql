-- v3.53 · Diretor passa a ver e guardar documentos (aba Documentação).
-- v3.46 · (1) Financeiro: aportes de sócios, contas a pagar e notas para confirmar (o perfil Financeiro passa a ver e confirmar despesas; Gerente vê).
--         (2) Conversas: bate-papo entre duas pessoas (só as duas leem e escrevem; Planta 3D fica fora).
-- SÓ TROCA AS DUAS FUNÇÕES DE ACESSO: não apaga nem altera dados. Pode rodar mais de uma vez.
-- Igual à v3.6 (despesas) + as coleções 'aportes' e 'contas'.

-- 1) quem LÊ (aportes e contas: quem tem acesso ao Financeiro — Advisor, Gerente/Diretor e Financeiro; corretor NÃO)
create or replace function public.cp_can_read(c text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then false
    when c like 'data/users/%' then c = 'data/users/' || auth.uid()::text
    when c in ('usuarios', 'perfis') then true
    when starts_with(c, 'conv~') then c ~ '^conv~[0-9a-f-]{36}~[0-9a-f-]{36}$'
                                      and position('~' || auth.uid()::text in c) > 0
                                      and coalesce(public.cp_perfil(), 'planta') <> 'planta'
    when starts_with(c, 'cxin~') then c = 'cxin~' || auth.uid()::text and public.cp_perfil() is not null
    else coalesce(
      case c
        when 'comm_people'  then public.cp_perfil() in ('dono','admin')
        when 'historia'     then public.cp_perfil() in ('dono','admin')
        when 'documentos'   then public.cp_perfil() in ('dono','admin') or public.cp_diretor()
        when 'despesas'     then public.cp_perfil() in ('dono','admin','financeiro','gerente') or public.cp_diretor()
        when 'aportes'      then public.cp_perfil() in ('dono','admin','gerente','financeiro')
        when 'contas'       then public.cp_perfil() in ('dono','admin','gerente','financeiro')
        when 'agendamentos' then public.cp_perfil() in ('dono','admin','atendimento','gerente')
        else public.cp_perfil() is not null
      end, false)
  end
$$;

-- 2) quem GRAVA (aportes e contas: Advisor, Diretor e Financeiro)
create or replace function public.cp_can_write(c text, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then false
    when c like 'data/users/%' then c = 'data/users/' || auth.uid()::text
    when c = 'usuarios' then public.cp_is_owner()
    when starts_with(c, 'conv~') then c ~ '^conv~[0-9a-f-]{36}~[0-9a-f-]{36}$'
                                      and position('~' || auth.uid()::text in c) > 0
                                      and starts_with(p, c || '/' || auth.uid()::text || '-')
                                      and coalesce(public.cp_perfil(), 'planta') <> 'planta'
    when starts_with(c, 'cxin~') then public.cp_perfil() is not null
                                      and (c = 'cxin~' || auth.uid()::text or p = c || '/' || auth.uid()::text)
    when c = 'perfis' then public.cp_is_owner()
                           or (p = 'perfis/' || auth.uid()::text and public.cp_perfil() is not null)
    when c = 'pagamento' then public.cp_is_owner()
                           or (p = 'pagamento/' || auth.uid()::text and public.cp_perfil() is not null)
    when c = 'push' then starts_with(p, 'push/' || auth.uid()::text || '-') and public.cp_perfil() is not null
    when c = 'despesas' then public.cp_perfil() in ('dono','admin','financeiro')
                           or (public.cp_diretor() and starts_with(p, 'despesas/' || auth.uid()::text || '-'))
    when c = 'aportes' then public.cp_perfil() in ('dono','admin','financeiro') or public.cp_diretor()
    when c = 'contas'  then public.cp_perfil() in ('dono','admin','financeiro') or public.cp_diretor()
    else coalesce(
      case c
        when 'comm_people'    then public.cp_perfil() in ('dono','admin')
        when 'historia'       then public.cp_perfil() in ('dono','admin')
        when 'documentos'     then public.cp_perfil() in ('dono','admin') or public.cp_diretor()
        when 'agendamentos'   then public.cp_perfil() in ('dono','admin','atendimento','gerente')
        when 'roleta'         then public.cp_perfil() in ('dono','admin','gerente','atendimento')
        when 'roleta_cfg'     then public.cp_perfil() in ('dono','admin','gerente','atendimento')
        when 'roleta_ordem'   then public.cp_perfil() in ('dono','admin','gerente','atendimento')
        when 'roleta_cli'     then public.cp_perfil() in ('dono','admin','gerente','atendimento')
        when 'vendas_manuais' then public.cp_perfil() in ('dono','admin','gerente')
        when 'contracts'      then public.cp_perfil() in ('dono','admin','gerente','corretor','financeiro','atendimento')
        else public.cp_perfil() in ('dono','admin')
      end, false)
  end
$$;

-- 3) Aviso no celular quando chega mensagem nas Conversas.
--    Só devolve os aparelhos de quem recebe se a mensagem existe de verdade, foi escrita por quem pede o aviso
--    há menos de 2 minutos e está na conversa entre os dois. Não grava nada.
create or replace function public.cp_push_chat(p_para text, p_msg text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me text := auth.uid()::text; col text; d jsonb; subs jsonb; nome text;
begin
  if auth.uid() is null or coalesce(public.cp_perfil(), 'planta') = 'planta' then
    return jsonb_build_object('erro','sem_permissao');
  end if;
  if p_para !~ '^[0-9a-f-]{36}$' or p_para = me then return jsonb_build_object('erro','destino'); end if;
  col := 'conv~' || least(me, p_para) || '~' || greatest(me, p_para);
  select data into d from public.docs where path = col || '/' || p_msg and starts_with(p_msg, me || '-');
  if d is null or d->>'de' <> me or coalesce((d->>'em')::bigint, 0) < (extract(epoch from now()) * 1000)::bigint - 120000 then
    return jsonb_build_object('erro','mensagem');
  end if;
  select coalesce(nullif(p.data->>'nome',''), pe.nome, 'Alguém da equipe') into nome
    from public.pessoas pe left join public.docs p on p.path = 'perfis/' || me where pe.uid = auth.uid();
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'sub', data->'sub')), '[]'::jsonb) into subs
    from public.docs where col = 'push' and data->>'uid' = p_para;
  return jsonb_build_object('subs', subs, 'nome', coalesce(nome, 'Alguém da equipe'),
    'txt', case when d ? 'audio' then '🎤 Áudio' else left(coalesce(d->>'txt',''), 120) end);
end $$;
revoke execute on function public.cp_push_chat(text, text) from public, anon;
grant execute on function public.cp_push_chat(text, text) to authenticated;
