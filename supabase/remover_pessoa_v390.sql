-- v3.9.0 · Remover pessoa da equipe DE VERDADE (só advisor executa)
-- Apaga a conta de acesso (e-mail, sessões), o cadastro (nome/telefone/foto),
-- os dados de pagamento, as preferências pessoais e as inscrições de aviso.
-- NÃO apaga contratos, vendas, despesas e comissões já registrados (histórico da empresa).
create or replace function public.cp_remover_pessoa(p_uid uuid) returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare n int := 0;
begin
  if not public.cp_is_owner() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  if p_uid is null then raise exception 'Pessoa inválida'; end if;
  if p_uid = auth.uid() then raise exception 'Você não pode remover a si mesmo'; end if;
  if exists (select 1 from public.app_owners where uid = p_uid) then raise exception 'Não é possível remover um advisor'; end if;
  delete from public.docs
   where path in ('usuarios/' || p_uid::text, 'perfis/' || p_uid::text, 'pagamento/' || p_uid::text)
      or col = 'data/users/' || p_uid::text
      or (col = 'push' and data->>'uid' = p_uid::text);
  get diagnostics n = row_count;
  delete from auth.users where id = p_uid; -- apaga em cascata a tabela pessoas e as sessões
  return jsonb_build_object('ok', true, 'docs', n);
end $$;
revoke all on function public.cp_remover_pessoa(uuid) from public, anon;
grant execute on function public.cp_remover_pessoa(uuid) to authenticated;
