-- v18: Otimização > área no mapa: cada embarque dentro de um retângulo (o painel corta pelo polígono)
-- com nome, empresa, data e hora. Só com a senha de gestores (tem nome).
create or replace function public.otim_area_embarques(senha text, p_de date, p_ate date, p_lat1 double precision, p_lon1 double precision,
  p_lat2 double precision, p_lon2 double precision, p_sentido text default null, p_linhas text[] default null)
returns table (data date, hora text, nome text, matricula text, tipopassageiro text, empresa text, linha text, sentido text,
               linha_cadastro text, situacao text, lat double precision, lon double precision)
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
         e.linhapassageiro, public.situacao_embarque(e.linha, e.linhapassageiro, e.tipopassageiro), e.la, e.lo
  from e
  where e.la between least(p_lat1, p_lat2) and greatest(p_lat1, p_lat2)
    and e.lo between least(p_lon1, p_lon2) and greatest(p_lon1, p_lon2)
  order by e.data_local, e.hora
  limit 5000;
end $$;
grant execute on function public.otim_area_embarques(text, date, date, double precision, double precision, double precision, double precision, text, text[]) to anon, authenticated;
notify pgrst, 'reload schema';
