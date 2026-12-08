-- v20: RFID (cartão, campo codigoid da TFleet) nas listas de nomes da Otimização.
-- Nomes novos (otim_area_rfid, otim_area_rfid_json, otim_pessoas_rfid) para não precisar apagar as funções antigas.
create or replace function public.otim_area_rfid(senha text, p_de date, p_ate date, p_lat1 double precision, p_lon1 double precision,
  p_lat2 double precision, p_lon2 double precision, p_sentido text default null, p_linhas text[] default null)
returns table (data date, hora text, nome text, matricula text, tipopassageiro text, empresa text, linha text, sentido text,
               linha_cadastro text, situacao text, lat double precision, lon double precision, rfid text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not gestores_senha_ok(senha) then raise exception 'senha incorreta' using errcode = '28000'; end if;
  return query
  with e as (
    select e.*, case when upper(e.sentido) = 'VOLTA' then e.lat_desembarque else e.lat end as la,
                case when upper(e.sentido) = 'VOLTA' then e.lon_desembarque else e.lon end as lo
    from public.embarques e
    where e.data_local between p_de and least(p_ate, p_de + 92)
      and (p_sentido is null or upper(e.sentido) = upper(p_sentido))
      and (p_linhas is null or e.linha = any(p_linhas))
  )
  select e.data_local, to_char(e.hora, 'HH24:MI'), e.nome, e.matricula, e.tipopassageiro, e.bruto->>'empresa', e.linha, upper(e.sentido),
         e.linhapassageiro, public.situacao_embarque(e.linha, e.linhapassageiro, e.tipopassageiro), e.la, e.lo, e.bruto->>'codigoid'
  from e
  where e.la between least(p_lat1, p_lat2) and greatest(p_lat1, p_lat2)
    and e.lo between least(p_lon1, p_lon2) and greatest(p_lon1, p_lon2)
  order by e.data_local, e.hora
  limit 5000;
end $$;
create or replace function public.otim_area_rfid_json(senha text, p_de date, p_ate date, p_lat1 double precision, p_lon1 double precision,
  p_lat2 double precision, p_lon2 double precision, p_sentido text default null, p_linhas text[] default null) returns jsonb
language sql stable set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) from public.otim_area_rfid(senha, p_de, p_ate, p_lat1, p_lon1, p_lat2, p_lon2, p_sentido, p_linhas) r $$;
create or replace function public.otim_pessoas_rfid(senha text, p_de date, p_ate date, p_linha text, p_sentido text default null)
returns table (nome text, matricula text, tipopassageiro text, empresa text, linha_cadastro text, situacao text,
               lat double precision, lon double precision, vezes integer, dias integer,
               hora text, hora_min text, hora_max text, ultimo date, rfid text)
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
         to_char(min(e.hora), 'HH24:MI'), to_char(max(e.hora), 'HH24:MI'), max(e.data_local), max(e.bruto->>'codigoid')
  from e
  where e.la is not null and e.lo is not null
  group by e.pessoa, round(e.la::numeric, 3), round(e.lo::numeric, 3)
  order by 9 desc, 1;
end $$;
grant execute on function public.otim_pessoas_rfid(text, date, date, text, text) to anon, authenticated;
grant execute on function public.otim_area_rfid(text, date, date, double precision, double precision, double precision, double precision, text, text[]) to anon, authenticated;
grant execute on function public.otim_area_rfid_json(text, date, date, double precision, double precision, double precision, double precision, text, text[]) to anon, authenticated;
notify pgrst, 'reload schema';
