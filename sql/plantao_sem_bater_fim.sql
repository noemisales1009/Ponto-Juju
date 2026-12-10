-- ============================================================
-- PLANTÃO DE 12h, 18h E 24h SEM BATER A SAÍDA
-- (rode DEPOIS de adicionar_plantao_12_24h.sql e adicionar_plantao_18h.sql, que já estão no banco)
-- ============================================================
-- A REGRA NOVA (pedida pela Noemi em 10/12/2026, porque os médicos esquecem de bater o fim):
--   * O médico só escolhe na ENTRADA: só o turno, 12h (7h às 19h), 18h (13h às 7h) ou 24h (7h às 7h).
--   * Ele NÃO bate a saída. O plantão fecha sozinho no horário previsto, com o valor inteiro
--     (só o atraso da entrada continua descontando, com a tolerância de 60 min).
--   * Acabam o "Bater o fim do plantão", o "Esqueci de bater o fim" e o desconto de saída antes da hora.
--   * Se o médico for embora antes, o admin apaga ou ajusta o turno dele à mão.
--
-- O QUE ESTE ARQUIVO FAZ:
--   1. ponto_jornada aceita fim_origem = 'automatico' (plantão que fechou sozinho).
--   2. abrir_jornada já abre o plantão fechado no horário previsto: nada fica aguardando.
--   3. Plantões abertos hoje que estavam aguardando o fim: fecham no horário previsto, valor inteiro.
--      Pedidos de "Esqueci de bater o fim" ainda pendentes: ficam aprovados (o valor entra inteiro).
--   4. Se o admin apagar todos os turnos de um plantão, o plantão some junto (o médico pode marcar de novo).
--   5. Texto do aviso ao médico que tenta apagar um turno do plantão.
--   Não apaga nenhum ponto. Plantões que já tiveram o fim batido continuam como estão.
--   encerrar_jornada e pedir_fim_esquecido continuam no banco, mas não fazem mais nada:
--   todo plantão já nasce com o fim registrado.
--
-- Pode ser rodado mais de uma vez. Roda numa transação: se algo falhar, nada é aplicado.
-- ============================================================

BEGIN;

-- 1) Origem do fim: 'batido', 'pedido' (regra antiga) ou 'automatico' (regra nova)
DO $$
DECLARE
    v_nome text;
BEGIN
    FOR v_nome IN
        SELECT conname FROM pg_constraint
        WHERE conrelid = 'public.ponto_jornada'::regclass
          AND contype = 'c'
          AND pg_get_constraintdef(oid) LIKE '%fim_origem%'
    LOOP
        EXECUTE format('ALTER TABLE public.ponto_jornada DROP CONSTRAINT %I', v_nome);
    END LOOP;
END;
$$;

ALTER TABLE public.ponto_jornada
  ADD CONSTRAINT ponto_jornada_fim_origem_check CHECK (fim_origem IN ('batido', 'pedido', 'automatico'));

-- 2) Abrir o plantão: 12h e 24h começam na Manhã (até 13h); 18h começa na Tarde (até 19h).
--    O plantão já nasce fechado no horário previsto e os turnos entram com o valor inteiro.
CREATE OR REPLACE FUNCTION public.abrir_jornada(p_ponto_id bigint, p_horas integer)
RETURNS public.ponto_jornada
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
    v_ponto public.ponto_juju2;
    v_jornada public.ponto_jornada;
    v_turno_inicio text;
    v_proximo text;
    v_hora_proximo time;
    v_turnos text[];
    v_turno text;
    v_fim timestamp with time zone;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Faça login novamente.' USING ERRCODE = 'PT400';
    END IF;

    IF p_horas IS NULL OR p_horas NOT IN (12, 18, 24) THEN
        RAISE EXCEPTION 'Escolha 12, 18 ou 24 horas.' USING ERRCODE = 'PT400';
    END IF;

    v_turno_inicio := CASE WHEN p_horas = 18 THEN 'Tarde' ELSE 'Manhã' END;
    v_proximo := CASE WHEN p_horas = 18 THEN 'Noite' ELSE 'Tarde' END;
    v_hora_proximo := CASE WHEN p_horas = 18 THEN time '19:00' ELSE time '13:00' END;
    v_turnos := CASE p_horas
                    WHEN 24 THEN ARRAY['Tarde', 'Noite']
                    WHEN 18 THEN ARRAY['Noite']
                    ELSE ARRAY['Tarde']
                END;
    v_fim := (CASE WHEN p_horas IN (18, 24) THEN (v_hoje + 1) + time '07:00' ELSE v_hoje + time '19:00' END)
             AT TIME ZONE 'America/Sao_Paulo';

    SELECT * INTO v_ponto
    FROM public.ponto_juju2
    WHERE id = p_ponto_id AND user_id = v_user_id
    FOR UPDATE;

    IF NOT FOUND
       OR v_ponto.falta = 'Sim'
       OR public.fn_turno_curto(v_ponto.turno) <> v_turno_inicio
       OR v_ponto.data_dia <> v_hoje
       OR v_ponto.batido_em IS NULL THEN
        RAISE EXCEPTION 'O plantão de %h começa no ponto da % de hoje.', p_horas, v_turno_inicio USING ERRCODE = 'PT400';
    END IF;

    IF v_ponto.jornada_id IS NOT NULL
       OR EXISTS (SELECT 1 FROM public.ponto_jornada WHERE user_id = v_user_id AND data_dia = v_hoje) THEN
        RAISE EXCEPTION 'Você já marcou um plantão de 12h, 18h ou 24h hoje.' USING ERRCODE = 'PT400';
    END IF;

    IF now() >= (v_hoje + v_hora_proximo) AT TIME ZONE 'America/Sao_Paulo' THEN
        RAISE EXCEPTION 'A % já começou. Bata o ponto de cada turno normalmente.', v_proximo USING ERRCODE = 'PT400';
    END IF;

    -- Em qualquer setor: o banco não aceita o mesmo médico duas vezes no mesmo turno
    FOREACH v_turno IN ARRAY v_turnos LOOP
        IF EXISTS (
            SELECT 1 FROM public.ponto_juju2
            WHERE user_id = v_user_id
              AND data_dia = v_hoje
              AND public.fn_turno_curto(turno) = v_turno
        ) THEN
            RAISE EXCEPTION 'Você já tem um registro na % de hoje.', v_turno USING ERRCODE = 'PT400';
        END IF;
    END LOOP;

    -- NOVO: o fim já fica registrado no horário previsto (o médico não bate a saída)
    INSERT INTO public.ponto_jornada
        (user_id, setor_id, data_dia, horas, fim_previsto, fim_em, fim_origem, minutos_antecipados, desconto_saida)
    VALUES
        (v_user_id, v_ponto.setor_id, v_hoje, p_horas, v_fim, v_fim, 'automatico', 0, 0)
    RETURNING * INTO v_jornada;

    -- Avisa o gatilho do atraso: estes turnos entram sem horário e sem atraso (só nesta transação).
    -- "data" ao meio-dia UTC, como o app sempre enviou (o gatilho deriva data_dia dela).
    PERFORM set_config('ponto.jornada', 'sim', true);

    -- NOVO: aguardando_fim = false, o valor entra inteiro
    FOREACH v_turno IN ARRAY v_turnos LOOP
        INSERT INTO public.ponto_juju2
            (user_id, created_by, data, data_dia, turno, setor_id, falta, turno_preenchido, jornada_id, aguardando_fim)
        VALUES
            (v_user_id, v_user_id, (v_hoje + time '12:00') AT TIME ZONE 'UTC', v_hoje, v_turno, v_ponto.setor_id,
             NULL, true, v_jornada.id, false);
    END LOOP;

    PERFORM set_config('ponto.jornada', '', true);

    -- O turno do início passa a fazer parte do plantão (o atraso dele continua valendo)
    UPDATE public.ponto_juju2
    SET jornada_id = v_jornada.id
    WHERE id = v_ponto.id;

    RETURN v_jornada;
END;
$$;

REVOKE ALL ON FUNCTION public.abrir_jornada(bigint, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.abrir_jornada(bigint, integer) TO authenticated;

-- 3) Plantões que estavam aguardando o fim: fecham no horário previsto, com o valor inteiro.
--    Os gatilhos recalculam o valor (cheio, menos o atraso da entrada, se houver).
UPDATE public.ponto_juju2
SET aguardando_fim = false
WHERE aguardando_fim;

UPDATE public.ponto_jornada
SET fim_em = fim_previsto,
    fim_origem = 'automatico',
    minutos_antecipados = 0,
    desconto_saida = 0
WHERE fim_em IS NULL;

UPDATE public.ponto_pedido
SET status = 'aprovado',
    decidido_em = now(),
    observacao = 'O plantão agora fecha sozinho no horário, com o valor inteiro.'
WHERE tipo = 'fim' AND status = 'pendente';

-- 4) Admin apagou todos os turnos de um plantão: o plantão some junto
--    (antes só sumia se estivesse aberto; agora todo plantão nasce com o fim registrado)
CREATE OR REPLACE FUNCTION public.fn_ponto_jornada_limpar()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF OLD.jornada_id IS NOT NULL THEN
        DELETE FROM public.ponto_jornada j
        WHERE j.id = OLD.jornada_id
          AND NOT EXISTS (SELECT 1 FROM public.ponto_juju2 p WHERE p.jornada_id = OLD.jornada_id);
    END IF;
    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_ponto_jornada_limpar() FROM PUBLIC, anon, authenticated;

-- 5) Turno do plantão: só o admin apaga (texto novo, sem "Bater o fim")
CREATE OR REPLACE FUNCTION public.fn_ponto_jornada_proteger()
RETURNS TRIGGER AS $$
BEGIN
    IF OLD.jornada_id IS NOT NULL
       AND current_user IN ('anon', 'authenticated')
       AND NOT public.is_admin_user() THEN
        RAISE EXCEPTION 'Este turno faz parte do seu plantão de 12h, 18h ou 24h. Para mudar, fale com a administração.'
        USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql;

COMMIT;

-- Confirmação: se aparecer esta linha no resultado, deu certo.
SELECT 'Plantão sem bater a saída liberado' AS resultado,
       (SELECT count(*) FROM public.ponto_juju2) AS pontos,
       (SELECT count(*) FROM public.ponto_jornada WHERE fim_em IS NULL) AS plantoes_abertos_deve_ser_zero,
       (SELECT count(*) FROM public.ponto_juju2 WHERE aguardando_fim) AS aguardando_fim_deve_ser_zero;

-- ============================================================
-- TESTE DEPOIS DE PUBLICAR O SITE (pelo app, no celular):
--   [ ] Manhã > Bater Ponto > "12 horas"  -> Manhã e Tarde no seu nome, sem faixa de "Bater o fim"
--   [ ] Meus Pontos                       -> os dois turnos com o valor, sem "Aguardando o fim"
--
-- PARA DESFAZER: rode de novo, de sql/adicionar_plantao_18h.sql, só a função abrir_jornada (2).
-- Os plantões fechados por este arquivo continuam fechados.
-- ============================================================
