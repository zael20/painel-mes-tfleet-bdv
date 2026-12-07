-- v17 (07/12/2026): Otimização > modo edição > "Enviar mudanças por e-mail"
-- Guarda a simulação (antes x depois: traçado, paradas, passageiros movidos, números) para abrir pelo link
-- proposta-rota.html?id=... Sem nomes de pessoas. Pode rodar mais de uma vez.

create table if not exists public.otim_propostas (
  id        uuid primary key default gen_random_uuid(),
  criado_em timestamptz not null default now(),
  titulo    text,
  dados     jsonb not null
);
alter table public.otim_propostas enable row level security;
revoke all on public.otim_propostas from anon, authenticated;

create or replace function public.otim_proposta_salvar(p_titulo text, p_dados jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if p_dados is null or length(p_dados::text) > 600000 then raise exception 'proposta vazia ou grande demais'; end if;
  -- trava simples contra abuso: no máximo 60 propostas por hora
  if (select count(*) from public.otim_propostas where criado_em > now() - interval '1 hour') >= 60 then
    raise exception 'muitas propostas na última hora, tente mais tarde';
  end if;
  insert into public.otim_propostas (titulo, dados) values (left(p_titulo, 200), p_dados) returning id into v;
  return v;
end $$;

create or replace function public.otim_proposta(p_id uuid) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('id', id, 'criado_em', criado_em, 'titulo', titulo, 'dados', dados) from public.otim_propostas where id = p_id;
$$;

grant execute on function public.otim_proposta_salvar(text, jsonb), public.otim_proposta(uuid) to anon, authenticated;
notify pgrst, 'reload schema';
