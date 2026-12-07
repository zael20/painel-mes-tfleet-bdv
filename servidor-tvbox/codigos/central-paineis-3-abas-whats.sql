-- =====================================================================
-- Central · Gestão de acessos — PASSO 3
--  A) Abas: dentro de cada painel, escolher quais abas a pessoa vê.
--     perms["abas:<painel>"] = lista das abas liberadas. SEM essa chave = todas
--     (inclusive abas novas). Com a chave, aba nova só entra se você marcar.
--     BI: barrado também no banco (bi_inicio, bi_dados, bi_detalhe, Horários).
--     Monitor, Vistorias/Ocorrências e Lotação: escondido na tela.
--  B) Celular no acesso + aviso no WhatsApp com a senha e o link da Central
--     (usa a mesma fila do WhatsApp das Demandas: sol_whats).
-- Pode rodar de novo sem problema.
-- =====================================================================

-- ---------------------------------------------------------------- A) abas
create table if not exists public.central_abas (
  painel text not null,
  id     text not null,
  titulo text not null,
  ordem  int  not null default 100,
  primary key (painel, id)
);
alter table public.central_abas enable row level security;

insert into public.central_abas (painel, id, titulo, ordem) values
  ('monitor',  'frota',     'Frota', 1),
  ('monitor',  'aparelhos', 'Aparelhos', 2),
  ('monitor',  'eventos',   'Eventos', 3),
  ('monitor',  'diag',      'Diagnóstico', 4),
  ('monitor',  'roteador',  'Uso no roteador', 5),
  ('monitor',  'config',    'Configurações', 6),
  ('vistoria', 'nova',      'Vistoria (fazer)', 1),
  ('vistoria', 'carros',    'Carros', 2),
  ('vistoria', 'dash',      'Dashboard', 3),
  ('vistoria', 'enviadas',  'Enviadas', 4),
  ('lotacao',  'ocup',      'Ocupação dos ônibus', 1),
  ('lotacao',  'fora',      'Passageiros fora de rota', 2),
  ('lotacao',  'cad',       'Cadastro e gestores', 3),
  ('lotacao',  'resp',      'Respostas', 4)
on conflict (painel, id) do update set titulo = excluded.titulo, ordem = excluded.ordem;

-- abas de um painel (BI vem direto de bi_paineis: painel novo do BI aparece sozinho)
create or replace function public._central_abas_de(p text) returns table (id text, titulo text, ordem int)
language sql stable security definer set search_path = public as $$
  select b.id, b.titulo, b.ordem from bi_paineis b where p = 'bi' and b.situacao <> 'excluido'
  union all
  select c.id, c.titulo, c.ordem from central_abas c where c.painel = p and p <> 'bi';
$$;

create or replace function public._central_aba_ok(a public.central_acessos, p_painel text, p_aba text) returns boolean
language sql stable as $$
  select coalesce(a.admin, false) or not (coalesce(a.perms, '{}'::jsonb) ? ('abas:' || p_painel))
      or (a.perms -> ('abas:' || p_painel)) ? p_aba;
$$;

-- token pode ver a aba? (senha pessoal confere; senha de gestores vê tudo)
create or replace function public._tf_aba(p_token text, p_painel text, p_aba text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare a central_acessos;
begin
  if coalesce(p_token, '') like 'tfs_%' then
    select * into a from public._central_pessoa(p_token);
    return a.id is not null and public._central_aba_ok(a, p_painel, p_aba);
  end if;
  return true;
end $$;
revoke execute on function public._tf_aba(text, text, text), public._central_abas_de(text) from public, anon, authenticated;

-- lista da tela de acessos, agora com as abas de cada painel
create or replace function public.acesso_paineis() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', c.id, 'titulo', c.titulo, 'dica', c.dica,
           'abas', (select coalesce(json_agg(json_build_object('id', x.id, 'titulo', x.titulo) order by x.ordem, x.id), '[]'::json)
                      from public._central_abas_de(c.id) x)) order by c.ordem, c.titulo), '[]'::json)
    from central_paineis c where c.ativo;
$$;
grant execute on function public.acesso_paineis() to anon, authenticated;

-- ---------------------------------------------------------------- B) celular
alter table public.central_acessos add column if not exists celular text;

drop function if exists public.acessos_lista(text);
create or replace function public.acessos_lista(p_auth text)
returns table (id bigint, nome text, perms jsonb, admin boolean, ativo boolean, criado_em timestamptz, ultimo_acesso timestamptz, celular text)
language plpgsql stable security definer set search_path = public as $$
begin
  if public._central_admin(p_auth) is null then raise exception 'senha incorreta' using errcode = '28000'; end if;
  return query
    select a.id, a.nome, a.perms, a.admin, a.ativo, a.criado_em,
           (select max(l.ts) from central_acessos_log l where l.acesso_id = a.id and l.evento in ('entrou', 'abriu')),
           a.celular
    from central_acessos a order by a.ativo desc, a.nome;
end $$;
grant execute on function public.acessos_lista(text) to anon, authenticated;

-- salvar: painéis + abas + celular
drop function if exists public.acesso_salvar(text, bigint, text, text, jsonb, boolean, boolean);
create or replace function public.acesso_salvar(p_auth text, p_id bigint, p_nome text, p_senha text,
  p_perms jsonb, p_admin boolean, p_ativo boolean, p_celular text default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare quem text := public._central_admin(p_auth); novo bigint; antes central_acessos; limpa jsonb := '{}'::jsonb; k text;
        ab jsonb; todas int; cel text := nullif(regexp_replace(coalesce(p_celular, ''), '\D', '', 'g'), '');
begin
  if quem is null then raise exception 'senha incorreta' using errcode = '28000'; end if;
  if length(trim(coalesce(p_nome, ''))) < 3 then raise exception 'Informe o nome completo.'; end if;
  if p_senha is not null and length(trim(p_senha)) < 4 then raise exception 'A senha precisa ter pelo menos 4 caracteres.'; end if;
  if p_senha is not null and trim(p_senha) = '8015' then raise exception 'Não use 8015 (é o código geral).'; end if;
  if p_id is null and p_senha is null then raise exception 'Defina a senha da pessoa.'; end if;
  if cel is not null and length(cel) not between 10 and 13 then raise exception 'Celular inválido. Use DDD + número.'; end if;
  for k in select id from central_paineis loop
    if jsonb_typeof(p_perms -> k) = 'array' then
      limpa := limpa || jsonb_build_object(k, (select coalesce(jsonb_agg(v), '[]'::jsonb)
        from jsonb_array_elements_text(p_perms -> k) v where v in ('ver', 'editar')));
      -- abas: só guarda se NÃO marcou todas (sem chave = todas, inclusive as novas)
      if jsonb_typeof(p_perms -> ('abas:' || k)) = 'array' then
        select coalesce(jsonb_agg(x.id order by x.ordem), '[]'::jsonb), (select count(*) from public._central_abas_de(k))
          into ab, todas
          from public._central_abas_de(k) x where (p_perms -> ('abas:' || k)) ? x.id;
        if todas > 0 and jsonb_array_length(ab) < todas then limpa := limpa || jsonb_build_object('abas:' || k, ab); end if;
      end if;
    end if;
  end loop;
  if p_id is not null then
    select * into antes from central_acessos where id = p_id;
    if antes.id is not null then   -- painel que saiu da lista mas a pessoa tinha: mantém
      limpa := (select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) from jsonb_each(antes.perms) e
                 where e.key not like 'abas:%' and not exists (select 1 from central_paineis c where c.id = e.key)) || limpa;
    end if;
  end if;
  begin
    if p_id is null then
      insert into central_acessos (nome, senha_hash, perms, admin, ativo, celular)
      values (trim(p_nome), public._central_hash(trim(p_senha)), limpa, coalesce(p_admin, false), coalesce(p_ativo, true), cel)
      returning id into novo;
      perform public._central_log(novo, trim(p_nome), 'cadastro', 'central', 'Acesso criado por ' || quem,
        'central_acessos', novo::text, jsonb_build_object('perms', limpa, 'admin', coalesce(p_admin, false)));
    else
      if antes.id is null then raise exception 'Acesso não encontrado.'; end if;
      update central_acessos set nome = trim(p_nome), perms = limpa, admin = coalesce(p_admin, false),
             ativo = coalesce(p_ativo, true), atualizado_em = now(), celular = cel,
             senha_hash = case when p_senha is null then senha_hash else public._central_hash(trim(p_senha)) end
       where id = p_id;
      novo := p_id;
      if p_senha is not null or not coalesce(p_ativo, true) then delete from central_sessoes where acesso_id = p_id; end if;
      perform public._central_log(novo, trim(p_nome), 'cadastro', 'central', 'Acesso alterado por ' || quem
          || case when p_senha is not null then ' (senha trocada)' else '' end,
        'central_acessos', novo::text, jsonb_strip_nulls(jsonb_build_object(
          'nome', case when antes.nome <> trim(p_nome) then jsonb_build_array(antes.nome, trim(p_nome)) end,
          'perms', case when antes.perms <> limpa then jsonb_build_array(antes.perms, limpa) end,
          'celular', case when antes.celular is distinct from cel then jsonb_build_array(antes.celular, cel) end,
          'admin', case when antes.admin <> coalesce(p_admin, false) then jsonb_build_array(antes.admin, coalesce(p_admin, false)) end,
          'ativo', case when antes.ativo <> coalesce(p_ativo, true) then jsonb_build_array(antes.ativo, coalesce(p_ativo, true)) end)));
    end if;
  exception when unique_violation then
    raise exception 'Essa senha já é de outra pessoa. Escolha outra.';
  end;
  return novo;
end $$;
grant execute on function public.acesso_salvar(text, bigint, text, text, jsonb, boolean, boolean, text) to anon, authenticated;

-- WhatsApp com a senha e o link da Central (a senha só existe na hora de criar/trocar; confere antes de mandar)
create or replace function public.acesso_whats(p_auth text, p_id bigint, p_senha text) returns text
language plpgsql security definer set search_path = public as $$
declare quem text := public._central_admin(p_auth); a central_acessos; n int;
begin
  if quem is null then raise exception 'senha incorreta' using errcode = '28000'; end if;
  select * into a from central_acessos where id = p_id and ativo;
  if a.id is null then raise exception 'Acesso não encontrado ou bloqueado.'; end if;
  if a.celular is null then raise exception 'Coloque o celular da pessoa para mandar no WhatsApp.'; end if;
  if a.senha_hash <> public._central_hash(trim(coalesce(p_senha, ''))) then raise exception 'Essa não é a senha atual dessa pessoa.'; end if;
  n := public._sol_whats_fila(null, array[a.celular],
    '🚍 *Central da Frota*' || chr(10) || chr(10) || 'Olá, ' || split_part(a.nome, ' ', 1) || '! Seu acesso à Central foi ' ||
    case when a.criado_em > now() - interval '10 minutes' then 'criado' else 'atualizado' end || '.' || chr(10) || chr(10) ||
    'Link: https://zael20.github.io/painel-mes-tfleet-bdv/central.html' || chr(10) ||
    'Sua senha: *{{SENHA}}*' || chr(10) || chr(10) || 'Para entrar, digite só a senha. Ela é pessoal, não compartilhe.', trim(p_senha));
  if n = 0 then raise exception 'Celular inválido. Use DDD + número.'; end if;
  perform public._central_log(a.id, a.nome, 'cadastro', 'central', 'Senha enviada no WhatsApp por ' || quem);
  return 'ok';
end $$;
grant execute on function public.acesso_whats(text, bigint, text) to anon, authenticated;

-- ---------------------------------------------------------------- BI barra no banco as abas não liberadas
do $$
declare r record; fn regprocedure; d text;
begin
  for r in select * from (values
    ('public.bi_inicio(text)',
     $a$from bi_paineis where situacao = 'todos' or (ed and situacao in ('admin', 'excluido'))),$a$,
     $a$from bi_paineis where (situacao = 'todos' or (ed and situacao in ('admin', 'excluido'))) and public._tf_aba(p_token, 'bi', id)),$a$),
    ('public.bi_dados(text,text,date,date,jsonb)',
     $a$if sit is null or sit = 'excluido' or (sit = 'admin' and not ed) then$a$,
     $a$if sit is null or sit = 'excluido' or (sit = 'admin' and not ed) or not public._tf_aba(p_token, 'bi', p_painel) then$a$),
    ('public.bi_detalhe(text,text,date,date,jsonb,text,text)',
     $a$  if p_ate - p_de > 92 then raise exception 'Escolha um período de até 3 meses.'; end if;$a$,
     $a$  if exists (select 1 from bi_paineis where id = p_tipo) and not public._tf_aba(p_token, 'bi', p_tipo) then raise exception 'Painel indisponível.'; end if;
  if p_ate - p_de > 92 then raise exception 'Escolha um período de até 3 meses.'; end if;$a$)
  ) v(f, velho, novo) loop
    fn := to_regprocedure(r.f);
    if fn is null then raise notice 'pulei % (não existe)', r.f; continue; end if;
    d := pg_get_functiondef(fn);
    if position('_tf_aba' in d) > 0 then continue; end if;
    if position(r.velho in d) = 0 then raise exception 'Não achei o trecho esperado em %.', r.f; end if;
    execute replace(d, r.velho, r.novo);
  end loop;
  -- funções da aba Horários: primeira linha depois do begin
  for r in select unnest(array['public.bi_horarios_motorista(text,date,date)', 'public.bi_justificativa(text,text)',
                               'public.bi_tempo_rota(text,date,date)']) f loop
    fn := to_regprocedure(r.f);
    if fn is null then raise notice 'pulei % (não existe)', r.f; continue; end if;
    d := pg_get_functiondef(fn);
    if position('_tf_aba' in d) > 0 then continue; end if;
    d := regexp_replace(d, E'\\nbegin\\s*\\n', E'\nbegin\n  if not public._tf_aba(p_token, ''bi'', ''horarios'') then raise exception ''Painel indisponível.''; end if;\n');
    if position('_tf_aba' in d) = 0 then raise exception 'Não achei o begin em %.', r.f; end if;
    execute d;
  end loop;
end $$;

notify pgrst, 'reload schema';
select c.id painel, (select count(*) from public._central_abas_de(c.id)) abas from public.central_paineis c order by c.ordem;
