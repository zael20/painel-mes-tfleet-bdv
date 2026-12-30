-- 30/12/2026: "treinar" o robô para entender FOTO sem explicação (motorista manda só a foto, ou foto + número)
-- 1) tabela ia_guia_fotos: o que procurar na foto -> categoria/problema. Exemplos tirados de fotos reais do grupo.
--    O Mizael (ou o CHECK BDV no futuro) pode acrescentar linhas no Table Editor; a IA recebe a lista a cada mensagem.
-- 2) contexto_ia devolve 'guia_fotos' (o fluxo n8n passa para o Gemini; precisa do fluxo novo importado).
-- 3) rede de segurança no banco (já vale SEM mexer no n8n): foto/vídeo que a IA ignorou, mas cuja descrição bate
--    com um sinal do guia, vira chamado (com o carro da legenda ou o que a mesma pessoa escreveu; senão aguardando carro).

create table if not exists public.ia_guia_fotos (
  id serial primary key,
  ordem int not null default 100,
  sinal text not null,              -- o que aparece na foto (para a IA ler)
  regex text not null,              -- palavras da descrição da IA que indicam esse caso (rede de segurança)
  categoria text not null,
  problema text not null,           -- frase padrão do chamado
  urgencia text not null default 'media',
  exemplo_msg_id text,              -- foto real de referência (whatsapp_msgs.msg_id)
  ativo boolean not null default true
);
alter table public.ia_guia_fotos enable row level security;
revoke all on public.ia_guia_fotos from anon, authenticated;

insert into public.ia_guia_fotos (ordem, sinal, regex, categoria, problema, urgencia, exemplo_msg_id)
select * from (values
 (10, 'Suporte azul do celular VAZIO (sem o celular), circulado/destacado, ou com o adesivo QR TFleet à mostra', '(suporte[^.]{0,60}(vazi|sem (o )?celular)|circulad|destacad)', 'suporte', 'Suporte do celular vazio/sem o celular: conferir suporte e celular', 'alta', 'AC9109DD08278B45AF22063F8740F7EE'),
 (20, 'Suporte azul quebrado, rachado, solto ou amarrado/improvisado com liga, fita ou arame', '(suporte[^.]{0,40}(quebrad|rachad|trincad|solt|improvis|liga|fita|amarrad))', 'suporte', 'Suporte do celular quebrado/solto', 'media', 'AC56322AE1E4316B7CC5421B7E7EA00E'),
 (30, 'Tela do celular trincada ou quebrada (rachaduras, vidro estilhaçado)', '(tela[^.]{0,30}(trincad|quebrad|rachad)|rachadura)', 'celular_defeito', 'Tela do celular trincada/quebrada', 'baixa', 'AC3E33AB2D02F2827B41AC6D41A3DAB0'),
 (40, 'Bateria inchada: celular ou capa estufada, tampa levantada, carcaça deformada', '(incha|estufad|deformad)', 'celular_defeito', 'Celular com bateria inchada (risco)', 'alta', 'AC0706E9C4CD1B254160099843B5B86F'),
 (50, 'Conector USB-C quebrado/preso dentro da entrada do celular, ou entrada de carga danificada', '(conector[^.]{0,40}(quebrad|danificad|pres)|entrada[^.]{0,30}(danificad|quebrad))', 'carregamento', 'Conector/entrada de carga do celular danificado', 'alta', 'AC837C81F15D45328EFD1ED6F5B557AA'),
 (60, 'Ponta do cabo de carregador quebrada, desencapada, dobrada ou com fios aparecendo', '(cabo[^.]{0,40}(quebrad|danificad|desencapad|desgast|rompid))', 'carregamento', 'Cabo de carregamento danificado', 'alta', 'ACD05F4314AA4FD7EDE4724F72E96FA2'),
 (70, 'Leitor RFID (caixinha "Passe seu crachá aqui") caído, solto, pendurado, fora do lugar ou desligado', '(leitor[^.]{0,40}(ca[ií]d|solt|pendurad|fora|desligad|quebrad))', 'contagem_passageiros', 'Leitor de passageiros (RFID) caído/solto', 'alta', 'AC078867E755D0DECD31485101A047F0'),
 (80, 'Tela do app BDV Viagem com viagem aberta e "Qtd. Passageiros: -" ou 0', '(qtd\.? passageiros[^.]{0,20}(-|0|tra[cç]o|h[ií]fen)|passageiros[^.]{0,20}(travad|sem registro))', 'contagem_passageiros', 'Viagem aberta sem registrar passageiros', 'alta', 'ACE7240CA6F50F6F02AF57937BC201F1'),
 (90, 'Celular com bateria muito baixa (1% a 10%) ou sem o cabo ligado', '(bateria (em )?([1-9]|10) ?(%|por ?cento))', 'carregamento', 'Celular descarregando (bateria muito baixa)', 'alta', 'AC12A604CC734456F1DD81037A180BF7'),
 (100,'Botão lateral do celular quebrado ou com papel/palito encaixado', '(bot[aã]o[^.]{0,30}(quebrad|papel|palito))', 'celular_defeito', 'Botão do celular quebrado', 'media', 'AC9F258A12FB3966159D756B547F3DC3'),
 (110,'Tela de atualização do sistema (One UI / atualizando) ou celular travado em tela que não é o BDV', '(one ui|atualiza[cç][aã]o do sistema|nenhum app liberado)', 'abrir_viagem', 'Celular travado em outra tela (atualização/Monitor), não abre o BDV', 'alta', 'AC4A0ED61C91A3E750C4FFAF3B755F0F')
) v(ordem, sinal, regex, categoria, problema, urgencia, exemplo_msg_id)
where not exists (select 1 from public.ia_guia_fotos);

-- 2) contexto para a IA ganha o guia
CREATE OR REPLACE FUNCTION public.contexto_ia(p_grupo text, p_msg_id text DEFAULT NULL::text)
 RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'duplicada', exists (select 1 from whatsapp_msgs where msg_id = p_msg_id),
    'mensagens', coalesce((select jsonb_agg(m order by m.ts) from (
        select ts, autor_nome, tipo, left(coalesce(nullif(texto,''), transcricao, ''), 300) as texto, ocorrencia_id
        from whatsapp_msgs where grupo_jid = p_grupo and ts > now() - interval '2 hours' and msg_id not like '%#%'
        order by ts desc limit 12) m), '[]'::jsonb),
    'abertas', coalesce((select jsonb_agg(o order by o.ultima_msg_em desc) from (
        select id, tag, categoria, problema, relatado_por, status, ultima_msg_em
        from ocorrencias where status in ('aberta','em_andamento','aguardando_carro','aguardando_teste')
        order by ultima_msg_em desc nulls last limit 60) o), '[]'::jsonb),
    'frota', to_jsonb(public.frota_lista()),
    'guia_fotos', coalesce((select jsonb_agg(jsonb_build_object('sinal', sinal, 'categoria', categoria,
                                   'problema', problema, 'urgencia', urgencia) order by ordem)
                            from ia_guia_fotos where ativo), '[]'::jsonb));
$function$;

-- 3) rede de segurança: aplicada dentro do registrar_mensagem (ver bloco 'guia_fotos' abaixo, feito por replace)
do $do$
declare d text := pg_get_functiondef('public.registrar_mensagem(jsonb)'::regprocedure);
  anchor text := 'if v_txt is not null and not public.frota_conhecida(v_txt) then v_txt := null; end if;';
  add text := $add$
  -- guia_fotos (30/12): foto/video que a IA ignorou mas a descricao mostra um defeito conhecido -> abre chamado
  if coalesce(ia->>'acao','ignorar') = 'ignorar' and coalesce(p->>'tipo','') in ('imagem','video') then
    declare g record;
    begin
      select x.categoria, x.problema, x.urgencia into g from ia_guia_fotos x
       where x.ativo and coalesce(p->>'transcricao','') ~* x.regex order by x.ordem limit 1;
      if found then
        ia := ia || jsonb_build_object('acao','nova', 'categoria', g.categoria, 'problema', g.problema,
              'urgencia', g.urgencia, 'confianca', 0.6, 'regra', 'guia_fotos',
              'tag', coalesce(public.numero_carro_texto(p->>'texto', false), nullif(ia->>'tag',''), ''));
        p := jsonb_set(p, '{ia}', ia);
        v_ia := public.normaliza_tag(nullif(ia->>'tag',''));
      end if;
    end;
  end if;$add$;
begin
  if position('guia_fotos' in d) > 0 then return; end if;
  if position(anchor in d) = 0 then raise exception 'anchor nao achado'; end if;
  execute replace(d, anchor, anchor || add);
end $do$;
