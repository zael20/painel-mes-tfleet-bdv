-- =====================================================================
-- Central · Gestão de acessos: lista de painéis que se atualiza sozinha
-- Rodar 1x no Supabase (SQL Editor). Pode rodar de novo sem problema.
--
-- 1) Tabela central_paineis = a lista de painéis da tela de acessos.
-- 2) acesso_salvar passa a aceitar QUALQUER painel dessa tabela
--    (antes só aceitava 6 fixos → Demandas, BI e Eventos não salvavam).
-- 3) Painel novo entra sozinho: a Central registra os cartões que ela tem,
--    e o SQL de um painel novo pode chamar central_painel_registrar(...).
-- 4) Quando um painel novo entra, quem já tinha TODOS os outros ganha ele
--    marcado (ver; e editar se editava todos).
-- =====================================================================

-- ---------------------------------------------------------------- 1) lista
create table if not exists public.central_paineis (
  id        text primary key,
  titulo    text not null,
  dica      text,
  ordem     int  not null default 100,
  ativo     boolean not null default true,
  criado_em timestamptz not null default now()
);
alter table public.central_paineis enable row level security;   -- só pelas funções abaixo

-- painéis que já existiam (sem dar acesso automático a ninguém nesse 1º carregamento)
insert into public.central_paineis (id, titulo, dica, ordem) values
  ('monitor',      'Monitor Frota',       'ver: indicadores e carros · editar: salvar configurações dos celulares', 10),
  ('vistoria',     'Vistorias',           'ver: vistorias feitas, carros e dashboard · editar: fazer vistoria', 20),
  ('ocorrencias',  'Ocorrências',         'ver: lista e indicadores · editar: resolver, descartar, reabrir', 30),
  ('lotacao',      'Lotação',             'ver: só indicadores (sem nomes) · editar: nomes, gestores, cadastro e respostas', 40),
  ('otimizacao',   'Otimização de rotas', 'ver: sugestões no mapa · editar: ver pessoas e marcar rotas', 50),
  ('roteador',     'Roteador',            'ver: histórico dos e-mails enviados · editar: registrar tratativa', 60),
  ('solicitacoes', 'Demandas',            'ver: acompanhar os pedidos · editar: criar, enviar e-mail e atualizar', 70),
  ('bi',           'BI da Frota',         'ver: painéis do BI · editar: cercas dos turnos e quais painéis aparecem', 80),
  ('eventos',      'Eventos',             'ver: lista de eventos e justificativas · editar: destinatários, quem recebe o quê, tipos, aceitar/devolver', 90)
on conflict (id) do nothing;

-- ---------------------------------------------------------------- 4) herança automática
create or replace function public._central_painel_novo() returns trigger
language plpgsql security definer set search_path = public as $$
declare outros text[];
begin
  select array_agg(id) into outros from central_paineis where ativo and id <> new.id;
  if outros is null or not new.ativo then return new; end if;
  -- tem "ver" (ou editar) em todos os outros → ganha ver; edita todos → ganha ver+editar
  update central_acessos a
     set perms = a.perms || jsonb_build_object(new.id,
           case when (select bool_and(coalesce(a.perms -> o, '[]'::jsonb) ? 'editar') from unnest(outros) o)
                then '["ver","editar"]'::jsonb else '["ver"]'::jsonb end),
         atualizado_em = now()
   where not a.admin
     and not (a.perms ? new.id)
     and (select bool_and(coalesce(a.perms -> o, '[]'::jsonb) ?| array['ver', 'editar']) from unnest(outros) o);
  return new;
end $$;

drop trigger if exists central_painel_novo on public.central_paineis;
create trigger central_painel_novo after insert on public.central_paineis
  for each row execute function public._central_painel_novo();

-- ---------------------------------------------------------------- leitura / registro
-- lista para a tela (só nomes e dicas, nada sensível)
create or replace function public.acesso_paineis() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', id, 'titulo', titulo, 'dica', dica) order by ordem, titulo), '[]'::json)
    from central_paineis where ativo;
$$;
grant execute on function public.acesso_paineis() to anon, authenticated;

-- usado pelo SQL de um painel novo:  select public.central_painel_registrar('hoje', 'Hoje', 'ver: ... · editar: ...');
create or replace function public.central_painel_registrar(p_id text, p_titulo text, p_dica text default null, p_ordem int default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if coalesce(trim(p_id), '') !~ '^[a-z0-9_]{2,40}$' then raise exception 'id de painel inválido: %', p_id; end if;
  insert into central_paineis (id, titulo, dica, ordem)
  values (trim(p_id), coalesce(nullif(trim(p_titulo), ''), trim(p_id)), nullif(trim(p_dica), ''),
          coalesce(p_ordem, (select coalesce(max(ordem), 0) + 10 from central_paineis)))
  on conflict (id) do nothing;
end $$;
revoke execute on function public.central_painel_registrar(text, text, text, int) from public, anon, authenticated;

-- a Central (administrador) manda os cartões que ela tem; os que faltam entram na lista
create or replace function public.acesso_paineis_sincronizar(p_auth text, p_paineis jsonb) returns json
language plpgsql security definer set search_path = public as $$
declare quem text := public._central_admin(p_auth); x jsonb; n int := 0;
begin
  if quem is null then raise exception 'senha incorreta' using errcode = '28000'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_paineis, '[]'::jsonb)) loop
    if (x->>'id') ~ '^[a-z0-9_]{2,40}$' and (x->>'id') <> 'central'
       and not exists (select 1 from central_paineis where id = x->>'id') then
      perform public.central_painel_registrar(x->>'id', x->>'titulo', x->>'dica');
      perform public._central_log(null, quem, 'cadastro', 'central', 'Painel novo na lista de acessos: ' || coalesce(x->>'titulo', x->>'id'));
      n := n + 1;
    end if;
  end loop;
  return json_build_object('novos', n, 'paineis', public.acesso_paineis());
end $$;
grant execute on function public.acesso_paineis_sincronizar(text, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------- 2) salvar aceita a lista da tabela
create or replace function public.acesso_salvar(p_auth text, p_id bigint, p_nome text, p_senha text,
  p_perms jsonb, p_admin boolean, p_ativo boolean) returns bigint
language plpgsql security definer set search_path = public as $$
declare quem text := public._central_admin(p_auth); novo bigint; antes central_acessos; limpa jsonb := '{}'::jsonb; k text;
begin
  if quem is null then raise exception 'senha incorreta' using errcode = '28000'; end if;
  if length(trim(coalesce(p_nome, ''))) < 3 then raise exception 'Informe o nome completo.'; end if;
  if p_senha is not null and length(trim(p_senha)) < 4 then raise exception 'A senha precisa ter pelo menos 4 caracteres.'; end if;
  if p_senha is not null and trim(p_senha) = '8015' then raise exception 'Não use 8015 (é o código geral).'; end if;
  if p_id is null and p_senha is null then raise exception 'Defina a senha da pessoa.'; end if;
  -- guarda os painéis da lista (central_paineis); níveis só ver/editar
  for k in select id from central_paineis loop
    if jsonb_typeof(p_perms -> k) = 'array' then
      limpa := limpa || jsonb_build_object(k, (select coalesce(jsonb_agg(v), '[]'::jsonb)
        from jsonb_array_elements_text(p_perms -> k) v where v in ('ver', 'editar')));
    end if;
  end loop;
  -- painel que saiu da lista mas a pessoa tinha: mantém como estava
  if p_id is not null then
    select * into antes from central_acessos where id = p_id;
    if antes.id is not null then
      limpa := (select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) from jsonb_each(antes.perms) e
                 where not exists (select 1 from central_paineis c where c.id = e.key)) || limpa;
    end if;
  end if;
  begin
    if p_id is null then
      insert into central_acessos (nome, senha_hash, perms, admin, ativo)
      values (trim(p_nome), public._central_hash(trim(p_senha)), limpa, coalesce(p_admin, false), coalesce(p_ativo, true))
      returning id into novo;
      perform public._central_log(novo, trim(p_nome), 'cadastro', 'central', 'Acesso criado por ' || quem,
        'central_acessos', novo::text, jsonb_build_object('perms', limpa, 'admin', coalesce(p_admin, false)));
    else
      if antes.id is null then raise exception 'Acesso não encontrado.'; end if;
      update central_acessos set nome = trim(p_nome), perms = limpa, admin = coalesce(p_admin, false),
             ativo = coalesce(p_ativo, true), atualizado_em = now(),
             senha_hash = case when p_senha is null then senha_hash else public._central_hash(trim(p_senha)) end
       where id = p_id;
      novo := p_id;
      if p_senha is not null or not coalesce(p_ativo, true) then delete from central_sessoes where acesso_id = p_id; end if;
      perform public._central_log(novo, trim(p_nome), 'cadastro', 'central', 'Acesso alterado por ' || quem
          || case when p_senha is not null then ' (senha trocada)' else '' end,
        'central_acessos', novo::text, jsonb_strip_nulls(jsonb_build_object(
          'nome', case when antes.nome <> trim(p_nome) then jsonb_build_array(antes.nome, trim(p_nome)) end,
          'perms', case when antes.perms <> limpa then jsonb_build_array(antes.perms, limpa) end,
          'admin', case when antes.admin <> coalesce(p_admin, false) then jsonb_build_array(antes.admin, coalesce(p_admin, false)) end,
          'ativo', case when antes.ativo <> coalesce(p_ativo, true) then jsonb_build_array(antes.ativo, coalesce(p_ativo, true)) end)));
    end if;
  exception when unique_violation then
    raise exception 'Essa senha já é de outra pessoa. Escolha outra.';
  end;
  return novo;
end $$;

notify pgrst, 'reload schema';

-- conferir: a lista que vai aparecer na tela
select id, titulo, ordem from public.central_paineis order by ordem;
