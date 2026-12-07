-- v14 (07/12/2026): Otimização de rotas > "Ver embarques dos passageiros"
-- Período por data (hoje, ontem, de/até), frequência por ponto (pessoas diferentes, vezes, dias, horário)
-- e situação do passageiro: da rota / fora de rota / não cadastrado.
-- Pode rodar mais de uma vez. Não apaga nada.

-- situação do embarque: 'nao_cad' (NÃO CADASTRADO), 'fora' (embarcou em linha diferente da cadastrada) ou 'rota'
create or replace function public.situacao_embarque(p_linha text, p_linhapassageiro text, p_tipo text) returns text
language sql stable set search_path = public as $$
  select case when upper(translate(coalesce(p_tipo, ''), 'ÃÁÂ', 'AAA')) like '%NAO CADASTR%' then 'nao_cad'
              -- fora de rota: linha cadastrada diferente da linha em que embarcou, ou ITINERANTE sem linha cadastrada
              when (public.norm_linha(p_linhapassageiro) is not null and public.norm_linha(p_linha) is not null
                    and position(public.norm_linha(p_linha) in public.norm_linha(p_linhapassageiro)) = 0)
                or (public.norm_linha(p_linhapassageiro) is null and upper(coalesce(p_tipo, '')) like '%ITINER%') then 'fora'
              else 'rota' end;
$$;

-- 1) pontos de embarque (ida) / desembarque (volta) no período, agrupados a cada ~110 m. SEM nomes (anon).
drop function if exists public.otim_embarques(date, date);
create or replace function public.otim_embarques(p_de date, p_ate date)
returns table (linha text, sentido text, tipolinha text, grupo text, situacao text, lat double precision, lon double precision,
               pessoas integer, vezes integer, dias integer, hora text, hora_min text, hora_max text)
language sql stable security definer set search_path = public as $$
with g as (select * from public.garagens(30)),
e as (
  select e.linha, upper(e.sentido) as sentido, e.tipolinha, e.data_local, e.hora,
         public.situacao_embarque(e.linha, e.linhapassageiro, e.tipopassageiro) as situacao,
         coalesce(public.norm_matricula(e.matricula), 'N:' || public.norm_nome(e.nome)) as pessoa,
         case when upper(e.sentido) = 'VOLTA' then e.lat_desembarque else e.lat end as la,
         case when upper(e.sentido) = 'VOLTA' then e.lon_desembarque else e.lon end as lo
  from public.embarques e
  where e.data_local between p_de and least(p_ate, p_de + 92)
    and e.linha is not null and e.sentido is not null
)
select e.linha, e.sentido, max(e.tipolinha), public.grupo_linha(e.linha, max(e.tipolinha)), e.situacao,
       round(avg(e.la)::numeric, 5)::float8, round(avg(e.lo)::numeric, 5)::float8,
       count(distinct e.pessoa)::int, count(*)::int, count(distinct e.data_local)::int,
       to_char(percentile_disc(0.5) within group (order by e.hora), 'HH24:MI'),
       to_char(min(e.hora), 'HH24:MI'), to_char(max(e.hora), 'HH24:MI')
from e
where e.la is not null and e.lo is not null and e.la between -10 and 2 and e.lo between -60 and -40
  and not exists (select 1 from g where public.no_local_ignorado(e.la, e.lo, g.lat, g.lon, g.raio_m, g.poligono))
group by e.linha, e.sentido, e.situacao, round(e.la::numeric, 3), round(e.lo::numeric, 3);
$$;
grant execute on function public.otim_embarques(date, date) to anon, authenticated;

-- 2) quem embarca (com a senha de gestores): uma linha por pessoa e ponto (~110 m) da linha/sentido no período
drop function if exists public.otim_embarques_pessoas(text, date, date, text, text);
create or replace function public.otim_embarques_pessoas(senha text, p_de date, p_ate date, p_linha text, p_sentido text default null)
returns table (nome text, matricula text, tipopassageiro text, empresa text, linha_cadastro text, situacao text,
               lat double precision, lon double precision, vezes integer, dias integer,
               hora text, hora_min text, hora_max text, ultimo date)
language plpgsql stable security definer set search_path = public as $$
begin
  if not gestores_senha_ok(senha) then raise exception 'senha incorreta' using errcode = '28000'; end if;
  return query
  with e as (
    select e.*, public.situacao_embarque(e.linha, e.linhapassageiro, e.tipopassageiro) as sit,
           coalesce(public.norm_matricula(e.matricula), 'N:' || public.norm_nome(e.nome)) as pessoa,
           case when upper(e.sentido) = 'VOLTA' then e.lat_desembarque else e.lat end as la,
           case when upper(e.sentido) = 'VOLTA' then e.lon_desembarque else e.lon end as lo
    from public.embarques e
    where e.data_local between p_de and least(p_ate, p_de + 92)
      and e.linha = p_linha and (p_sentido is null or upper(e.sentido) = upper(p_sentido))
  )
  select max(e.nome), max(e.matricula), max(e.tipopassageiro), max(e.bruto->>'empresa'), max(e.linhapassageiro), max(e.sit),
         round(avg(e.la)::numeric, 5)::float8, round(avg(e.lo)::numeric, 5)::float8,
         count(*)::int, count(distinct e.data_local)::int,
         to_char(percentile_disc(0.5) within group (order by e.hora), 'HH24:MI'),
         to_char(min(e.hora), 'HH24:MI'), to_char(max(e.hora), 'HH24:MI'), max(e.data_local)
  from e
  where e.la is not null and e.lo is not null
  group by e.pessoa, round(e.la::numeric, 3), round(e.lo::numeric, 3)
  order by 9 desc, 1;
end $$;
grant execute on function public.otim_embarques_pessoas(text, date, date, text, text) to anon, authenticated;

notify pgrst, 'reload schema';

-- teste rápido (deve voltar linhas, sem nomes):
-- select * from public.otim_embarques(current_date - 7, current_date) order by pessoas desc limit 20;
