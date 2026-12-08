-- v4: cada perfil só lê os arquivos que aparecem em documentos que ele pode ler
-- (corretor: só os dos contratos dele). Dono/admin leem tudo; quem enviou lê o que enviou.
create or replace function public.cp_can_read_file(n text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then false
    when public.cp_is_owner() or public.cp_perfil() in ('admin') then true
    when public.cp_perfil() is null then false
    else exists (
      select 1 from public.docs d
      where position(n in d.data::text) > 0
        and public.cp_can_read_row(d.col, d.data)
    )
  end
$$;
revoke execute on function public.cp_can_read_file(text) from public, anon;
grant execute on function public.cp_can_read_file(text) to authenticated;

drop policy if exists arquivos_select on storage.objects;
create policy arquivos_select on storage.objects for select to authenticated
  using (bucket_id = 'arquivos' and (owner_id = auth.uid()::text or public.cp_can_read_file(name)));
