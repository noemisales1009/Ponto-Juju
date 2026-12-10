-- ============================================================
-- PLANTÃO DE 18 HORAS (TARDE + NOITE, 13h ÀS 7h): SÓ O INÍCIO E O FIM
-- (rode DEPOIS de adicionar_plantao_12_24h.sql, que já está no banco desde 09/12/2026)
-- ============================================================
-- A REGRA (pedida pela Noemi em 10/12/2026): igual ao plantão de 12h/24h, só que começa na Tarde.
--   * Ao bater a Tarde, o médico escolhe: só a Tarde ou 18 horas (13h às 7h do dia seguinte).
--     18h: o app marca a Noite no nome dele, sem horário e sem atraso.
--   * Ele bate o FIM às 7h. Sair antes desconta o tempo que faltou, sem tolerância.
--     Sem o fim batido, o valor fica zero e o plantão fica pendente ("Esqueci de bater o fim").
--   * Vaga da Noite cheia: o app bloqueia antes de bater.
--
-- O QUE ESTE ARQUIVO FAZ (não apaga nem altera nenhum ponto):
--   1. ponto_jornada passa a aceitar horas = 18.
--   2. abrir_jornada aceita 18h (começa na Tarde, até as 19h).
--   3. pedir_fim_esquecido entende o horário de saída do plantão que começa às 13h.
--   As outras partes (gatilho do atraso, encerrar_jornada, decidir_pedido) já servem para 18h.
--
-- Pode ser rodado mais de uma vez. Roda numa transação: se algo falhar, nada é aplicado.
-- ============================================================

BEGIN;

-- 1) Horas aceitas: 12, 18 e 24. O nome da regra antiga foi dado pelo banco: apagar a que confere as horas.
DO $$
DECLARE
    v_nome text;
BEGIN
    FOR v_nome IN
        SELECT conname FROM pg_constraint
        WHERE conrelid = 'public.ponto_jornada'::regclass
          AND contype = 'c'
          AND pg_get_constraintdef(oid) LIKE '%horas%'
    LOOP
        EXECUTE format('ALTER TABLE public.ponto_jornada DROP CONSTRAINT %I', v_nome);
    END LOOP;
END;
$$;

ALTER TABLE public.ponto_jornada
  ADD CONSTRAINT ponto_jornada_horas_check CHECK (horas IN (12, 18, 24));

-- 2) Abrir o plantão: 12h e 24h começam na Manhã (até 13h); 18h começa na Tarde (até 19h)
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

    INSERT INTO public.ponto_jornada (user_id, setor_id, data_dia, horas, fim_previsto)
    VALUES (
        v_user_id,
        v_ponto.setor_id,
        v_hoje,
        p_horas,
        (CASE WHEN p_horas IN (18, 24) THEN (v_hoje + 1) + time '07:00' ELSE v_hoje + time '19:00' END)
            AT TIME ZONE 'America/Sao_Paulo'
    )
    RETURNING * INTO v_jornada;

    -- Avisa o gatilho do atraso: estes turnos entram sem horário e sem atraso (só nesta transação).
    -- "data" ao meio-dia UTC, como o app sempre enviou (o gatilho deriva data_dia dela).
    PERFORM set_config('ponto.jornada', 'sim', true);

    FOREACH v_turno IN ARRAY v_turnos LOOP
        INSERT INTO public.ponto_juju2
            (user_id, created_by, data, data_dia, turno, setor_id, falta, turno_preenchido, jornada_id, aguardando_fim)
        VALUES
            (v_user_id, v_user_id, (v_hoje + time '12:00') AT TIME ZONE 'UTC', v_hoje, v_turno, v_ponto.setor_id,
             NULL, true, v_jornada.id, true);
    END LOOP;

    PERFORM set_config('ponto.jornada', '', true);

    -- O turno do início passa a fazer parte do plantão: valor zero até o fim (o atraso dele fica gravado)
    UPDATE public.ponto_juju2
    SET jornada_id = v_jornada.id, aguardando_fim = true
    WHERE id = v_ponto.id;

    RETURN v_jornada;
END;
$$;

-- 3) "Esqueci de bater o fim": o horário informado é o primeiro depois do início do plantão
--    (07:00 no de 12h/24h, 13:00 no de 18h). Ex.: no de 18h, 06:30 é a manhã seguinte.
CREATE OR REPLACE FUNCTION public.pedir_fim_esquecido(p_jornada_id bigint, p_horario time, p_motivo text)
RETURNS public.ponto_pedido
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    c_prazo CONSTANT interval := interval '2 hours';
    v_user_id uuid := auth.uid();
    v_motivo text := btrim(COALESCE(p_motivo, ''));
    v_jornada public.ponto_jornada;
    v_inicio timestamp with time zone;
    v_fim timestamp with time zone;
    v_pedido public.ponto_pedido;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Faça login novamente.' USING ERRCODE = 'PT400';
    END IF;

    SELECT * INTO v_jornada FROM public.ponto_jornada WHERE id = p_jornada_id AND user_id = v_user_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Plantão não encontrado.' USING ERRCODE = 'PT400';
    END IF;

    IF v_jornada.fim_em IS NOT NULL THEN
        RAISE EXCEPTION 'O fim deste plantão já foi registrado.' USING ERRCODE = 'PT400';
    END IF;

    IF now() <= v_jornada.fim_previsto + c_prazo THEN
        RAISE EXCEPTION 'Ainda dá para bater o fim do plantão pelo app.' USING ERRCODE = 'PT400';
    END IF;

    IF p_horario IS NULL THEN
        RAISE EXCEPTION 'Informe o horário em que saiu.' USING ERRCODE = 'PT400';
    END IF;

    IF char_length(v_motivo) < 10 THEN
        RAISE EXCEPTION 'Escreva o motivo (pelo menos 10 letras).' USING ERRCODE = 'PT400';
    END IF;

    v_inicio := (v_jornada.data_dia + CASE WHEN v_jornada.horas = 18 THEN time '13:00' ELSE time '07:00' END)
                AT TIME ZONE 'America/Sao_Paulo';
    v_fim := (v_jornada.data_dia + p_horario) AT TIME ZONE 'America/Sao_Paulo';
    IF v_fim <= v_inicio THEN
        v_fim := v_fim + interval '1 day';
    END IF;

    IF v_fim > now() THEN
        RAISE EXCEPTION 'Esse horário ainda não chegou.' USING ERRCODE = 'PT400';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.ponto_pedido
        WHERE tipo = 'fim' AND status = 'pendente' AND jornada_id = p_jornada_id
    ) THEN
        RAISE EXCEPTION 'Já existe um pedido para este plantão aguardando aprovação.' USING ERRCODE = 'PT400';
    END IF;

    INSERT INTO public.ponto_pedido (tipo, user_id, data_dia, turno, setor_id, horario, motivo, jornada_id, fim_em)
    VALUES ('fim', v_user_id, v_jornada.data_dia,
            CASE WHEN v_jornada.horas = 18 THEN 'Tarde' ELSE 'Manhã' END,
            v_jornada.setor_id, p_horario, v_motivo, v_jornada.id, v_fim)
    RETURNING * INTO v_pedido;

    RETURN v_pedido;
END;
$$;

REVOKE ALL ON FUNCTION public.abrir_jornada(bigint, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.pedir_fim_esquecido(bigint, time, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.abrir_jornada(bigint, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pedir_fim_esquecido(bigint, time, text) TO authenticated;

COMMIT;

-- Confirmação: se aparecer esta linha no resultado, deu certo.
SELECT 'Plantão de 18h liberado' AS resultado,
       (SELECT count(*) FROM public.ponto_juju2) AS pontos,
       (SELECT pg_get_constraintdef(oid) FROM pg_constraint
         WHERE conrelid = 'public.ponto_jornada'::regclass AND conname = 'ponto_jornada_horas_check') AS horas_aceitas;

-- ============================================================
-- TESTE DEPOIS DE PUBLICAR O SITE (pelo app, no celular):
--   [ ] Tarde > Bater Ponto > "Só a Tarde"             -> igual a hoje
--   [ ] Tarde > Bater Ponto > "18 horas"               -> Tarde e Noite no seu nome; aviso "Bater o fim" às 7h
--   [ ] Noite com as vagas cheias > escolher 18 horas  -> bloqueado, com aviso
--
-- PARA DESFAZER: rode de novo, de sql/adicionar_plantao_12_24h.sql, só as funções
-- abrir_jornada (5a) e pedir_fim_esquecido (5d). Plantões de 18h já abertos continuam funcionando.
-- ============================================================
