-- v3.6 · Despesas do plantão. SÓ ADICIONA/TROCA FUNÇÕES: não apaga nem altera dados. Pode rodar mais de uma vez.
-- Diretor (Felipe) = acesso de Gerente + lançar/ver despesas. NÃO é Advisor: Comissões, Histórico, Documentação e Equipe seguem só do Advisor.
-- Despesas: só dono, admin (Advisor) e o Diretor leem; só o Diretor grava as dele (dono/admin também podem corrigir).

create or replace function public.cp_diretor() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.docs d
    where d.path = 'usuarios/' || auth.uid()::text
      and d.data->>'perfil' = 'diretor'
      and coalesce((d.data->>'ativo')::boolean, true))
$$;
revoke execute on function public.cp_diretor() from public, anon;
grant execute on function public.cp_diretor() to authenticated;

-- 1) o perfil "diretor" vale como gerente no banco
create or replace function public.cp_perfil() returns text
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then null
    when public.cp_is_owner() then 'dono'
    else (select case when d.data->>'perfil' = 'diretor' then 'gerente' else d.data->>'perfil' end
          from public.docs d
          where d.path = 'usuarios/' || auth.uid()::text
            and coalesce((d.data->>'ativo')::boolean, true)
            and d.data->>'perfil' in ('admin','gerente','corretor','financeiro','atendimento','planta','diretor'))
  end
$$;

-- 2) quem LÊ despesas
create or replace function public.cp_can_read(c text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then false
    when c like 'data/users/%' then c = 'data/users/' || auth.uid()::text
    when c in ('usuarios', 'perfis') then true
    else coalesce(
      case c
        when 'comm_people'  then public.cp_perfil() in ('dono','admin')
        when 'historia'     then public.cp_perfil() in ('dono','admin')
        when 'documentos'   then public.cp_perfil() in ('dono','admin')
        when 'despesas'     then public.cp_perfil() in ('dono','admin') or public.cp_diretor()
        when 'agendamentos' then public.cp_perfil() in ('dono','admin','atendimento','gerente')
        else public.cp_perfil() is not null
      end, false)
  end
$$;

-- 3) quem GRAVA despesas: o Diretor só no próprio caminho despesas/<id>-<algo>
create or replace function public.cp_can_write(c text, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then false
    when c like 'data/users/%' then c = 'data/users/' || auth.uid()::text
    when c = 'usuarios' then public.cp_is_owner()
    when c = 'perfis' then public.cp_is_owner()
                           or (p = 'perfis/' || auth.uid()::text and public.cp_perfil() is not null)
    when c = 'pagamento' then public.cp_is_owner()
                           or (p = 'pagamento/' || auth.uid()::text and public.cp_perfil() is not null)
    when c = 'push' then starts_with(p, 'push/' || auth.uid()::text || '-') and public.cp_perfil() is not null
    when c = 'despesas' then public.cp_perfil() in ('dono','admin')
                           or (public.cp_diretor() and starts_with(p, 'despesas/' || auth.uid()::text || '-'))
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
