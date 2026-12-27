-- v3.60 · dados do representante e da conta que entram no contrato: saem do código público e ficam só no banco.
-- Os valores são gravados à parte, direto no painel do Supabase. NUNCA escreva os valores neste arquivo.
create or replace function public.cp_contrato_base() returns jsonb
language sql stable security definer set search_path = public as $$
  select case
    when auth.uid() is null then null
    when public.cp_is_owner() or public.cp_perfil() in ('dono','admin','gerente','corretor','financeiro','atendimento')
      then (select v::jsonb from public.cp_config where k = 'contrato_base')
  end
$$;
revoke execute on function public.cp_contrato_base() from public, anon;
grant execute on function public.cp_contrato_base() to authenticated;
