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
        when 'documentos'   then public.cp_perfil() in ('dono','admin')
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
        when 'documentos'     then public.cp_perfil() in ('dono','admin')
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
