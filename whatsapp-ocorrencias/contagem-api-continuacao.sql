-- 30/12/2026: fecha pela API também o chamado de CONTINUAÇÃO ("fiz o procedimento e não deu")
-- Caso real: carro 81, chamado #221 (não registra passageiro) fechou pela API em 13/11,
-- mas a resposta "não deu certo, fiz o procedimento" virou chamado novo #230 categoria 'outro'
-- e o texto não falava em passageiro -> a regra não pegava e ficou aberto 47 dias.
-- Regra nova: chamado outro/celular_defeito/abrir_viagem com texto de "procedimento não deu /
-- não funcionou / continua" no MESMO carro até 24h depois de um chamado de contagem de passageiros
-- é tratado como contagem. Continua valendo: viagem depois do relato com 3+ passageiros.

create or replace function public.contagem_continuacao(p_id bigint)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select exists (
    select 1 from ocorrencias o join ocorrencias p
      on p.tag = o.tag and p.id <> o.id
     and (p.categoria = 'contagem_passageiros' or public.procedimento_aplica(p.categoria, p.problema))
     and coalesce(p.primeira_msg_em, p.criado_em) <= coalesce(o.primeira_msg_em, o.criado_em)
     and coalesce(p.primeira_msg_em, p.criado_em) >= coalesce(o.primeira_msg_em, o.criado_em) - interval '24 hours'
    where o.id = p_id
      and o.categoria in ('outro','celular_defeito','abrir_viagem')
      and coalesce(o.problema,'') !~* '(bateria inchad|inchad|tela trincad|tela quebrad|trincad|carca[cç]a|carreg|lent|devagar|demor)'
      and coalesce(o.problema,'') ~* '(procediment|n[aã]o deu|n[aã]o funcion|n[aã]o prest|continua|mesmo problema|ainda n[aã]o)')
$$;

CREATE OR REPLACE FUNCTION public.resolver_contagem_pela_api(p_tag text DEFAULT NULL::text, p_id bigint DEFAULT NULL::bigint)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare n integer;
begin
  if to_regclass('public.viagens') is null then return 0; end if;
  with alvo as (
    select o.id, v.saida_ts, v.ocupacao, v.linha,
           (not public.api_fecha_categoria(o.categoria, o.problema)) as continuacao
    from ocorrencias o
    cross join lateral (
      select x.* from viagens x
      where public.normaliza_tag(x.frota) = o.tag and x.saida_ts > coalesce(o.primeira_msg_em, o.criado_em)
        and coalesce(x.ocupacao, 0) >= 3
        -- reaberta no painel: so vale viagem depois da reabertura
        and x.saida_ts > coalesce((select max(l.em) from ocorrencia_status_log l where l.ocorrencia_id = o.id
                                    and l.de = 'resolvida' and l.para in ('aberta','em_andamento')), '-infinity')
      order by x.saida_ts limit 1) v
    where o.status in ('aberta','em_andamento','aguardando_teste','historico') and o.tag is not null
      and (public.api_fecha_categoria(o.categoria, o.problema) or public.contagem_continuacao(o.id))
      and (p_tag is null or o.tag = public.normaliza_tag(p_tag)) and (p_id is null or o.id = p_id))
  update ocorrencias o set status = 'resolvida', resolvido_por = 'api', resolvido_em = a.saida_ts,
         procedimento_status = case when o.procedimento_status in ('pendente','enviado') then 'sem_resposta' else o.procedimento_status end,
         solucao = coalesce(nullif(o.solucao,''), left('Fechada automaticamente: o relato era que ' ||
                   case when a.continuacao then 'o procedimento do leitor de passageiros não tinha resolvido (continuação de um chamado de contagem do mesmo carro)'
                        when o.categoria = 'abrir_viagem' and o.problema !~* '(registr|passageir|crach|leitor|cart[aã]o)'
                        then 'o app não abria ou não registrava a viagem' else 'o carro não registrava passageiros' end ||
                   ', e a API TFleet mostra que ele voltou a registrar em ' ||
                   to_char(a.saida_ts at time zone 'America/Belem', 'DD/MM "às" HH24:MI') ||
                   ' (' || a.ocupacao || ' passageiros' || coalesce(', ' || a.linha, '') || ').', 1000))
    from alvo a where o.id = a.id;
  get diagnostics n = row_count;
  return n;
end $function$;

-- passa a régua nos que já estão abertos
select public.resolver_contagem_pela_api(null, null);
