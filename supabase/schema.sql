-- =====================================================================
-- Capital Prime · estrutura do Supabase (rode UMA vez, inteiro)
-- Onde: Supabase > SQL Editor > New query > cole tudo > Run
-- Pode rodar de novo sem problema: os comandos são "se não existir".
-- =====================================================================

-- 1) Tabelas ------------------------------------------------------------

-- Todos os dados do sistema (contratos, vendas, comissões, agenda...)
-- ficam aqui: uma linha por documento. path = coleção/id.
create table if not exists public.docs (
  path       text primary key,
  col        text not null,
  id         text not null,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
create index if not exists docs_col_idx on public.docs (col);

-- Donos do sistema (quem pode liberar acessos). Ninguém lê isto pelo site.
create table if not exists public.app_owners (
  uid uuid primary key references auth.users (id) on delete cascade
);

-- Nome e e-mail de cada conta criada (para a tela Equipe achar as pessoas).
create table if not exists public.pessoas (
  uid       uuid primary key references auth.users (id) on delete cascade,
  nome      text not null default '',
  email     text not null default '',
  criado_em timestamptz not null default now()
);

-- 2) Cria a "pessoa" automaticamente quando alguém cria conta --------------
create or replace function public.cp_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.pessoas (uid, nome, email)
  values (new.id,
          coalesce(nullif(new.raw_user_meta_data->>'nome', ''), split_part(coalesce(new.email, ''), '@', 1)),
          coalesce(new.email, ''))
  on conflict (uid) do nothing;
  return new;
end $$;

drop trigger if exists cp_on_signup on auth.users;
create trigger cp_on_signup after insert on auth.users
  for each row execute function public.cp_new_user();

-- contas que já existirem antes deste script
insert into public.pessoas (uid, nome, email)
select u.id,
       coalesce(nullif(u.raw_user_meta_data->>'nome', ''), split_part(coalesce(u.email, ''), '@', 1)),
       coalesce(u.email, '')
from auth.users u
on conflict (uid) do nothing;

-- 3) Quem é quem --------------------------------------------------------
create or replace function public.cp_is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.app_owners where uid = auth.uid())
$$;

-- Perfil de acesso de quem está logado (null = sem acesso liberado).
create or replace function public.cp_perfil() returns text
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then null
    when public.cp_is_owner() then 'dono'
    else (select d.data->>'perfil'
          from public.docs d
          where d.path = 'usuarios/' || auth.uid()::text
            and coalesce((d.data->>'ativo')::boolean, true)
            and d.data->>'perfil' in ('admin','gerente','corretor','financeiro','atendimento','planta'))
  end
$$;

-- Quem pode LER cada coleção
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
        when 'agendamentos' then public.cp_perfil() in ('dono','admin','atendimento','gerente')
        else public.cp_perfil() is not null
      end, false)
  end
$$;

-- Quem pode GRAVAR/APAGAR em cada coleção
create or replace function public.cp_can_write(c text, p text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then false
    when c like 'data/users/%' then c = 'data/users/' || auth.uid()::text
    when c = 'usuarios' then public.cp_is_owner()
    when c = 'perfis' then public.cp_is_owner()
                           or (p = 'perfis/' || auth.uid()::text and public.cp_perfil() is not null)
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

-- 4) Regras de acesso (RLS) ---------------------------------------------
alter table public.docs enable row level security;

drop policy if exists docs_select on public.docs;
drop policy if exists docs_insert on public.docs;
drop policy if exists docs_update on public.docs;
drop policy if exists docs_delete on public.docs;

create policy docs_select on public.docs for select to authenticated
  using (public.cp_can_read(col));
create policy docs_insert on public.docs for insert to authenticated
  with check (path = col || '/' || id and public.cp_can_write(col, path));
create policy docs_update on public.docs for update to authenticated
  using (public.cp_can_write(col, path))
  with check (path = col || '/' || id and public.cp_can_write(col, path));
create policy docs_delete on public.docs for delete to authenticated
  using (public.cp_can_write(col, path));

revoke all on public.docs from anon;
grant select, insert, update, delete on public.docs to authenticated;

-- data de alteração e quem alterou
create or replace function public.cp_touch() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end $$;
drop trigger if exists docs_touch on public.docs;
create trigger docs_touch before insert or update on public.docs
  for each row execute function public.cp_touch();

-- Atualiza só alguns campos de um documento sem apagar os outros
-- (duas pessoas mexendo em campos diferentes do mesmo contrato não se atropelam).
create or replace function public.doc_merge(p_path text, p_col text, p_id text, p_patch jsonb)
returns void language plpgsql security invoker set search_path = public as $$
begin
  insert into public.docs (path, col, id, data)
  values (p_path, p_col, p_id, coalesce(p_patch, '{}'::jsonb))
  on conflict (path) do update
    set data = public.docs.data || coalesce(excluded.data, '{}'::jsonb);
end $$;
grant execute on function public.doc_merge(text, text, text, jsonb) to authenticated;
grant execute on function public.cp_is_owner() to authenticated;
grant execute on function public.cp_perfil() to authenticated;
grant execute on function public.cp_can_read(text) to authenticated;
grant execute on function public.cp_can_write(text, text) to authenticated;
-- visitantes sem login não chamam nenhuma função
revoke execute on function public.doc_merge(text, text, text, jsonb) from public, anon;
revoke execute on function public.cp_is_owner() from public, anon;
revoke execute on function public.cp_perfil() from public, anon;
revoke execute on function public.cp_can_read(text) from public, anon;
revoke execute on function public.cp_can_write(text, text) from public, anon;

-- pessoas: cada um vê a si mesmo; dono e quem tem acesso veem a equipe
alter table public.pessoas enable row level security;
drop policy if exists pessoas_select on public.pessoas;
drop policy if exists pessoas_update_self on public.pessoas;
create policy pessoas_select on public.pessoas for select to authenticated
  using (uid = auth.uid() or public.cp_is_owner() or public.cp_perfil() is not null);
create policy pessoas_update_self on public.pessoas for update to authenticated
  using (uid = auth.uid()) with check (uid = auth.uid());
revoke all on public.pessoas from anon;
revoke all on public.pessoas from authenticated;
grant select on public.pessoas to authenticated;
grant update (nome) on public.pessoas to authenticated;

-- app_owners: fechado para o site (só as funções acima leem)
alter table public.app_owners enable row level security;
revoke all on public.app_owners from anon, authenticated;

-- 5) Tempo real (avisa os outros computadores quando algo muda) -----------
alter table public.docs replica identity full;
do $$
begin
  if not exists (select 1 from pg_publication_tables
                 where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'docs') then
    alter publication supabase_realtime add table public.docs;
  end if;
end $$;

-- 6) Pasta de arquivos (comprovantes, contratos assinados, documentos) -----
-- Endereços longos e aleatórios; quem não tem o endereço não acha o arquivo.
insert into storage.buckets (id, name, public, file_size_limit)
values ('arquivos', 'arquivos', true, 20971520)
on conflict (id) do update set public = true, file_size_limit = 20971520;

drop policy if exists arquivos_insert on storage.objects;
drop policy if exists arquivos_update on storage.objects;
drop policy if exists arquivos_delete on storage.objects;

create policy arquivos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'arquivos'
              and public.cp_perfil() in ('dono','admin','gerente','corretor','financeiro','atendimento'));
create policy arquivos_update on storage.objects for update to authenticated
  using (bucket_id = 'arquivos' and public.cp_is_owner())
  with check (bucket_id = 'arquivos' and public.cp_is_owner());
create policy arquivos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'arquivos'
         and public.cp_perfil() in ('dono','admin','gerente','corretor','financeiro','atendimento'));

-- Pronto. Próximo passo (depois de criar SUA conta no site):
-- rode o arquivo 2-virar-dono.sql, trocando o e-mail pelo seu.
-- v2.5 · cada corretor lê só os PRÓPRIOS contratos; o mapa continua mostrando unidades ocupadas

-- 1) leitura por linha
create or replace function public.cp_can_read_row(c text, d jsonb) returns boolean
language sql stable security definer set search_path = public as $$
  select public.cp_can_read(c) and (
    c <> 'contracts' or public.cp_perfil() is distinct from 'corretor'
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
  )
$$;
revoke execute on function public.cp_can_read_row(text, jsonb) from public, anon;
grant execute on function public.cp_can_read_row(text, jsonb) to authenticated;

drop policy if exists docs_select on public.docs;
create policy docs_select on public.docs for select to authenticated
  using (public.cp_can_read_row(col, data));

-- 2) ocupação das unidades (só número e situação, sem nomes nem valores)
create or replace function public.cp_ocupacao(u text) returns void
language plpgsql security definer set search_path = public as $$
declare st text;
begin
  if u is null or u !~ '^\s*\d+\s*$' then return; end if;
  u := (trim(u)::int)::text;
  select case when bool_or(data->>'status' = 'Assinado') then 'Assinado'
              when bool_or(data->>'status' = 'Gerado') then 'Gerado' end
    into st
    from public.docs
   where col = 'contracts' and data->>'unidade' ~ '^\s*\d+\s*$' and (trim(data->>'unidade')::int)::text = u;
  if st is null then
    delete from public.docs where path = 'ocupacao/' || u;
  else
    insert into public.docs (path, col, id, data)
    values ('ocupacao/' || u, 'ocupacao', u, jsonb_build_object('un', u::int, 'status', st))
    on conflict (path) do update set data = excluded.data;
  end if;
end $$;
revoke execute on function public.cp_ocupacao(text) from public, anon, authenticated;

create or replace function public.cp_ocupacao_trg() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op in ('UPDATE','DELETE') and old.col = 'contracts' then perform public.cp_ocupacao(old.data->>'unidade'); end if;
  if tg_op in ('INSERT','UPDATE') and new.col = 'contracts' then perform public.cp_ocupacao(new.data->>'unidade'); end if;
  return null;
end $$;
drop trigger if exists docs_ocupacao on public.docs;
create trigger docs_ocupacao after insert or update or delete on public.docs
  for each row execute function public.cp_ocupacao_trg();

-- preenche com o que já existe
select public.cp_ocupacao(distinct_u) from (
  select distinct data->>'unidade' as distinct_u from public.docs where col = 'contracts'
) x;

-- v2.7 · corretor envia, gerente autoriza: o corretor só mexe em contrato enquanto estiver como Rascunho ou Aguardando
create or replace function public.cp_contract_guard() returns trigger
language plpgsql set search_path = public as $$
declare ok text[] := array['Rascunho','Aguardando'];
begin
  if tg_op = 'DELETE' then
    if old.col = 'contracts' and public.cp_perfil() = 'corretor'
       and coalesce(old.data->>'status','Rascunho') <> all (ok) then
      raise exception 'corretor nao pode excluir contrato ja autorizado' using errcode = '42501';
    end if;
    return old;
  end if;
  if new.col = 'contracts' and public.cp_perfil() = 'corretor' then
    if coalesce(new.data->>'status','Rascunho') <> all (ok)
       or (tg_op = 'UPDATE' and coalesce(old.data->>'status','Rascunho') <> all (ok)) then
      raise exception 'corretor so envia para autorizacao do gerente' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists docs_guard on public.docs;
create trigger docs_guard before insert or update or delete on public.docs
  for each row execute function public.cp_contract_guard();
-- v2.7.1 · dados de pagamento (CPF, banco, Pix): só o dono do dado, dono/admin e financeiro leem; só o próprio usuário (ou dono) grava
create or replace function public.cp_can_read_row(c text, d jsonb) returns boolean
language sql stable security definer set search_path = public as $$
  select public.cp_can_read(c) and (
    case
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

-- v2.8 · a tabela de taxas dos vendedores (doc comm_people/taxas) pode ser lida por qualquer perfil, para o corretor ver a PRÓPRIA comissão
create or replace function public.cp_can_read(c text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then false
    when c like 'data/users/%' then c = 'data/users/' || auth.uid()::text
    when c in ('usuarios', 'perfis') then true
    when c = 'comm_people' then public.cp_perfil() is not null
    else coalesce(
      case c
        when 'historia'     then public.cp_perfil() in ('dono','admin')
        when 'documentos'   then public.cp_perfil() in ('dono','admin')
        when 'agendamentos' then public.cp_perfil() in ('dono','admin','atendimento','gerente')
        else public.cp_perfil() is not null
      end, false)
  end
$$;
create or replace function public.cp_can_read_row(c text, d jsonb) returns boolean
language sql stable security definer set search_path = public as $$
  select public.cp_can_read(c) and (
    case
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
-- v2.9 · notificações no celular (Web Push)
-- 1) cada aparelho cadastrado vira um doc push/<uid>-<hash>: só o dono do aparelho lê e grava
create or replace function public.cp_can_read_row(c text, d jsonb) returns boolean
language sql stable security definer set search_path = public as $$
  select public.cp_can_read(c) and (
    case
      when c = 'push' then d->>'uid' = auth.uid()::text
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

-- 2) quem deve receber o aviso de um contrato; marca como enviado (nunca repete o mesmo aviso)
create or replace function public.cp_push_alvos(p_id text, p_evento text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c jsonb; st text; perf text; nomes text[]; uids text[]; subs jsonb; rt jsonb;
begin
  perf := public.cp_perfil();
  if auth.uid() is null or not (public.cp_is_owner() or perf in ('dono','admin','gerente','financeiro','atendimento')) then
    return jsonb_build_object('erro','sem_permissao');
  end if;
  if p_evento not in ('pendente','aprovada') then return jsonb_build_object('erro','evento'); end if;
  select data into c from public.docs where path = 'contracts/' || p_id and col = 'contracts';
  if c is null then return jsonb_build_object('erro','sem_contrato'); end if;
  st := c->>'status';
  if (p_evento = 'pendente' and st <> 'Gerado') or (p_evento = 'aprovada' and st <> 'Assinado') then
    return jsonb_build_object('erro','status_diferente');
  end if;
  if coalesce(c->'notif','{}'::jsonb) ? p_evento then return jsonb_build_object('erro','ja_enviado'); end if;
  update public.docs
     set data = jsonb_set(data, '{notif}', coalesce(data->'notif','{}'::jsonb) || jsonb_build_object(p_evento, now()::text))
   where path = 'contracts/' || p_id and col = 'contracts';
  nomes := array(select lower(regexp_replace(trim(s), '\s+', ' ', 'g'))
                   from regexp_split_to_table(coalesce(c->>'vendedor',''), '\s*(,|;|&|/|\+|\se\s)\s*', 'i') s
                  where length(trim(s)) > 0);
  select array_agg(distinct x) into uids from (
    select c->>'createdBy' as x
    union
    select substring(path from 8) from public.docs
     where col = 'perfis'
       and lower(regexp_replace(trim(coalesce(data->>'nome','')), '\s+', ' ', 'g')) = any(nomes)
  ) t where x is not null;
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'sub', data->'sub')), '[]'::jsonb) into subs
    from public.docs where col = 'push' and data->>'uid' = any(coalesce(uids, array[]::text[]));
  select data->'rates' into rt from public.docs where path = 'comm_people/taxas';
  return jsonb_build_object(
    'contrato', jsonb_build_object('unidade', c->'unidade', 'preco', c->'preco', 'forma', c->'forma',
                                   'origemCliente', c->'origemCliente', 'pctVend', c->'pctVend', 'vendedor', c->'vendedor'),
    'rates', coalesce(rt, '{}'::jsonb), 'subs', subs);
end $$;
revoke execute on function public.cp_push_alvos(text, text) from public, anon;
grant execute on function public.cp_push_alvos(text, text) to authenticated;

-- 3) remove aparelhos que o serviço de push informou que não existem mais
create or replace function public.cp_push_drop(p_ids text[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or public.cp_perfil() is null and not public.cp_is_owner() then return; end if;
  delete from public.docs where col = 'push' and id = any(p_ids);
end $$;
revoke execute on function public.cp_push_drop(text[]) from public, anon;
grant execute on function public.cp_push_drop(text[]) to authenticated;
-- v2.9.1 · configurações secretas do sistema (chave do Gemini, chaves de notificação): só as funções do servidor leem
create table if not exists public.cp_config (
  k text primary key,
  v text not null,
  updated_at timestamptz not null default now()
);
alter table public.cp_config enable row level security;
revoke all on public.cp_config from anon, authenticated;
-- o servidor de avisos (função push) grava a própria chave na primeira vez
grant select, insert on table public.cp_config to service_role;

create or replace function public.cp_cfg_set(p_k text, p_v text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not (public.cp_is_owner() or public.cp_perfil() in ('dono','admin')) then
    raise exception 'so o advisor pode alterar' using errcode = '42501';
  end if;
  if p_k not in ('gemini_key') then raise exception 'chave invalida'; end if;
  if p_v is null or length(trim(p_v)) = 0 then
    delete from public.cp_config where k = p_k;
  else
    insert into public.cp_config(k, v) values (p_k, trim(p_v))
    on conflict (k) do update set v = excluded.v, updated_at = now();
  end if;
end $$;
revoke execute on function public.cp_cfg_set(text, text) from public, anon;
grant execute on function public.cp_cfg_set(text, text) to authenticated;

create or replace function public.cp_cfg_has(p_k text) returns boolean
language sql stable security definer set search_path = public as $$
  select (public.cp_is_owner() or public.cp_perfil() in ('dono','admin'))
         and exists (select 1 from public.cp_config where k = p_k and p_k in ('gemini_key'))
$$;
revoke execute on function public.cp_cfg_has(text) from public, anon;
grant execute on function public.cp_cfg_has(text) to authenticated;
-- v2.9.2 · advisor envia um aviso de teste (com som) ao aparelho de uma pessoa da equipe
create or replace function public.cp_push_ping(p_uid text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare subs jsonb;
begin
  if auth.uid() is null or not (public.cp_is_owner() or public.cp_perfil() in ('dono','admin')) then
    return jsonb_build_object('erro','sem_permissao');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'sub', data->'sub')), '[]'::jsonb) into subs
    from public.docs where col = 'push' and data->>'uid' = p_uid;
  return jsonb_build_object('subs', subs);
end $$;
revoke execute on function public.cp_push_ping(text) from public, anon;
grant execute on function public.cp_push_ping(text) to authenticated;
