-- Histórico consultável do Monitor (Bluetooth, roteador/dados, quiosque, comandos) com motorista da viagem
-- security invoker: respeita o RLS (events e viagens já são leitura do painel)
create or replace function public.monitor_historico(p_de date, p_ate date)
returns table(ts timestamptz, carro text, device_id text, categoria text, tipo text, descricao text,
              motorista text, linha text, em_viagem boolean, roteador_mb numeric, celular_mb numeric)
language sql stable security invoker set search_path = public as $$
  with ev as (
    select e.ts, coalesce(nullif(e.device_name,''), s.device_name, e.device_id) carro, e.device_id, e.type, e.message, e.detail
    from events e left join v_last_sample s on s.device_id = e.device_id
    where e.ts >= (p_de::timestamp at time zone 'America/Belem')
      and e.ts <  ((p_ate + 1)::timestamp at time zone 'America/Belem')
      and e.type in ('bt_pareado','bt_despareado','bt_pareados_lista','musica_tocando','bluetooth_desligado','bluetooth_ligado',
                     'hotspot_ligado','hotspot_desligado','hotspot_clientes','resumo_dados','dados_moveis_ligado','wifi_ligado',
                     'modo_aviao_ligado','modo_aviao_desligado','quiosque_pausado','quiosque_senha_errada','quiosque_tentativa',
                     'quiosque_admin_app','quiosque_desligado','comando_remoto','volume_corrigido')
      and (e.type <> 'resumo_dados' or coalesce((e.detail->>'roteador_mb')::numeric,0) > 0 or coalesce((e.detail->>'celular_mb')::numeric,0) >= 200)
  )
  select ev.ts, ev.carro, ev.device_id,
    case when ev.type like 'bt_%' or ev.type like 'bluetooth_%' or ev.type='musica_tocando' then 'Bluetooth / som'
         when ev.type like 'hotspot_%' or ev.type in ('resumo_dados','dados_moveis_ligado','wifi_ligado','modo_aviao_ligado','modo_aviao_desligado') then 'Roteador / dados'
         when ev.type like 'quiosque_%' then 'Quiosque'
         when ev.type = 'comando_remoto' then 'Comando do painel'
         else 'Outros' end,
    ev.type, ev.message,
    coalesce(v.motorista, '(fora de viagem' || coalesce('; último: ' || u.motorista, '') || ')'),
    coalesce(v.linha, u.linha), v.motorista is not null,
    (ev.detail->>'roteador_mb')::numeric, (ev.detail->>'celular_mb')::numeric
  from ev
  left join lateral (select x.motorista, x.linha from viagens x
     where x.frota = ev.carro and x.saida_ts <= ev.ts and coalesce(x.chegada_ts, x.saida_ts + interval '5 hours') >= ev.ts
     order by x.saida_ts desc limit 1) v on true
  left join lateral (select x.motorista, x.linha from viagens x
     where v.motorista is null and x.frota = ev.carro and x.saida_ts <= ev.ts and x.saida_ts >= ev.ts - interval '14 hours'
     order by x.saida_ts desc limit 1) u on true
  order by ev.ts desc
$$;
create index if not exists viagens_frota_saida on public.viagens (frota, saida_ts desc);
