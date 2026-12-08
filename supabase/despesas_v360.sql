-- v3.6 · Despesas do plantão (perfil Diretor). SÓ ADICIONA: não apaga nem altera dados existentes.
-- Pode rodar mais de uma vez.
-- Regras: o Diretor (Felipe) grava e lê SÓ as próprias despesas e não lê mais nada do sistema.
--         Advisor (dono e admin) lê e corrige todas as despesas.

-- 1) o perfil "diretor" passa a existir
create or replace function public.cp_perfil() returns text
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then null
    when public.cp_is_owner() then 'dono'
    else (select d.data->>'perfil'
          from public.docs d
          where d.path = 'usuarios/' || auth.uid()::text
            and coalesce((d.data->>'ativo')::boolean, true)
            and d.data->>'perfil' in ('admin','gerente','corretor','financeiro','atendimento','planta','diretor'))
  end
$$;

-- 2) quem LÊ cada coleção (diretor só enxerga as próprias despesas e o que é dele)
create or replace function public.cp_can_read(c text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then false
    when c like 'data/users/%' then c = 'data/users/' || auth.uid()::text
    when c in ('usuarios', 'perfis') then true
    when public.cp_perfil() = 'diretor' then c in ('despesas','pagamento','push')
    else coalesce(
      case c
        when 'comm_people'  then public.cp_perfil() in ('dono','admin')
        when 'historia'     then public.cp_perfil() in ('dono','admin')
        when 'documentos'   then public.cp_perfil() in ('dono','admin')
        when 'despesas'     then public.cp_perfil() in ('dono','admin','diretor')
        when 'agendamentos' then public.cp_perfil() in ('dono','admin','atendimento','gerente')
        else public.cp_perfil() is not null
      end, false)
  end
$$;

-- 3) leitura por linha: despesa do diretor só dele; dono e admin leem todas
create or replace function public.cp_can_read_row(c text, d jsonb) returns boolean
language sql stable security definer set search_path = public as $$
  select public.cp_can_read(c) and (
    case
      when c = 'push' then d->>'uid' = auth.uid()::text
      when c = 'despesas' then public.cp_is_owner() or public.cp_perfil() in ('dono','admin')
                               or d->>'uid' = auth.uid()::text
      when c = 'comm_people' then public.cp_is_owner() or public.cp_perfil() in ('dono','admin') or d->>'tipo' = 'taxas'
      when c = 'pagamento' then public.cp_is_owner() or public.cp_perfil() in ('dono','admin','financeiro')
                                or d->>'uid' = auth.uid()::text
      when c = 'contracts' then public.cp_perfil() is distinct from 'corretor'
        or d->>'createdBy' = auth.uid()::text
        or exists (
          select 1
          from public.docs p,
               lateral regexp_split_to_table(coalesce(d->>'vendedor',''), '\s*(,|;|&|/|\+|\se\s)\s*', 'i') s
          where p.path = 'perfis/' || auth.uid()::text
            and length(trim(s)) > 0
            and lower(regexp_replace(trim(s), '\s+', ' ', 'g'))
              = lower(regexp_replace(trim(coalesce(p.data->>'nome','')), '\s+', ' ', 'g'))
        )
      else true
    end)
$$;

-- 4) quem GRAVA/APAGA: diretor só em despesas/<id do usuário>-<algo>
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
    when c = 'despesas' then public.cp_is_owner() or public.cp_perfil() in ('dono','admin')
                           or (public.cp_perfil() = 'diretor' and starts_with(p, 'despesas/' || auth.uid()::text || '-'))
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

-- 5) arquivos (foto do comprovante): diretor envia e apaga só o que ele mesmo enviou
drop policy if exists arquivos_insert on storage.objects;
create policy arquivos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'arquivos'
              and public.cp_perfil() in ('dono','admin','gerente','corretor','financeiro','atendimento','diretor'));
drop policy if exists arquivos_delete on storage.objects;
create policy arquivos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'arquivos'
         and (public.cp_perfil() in ('dono','admin','gerente','corretor','financeiro','atendimento')
              or (public.cp_perfil() = 'diretor' and owner_id = auth.uid()::text)));
