-- v16 (07/12/2026): Otimização > modo edição: rota REALIZADA (GPS do celular do Monitor) de cada viagem da linha no período.
-- Viagem = tabela viagens (BDV/TFleet: frota, saída, chegada). GPS = samples (denso, ~20 s) ou samples_gps (enxuto, 5 min).
-- Sem nomes de pessoas: pode ser anon. Pode rodar mais de uma vez.

create or replace function public.otim_trilha(p_linha text, p_sentido text, p_de date, p_ate date, p_max int default 8)
returns table (data_local date, frota text, saida timestamptz, chegada timestamptz, minutos int, km_bdv numeric, n int, pontos jsonb)
language plpgsql stable security definer set search_path = public as $$
declare v record; pts jsonb; nn int;
begin
  for v in
    select x.data_local, x.frota, x.saida_ts, x.chegada_ts, x.km
    from public.viagens x
    where x.data_local between p_de and least(p_ate, p_de + 62)
      and public.norm_linha(x.linha) = public.norm_linha(p_linha)
      and upper(x.tipo) = upper(p_sentido)
      and x.saida_ts is not null and x.chegada_ts is not null and x.frota is not null
      and x.chegada_ts > x.saida_ts and x.chegada_ts - x.saida_ts < interval '6 hours'
    order by x.saida_ts desc
    limit greatest(1, least(p_max, 20))
  loop
    -- GPS do carro: celular do Monitor cujo nome tem o nº da frota (samples, ~20 s); sem isso, GPS enxuto (5 min)
    with s0 as (
      select s.ts, s.lat, s.lon from public.samples s
       where s.ts between v.saida_ts and v.chegada_ts and public.normaliza_tag(s.device_name) = public.normaliza_tag(v.frota)
         and s.lat is not null and s.lon is not null and not (s.lat = 0 and s.lon = 0)
    ),
    s as (
      select * from s0
      union all
      select g.ts, g.lat, g.lon from public.samples_gps g
       where g.frota = public.normaliza_tag(v.frota) and g.ts between v.saida_ts and v.chegada_ts
         and not exists (select 1 from s0)
    ),
    f as (   -- 1 ponto a cada 20 s
      select distinct on (floor(extract(epoch from s.ts) / 20)) s.ts, s.lat, s.lon from s
      order by floor(extract(epoch from s.ts) / 20), s.ts
    )
    select coalesce(jsonb_agg(jsonb_build_array(round(f.lat::numeric, 5), round(f.lon::numeric, 5), extract(epoch from f.ts)::bigint) order by f.ts), '[]'::jsonb), count(*)
      into pts, nn from f;
    data_local := v.data_local; frota := v.frota; saida := v.saida_ts; chegada := v.chegada_ts;
    minutos := round(extract(epoch from v.chegada_ts - v.saida_ts) / 60); km_bdv := v.km; n := nn; pontos := pts;
    return next;
  end loop;
end $$;
grant execute on function public.otim_trilha(text, text, date, date, int) to anon, authenticated;

notify pgrst, 'reload schema';

-- teste: select data_local, frota, minutos, n from public.otim_trilha('FLAMBOYANT B - ADM', 'IDA', current_date - 7, current_date);
