-- ============================================================
-- PENDÊNCIAS DA UTI PED (OUTUBRO E NOVEMBRO): LANÇAR DIRETO ATÉ 22/12/2026
-- (rode DEPOIS de liberar_data_passada_por_medico.sql e estender_regularizacao_04_12.sql)
-- ============================================================
-- PEDIDO DA NOEMI (15/12/2026): 31 turnos da UTI Ped de outubro e novembro ficaram sem o ponto.
--
-- A REGRA:
--   * Até 22/12/2026, qualquer médico bate o PRÓPRIO ponto nesses 31 turnos, direto, sem pedido.
--     Entra sem horário, sem GPS, sem atraso e com o valor cheio, marcado "Lançado depois em DD/MM/AAAA".
--   * Vaga cheia bloqueia (o banco confere, mesmo com dois médicos ao mesmo tempo).
--   * Depois de 22/12, esses turnos só entram por "Esqueci de bater o ponto", com justificativa e
--     aprovação do admin, sem o prazo de 2 dias. Os outros dias continuam com o prazo de 2 dias.
--   * A Dra. Lélia continua podendo lançar qualquer data passada (ponto_data_livre).
--
-- O QUE ESTE ARQUIVO FAZ (não apaga nem altera nenhum ponto, nem troca nenhum gatilho):
--   1. Cria a tabela ponto_turno_liberado com os 31 turnos e o número de vagas de cada um.
--   2. Troca registrar_presenca_passada: aceita também os turnos liberados, até o prazo.
--   3. Troca pedir_ponto_esquecido: igual à de produção, aceitando os turnos liberados sem o prazo de 2 dias.
--
-- Pode ser rodado mais de uma vez. Roda numa transação: se algo falhar, nada é aplicado.
-- ============================================================

BEGIN;

-- 1) Turnos liberados
CREATE TABLE IF NOT EXISTS public.ponto_turno_liberado (
  data_dia date NOT NULL,
  turno text NOT NULL CHECK (turno IN ('Manhã', 'Tarde', 'Noite')),
  setor_id bigint NOT NULL,
  vagas integer NOT NULL CHECK (vagas > 0),
  liberado_ate date NOT NULL,
  PRIMARY KEY (data_dia, turno, setor_id)
);

ALTER TABLE public.ponto_turno_liberado ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ponto_turno_liberado FROM anon, authenticated;
GRANT SELECT ON public.ponto_turno_liberado TO authenticated;

DROP POLICY IF EXISTS "Médicos logados veem os turnos liberados" ON public.ponto_turno_liberado;
CREATE POLICY "Médicos logados veem os turnos liberados"
  ON public.ponto_turno_liberado FOR SELECT TO authenticated
  USING (true);

-- UTI Ped = setor 3. Vagas: semana Manhã 5, Tarde 4, Noite 3; fim de semana Manhã 4, Tarde 3, Noite 3.
INSERT INTO public.ponto_turno_liberado (data_dia, turno, setor_id, vagas, liberado_ate)
SELECT v.data_dia, v.turno, 3, v.vagas, DATE '2026-12-22'
FROM (VALUES
    (DATE '2026-10-02', 'Noite', 3),
    (DATE '2026-10-03', 'Manhã', 4),
    (DATE '2026-10-04', 'Noite', 3),
    (DATE '2026-10-05', 'Manhã', 5),
    (DATE '2026-10-07', 'Tarde', 4),
    (DATE '2026-10-13', 'Noite', 3),
    (DATE '2026-10-14', 'Tarde', 4),
    (DATE '2026-10-14', 'Noite', 3),
    (DATE '2026-10-16', 'Manhã', 5),
    (DATE '2026-10-16', 'Tarde', 4),
    (DATE '2026-10-21', 'Tarde', 4),
    (DATE '2026-10-21', 'Noite', 3),
    (DATE '2026-10-22', 'Tarde', 4),
    (DATE '2026-10-24', 'Manhã', 4),
    (DATE '2026-10-24', 'Tarde', 3),
    (DATE '2026-10-25', 'Noite', 3),
    (DATE '2026-10-26', 'Manhã', 5),
    (DATE '2026-10-28', 'Tarde', 4),
    (DATE '2026-10-31', 'Manhã', 4),
    (DATE '2026-10-31', 'Tarde', 3),
    (DATE '2026-11-02', 'Noite', 3),
    (DATE '2026-11-04', 'Tarde', 4),
    (DATE '2026-11-06', 'Noite', 3),
    (DATE '2026-11-07', 'Manhã', 4),
    (DATE '2026-11-08', 'Manhã', 4),
    (DATE '2026-11-09', 'Noite', 3),
    (DATE '2026-11-10', 'Tarde', 4),
    (DATE '2026-11-10', 'Noite', 3),
    (DATE '2026-11-11', 'Noite', 3),
    (DATE '2026-11-12', 'Tarde', 4),
    (DATE '2026-11-12', 'Noite', 3)
) AS v (data_dia, turno, vagas)
ON CONFLICT (data_dia, turno, setor_id) DO UPDATE
SET vagas = EXCLUDED.vagas, liberado_ate = EXCLUDED.liberado_ate;

-- 2) Bater o próprio ponto em data passada: Dra. Lélia (qualquer data) ou turno liberado (até o prazo)
CREATE OR REPLACE FUNCTION public.registrar_presenca_passada(p_data_dia date, p_turno text, p_setor_id bigint)
RETURNS public.ponto_juju2
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
    v_liberado public.ponto_turno_liberado;
    v_ocupadas integer;
    v_ponto public.ponto_juju2;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Faça login novamente.' USING ERRCODE = 'PT400';
    END IF;

    IF p_data_dia IS NULL OR p_data_dia >= v_hoje THEN
        RAISE EXCEPTION 'Escolha uma data que já passou.' USING ERRCODE = 'PT400';
    END IF;

    IF p_turno IS NULL OR p_turno NOT IN ('Manhã', 'Tarde', 'Noite')
       OR NOT EXISTS (SELECT 1 FROM public.setor_juju WHERE id = p_setor_id) THEN
        RAISE EXCEPTION 'Turno ou setor inválido.' USING ERRCODE = 'PT400';
    END IF;

    SELECT * INTO v_liberado
    FROM public.ponto_turno_liberado
    WHERE data_dia = p_data_dia AND turno = p_turno AND setor_id = p_setor_id
      AND liberado_ate >= v_hoje;

    IF v_liberado.data_dia IS NULL
       AND NOT EXISTS (SELECT 1 FROM public.ponto_data_livre WHERE user_id = v_user_id) THEN
        RAISE EXCEPTION 'Este plantão não está liberado. Use "Esqueci de bater o ponto", em Meus Pontos.' USING ERRCODE = 'PT400';
    END IF;

    -- Em qualquer setor, presença ou falta
    IF EXISTS (
        SELECT 1 FROM public.ponto_juju2
        WHERE user_id = v_user_id
          AND data_dia = p_data_dia
          AND public.fn_turno_curto(turno) = p_turno
    ) THEN
        RAISE EXCEPTION 'Você já tem um registro na % deste dia.', p_turno USING ERRCODE = 'PT400';
    END IF;

    -- Turno liberado: confere a vaga. A trava evita que dois médicos peguem a última vaga juntos.
    IF v_liberado.data_dia IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtext('ponto_vaga:' || p_data_dia || ':' || p_turno || ':' || p_setor_id));

        SELECT count(*) INTO v_ocupadas
        FROM public.ponto_juju2
        WHERE data_dia = p_data_dia
          AND setor_id = p_setor_id
          AND public.fn_turno_curto(turno) = p_turno;

        IF v_ocupadas >= v_liberado.vagas THEN
            RAISE EXCEPTION 'A % de % já está com todas as vagas preenchidas.', p_turno, to_char(p_data_dia, 'DD/MM')
            USING ERRCODE = 'PT400';
        END IF;
    END IF;

    -- Mesmo caminho do "Esqueci de bater" aprovado: o gatilho do atraso deixa entrar sem horário
    -- e sem desconto. Vale só para esta gravação.
    PERFORM set_config('ponto.pedido_aprovado', 'sim', true);

    INSERT INTO public.ponto_juju2 (user_id, created_by, data, data_dia, turno, setor_id, falta, turno_preenchido)
    VALUES (v_user_id, v_user_id, (p_data_dia + time '12:00') AT TIME ZONE 'UTC', p_data_dia, p_turno, p_setor_id, NULL, true)
    RETURNING * INTO v_ponto;

    PERFORM set_config('ponto.pedido_aprovado', '', true);

    INSERT INTO public.ponto_sem_gps (ponto_id, user_id, motivo)
    VALUES (v_ponto.id, v_user_id, 'Lançado depois em ' || to_char(v_hoje, 'DD/MM/YYYY'));

    -- Pedido de "ponto esquecido" aguardando para o mesmo plantão: não precisa mais
    UPDATE public.ponto_pedido
    SET status = 'recusado',
        decidido_em = now(),
        observacao = 'Encerrado automaticamente: o ponto deste plantão foi batido depois do pedido.'
    WHERE tipo = 'esquecido'
      AND status = 'pendente'
      AND user_id = v_user_id
      AND data_dia = p_data_dia
      AND turno = p_turno;

    RETURN v_ponto;
END;
$$;

REVOKE ALL ON FUNCTION public.registrar_presenca_passada(date, text, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.registrar_presenca_passada(date, text, bigint) TO authenticated;

-- 3) "Esqueci de bater o ponto": igual à de estender_regularizacao_04_12.sql, e os turnos
--    liberados podem ser pedidos a qualquer tempo (com justificativa e aprovação do admin)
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

    -- NOVO: turno liberado (pendências da UTI Ped) não tem o prazo de 2 dias
    IF p_data_dia > v_hoje
       OR (p_data_dia < v_primeiro_dia
           AND NOT EXISTS (
               SELECT 1 FROM public.ponto_turno_liberado
               WHERE data_dia = p_data_dia AND turno = p_turno AND setor_id = p_setor_id
           )) THEN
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

COMMIT;

-- Confirmação: tem que aparecer a frase, 31 turnos e o prazo 22/12/2026.
SELECT 'Pendências da UTI Ped liberadas' AS resultado,
       (SELECT count(*) FROM public.ponto_turno_liberado) AS turnos_liberados,
       (SELECT to_char(max(liberado_ate), 'DD/MM/YYYY') FROM public.ponto_turno_liberado) AS prazo,
       (SELECT count(*) FROM public.ponto_juju2) AS pontos;

-- ============================================================
-- VER QUEM LANÇOU NESSES TURNOS:
--   SELECT u.nome, p.data_dia, p.turno, p.valor_plantao, s.motivo
--   FROM public.ponto_turno_liberado l
--   JOIN public.ponto_juju2 p ON p.data_dia = l.data_dia AND p.setor_id = l.setor_id
--                            AND public.fn_turno_curto(p.turno) = l.turno
--   JOIN public.ponto_sem_gps s ON s.ponto_id = p.id AND s.motivo LIKE 'Lançado depois em%'
--   LEFT JOIN public.usuarios u ON u.user_id = p.user_id
--   ORDER BY p.data_dia, l.turno, u.nome;
--
-- PARA ENCERRAR ANTES DE 22/12 (o "Esqueci de bater" desses turnos continua):
--   UPDATE public.ponto_turno_liberado SET liberado_ate = DATE '2026-01-01';
-- ============================================================
