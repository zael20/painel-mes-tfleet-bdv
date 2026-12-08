-- v19: o site (PostgREST) corta qualquer lista em 1000 linhas. Estas versões devolvem tudo num JSON só.
create or replace function public.rota_pontos_json(dias integer, capacidade integer) returns jsonb
language sql stable set search_path = public as $$ select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) from public.rota_pontos(dias, capacidade) r $$;
create or replace function public.otim_embarques_json(p_de date, p_ate date) returns jsonb
language sql stable set search_path = public as $$ select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) from public.otim_embarques(p_de, p_ate) r $$;
create or replace function public.otim_area_embarques_json(senha text, p_de date, p_ate date, p_lat1 double precision, p_lon1 double precision,
  p_lat2 double precision, p_lon2 double precision, p_sentido text default null, p_linhas text[] default null) returns jsonb
language sql stable set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) from public.otim_area_embarques(senha, p_de, p_ate, p_lat1, p_lon1, p_lat2, p_lon2, p_sentido, p_linhas) r $$;
grant execute on function public.rota_pontos_json(integer, integer) to anon, authenticated;
grant execute on function public.otim_embarques_json(date, date) to anon, authenticated;
grant execute on function public.otim_area_embarques_json(text, date, date, double precision, double precision, double precision, double precision, text, text[]) to anon, authenticated;
notify pgrst, 'reload schema';
