-- v3.0 · reforço de segurança (pode rodar mais de uma vez)

-- 1) Arquivos: bucket PRIVADO, só tipos esperados, só quem tem acesso lê (link temporário)
update storage.buckets
   set public = false,
       file_size_limit = 20971520,
       allowed_mime_types = array['application/pdf','image/jpeg','image/png','image/webp','image/gif','image/heic','image/heif','video/*','text/*','application/json']
 where id = 'arquivos';
drop policy if exists arquivos_select on storage.objects;
create policy arquivos_select on storage.objects for select to authenticated
  using (bucket_id = 'arquivos' and (public.cp_is_owner() or public.cp_perfil() is not null));

-- 2) Quem ainda não foi liberado NÃO lê equipe nem perfis (só o próprio cadastro)
create or replace function public.cp_can_read_doc(p text, c text, d jsonb) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then false
    when c in ('usuarios','perfis') then (public.cp_is_owner() or public.cp_perfil() is not null or p = c || '/' || auth.uid()::text)
    else public.cp_can_read_row(c, d)
  end
$$;
revoke execute on function public.cp_can_read_doc(text, text, jsonb) from public, anon;
grant execute on function public.cp_can_read_doc(text, text, jsonb) to authenticated;
drop policy if exists docs_select on public.docs;
create policy docs_select on public.docs for select to authenticated
  using (public.cp_can_read_doc(path, col, data));

-- 3) Ninguém se passa por outra pessoa trocando o próprio nome (o nome liga o corretor aos contratos dele)
create or replace function public.cp_perfil_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare n text; velho text;
begin
  if new.col <> 'perfis' or public.cp_is_owner() or coalesce(public.cp_perfil(),'') in ('dono','admin') then return new; end if;
  n := lower(regexp_replace(trim(coalesce(new.data->>'nome','')), '\s+', ' ', 'g'));
  if tg_op = 'UPDATE' then
    velho := lower(regexp_replace(trim(coalesce(old.data->>'nome','')), '\s+', ' ', 'g'));
    if velho <> '' and n <> velho then
      new.data := jsonb_set(new.data, '{nome}', coalesce(old.data->'nome', '""'::jsonb));
      n := velho;
    end if;
  end if;
  if n <> '' and exists (select 1 from public.docs x where x.col = 'perfis' and x.path <> new.path
        and lower(regexp_replace(trim(coalesce(x.data->>'nome','')), '\s+', ' ', 'g')) = n) then
    raise exception 'esse nome ja pertence a outra pessoa' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists docs_perfil_guard on public.docs;
create trigger docs_perfil_guard before insert or update on public.docs
  for each row execute function public.cp_perfil_guard();

-- 4) Contratos: corretor só mexe nos próprios; contrato assinado só o advisor apaga
create or replace function public.cp_contract_guard() returns trigger
language plpgsql set search_path = public as $$
declare ok text[] := array['Rascunho','Aguardando'];
begin
  if tg_op = 'DELETE' then
    if old.col = 'contracts' then
      if public.cp_perfil() = 'corretor' and (coalesce(old.data->>'status','Rascunho') <> all (ok) or not public.cp_can_read_row('contracts', old.data)) then
        raise exception 'corretor nao pode excluir este contrato' using errcode = '42501';
      end if;
      if old.data->>'status' = 'Assinado' and coalesce(public.cp_perfil(),'') not in ('dono','admin') then
        raise exception 'so o advisor exclui contrato assinado' using errcode = '42501';
      end if;
    end if;
    return old;
  end if;
  if new.col = 'contracts' and public.cp_perfil() = 'corretor' then
    if coalesce(new.data->>'status','Rascunho') <> all (ok)
       or (tg_op = 'UPDATE' and (coalesce(old.data->>'status','Rascunho') <> all (ok) or not public.cp_can_read_row('contracts', old.data))) then
      raise exception 'corretor so envia para autorizacao do gerente' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;

-- 5) Registro de ações sensíveis (quem, quando, o que mudou). Só o advisor lê; ninguém apaga pelo site.
create table if not exists public.cp_audit (
  id bigint generated always as identity primary key,
  em timestamptz not null default now(),
  uid uuid, perfil text, op text not null, col text not null, path text not null,
  antes jsonb, depois jsonb
);
alter table public.cp_audit enable row level security;
revoke all on public.cp_audit from anon, authenticated;
grant select on public.cp_audit to authenticated;
drop policy if exists cp_audit_select on public.cp_audit;
create policy cp_audit_select on public.cp_audit for select to authenticated
  using (public.cp_is_owner() or public.cp_perfil() in ('dono','admin'));
create index if not exists cp_audit_em_idx on public.cp_audit (em desc);

create or replace function public.cp_audit_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare o jsonb := case when tg_op = 'INSERT' then '{}'::jsonb else old.data end;
        n jsonb := case when tg_op = 'DELETE' then '{}'::jsonb else new.data end;
        c text := coalesce(new.col, old.col); p text := coalesce(new.path, old.path);
        a jsonb; d jsonb; k text;
begin
  if c not in ('contracts','usuarios','comm_people','pagamento','perfis','vendas_manuais','empresa','empreendimentos') then return null; end if;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into a from jsonb_each(o) e
   where e.key not in ('updatedAt','notif','foto','em') and n->e.key is distinct from e.value;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into d from jsonb_each(n) e
   where e.key not in ('updatedAt','notif','foto','em') and o->e.key is distinct from e.value;
  if tg_op = 'UPDATE' and a = '{}'::jsonb and d = '{}'::jsonb then return null; end if;
  if c = 'pagamento' then
    select coalesce(jsonb_object_agg(x, '***'), '{}'::jsonb) into a from jsonb_object_keys(a) x;
    select coalesce(jsonb_object_agg(x, '***'), '{}'::jsonb) into d from jsonb_object_keys(d) x;
  end if;
  if c = 'contracts' and tg_op <> 'UPDATE' then
    a := jsonb_strip_nulls(jsonb_build_object('nome', o->'nome', 'unidade', o->'unidade', 'status', o->'status', 'preco', o->'preco'));
    d := jsonb_strip_nulls(jsonb_build_object('nome', n->'nome', 'unidade', n->'unidade', 'status', n->'status', 'preco', n->'preco'));
  end if;
  insert into public.cp_audit(uid, perfil, op, col, path, antes, depois)
  values (auth.uid(), public.cp_perfil(), tg_op, c, p, nullif(a, '{}'::jsonb), nullif(d, '{}'::jsonb));
  return null;
end $$;
drop trigger if exists docs_audit on public.docs;
create trigger docs_audit after insert or update or delete on public.docs
  for each row execute function public.cp_audit_trg();

-- 6) Só quem tem acesso remove aparelhos de notificação
create or replace function public.cp_push_drop(p_ids text[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or not (public.cp_is_owner() or coalesce(public.cp_perfil(),'') in ('dono','admin','gerente','financeiro','atendimento')) then return; end if;
  delete from public.docs where col = 'push' and id = any(p_ids);
end $$;
