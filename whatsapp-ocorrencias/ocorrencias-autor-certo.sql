-- 30/12/2026: o robô não mistura mais carro de uma pessoa com mensagem de outra
-- Caso real (29/12): David 10:34 foto do conector + "adaptador do carro 90 não conecta";
-- Gil 10:35 "carro 39 não registrou passageiro"; David 10:35 "não tem como fechar a viagem".
--  a) a IA pôs carro 39 (da mensagem do Gil) na frase do David -> chamado #403 errado, fechado pela vistoria do 39
--     e aviso de resolvida mandado para o David.
--  b) a foto do David chegou antes do texto "carro 90"; sem número, o sistema completou pela viagem TFleet
--     (carro 55) e juntou no chamado do 55 (#401 -> #395).
-- Correção sem mexer no fluxo n8n: registrar_mensagem vira um invólucro que
--  1) ANTES: se o carro que a IA deu não está escrito na própria mensagem, usa o número que a MESMA pessoa
--     escreveu até 30 min antes/depois; se não há, e o número só aparece em mensagem de OUTRA pessoa,
--     tira o número (fica aguardando o carro) - a não ser que a pessoa já tenha chamado aberto desse carro.
--  2) DEPOIS: mensagem com número escrito puxa para o chamado certo as mensagens da mesma pessoa dos 3 min
--     anteriores que não tinham número próprio e caíram em chamado de outro carro (mesma categoria);
--     o chamado que ficar vazio vira "Juntada".

do $$ begin
  if to_regprocedure('public.registrar_mensagem_base(jsonb)') is null then
    alter function public.registrar_mensagem(jsonb) rename to registrar_mensagem_base;
  end if;
end $$;

create or replace function public.registrar_mensagem(p jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare
  ia      jsonb := coalesce(p->'ia', '{}'::jsonb);
  v_autor text  := coalesce(nullif(p->>'autor_jid',''), p->>'autor_nome');
  v_fone  text  := public.normaliza_fone(p->>'autor_jid');
  v_ts    timestamptz := coalesce((p->>'ts')::timestamptz, now());
  v_ia    text  := public.normaliza_tag(nullif(ia->>'tag',''));
  v_txt   text  := public.numero_carro_texto(p->>'texto', false);
  v_aut   text;
  r       jsonb;
  v_id    bigint;
  v_tag   text;
  v_cat   text;
  m       record;
begin
  if v_txt is not null and not public.frota_conhecida(v_txt) then v_txt := null; end if;

  -- 1) carro da IA que não está na mensagem: confere se é da mesma pessoa
  if v_ia is not null and v_ia is distinct from v_txt and coalesce(ia->>'acao','') in ('nova','atualiza') then
    select public.numero_carro_texto(w.texto, false) into v_aut from whatsapp_msgs w
     where coalesce(nullif(w.autor_jid,''), w.autor_nome) = v_autor and w.msg_id <> p->>'msg_id'
       and w.ts between v_ts - interval '30 minutes' and v_ts + interval '30 minutes'
       and public.numero_carro_texto(w.texto, false) is not null
       and public.frota_conhecida(public.numero_carro_texto(w.texto, false))
     order by abs(extract(epoch from w.ts - v_ts)) limit 1;
    if v_aut is not null and v_aut <> v_ia then
      ia := ia || jsonb_build_object('tag', v_aut);
    elsif v_aut is null
      and not exists (select 1 from ocorrencias o where o.tag = v_ia and o.reporter_phone = v_fone
                       and o.status in ('aberta','em_andamento','aguardando_teste','aguardando_carro'))
      and exists (select 1 from whatsapp_msgs w
                   where coalesce(nullif(w.autor_jid,''), w.autor_nome) <> v_autor and w.grupo_jid = p->>'grupo_jid'
                     and w.ts between v_ts - interval '2 hours' and v_ts
                     and public.numero_carro_texto(w.texto, false) = v_ia) then
      ia := ia || jsonb_build_object('tag', '');
    end if;
    -- a IA apontou um chamado de outro carro: deixa o sistema achar pelo carro certo
    if ia->>'tag' is distinct from v_ia and nullif(ia->>'ocorrencia_id','') is not null
       and (select tag from ocorrencias where id = (ia->>'ocorrencia_id')::bigint) is distinct from public.normaliza_tag(nullif(ia->>'tag','')) then
      ia := ia - 'ocorrencia_id';
    end if;
    ia := ia || jsonb_build_object('tag_ajustada', v_ia);
    p := jsonb_set(p, '{ia}', ia);
  end if;

  r := public.registrar_mensagem_base(p);

  -- 2) número escrito agora corrige as mensagens sem número que a mesma pessoa mandou logo antes
  v_id := nullif(r->>'ocorrencia_id','')::bigint;
  if v_txt is not null and v_id is not null then
    select tag, categoria into v_tag, v_cat from ocorrencias where id = v_id;
    if v_tag = v_txt then
      for m in select w.msg_id, w.ocorrencia_id from whatsapp_msgs w join ocorrencias o on o.id = w.ocorrencia_id
                where coalesce(nullif(w.autor_jid,''), w.autor_nome) = v_autor and w.msg_id <> p->>'msg_id'
                  and w.ts between v_ts - interval '3 minutes' and v_ts
                  and w.ocorrencia_id <> v_id and o.categoria = v_cat and o.tag is distinct from v_tag
                  and coalesce(o.tag_fonte,'') not in ('painel','correcao')
                  and public.numero_carro_texto(w.texto, false) is null
                  and coalesce(w.transcricao,'') !~* '(carro|[oô]nibus|etiqueta|n[uú]mero)\D{0,15}\d{1,3}'
      loop
        update whatsapp_msgs set ocorrencia_id = v_id where msg_id = m.msg_id;
        update ocorrencias set status = 'descartada', resolvido_por = 'sistema', tag_fonte = 'correcao',
               solucao = 'Juntada à ocorrência #' || v_id || ' (a pessoa escreveu o carro ' || v_tag || ' logo depois)'
         where id = m.ocorrencia_id and status not in ('descartada','resolvida')
           and not exists (select 1 from whatsapp_msgs x where x.ocorrencia_id = m.ocorrencia_id);
      end loop;
      -- foto que já tinha sido juntada no chamado do outro carro: corrige o texto da juntada antiga
      update ocorrencias o set tag = v_tag, tag_fonte = 'correcao',
             solucao = 'Juntada à ocorrência #' || v_id || ' (a pessoa escreveu o carro ' || v_tag || ' logo depois)'
       where o.status = 'descartada' and o.resolvido_por = 'sistema' and o.reporter_phone = v_fone
         and o.criado_em between v_ts - interval '3 minutes' and v_ts and o.categoria = v_cat
         and o.tag is distinct from v_tag and coalesce(o.tag_fonte,'') not in ('painel','correcao');
    end if;
  end if;
  return r;
end $$;

revoke all on function public.registrar_mensagem(jsonb) from public, anon, authenticated;
grant execute on function public.registrar_mensagem(jsonb) to service_role;
revoke all on function public.registrar_mensagem_base(jsonb) from public, anon, authenticated;

-- 30/12 noite (já aplicado no Supabase, dentro do registrar_mensagem logo após a checagem de v_txt):
-- foto/vídeo com legenda só do número do carro (ex.: foto do suporte + "86") era IGNORADA pela IA.
-- Agora vira chamado (suporte / carregamento / outro pela descrição da foto), confiança 0.5, ia.regra='foto_so_numero'.
