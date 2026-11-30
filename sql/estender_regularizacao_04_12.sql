-- ============================================================
-- REGULARIZAÇÃO DO FECHAMENTO: prazo estendido de 30/11 para 04/12/2026
-- ============================================================
-- Até 04/12 o médico ainda consegue:
--   * bater direto, sem pedido, os plantões de 01/09 a 31/10 (entram sem horário e sem desconto)
--   * pedir "Esqueci de bater o ponto" para plantões desde 01/09 (o admin aprova)
--   * justificar atraso de qualquer plantão, sem prazo (o admin aprova e o desconto sai)
-- A partir de 05/12 tudo volta sozinho à regra normal (pedido só até 2 dias depois do plantão).
--
-- As três funções abaixo são as que estão hoje no banco (copiadas em 30/11),
-- com UMA linha trocada em cada uma: a data '2026-11-30' virou '2026-12-04'.
-- Roda numa transação: se algo falhar, nada é aplicado.
-- ============================================================

BEGIN;

-- 1) Trigger do ponto: liberação de set/out (só muda c_livre_prazo)
CREATE OR REPLACE FUNCTION public.fn_ponto_desconto_atraso()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    c_tolerancia_minutos CONSTANT integer := 60;
    c_livre_inicio CONSTANT date := DATE '2026-09-01';
    c_livre_fim CONSTANT date := DATE '2026-10-31';
    c_livre_prazo CONSTANT date := DATE '2026-12-04';
    v_hora_inicio integer;
    v_duracao_minutos integer;
    v_inicio_turno timestamp with time zone;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF current_user IN ('anon', 'authenticated') THEN
            NEW.batido_em := OLD.batido_em;
            NEW.minutos_atraso := OLD.minutos_atraso;
            NEW.desconto_atraso := OLD.desconto_atraso;

            IF OLD.falta IS DISTINCT FROM 'Sim'
               AND NEW.falta IS DISTINCT FROM 'Sim'
               AND (NEW.data_dia IS DISTINCT FROM OLD.data_dia OR NEW.turno IS DISTINCT FROM OLD.turno)
               AND NOT EXISTS (
                   SELECT 1
                   FROM public.usuarios
                   WHERE usuarios.user_id = auth.uid()
                   AND usuarios.role = 'admin'
               ) THEN
                RAISE EXCEPTION 'Só o admin pode mudar a data ou o turno de um ponto.'
                USING ERRCODE = '42501';
            END IF;
        END IF;

    ELSIF auth.uid() IS NOT NULL
          AND current_setting('ponto.pedido_aprovado', true) IS DISTINCT FROM 'sim' THEN
        NEW.batido_em := NULL;
        NEW.minutos_atraso := NULL;
        NEW.desconto_atraso := NULL;

        IF NEW.turno ILIKE '%noite%' THEN
            v_hora_inicio := 19;
            v_duracao_minutos := 720;
        ELSIF NEW.turno ILIKE '%manhã%' OR NEW.turno ILIKE '%manha%' THEN
            v_hora_inicio := 7;
            v_duracao_minutos := 360;
        ELSIF NEW.turno ILIKE '%tarde%' THEN
            v_hora_inicio := 13;
            v_duracao_minutos := 360;
        END IF;

        -- LIBERAÇÃO SET/OUT: entra sem horário, sem atraso e sem desconto
        IF NEW.falta IS DISTINCT FROM 'Sim'
           AND NEW.data_dia BETWEEN c_livre_inicio AND c_livre_fim
           AND (now() AT TIME ZONE 'America/Sao_Paulo')::date <= c_livre_prazo THEN
            NULL;

        ELSIF NEW.falta IS DISTINCT FROM 'Sim' AND v_hora_inicio IS NOT NULL THEN
            v_inicio_turno := (NEW.data_dia + make_time(v_hora_inicio, 0, 0)) AT TIME ZONE 'America/Sao_Paulo';

            IF NEW.data_dia IS DISTINCT FROM (now() AT TIME ZONE 'America/Sao_Paulo')::date
               OR now() < v_inicio_turno THEN
                RAISE EXCEPTION 'O ponto só pode ser batido na data de hoje, a partir do início do turno.'
                USING ERRCODE = '42501';
            END IF;

            NEW.batido_em := now();

            NEW.minutos_atraso := GREATEST(
                floor(extract(epoch FROM now() - v_inicio_turno) / 60)::integer - c_tolerancia_minutos,
                0
            );

            NEW.desconto_atraso := round(
                COALESCE(NEW.valor_plantao, 0) * LEAST(NEW.minutos_atraso, v_duracao_minutos) / v_duracao_minutos,
                2
            );
        END IF;
    END IF;

    IF NEW.falta IS DISTINCT FROM 'Sim' AND COALESCE(NEW.desconto_atraso, 0) > 0 THEN
        NEW.valor_plantao := GREATEST(NEW.valor_plantao - NEW.desconto_atraso, 0);
    END IF;

    RETURN NEW;
END;
$function$;

-- 2) Pedido "Esqueci de bater o ponto" (só muda c_transicao_fim)
CREATE OR REPLACE FUNCTION public.pedir_ponto_esquecido(p_data_dia date, p_turno text, p_setor_id bigint, p_horario time without time zone, p_motivo text)
 RETURNS ponto_pedido
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    c_transicao_inicio CONSTANT date := DATE '2026-09-01';
    c_transicao_fim CONSTANT date := DATE '2026-12-04';
    v_user_id uuid := auth.uid();
    v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
    v_primeiro_dia date;
    v_motivo text := btrim(COALESCE(p_motivo, ''));
    v_hora_inicio integer;
    v_pedido public.ponto_pedido;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Faça login novamente.' USING ERRCODE = 'PT400';
    END IF;

    v_hora_inicio := CASE p_turno WHEN 'Manhã' THEN 7 WHEN 'Tarde' THEN 13 WHEN 'Noite' THEN 19 END;

    IF v_hora_inicio IS NULL OR p_data_dia IS NULL OR p_horario IS NULL
       OR NOT EXISTS (SELECT 1 FROM public.setor_juju WHERE id = p_setor_id) THEN
        RAISE EXCEPTION 'Preencha a data, o turno, o setor e o horário.' USING ERRCODE = 'PT400';
    END IF;

    IF char_length(v_motivo) < 10 THEN
        RAISE EXCEPTION 'Escreva o motivo (pelo menos 10 letras).' USING ERRCODE = 'PT400';
    END IF;

    -- Prazo normal: 2 dias. Durante a transição, vale desde o início dela.
    v_primeiro_dia := v_hoje - 2;
    IF v_hoje <= c_transicao_fim THEN
        v_primeiro_dia := LEAST(v_primeiro_dia, c_transicao_inicio);
    END IF;

    IF p_data_dia > v_hoje OR p_data_dia < v_primeiro_dia THEN
        RAISE EXCEPTION 'O pedido só pode ser feito para plantões de % até hoje.', to_char(v_primeiro_dia, 'DD/MM/YYYY')
        USING ERRCODE = 'PT400';
    END IF;

    IF now() < (p_data_dia + make_time(v_hora_inicio, 0, 0)) AT TIME ZONE 'America/Sao_Paulo' THEN
        RAISE EXCEPTION 'Esse turno ainda não começou.' USING ERRCODE = 'PT400';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.ponto_juju2
        WHERE user_id = v_user_id
          AND data_dia = p_data_dia
          AND public.fn_turno_curto(turno) = p_turno
          AND falta IS DISTINCT FROM 'Sim'
    ) THEN
        RAISE EXCEPTION 'Você já tem ponto neste turno.' USING ERRCODE = 'PT400';
    END IF;

    -- Um pedido por plantão. Vale para justificativa aguardando, aprovada ou recusada.
    IF EXISTS (
        SELECT 1 FROM public.ponto_pedido
        WHERE tipo = 'atraso'
          AND user_id = v_user_id AND data_dia = p_data_dia AND turno = p_turno
    ) THEN
        RAISE EXCEPTION 'Você já justificou um atraso neste plantão. Fale com a administração.' USING ERRCODE = 'PT400';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.ponto_pedido
        WHERE tipo = 'esquecido' AND status = 'pendente'
          AND user_id = v_user_id AND data_dia = p_data_dia AND turno = p_turno
    ) THEN
        RAISE EXCEPTION 'Já existe um pedido para este turno aguardando aprovação.' USING ERRCODE = 'PT400';
    END IF;

    INSERT INTO public.ponto_pedido (tipo, user_id, data_dia, turno, setor_id, horario, motivo)
    VALUES ('esquecido', v_user_id, p_data_dia, p_turno, p_setor_id, p_horario, v_motivo)
    RETURNING * INTO v_pedido;

    RETURN v_pedido;
END;
$function$;

-- 3) Justificativa de atraso (só muda c_transicao_fim)
CREATE OR REPLACE FUNCTION public.pedir_abono_atraso(p_ponto_id bigint, p_motivo text)
 RETURNS ponto_pedido
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    c_transicao_fim CONSTANT date := DATE '2026-12-04';
    v_user_id uuid := auth.uid();
    v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
    v_motivo text := btrim(COALESCE(p_motivo, ''));
    v_ponto public.ponto_juju2;
    v_pedido public.ponto_pedido;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Faça login novamente.' USING ERRCODE = 'PT400';
    END IF;

    IF char_length(v_motivo) < 10 THEN
        RAISE EXCEPTION 'Escreva o motivo do atraso (pelo menos 10 letras).' USING ERRCODE = 'PT400';
    END IF;

    SELECT * INTO v_ponto FROM public.ponto_juju2 WHERE id = p_ponto_id AND user_id = v_user_id;

    IF NOT FOUND OR v_ponto.falta = 'Sim' OR COALESCE(v_ponto.desconto_atraso, 0) <= 0 THEN
        RAISE EXCEPTION 'Este ponto não tem desconto por atraso.' USING ERRCODE = 'PT400';
    END IF;

    -- Prazo normal: 2 dias. Até o fim da transição, não tem prazo.
    IF v_hoje > c_transicao_fim AND v_ponto.data_dia < v_hoje - 2 THEN
        RAISE EXCEPTION 'O prazo para justificar é de até 2 dias depois do plantão.' USING ERRCODE = 'PT400';
    END IF;

    IF EXISTS (SELECT 1 FROM public.ponto_pedido WHERE tipo = 'atraso' AND ponto_id = p_ponto_id) THEN
        RAISE EXCEPTION 'Este atraso já foi justificado.' USING ERRCODE = 'PT400';
    END IF;

    INSERT INTO public.ponto_pedido
        (tipo, user_id, ponto_id, data_dia, turno, setor_id, horario, motivo, minutos_atraso, desconto_original)
    VALUES
        ('atraso', v_user_id, v_ponto.id, v_ponto.data_dia, public.fn_turno_curto(v_ponto.turno), v_ponto.setor_id,
         (v_ponto.batido_em AT TIME ZONE 'America/Sao_Paulo')::time, v_motivo,
         v_ponto.minutos_atraso, v_ponto.desconto_atraso)
    RETURNING * INTO v_pedido;

    RETURN v_pedido;
END;
$function$;

COMMIT;

-- ============================================================
-- CONFERIR DEPOIS DE RODAR (as três linhas devem aparecer):
--   SELECT proname FROM pg_proc
--    WHERE proname IN ('fn_ponto_desconto_atraso', 'pedir_ponto_esquecido', 'pedir_abono_atraso')
--      AND prosrc LIKE '%2026-12-04%';
-- ============================================================
