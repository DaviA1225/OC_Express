-- 0081 — Equipe interna duplica solicitação de parceiro (cópia fora do portal)
--
-- Sintoma (Davi, 2026-12-02): o parceiro Joacir PJ deixou de usar o portal, mas
-- vários veículos dele continuam rodando com a gente. A equipe interna passou a
-- duplicar as solicitações dele, e a cópia saía sem motorista, veículo, placas
-- e composição.
--
-- Causa (app): o "Duplicar" do app interno copiava só os campos internos
-- (motorista_id, veiculo_id, carreta_id, ...). Em solicitação de parceiro eles
-- são NULL por construção — o CHECK solicitacoes_origem_integridade manda os
-- dados para parceiro_* — então a cópia nascia origem='interno' e vazia. O app
-- passa a copiar a linha do parceiro como ela é: origem, parceiro_id, as
-- referências parceiro_* e o autor (parceiro_usuario_id) da original.
--
-- Decisão do Davi: a cópia feita pela equipe NÃO aparece no portal do
-- parceiro. Continua sendo do parceiro em todo o resto (CHECK de origem,
-- relatórios, Pamcard), só fica invisível para ele. Para isso:
--
--   A. Coluna `solicitacoes.oculta_no_portal` (default false — nada do que já
--      existe muda). O app interno marca true na cópia; quem não é interno
--      não muda a coluna nem no INSERT (item 1) nem no UPDATE (item 8).
--   B. Tudo por onde o parceiro enxerga uma solicitação passa a ignorar as
--      ocultas: a view `portal_solicitacoes` (lista, detalhe e o Duplicar do
--      portal), os helpers dos anexos (tabela + storage), e o parceiro_id
--      denormalizado em pendências e agendamentos — numa cópia oculta eles
--      nascem com parceiro_id NULL, ou seja, viram pendência/agendamento
--      interno, que o RLS do parceiro já não casa (0046).
--      Sobram as RPCs do portal que recebem o id (editar, cancelar, pedir
--      agendamento) e a function baixar-oc: elas validam a posse por
--      parceiro_id, mas o parceiro só chegaria nelas sabendo o UUID da cópia,
--      e nenhum caminho acima o entrega mais. Risco residual aceito.
--
-- Três travas BEFORE INSERT em `solicitacoes` foram escritas pensando no
-- PORTAL e valiam também para a equipe interna. Todas deixam o interno passar:
--
--   1. solicitacao_sanitizar_insert_externo (0047/0054) exigia autor em todo
--      INSERT de origem='parceiro', inclusive do interno. Duplicar uma
--      solicitação cujo autor já foi excluído (ON DELETE SET NULL, 0031) — o
--      que acontece quando o parceiro sai e os usuários dele são apagados —
--      abortava. Para o interno a exigência cai. O NULL continua com o
--      significado da 0054 (AUTOR APAGADO): a cópia herda o autor da original,
--      então só nasce sem autor quando a original já estava sem.
--   2. check_parceiro_solicitacoes_bloqueadas (0033): o bloqueio é a pausa do
--      PORTAL. Com ele ligado — natural para parceiro que saiu — a equipe
--      interna também não conseguia criar em nome do parceiro.
--   3. check_portal_rate_limit_diario (0022/0079): o limite de 50/dia por
--      usuário é anti-abuso do portal. A cópia interna herda o autor e
--      esbarraria no limite dele como se ele mesmo a tivesse criado.
--
-- Para o parceiro nada muda: as três continuam valendo integralmente para quem
-- não é is_interno(). A FORMA da linha (só parceiro_*, nenhum id interno)
-- continua garantida pelo CHECK de origem, para todo mundo.
--
-- Corpos copiados das versões vigentes (0020, 0033, 0035, 0054, 0061, 0075 e
-- 0079); a única mudança em cada um é a indicada no comentário do bloco.
-- CREATE OR REPLACE mantém GRANTs e os triggers apontando para as funções; o
-- único trigger novo é o do item 8. Nenhuma policy é criada ou trocada.
-- Idempotente.
--
-- Depois do push: o PL/pgSQL guarda o corpo por conexão do pool, então por
-- alguns minutos uma conexão antiga ainda pode recusar a cópia.

-- ============================================================
-- A. Coluna que tira a solicitação do portal
-- ============================================================
-- Constante como default: no Postgres 11+ o ADD COLUMN não reescreve a tabela.

ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS oculta_no_portal boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN solicitacoes.oculta_no_portal IS
  'true = solicitacao de parceiro criada pela equipe interna (Duplicar) que NAO '
  'aparece no portal: a view portal_solicitacoes, os helpers de anexos e o '
  'parceiro_id de pendencias/agendamentos ignoram a linha (0081). So o interno '
  'muda a coluna: a sanitizacao do INSERT externo zera e o trigger '
  'trg_solicitacoes_preservar_oculta desfaz UPDATE de quem nao e interno.';

-- ============================================================
-- 1. Sanitização do INSERT externo: interno sai antes da exigência de autor
-- ============================================================
-- Mesmo corpo da 0054, com duas mudanças: o bloco de presença do autor vem
-- DEPOIS do early return de is_interno() (a 0054 o pôs antes porque "o app
-- interno nunca cria origem='parceiro'" — deixou de ser verdade com o
-- Duplicar), e `oculta_no_portal` entra na lista de colunas zeradas.
--
-- ATENCAO (nota preservada da 0047): um `NEW.<coluna>` inexistente NAO falha ao
-- criar a funcao — so estoura em tempo de execucao, com 42703, em TODO insert de
-- parceiro. A unica coluna nova referenciada e `oculta_no_portal`, criada no
-- bloco A logo acima.

CREATE OR REPLACE FUNCTION solicitacao_sanitizar_insert_externo()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  -- Interno cria pelo app interno com atendente_id, status etc. legitimos —
  -- inclusive a copia de solicitacao de parceiro (0081), que herda o autor da
  -- original e herda NULL quando ele ja foi apagado (0054).
  IF is_interno() THEN
    RETURN NEW;
  END IF;

  -- Presenca do autor: era garantida pelo CHECK de origem ate a 0054, que
  -- afrouxou a coluna para permitir o SET NULL da 0031 (autor apagado). No
  -- INSERT do portal a exigencia continua de pe.
  IF NEW.origem = 'parceiro' AND NEW.parceiro_usuario_id IS NULL THEN
    RAISE EXCEPTION 'Solicitacao de parceiro exige parceiro_usuario_id.'
      USING ERRCODE = '23514';
  END IF;

  -- Estado e trilha operacional pertencem a equipe interna.
  NEW.status                    := 'recebida';
  NEW.atendente_id              := NULL;
  NEW.documentado_por           := NULL;
  NEW.documentado_em            := NULL;
  NEW.pdf_url                   := NULL;
  NEW.enviada_em                := NULL;
  NEW.finalizada_em             := NULL;
  NEW.numero_instrucao          := NULL;
  NEW.cte_emitido               := false;
  NEW.mdfe_emitido              := false;
  NEW.vale_pedagio              := false;
  NEW.created_by                := auth.uid();
  -- `pamcard_status`/`pamcard_numero` sao do parceiro (ele declara se tem cartao).
  -- Ja "providenciar" e a acao rastreada da equipe interna: nao vem do cliente.
  NEW.pamcard_providenciado_em  := NULL;
  NEW.pamcard_providenciado_por := NULL;
  -- Notas internas e o id de mensagem do WhatsApp sao de uso exclusivo da operacao.
  NEW.observacoes_internas      := NULL;
  NEW.external_msg_id           := NULL;
  -- 0081: esconder do portal e decisao da equipe (copia feita no interno).
  NEW.oculta_no_portal          := false;

  -- Posse do autor: o id informado precisa ser do parceiro da sessao. Roda como
  -- o usuario que insere (nao e SECURITY DEFINER), entao a RLS do parceiro so
  -- enxerga os usuarios da propria empresa.
  -- O IS NOT NULL continua aqui de proposito: o bloco de presenca la em cima so
  -- cobre `origem='parceiro'`, e nao ha por que transformar coluna nula em erro
  -- de posse em qualquer outro caminho.
  IF NEW.parceiro_usuario_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM parceiro_usuarios
      WHERE id = NEW.parceiro_usuario_id
        AND parceiro_id = NEW.parceiro_id
    ) THEN
      RAISE EXCEPTION 'Usuario informado nao pertence a este parceiro.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION solicitacao_sanitizar_insert_externo() IS
  'Zera as colunas de dominio interno (status, atendente, pdf, flags, datas, '
  'oculta_no_portal) em INSERTs feitos por quem nao e interno, e valida presenca '
  'e posse de parceiro_usuario_id (migrations 0047 e 0054). O interno passa '
  'direto, inclusive na copia de solicitacao de parceiro sem autor (0081).';

-- ============================================================
-- 2. Bloqueio de novas solicitacoes do parceiro: so vale para o portal
-- ============================================================
-- Mesmo corpo da 0033, com o desvio do interno depois do filtro de origem (o
-- caso comum — solicitacao interna — continua saindo sem chamar is_interno()).

CREATE OR REPLACE FUNCTION check_parceiro_solicitacoes_bloqueadas()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_bloqueado boolean;
BEGIN
  IF NEW.origem <> 'parceiro' OR NEW.parceiro_id IS NULL THEN
    RETURN NEW;
  END IF;

  -- 0081: o bloqueio pausa o PORTAL. A equipe interna continua podendo criar
  -- em nome do parceiro (Duplicar de solicitacao de parceiro).
  IF is_interno() THEN
    RETURN NEW;
  END IF;

  SELECT solicitacoes_bloqueadas INTO v_bloqueado
  FROM parceiros
  WHERE id = NEW.parceiro_id;

  IF v_bloqueado IS TRUE THEN
    RAISE EXCEPTION
      'Novas solicitacoes estao temporariamente indisponiveis para este parceiro.'
      USING ERRCODE = 'PT423';
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION check_parceiro_solicitacoes_bloqueadas() IS
  'Bloqueia INSERT do portal em solicitacoes quando '
  'parceiros.solicitacoes_bloqueadas=true. SQLSTATE PT423. O interno passa (0081).';

-- ============================================================
-- 3. Limite diario do portal: so vale para o portal
-- ============================================================
-- Mesmo corpo da 0079 (fuso America/Campo_Grande), com o desvio do interno.

CREATE OR REPLACE FUNCTION public.check_portal_rate_limit_diario()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_count integer;
  v_limite constant integer := 50;
BEGIN
  IF NEW.origem <> 'parceiro' OR NEW.parceiro_usuario_id IS NULL THEN
    RETURN NEW;
  END IF;

  -- 0081: a copia feita pela equipe interna herda o autor da original, mas nao
  -- foi ele quem criou — o limite do portal nao barra a equipe. (Ela ainda
  -- entra na contagem do dia desse autor; irrelevante perto de 50/dia.)
  IF is_interno() THEN
    RETURN NEW;
  END IF;

  SELECT count(*)::int INTO v_count
  FROM solicitacoes
  WHERE parceiro_usuario_id = NEW.parceiro_usuario_id
    AND (created_at AT TIME ZONE 'America/Campo_Grande')::date
        = (now()        AT TIME ZONE 'America/Campo_Grande')::date;

  IF v_count >= v_limite THEN
    RAISE EXCEPTION
      'Limite diario de % solicitacoes por usuario atingido. Tente novamente amanha.',
      v_limite
      USING ERRCODE = 'PT429';
  END IF;

  RETURN NEW;
END;
$function$;

COMMENT ON FUNCTION public.check_portal_rate_limit_diario() IS
  'Bloco 6.4: bloqueia INSERT do portal em solicitacoes quando o '
  'parceiro_usuario_id ja criou 50 solicitacoes no dia (America/Campo_Grande). '
  'SQLSTATE PT429. O interno passa (0081).';

-- ============================================================
-- 4. portal_solicitacoes — sem as copias ocultas
-- ============================================================
-- Mesma view da 0075 (mesmas colunas, mesma ordem), com `NOT oculta_no_portal`
-- no WHERE. CREATE OR REPLACE mantem os GRANTs; o GRANT abaixo e o mesmo da
-- 0075, repetido para o caso de a view nao existir no destino.

CREATE OR REPLACE VIEW portal_solicitacoes
WITH (security_invoker = false) AS
SELECT id, numero_interno, tipo, status, origem,
       parceiro_id, parceiro_usuario_id, parceiro_motorista_id,
       parceiro_veiculo_id, parceiro_carreta_id,
       parceiro_primeira_carreta_id, parceiro_dolly_id,
       parceiro_subcontratada_id,
       cliente_id, pamcard_status, pamcard_numero,
       observacoes, created_at, enviada_em, finalizada_em,
       local_carregamento
FROM solicitacoes
WHERE origem = 'parceiro' AND parceiro_id = get_current_parceiro_id()
  AND NOT oculta_no_portal;

GRANT SELECT ON portal_solicitacoes TO authenticated;

COMMENT ON VIEW portal_solicitacoes IS
  'Solicitações do parceiro logado, apenas com colunas seguras. O portal lê '
  'por aqui; o parceiro não tem policy de SELECT na tabela solicitacoes. '
  '`local_carregamento` desde a 0075 (carga de retorno escolhida). Sem as '
  'cópias feitas pela equipe interna (oculta_no_portal, 0081).';

-- ============================================================
-- 5. Anexos (tabela + storage) — sem as copias ocultas
-- ============================================================
-- Mesmos corpos da 0020, com `AND NOT oculta_no_portal`. As policies de
-- solicitacao_anexos e do bucket chamam estes helpers, entao nao mudam.

CREATE OR REPLACE FUNCTION solicitacao_pertence_ao_parceiro_logado(p_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM solicitacoes
     WHERE id = p_id
       AND origem = 'parceiro'
       AND parceiro_id = get_current_parceiro_id()
       AND NOT oculta_no_portal
  );
$$;

CREATE OR REPLACE FUNCTION storage_anexo_pertence_ao_parceiro_logado(p_name text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM solicitacoes
     WHERE id::text = split_part(p_name, '/', 1)
       AND origem = 'parceiro'
       AND parceiro_id = get_current_parceiro_id()
       AND NOT oculta_no_portal
  );
$$;

-- ============================================================
-- 6. Pendencia em copia oculta nasce interna
-- ============================================================
-- Mesmo corpo da 0035; o parceiro_id denormalizado vira NULL quando a
-- solicitacao esta oculta. NULL = pendencia interna (0046): o RLS do parceiro
-- nao casa, e o app interno ja a trata como "Pendências internas".

CREATE OR REPLACE FUNCTION pendencia_preencher_insert()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
AS $$
BEGIN
  SELECT CASE WHEN oculta_no_portal THEN NULL ELSE parceiro_id END
    INTO NEW.parceiro_id
    FROM solicitacoes WHERE id = NEW.solicitacao_id;
  NEW.criada_por := COALESCE(NEW.criada_por, auth.uid());
  NEW.status := 'aberta';
  NEW.resolvida_em := NULL;
  NEW.resolvida_por := NULL;
  RETURN NEW;
END;
$$;

-- ============================================================
-- 7. Agendamento de copia oculta nasce sem parceiro
-- ============================================================
-- Mesmo corpo da 0061; o parceiro_id denormalizado (chave do RLS do parceiro
-- em `agendamentos`) vira NULL quando a solicitacao esta oculta — fica como o
-- agendamento que a equipe registra para motorista que mandou WhatsApp direto.

CREATE OR REPLACE FUNCTION agendamento_preencher_insert()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
AS $$
DECLARE
  v_cliente_requer boolean;
BEGIN
  -- LEFT JOIN de proposito: solicitacao sem cliente tem que cair no "nao exige
  -- agendamento" abaixo, e nao sumir do resultado e virar "nao encontrada".
  -- 0081: copia oculta do portal nao leva o parceiro_id (o parceiro nao a ve).
  SELECT CASE WHEN s.oculta_no_portal THEN NULL ELSE s.parceiro_id END,
         c.requer_agendamento
    INTO NEW.parceiro_id, v_cliente_requer
    FROM solicitacoes s
    LEFT JOIN clientes c ON c.id = s.cliente_id
   WHERE s.id = NEW.solicitacao_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Solicitacao nao encontrada.' USING ERRCODE = '23503';
  END IF;

  IF v_cliente_requer IS NOT TRUE THEN
    RAISE EXCEPTION 'Esta rota nao exige agendamento.' USING ERRCODE = '23514';
  END IF;

  -- Quem pediu: o usuario de parceiro logado, quando houver. Agendamento
  -- criado pela equipe (motorista que mandou WhatsApp direto) fica NULL.
  IF NEW.parceiro_usuario_id IS NULL THEN
    SELECT pu.id INTO NEW.parceiro_usuario_id
      FROM parceiro_usuarios pu
     WHERE pu.user_id = auth.uid() AND pu.ativo = true
     LIMIT 1;
  END IF;

  NEW.created_by         := auth.uid();
  NEW.status             := 'solicitado';
  NEW.assumido_por       := NULL;
  NEW.assumido_em        := NULL;
  NEW.agendado_por       := NULL;
  NEW.agendado_em        := NULL;
  NEW.data_agendada      := NULL;
  NEW.hora_agendada      := NULL;
  NEW.hora_fora_da_grade := false;
  NEW.comprovante_path   := NULL;

  RETURN NEW;
END;
$$;

-- ============================================================
-- 8. So o interno muda oculta_no_portal depois de criada
-- ============================================================
-- A sanitizacao (item 1) cobre so o INSERT. A policy de UPDATE do parceiro
-- (`solicitacoes_parceiro_edit_cancel`, 0043) nao restringe coluna, e mesmo
-- sendo inocua na pratica (sem policy de SELECT o UPDATE nao acha linha — 0044),
-- a flag nao pode depender disso: o parceiro desocultaria a copia (ou ocultaria
-- as proprias) se um dia passar a enxergar a linha. Quem nao e interno tem a
-- mudanca desfeita em silencio, no mesmo espirito da sanitizacao.
-- `UPDATE OF oculta_no_portal`: so dispara quando a coluna esta no SET — as
-- RPCs do portal e o fluxo normal do interno nem passam por aqui.

CREATE OR REPLACE FUNCTION solicitacao_preservar_oculta_no_portal()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NEW.oculta_no_portal IS DISTINCT FROM OLD.oculta_no_portal
     AND NOT is_interno() THEN
    NEW.oculta_no_portal := OLD.oculta_no_portal;
  END IF;
  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION solicitacao_preservar_oculta_no_portal() IS
  'Desfaz mudanca de solicitacoes.oculta_no_portal feita por quem nao e '
  'interno (0081). O INSERT e coberto por solicitacao_sanitizar_insert_externo.';

DROP TRIGGER IF EXISTS trg_solicitacoes_preservar_oculta ON solicitacoes;
CREATE TRIGGER trg_solicitacoes_preservar_oculta
  BEFORE UPDATE OF oculta_no_portal ON solicitacoes
  FOR EACH ROW EXECUTE FUNCTION solicitacao_preservar_oculta_no_portal();

NOTIFY pgrst, 'reload schema';
