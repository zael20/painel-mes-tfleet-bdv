-- =====================================================================
-- Central · Gestão de acessos — PASSO 2: cada painel com caixinha própria
-- Rodar DEPOIS do central-paineis.sql. Pode rodar de novo sem problema.
--
-- Hoje, Visitas (eram "Demandas") e Mapa ao vivo, DDS, Totens (eram "BI")
-- viram painéis próprios. Ninguém perde acesso: quem tinha Demandas/BI
-- ganha o filho com o mesmo nível. Depois dá para desmarcar um por um.
-- =====================================================================

alter table public.central_paineis add column if not exists pai text;

-- ids da família: o painel + os filhos dele (ex.: bi → bi, mapa, dds, totem)
create or replace function public._central_familia(p text) returns text[]
language sql stable security definer set search_path = public as $$
  select array[p] || coalesce((select array_agg(id) from central_paineis where pai = p and ativo), '{}');
$$;

create or replace function public._central_pode_algum(a public.central_acessos, p_paineis text[], p_nivel text) returns boolean
language sql stable as $$
  select coalesce((select bool_or(public._central_pode(a, x, p_nivel)) from unnest(p_paineis) x), false);
$$;

-- token pode no painel? tfs_ = senha pessoal (confere o painel); outros tokens usam p_padrao
create or replace function public._tf_pode(p_token text, p_painel text, p_nivel text, p_padrao boolean) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare a central_acessos;
begin
  if coalesce(p_token, '') like 'tfs_%' then
    select * into a from public._central_pessoa(p_token);
    return a.id is not null and public._central_pode(a, p_painel, p_nivel);
  end if;
  return p_padrao;
end $$;

-- painel novo: filho herda o nível do pai; sem pai, regra "tinha todos os outros"
create or replace function public._central_painel_novo() returns trigger
language plpgsql security definer set search_path = public as $$
declare outros text[];
begin
  if not new.ativo then return new; end if;
  if new.pai is not null then
    update central_acessos a set perms = a.perms || jsonb_build_object(new.id, a.perms -> new.pai), atualizado_em = now()
     where a.perms ? new.pai and not (a.perms ? new.id);
    return new;
  end if;
  select array_agg(id) into outros from central_paineis where ativo and id <> new.id;
  if outros is null then return new; end if;
  update central_acessos a
     set perms = a.perms || jsonb_build_object(new.id,
           case when (select bool_and(coalesce(a.perms -> o, '[]'::jsonb) ? 'editar') from unnest(outros) o)
                then '["ver","editar"]'::jsonb else '["ver"]'::jsonb end),
         atualizado_em = now()
   where not a.admin and not (a.perms ? new.id)
     and (select bool_and(coalesce(a.perms -> o, '[]'::jsonb) ?| array['ver', 'editar']) from unnest(outros) o);
  return new;
end $$;

insert into public.central_paineis (id, titulo, dica, ordem, pai) values
  ('hoje',    'Hoje',              'ver: o que pede ação agora e a ficha do ônibus', 5, 'solicitacoes'),
  ('mapa',    'Mapa ao vivo',      'ver: ônibus no mapa, rota, cercas e trilha', 6, 'bi'),
  ('dds',     'DDS do Transporte', 'ver: ocupação e pontualidade do dia em %', 7, 'bi'),
  ('visitas', 'Visitas aos carros','ver e editar: responder, remarcar e cadastrar quem pede visita (precisa marcar editar)', 75, 'solicitacoes'),
  ('totem',   'Totens',            'ver: situação dos totens · editar: reiniciar, acesso remoto e ações', 85, 'bi')
on conflict (id) do update set pai = excluded.pai where central_paineis.pai is null;

-- se a Central já tinha registrado algum desses sozinha, copia o nível do pai do mesmo jeito
update public.central_acessos a set perms = a.perms || jsonb_build_object(c.id, a.perms -> c.pai), atualizado_em = now()
  from public.central_paineis c
 where c.pai is not null and a.perms ? c.pai and not (a.perms ? c.id);

-- ---------------------------------------------------------------- BI: login aceita a família; BI em si continua só p/ BI
create or replace function public._bi_exige(p_token text, p_editar boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_quem(p_token);
begin
  if q is null then raise exception 'sessao'; end if;
  if not public._tf_pode(p_token, 'bi', 'ver', true) and not public._tf_pode(p_token, 'lotacao', 'ver', true) then
    raise exception 'Sua senha não tem acesso ao BI. Peça para liberar o painel BI da Frota na Gestão de acessos.';
  end if;
  if p_editar and not (q->>'edita')::boolean then raise exception 'Você pode ver o BI, mas não alterar.'; end if;
  return q;
end $$;

-- páginas filhas do BI (mapa, dds, totem): confere o painel delas
create or replace function public._bi_exige_painel(p_token text, p_paineis text[], p_editar boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._bi_quem(p_token); a central_acessos; ed boolean := true;
begin
  if q is null then raise exception 'sessao'; end if;
  if p_token like 'tfs_%' then
    select * into a from public._central_pessoa(p_token);
    if not public._central_pode_algum(a, p_paineis, 'ver') then
      raise exception 'Sua senha não tem acesso a este painel. Peça para liberar na Gestão de acessos.';
    end if;
    ed := public._central_pode_algum(a, p_paineis, 'editar');
  end if;
  if p_editar and not ed then raise exception 'Você pode ver este painel, mas não alterar.'; end if;
  return q || jsonb_build_object('edita', ed);
end $$;
revoke execute on function public._bi_exige_painel(text, text[], boolean), public._tf_pode(text, text, text, boolean)
  from public, anon, authenticated;

-- ---------------------------------------------------------------- Demandas: idem
create or replace function public._sol_exige(p_token text, p_admin boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._sol_quem(p_token);
begin
  if q is null then raise exception 'sessao' using errcode = '28000'; end if;
  if not public._tf_pode(p_token, 'solicitacoes', 'ver', true) then
    raise exception 'Sua senha não tem acesso às Demandas. Peça para liberar na Gestão de acessos.';
  end if;
  if p_admin and not (q->>'admin')::boolean then raise exception 'Só o administrador pode fazer isso.'; end if;
  return q;
end $$;

create or replace function public._hj_exige(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q jsonb := public._sol_quem(p_token);
begin
  if q is null then raise exception 'sessao' using errcode = '28000'; end if;
  if q->>'tipo' <> 'interno' then raise exception 'Este painel é só da equipe.'; end if;
  if not public._tf_pode(p_token, 'hoje', 'ver', true) then
    raise exception 'Sua senha não tem acesso ao painel Hoje. Peça para liberar na Gestão de acessos.';
  end if;
  return q;
end $$;
revoke execute on function public._hj_exige(text) from public, anon, authenticated;

-- ---------------------------------------------------------------- ajustes pontuais nas funções que já existem
do $$
declare r record; fn regprocedure; d text;
begin
  for r in select * from (values
    ('public.bi_entrar(text)',  $a$(public._central_pode(a, 'bi', 'ver') or public._central_pode(a, 'lotacao', 'ver'))$a$,
                                $a$public._central_pode_algum(a, array['lotacao'] || public._central_familia('bi'), 'ver')$a$),
    ('public._bi_quem(text)',   $a$(public._central_pode(a, 'bi', 'ver') or public._central_pode(a, 'lotacao', 'ver'))$a$,
                                $a$public._central_pode_algum(a, array['lotacao'] || public._central_familia('bi'), 'ver')$a$),
    ('public.mapa_frota(text)', $a$public._bi_exige(p_token)$a$, $a$public._bi_exige_painel(p_token, array['mapa'])$a$),
    ('public.mapa_tracado(text,text,text)', $a$public._bi_exige(p_token)$a$, $a$public._bi_exige_painel(p_token, array['mapa', 'bi', 'lotacao'])$a$),
    ('public.bi_trilha(text,text,timestamptz,timestamptz,text)', $a$public._bi_exige(p_token)$a$, $a$public._bi_exige_painel(p_token, array['mapa', 'bi', 'lotacao'])$a$),
    ('public.bi_dds(text,date,text)', $a$public._bi_exige(p_token)$a$, $a$public._bi_exige_painel(p_token, array['dds'])$a$),
    ('public.totem_painel(text,text,integer)', $a$public._bi_exige(p_token)$a$, $a$public._bi_exige_painel(p_token, array['totem'])$a$),
    ('public.totem_acao(text,text,text,text)', $a$public._bi_exige(p_token, true)$a$, $a$public._bi_exige_painel(p_token, array['totem'], true)$a$),
    ('public._sol_quem(text)',  $a$a.admin or coalesce(a.perms, '{}'::jsonb) ? 'solicitacoes'$a$,
                                $a$a.admin or coalesce(a.perms, '{}'::jsonb) ?| public._central_familia('solicitacoes')$a$),
    ('public.sol_entrar(text,text)', $a$a.admin or coalesce(a.perms, '{}'::jsonb) ? 'solicitacoes'$a$,
                                $a$a.admin or coalesce(a.perms, '{}'::jsonb) ?| public._central_familia('solicitacoes')$a$),
    ('public._vis_quem(text)',  $a$q->>'tipo' = 'interno' and coalesce((q->>'edita')::boolean, false)$a$,
                                $a$q->>'tipo' = 'interno' and public._tf_pode(p_token, 'visitas', 'editar', coalesce((q->>'edita')::boolean, false))$a$)
  ) v(f, velho, novo) loop
    fn := to_regprocedure(r.f);
    if fn is null then raise notice 'pulei % (não existe neste banco)', r.f; continue; end if;
    d := pg_get_functiondef(fn);
    if position(r.novo in d) > 0 then continue; end if;                       -- já ajustada
    if position(r.velho in d) = 0 then raise exception 'Não achei o trecho esperado em %. Me mande este erro.', r.f; end if;
    execute replace(d, r.velho, r.novo);
  end loop;
end $$;

notify pgrst, 'reload schema';

-- conferir: painéis e quantas pessoas têm cada um
select c.id, c.titulo, c.pai, (select count(*) from central_acessos a where a.perms ? c.id) as pessoas
  from public.central_paineis c order by c.ordem;
