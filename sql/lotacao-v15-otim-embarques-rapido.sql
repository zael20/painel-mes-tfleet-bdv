-- v15 (07/12/2026): Otimização > embarques mais rápido (30+ dias dava timeout de 10 s do site)
-- 1) índice por data  2) normaliza a linha 1 vez por linha  3) testa a garagem por PONTO agrupado, não por embarque.
-- Pode rodar mais de uma vez. Não apaga dados.

create index if not exists embarques_data on public.embarques (data_local);

drop function if exists public.otim_embarques(date, date);
create or replace function public.otim_embarques(p_de date, p_ate date)
returns table (linha text, sentido text, tipolinha text, grupo text, situacao text, lat double precision, lon double precision,
               pessoas integer, vezes integer, dias integer, hora text, hora_min text, hora_max text)
language sql stable security definer set search_path = public as $$
with e0 as (
  select e.linha, upper(e.sentido) as sentido, e.tipolinha, e.data_local, e.hora, e.tipopassageiro,
         public.norm_linha(e.linha) as nl, public.norm_linha(e.linhapassageiro) as np,
         coalesce(public.norm_matricula(e.matricula), 'N:' || public.norm_nome(e.nome)) as pessoa,
         case when upper(e.sentido) = 'VOLTA' then e.lat_desembarque else e.lat end as la,
         case when upper(e.sentido) = 'VOLTA' then e.lon_desembarque else e.lon end as lo
  from public.embarques e
  where e.data_local between p_de and least(p_ate, p_de + 92)
    and e.linha is not null and e.sentido is not null
),
e as (
  select e0.*,
         case when upper(translate(coalesce(e0.tipopassageiro, ''), 'ÃÁÂ', 'AAA')) like '%NAO CADASTR%' then 'nao_cad'
              when (e0.np is not null and e0.nl is not null and position(e0.nl in e0.np) = 0)
                or (e0.np is null and upper(coalesce(e0.tipopassageiro, '')) like '%ITINER%') then 'fora'
              else 'rota' end as sit
  from e0
  where e0.la between -10 and 2 and e0.lo between -60 and -40
),
a as (
  select e.linha, e.sentido, max(e.tipolinha) as tl, e.sit,
         avg(e.la) as la, avg(e.lo) as lo,
         count(distinct e.pessoa)::int as pessoas, count(*)::int as vezes, count(distinct e.data_local)::int as dias,
         to_char(percentile_disc(0.5) within group (order by e.hora), 'HH24:MI') as hora,
         to_char(min(e.hora), 'HH24:MI') as hmin, to_char(max(e.hora), 'HH24:MI') as hmax
  from e
  group by e.linha, e.sentido, e.sit, round(e.la::numeric, 3), round(e.lo::numeric, 3)
),
g as materialized (select * from public.garagens(30))
select a.linha, a.sentido, a.tl, public.grupo_linha(a.linha, a.tl), a.sit,
       round(a.la::numeric, 5)::float8, round(a.lo::numeric, 5)::float8,
       a.pessoas, a.vezes, a.dias, a.hora, a.hmin, a.hmax
from a
where not exists (select 1 from g where public.no_local_ignorado(a.la, a.lo, g.lat, g.lon, g.raio_m, g.poligono));
$$;
grant execute on function public.otim_embarques(date, date) to anon, authenticated;

notify pgrst, 'reload schema';

-- teste de tempo (30 dias):
-- explain analyze select * from public.otim_embarques(current_date - 30, current_date);
