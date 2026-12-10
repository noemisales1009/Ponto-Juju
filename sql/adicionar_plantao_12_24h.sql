-- ============================================================
-- PLANTÃO DE 12 OU 24 HORAS: O MÉDICO BATE SÓ O INÍCIO E O FIM
-- (rode DEPOIS de adicionar_pedidos_ponto.sql e estender_regularizacao_04_12.sql)
-- ============================================================
-- A REGRA (decidida pela Noemi em 09/12/2026):
--   * Ao bater a Manhã, o médico escolhe: só a Manhã, 12 horas (7h às 19h) ou 24 horas (7h às 7h).
--     12h: o app marca Manhã e Tarde no nome dele. 24h: Manhã, Tarde e Noite.
--     Os turnos seguintes entram sem horário e sem atraso: o atraso vale só na entrada (Manhã).
--   * No fim, ele bate o FIM do plantão. Se sair antes da hora, desconta proporcional ao tempo
--     que faltou, SEM tolerância (a tolerância de 60 min vale só para o atraso da entrada).
--     Turno que ainda nem tinha começado sai do nome dele, e a vaga fica livre.
--   * Enquanto o fim não for batido, o plantão inteiro fica com valor zero (não entra no pagamento).
--   * Prazo para bater o fim pelo app: até 2 horas depois do fim previsto. Depois disso o plantão
--     fica PENDENTE: o médico pede "Esqueci de bater o fim" com o horário em que saiu, e o admin
--     aprova ou recusa. Aprovado, o desconto é calculado por esse horário e o valor entra no
--     pagamento. Recusado, o médico pode pedir de novo.
--   * Vaga cheia em algum turno seguinte: o app bloqueia antes de bater (as vagas ficam no app).
--   * Troca de plantão já paga: continua sem desconto (nem de atraso, nem de saída).
--
-- O QUE ESTE ARQUIVO FAZ (não apaga nem altera nenhum ponto que já existe):
--   1. Cria a tabela ponto_jornada (um plantão de 12h ou 24h por linha). Só o próprio médico e o
--      admin leem. Ninguém grava nela pelo app: quem grava são as funções do passo 5.
--   2. Acrescenta colunas em ponto_juju2 (jornada_id, aguardando_fim, minutos_saida, desconto_saida)
--      e em ponto_pedido (jornada_id, fim_em; tipo novo 'fim'). Os pontos de hoje ficam com
--      aguardando_fim = false e o resto vazio: o valor deles não muda.
--   3. Troca o gatilho do atraso (fn_ponto_desconto_atraso) pela versão que está no banco desde
--      30/11 (estender_regularizacao_04_12.sql), com três acréscimos marcados com "NOVO".
--   4. Impede o médico de apagar um turno do plantão de 12h/24h (o admin pode).
--   5. Funções novas: abrir_jornada, encerrar_jornada e pedir_fim_esquecido (médico).
--      decidir_pedido (admin) passa a aprovar também o "Esqueci de bater o fim".
--
-- O site que está no ar hoje continua funcionando depois deste SQL: ele não usa nada daqui.
-- ORDEM: rode este SQL ANTES de publicar o site novo.
-- ERRCODE PT400: mensagem escrita para o médico; o app mostra o texto como está (utils/errors.ts).
-- Pode ser rodado mais de uma vez. Roda numa transação: se algo falhar, nada é aplicado.
-- ============================================================

BEGIN;

-- ------------------------------------------------------------
-- 1) Tabela dos plantões de 12h/24h
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.ponto_jornada (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES auth.users (id),
  setor_id bigint NOT NULL REFERENCES public.setor_juju (id),
  data_dia date NOT NULL,
  horas smallint NOT NULL CHECK (horas IN (12, 24)),
  fim_previsto timestamp with time zone NOT NULL,
  -- Preenchidos quando o fim é batido (fim_origem 'batido') ou aprovado pelo admin ('pedido')
  fim_em timestamp with time zone,
  fim_origem text CHECK (fim_origem IN ('batido', 'pedido')),
  minutos_antecipados integer,
  desconto_saida numeric,
  -- Onde o fim foi batido (o GPS não é obrigatório: só fica registrado para o admin)
  fim_latitude double precision,
  fim_longitude double precision,
  fim_precisao_metros double precision,
  fim_distancia_metros double precision,
  fim_sem_gps text CHECK (fim_sem_gps IS NULL OR char_length(fim_sem_gps) <= 300),
  criado_em timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT uq_ponto_jornada_dia UNIQUE (user_id, data_dia)
);

CREATE INDEX IF NOT EXISTS idx_ponto_jornada_aberta ON public.ponto_jornada (user_id) WHERE fim_em IS NULL;

-- O Supabase dá acesso total a tabelas novas por padrão: tirar tudo e liberar só a leitura
ALTER TABLE public.ponto_jornada ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ponto_jornada FROM anon, authenticated;
GRANT SELECT ON public.ponto_jornada TO authenticated;

DROP POLICY IF EXISTS "Médico vê os próprios plantões de 12h/24h; admin vê todos" ON public.ponto_jornada;
CREATE POLICY "Médico vê os próprios plantões de 12h/24h; admin vê todos"
  ON public.ponto_jornada FOR SELECT TO authenticated
  USING (user_id = (select auth.uid()) OR public.is_admin_user());

-- ------------------------------------------------------------
-- 2) Colunas novas
-- ------------------------------------------------------------
ALTER TABLE public.ponto_juju2
  ADD COLUMN IF NOT EXISTS jornada_id bigint REFERENCES public.ponto_jornada (id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS aguardando_fim boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS minutos_saida integer,
  ADD COLUMN IF NOT EXISTS desconto_saida numeric;

CREATE INDEX IF NOT EXISTS idx_ponto_juju2_jornada_id ON public.ponto_juju2 (jornada_id) WHERE jornada_id IS NOT NULL;

ALTER TABLE public.ponto_pedido
  ADD COLUMN IF NOT EXISTS jornada_id bigint REFERENCES public.ponto_jornada (id) ON DELETE CASCADE,
  ADD COLUMN IF NOT EXISTS fim_em timestamp with time zone;

-- Tipo novo 'fim'. O nome da regra antiga foi dado pelo banco: apagar a que confere o tipo.
DO $$
DECLARE
    v_nome text;
BEGIN
    FOR v_nome IN
        SELECT conname FROM pg_constraint
        WHERE conrelid = 'public.ponto_pedido'::regclass
          AND contype = 'c'
          AND pg_get_constraintdef(oid) LIKE '%tipo%'
    LOOP
        EXECUTE format('ALTER TABLE public.ponto_pedido DROP CONSTRAINT %I', v_nome);
    END LOOP;
END;
$$;

ALTER TABLE public.ponto_pedido
  ADD CONSTRAINT ponto_pedido_tipo_check CHECK (tipo IN ('atraso', 'esquecido', 'fim'));

-- Um pedido de fim aguardando por plantão
CREATE UNIQUE INDEX IF NOT EXISTS uq_ponto_pedido_fim_pendente
  ON public.ponto_pedido (jornada_id) WHERE tipo = 'fim' AND status = 'pendente';

-- ------------------------------------------------------------
-- 3) Gatilho do atraso: versão de 30/11 + plantão de 12h/24h
-- ------------------------------------------------------------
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
            -- NOVO: o plantão de 12h/24h só muda pelas funções do banco
            NEW.jornada_id := OLD.jornada_id;
            NEW.aguardando_fim := OLD.aguardando_fim;
            NEW.minutos_saida := OLD.minutos_saida;
            NEW.desconto_saida := OLD.desconto_saida;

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

    -- NOVO: turnos seguintes do plantão de 12h/24h (gravados por abrir_jornada):
    -- entram antes de o turno começar, sem horário e sem atraso
    ELSIF auth.uid() IS NOT NULL
          AND current_setting('ponto.jornada', true) = 'sim' THEN
        NEW.batido_em := NULL;
        NEW.minutos_atraso := NULL;
        NEW.desconto_atraso := NULL;
        NEW.minutos_saida := NULL;
        NEW.desconto_saida := NULL;

    ELSIF auth.uid() IS NOT NULL
          AND current_setting('ponto.pedido_aprovado', true) IS DISTINCT FROM 'sim' THEN
        NEW.batido_em := NULL;
        NEW.minutos_atraso := NULL;
        NEW.desconto_atraso := NULL;
        -- NOVO: um ponto comum nunca nasce como parte de plantão de 12h/24h
        NEW.jornada_id := NULL;
        NEW.aguardando_fim := false;
        NEW.minutos_saida := NULL;
        NEW.desconto_saida := NULL;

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

    -- NOVO: aguardando o fim do plantão de 12h/24h, o valor fica zero (não entra no pagamento).
    -- Depois do fim, o valor volta, menos o desconto do atraso e o da saída antes da hora.
    IF NEW.falta IS DISTINCT FROM 'Sim' AND NEW.aguardando_fim THEN
        NEW.valor_plantao := 0;
    ELSIF NEW.falta IS DISTINCT FROM 'Sim'
          AND COALESCE(NEW.desconto_atraso, 0) + COALESCE(NEW.desconto_saida, 0) > 0 THEN
        NEW.valor_plantao := GREATEST(
            NEW.valor_plantao - COALESCE(NEW.desconto_atraso, 0) - COALESCE(NEW.desconto_saida, 0),
            0
        );
    END IF;

    RETURN NEW;
END;
$function$;

-- ------------------------------------------------------------
-- 4) Turno do plantão de 12h/24h: só o admin apaga
-- ------------------------------------------------------------
-- Sem isto, o médico apagaria a Tarde ou a Noite e o plantão ficaria pela metade.
CREATE OR REPLACE FUNCTION public.fn_ponto_jornada_proteger()
RETURNS TRIGGER AS $$
BEGIN
    IF OLD.jornada_id IS NOT NULL
       AND current_user IN ('anon', 'authenticated')
       AND NOT public.is_admin_user() THEN
        RAISE EXCEPTION 'Este turno faz parte do seu plantão de 12h ou 24h. Para sair antes, use "Bater o fim do plantão".'
        USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_ponto_jornada_proteger ON public.ponto_juju2;
CREATE TRIGGER trg_ponto_jornada_proteger
BEFORE DELETE
ON public.ponto_juju2
FOR EACH ROW
EXECUTE FUNCTION public.fn_ponto_jornada_proteger();

-- Se o admin apagar todos os turnos de um plantão ainda aberto, o plantão some junto
-- (senão o médico continuaria vendo "Bater o fim" de um plantão que não existe mais).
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
          AND j.fim_em IS NULL
          AND NOT EXISTS (SELECT 1 FROM public.ponto_juju2 p WHERE p.jornada_id = OLD.jornada_id);
    END IF;
    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_ponto_jornada_limpar() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_ponto_jornada_limpar ON public.ponto_juju2;
CREATE TRIGGER trg_ponto_jornada_limpar
AFTER DELETE
ON public.ponto_juju2
FOR EACH ROW
EXECUTE FUNCTION public.fn_ponto_jornada_limpar();

-- ------------------------------------------------------------
-- 5a) Médico: transformar o ponto da Manhã de hoje em plantão de 12h ou 24h
-- ------------------------------------------------------------
-- O app chama logo depois de bater a Manhã (registrar_presenca ou registrar_presenca_sem_gps).
-- Ao mudar os horários dos turnos, mudar também SHIFT_START_HOUR em constants.ts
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
    v_turnos text[];
    v_turno text;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Faça login novamente.' USING ERRCODE = 'PT400';
    END IF;

    IF p_horas IS NULL OR p_horas NOT IN (12, 24) THEN
        RAISE EXCEPTION 'Escolha 12 ou 24 horas.' USING ERRCODE = 'PT400';
    END IF;

    SELECT * INTO v_ponto
    FROM public.ponto_juju2
    WHERE id = p_ponto_id AND user_id = v_user_id
    FOR UPDATE;

    IF NOT FOUND
       OR v_ponto.falta = 'Sim'
       OR public.fn_turno_curto(v_ponto.turno) <> 'Manhã'
       OR v_ponto.data_dia <> v_hoje
       OR v_ponto.batido_em IS NULL THEN
        RAISE EXCEPTION 'O plantão de 12h ou 24h começa no ponto da Manhã de hoje.' USING ERRCODE = 'PT400';
    END IF;

    IF v_ponto.jornada_id IS NOT NULL
       OR EXISTS (SELECT 1 FROM public.ponto_jornada WHERE user_id = v_user_id AND data_dia = v_hoje) THEN
        RAISE EXCEPTION 'Você já marcou um plantão de 12h ou 24h hoje.' USING ERRCODE = 'PT400';
    END IF;

    IF now() >= (v_hoje + time '13:00') AT TIME ZONE 'America/Sao_Paulo' THEN
        RAISE EXCEPTION 'A Tarde já começou. Bata o ponto de cada turno normalmente.' USING ERRCODE = 'PT400';
    END IF;

    v_turnos := CASE WHEN p_horas = 24 THEN ARRAY['Tarde', 'Noite'] ELSE ARRAY['Tarde'] END;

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
        (CASE WHEN p_horas = 24 THEN (v_hoje + 1) + time '07:00' ELSE v_hoje + time '19:00' END)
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

    -- A Manhã passa a fazer parte do plantão: valor zero até o fim (o atraso dela fica gravado)
    UPDATE public.ponto_juju2
    SET jornada_id = v_jornada.id, aguardando_fim = true
    WHERE id = v_ponto.id;

    RETURN v_jornada;
END;
$$;

-- ------------------------------------------------------------
-- 5b) Uso interno: fechar o plantão num horário (batido agora ou aprovado pelo admin)
-- ------------------------------------------------------------
-- Para cada turno do plantão:
--   * o turno ainda não tinha começado no horário de saída: sai do nome do médico (vaga livre);
--   * senão: o valor volta, menos o desconto proporcional ao tempo que faltou no turno.
-- Troca de plantão já paga (recebedor_id): sem desconto, como no atraso.
CREATE OR REPLACE FUNCTION public.fn_jornada_fechar(p_jornada_id bigint, p_fim timestamp with time zone, p_origem text)
RETURNS public.ponto_jornada
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_jornada public.ponto_jornada;
    v_limite timestamp with time zone;
    v_ponto record;
    v_turno text;
    v_inicio timestamp with time zone;
    v_fim_turno timestamp with time zone;
    v_duracao integer;
    v_minutos integer;
    v_cheio numeric;
    v_desconto numeric;
    v_total_desconto numeric := 0;
BEGIN
    SELECT * INTO v_jornada FROM public.ponto_jornada WHERE id = p_jornada_id FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Plantão não encontrado.' USING ERRCODE = 'PT400';
    END IF;

    IF v_jornada.fim_em IS NOT NULL THEN
        RAISE EXCEPTION 'O fim deste plantão já foi registrado.' USING ERRCODE = 'PT400';
    END IF;

    -- Saída depois do fim previsto não ganha nada a mais: conta como saída no horário
    v_limite := LEAST(p_fim, v_jornada.fim_previsto);

    FOR v_ponto IN
        SELECT id, turno, recebedor_id
        FROM public.ponto_juju2
        WHERE jornada_id = p_jornada_id
          AND falta IS DISTINCT FROM 'Sim'
        ORDER BY id
    LOOP
        v_turno := public.fn_turno_curto(v_ponto.turno);
        v_inicio := (v_jornada.data_dia + CASE v_turno
                        WHEN 'Manhã' THEN time '07:00'
                        WHEN 'Tarde' THEN time '13:00'
                        ELSE time '19:00'
                     END) AT TIME ZONE 'America/Sao_Paulo';
        v_duracao := CASE WHEN v_turno = 'Noite' THEN 720 ELSE 360 END;
        v_fim_turno := v_inicio + make_interval(mins => v_duracao);

        IF v_limite <= v_inicio THEN
            DELETE FROM public.ponto_juju2 WHERE id = v_ponto.id;
        ELSE
            -- Os gatilhos recalculam o valor cheio, menos o desconto do atraso
            UPDATE public.ponto_juju2 SET aguardando_fim = false WHERE id = v_ponto.id;

            v_minutos := GREATEST(floor(extract(epoch FROM v_fim_turno - v_limite) / 60)::integer, 0);

            IF v_minutos > 0 AND v_ponto.recebedor_id IS NULL THEN
                SELECT valor_plantao + COALESCE(desconto_atraso, 0) INTO v_cheio
                FROM public.ponto_juju2 WHERE id = v_ponto.id;

                v_desconto := round(COALESCE(v_cheio, 0) * LEAST(v_minutos, v_duracao) / v_duracao, 2);

                UPDATE public.ponto_juju2
                SET minutos_saida = v_minutos, desconto_saida = v_desconto
                WHERE id = v_ponto.id;

                v_total_desconto := v_total_desconto + v_desconto;
            END IF;
        END IF;
    END LOOP;

    -- Algum turno que o admin transformou em falta: sai da espera também
    UPDATE public.ponto_juju2 SET aguardando_fim = false
    WHERE jornada_id = p_jornada_id AND aguardando_fim;

    UPDATE public.ponto_jornada
    SET fim_em = p_fim,
        fim_origem = p_origem,
        minutos_antecipados = GREATEST(floor(extract(epoch FROM v_jornada.fim_previsto - v_limite) / 60)::integer, 0),
        desconto_saida = v_total_desconto
    WHERE id = p_jornada_id
    RETURNING * INTO v_jornada;

    RETURN v_jornada;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_jornada_fechar(bigint, timestamp with time zone, text) FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------------------
-- 5c) Médico: bater o fim do plantão
-- ------------------------------------------------------------
-- O GPS não é obrigatório (GPS_OBRIGATORIO = false no app): a posição só fica registrada.
-- Ao mudar o local ou o prazo, mudar também LOCAL_PONTO em constants.ts e
-- PRAZO_BATER_FIM_HORAS em src/services/jornadaService.ts
CREATE OR REPLACE FUNCTION public.encerrar_jornada(
  p_jornada_id bigint,
  p_latitude double precision,
  p_longitude double precision,
  p_precisao_metros double precision,
  p_sem_gps text
)
RETURNS public.ponto_jornada
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    c_prazo CONSTANT interval := interval '2 hours';
    c_latitude CONSTANT double precision := -2.53614;
    c_longitude CONSTANT double precision := -44.297487;
    v_user_id uuid := auth.uid();
    v_jornada public.ponto_jornada;
    v_distancia double precision;
    v_com_gps boolean := p_latitude IS NOT NULL AND p_longitude IS NOT NULL;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Faça login novamente.' USING ERRCODE = 'PT400';
    END IF;

    SELECT * INTO v_jornada FROM public.ponto_jornada WHERE id = p_jornada_id AND user_id = v_user_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Plantão não encontrado.' USING ERRCODE = 'PT400';
    END IF;

    IF v_jornada.fim_em IS NOT NULL THEN
        RAISE EXCEPTION 'O fim deste plantão já foi batido.' USING ERRCODE = 'PT400';
    END IF;

    IF now() > v_jornada.fim_previsto + c_prazo THEN
        RAISE EXCEPTION 'O prazo para bater o fim acabou. Toque em "Esqueci de bater o fim" para pedir à administração.' USING ERRCODE = 'PT400';
    END IF;

    IF v_com_gps THEN
        v_distancia := 2 * 6371000 * asin(sqrt(
            power(sin(radians(p_latitude - c_latitude) / 2), 2) +
            cos(radians(c_latitude)) * cos(radians(p_latitude)) *
            power(sin(radians(p_longitude - c_longitude) / 2), 2)
        ));
    END IF;

    PERFORM public.fn_jornada_fechar(p_jornada_id, now(), 'batido');

    UPDATE public.ponto_jornada
    SET fim_latitude = CASE WHEN v_com_gps THEN p_latitude END,
        fim_longitude = CASE WHEN v_com_gps THEN p_longitude END,
        fim_precisao_metros = CASE WHEN v_com_gps THEN p_precisao_metros END,
        fim_distancia_metros = v_distancia,
        fim_sem_gps = CASE WHEN NOT v_com_gps
                           THEN left(COALESCE(NULLIF(btrim(p_sem_gps), ''), 'Sem localização'), 300)
                      END
    WHERE id = p_jornada_id
    RETURNING * INTO v_jornada;

    RETURN v_jornada;
END;
$$;

-- ------------------------------------------------------------
-- 5d) Médico: "Esqueci de bater o fim" (plantão pendente)
-- ------------------------------------------------------------
-- Só depois do prazo de bater pelo app. Sem prazo para pedir: o plantão fica pendente até regularizar.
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

    -- O horário é o primeiro depois das 07:00 do dia do plantão (no de 24h, 06:30 é a manhã seguinte)
    v_fim := (v_jornada.data_dia + p_horario) AT TIME ZONE 'America/Sao_Paulo';
    IF v_fim <= (v_jornada.data_dia + time '07:00') AT TIME ZONE 'America/Sao_Paulo' THEN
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
    VALUES ('fim', v_user_id, v_jornada.data_dia, 'Manhã', v_jornada.setor_id, p_horario, v_motivo, v_jornada.id, v_fim)
    RETURNING * INTO v_pedido;

    RETURN v_pedido;
END;
$$;

-- ------------------------------------------------------------
-- 5e) Admin: aprovar ou recusar (versão de adicionar_pedidos_ponto.sql + o tipo 'fim')
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.decidir_pedido(p_pedido_id bigint, p_aprovar boolean, p_observacao text)
RETURNS public.ponto_pedido
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_pedido public.ponto_pedido;
    v_ponto_id bigint;
BEGIN
    IF v_user_id IS NULL OR NOT public.is_admin_user() THEN
        RAISE EXCEPTION 'Só o administrador pode decidir os pedidos.' USING ERRCODE = 'PT400';
    END IF;

    IF p_aprovar IS NULL THEN
        RAISE EXCEPTION 'Escolha aprovar ou recusar.' USING ERRCODE = 'PT400';
    END IF;

    SELECT * INTO v_pedido FROM public.ponto_pedido WHERE id = p_pedido_id FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Pedido não encontrado.' USING ERRCODE = 'PT400';
    END IF;

    IF v_pedido.status <> 'pendente' THEN
        RAISE EXCEPTION 'Este pedido já foi decidido.' USING ERRCODE = 'PT400';
    END IF;

    IF v_pedido.user_id = v_user_id THEN
        RAISE EXCEPTION 'Ninguém pode decidir o próprio pedido.' USING ERRCODE = 'PT400';
    END IF;

    IF p_aprovar AND v_pedido.tipo = 'atraso' THEN
        IF v_pedido.ponto_id IS NULL OR NOT EXISTS (SELECT 1 FROM public.ponto_juju2 WHERE id = v_pedido.ponto_id) THEN
            RAISE EXCEPTION 'O ponto deste pedido foi apagado.' USING ERRCODE = 'PT400';
        END IF;

        -- Os triggers recalculam o valor cheio e não descontam nada
        UPDATE public.ponto_juju2 SET desconto_atraso = 0 WHERE id = v_pedido.ponto_id;
        v_ponto_id := v_pedido.ponto_id;

    -- NOVO: fim do plantão de 12h/24h no horário informado pelo médico
    ELSIF p_aprovar AND v_pedido.tipo = 'fim' THEN
        IF v_pedido.jornada_id IS NULL OR v_pedido.fim_em IS NULL THEN
            RAISE EXCEPTION 'O plantão deste pedido foi apagado.' USING ERRCODE = 'PT400';
        END IF;

        PERFORM public.fn_jornada_fechar(v_pedido.jornada_id, v_pedido.fim_em, 'pedido');

    ELSIF p_aprovar THEN
        IF EXISTS (
            SELECT 1 FROM public.ponto_juju2
            WHERE user_id = v_pedido.user_id
              AND data_dia = v_pedido.data_dia
              AND public.fn_turno_curto(turno) = v_pedido.turno
              AND falta IS DISTINCT FROM 'Sim'
        ) THEN
            RAISE EXCEPTION 'O médico já tem ponto neste turno. Recuse o pedido.' USING ERRCODE = 'PT400';
        END IF;

        -- Avisa o trigger do atraso: entra sem horário e sem desconto (só nesta transação)
        PERFORM set_config('ponto.pedido_aprovado', 'sim', true);

        -- Se um colega registrou falta para o médico, a falta vira presença.
        -- created_by passa a ser o médico: o colega não pode mais apagar o ponto.
        SELECT id INTO v_ponto_id
        FROM public.ponto_juju2
        WHERE user_id = v_pedido.user_id
          AND data_dia = v_pedido.data_dia
          AND public.fn_turno_curto(turno) = v_pedido.turno
          AND falta = 'Sim'
        ORDER BY id
        LIMIT 1;

        IF v_ponto_id IS NOT NULL THEN
            UPDATE public.ponto_juju2
            SET falta = NULL, turno_preenchido = true, created_by = v_pedido.user_id
            WHERE id = v_ponto_id;
        ELSE
            -- "data" ao meio-dia UTC, como o app sempre enviou (o trigger deriva data_dia dela)
            INSERT INTO public.ponto_juju2 (user_id, created_by, data, data_dia, turno, setor_id, falta, turno_preenchido)
            VALUES (v_pedido.user_id, v_pedido.user_id, (v_pedido.data_dia + time '12:00') AT TIME ZONE 'UTC',
                    v_pedido.data_dia, v_pedido.turno, v_pedido.setor_id, NULL, true)
            RETURNING id INTO v_ponto_id;
        END IF;

        PERFORM set_config('ponto.pedido_aprovado', '', true);
    END IF;

    UPDATE public.ponto_pedido
    SET status = CASE WHEN p_aprovar THEN 'aprovado' ELSE 'recusado' END,
        decidido_por = v_user_id,
        decidido_em = now(),
        observacao = NULLIF(btrim(COALESCE(p_observacao, '')), ''),
        ponto_id = COALESCE(v_ponto_id, ponto_id)
    WHERE id = p_pedido_id
    RETURNING * INTO v_pedido;

    RETURN v_pedido;
END;
$$;

REVOKE ALL ON FUNCTION public.abrir_jornada(bigint, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.encerrar_jornada(bigint, double precision, double precision, double precision, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.pedir_fim_esquecido(bigint, time, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.decidir_pedido(bigint, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.abrir_jornada(bigint, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.encerrar_jornada(bigint, double precision, double precision, double precision, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pedir_fim_esquecido(bigint, time, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.decidir_pedido(bigint, boolean, text) TO authenticated;

COMMIT;

-- Confirmação: se aparecer esta linha no resultado, deu certo. "pontos" deve ser igual ao de antes.
SELECT 'Plantão de 12h/24h liberado' AS resultado,
       (SELECT count(*) FROM public.ponto_juju2) AS pontos,
       (SELECT count(*) FROM public.ponto_juju2 WHERE aguardando_fim) AS aguardando_fim_deve_ser_zero,
       (SELECT string_agg(tgname, ', ' ORDER BY tgname)
          FROM pg_trigger
         WHERE tgrelid = 'public.ponto_juju2'::regclass AND NOT tgisinternal) AS gatilhos;

-- ============================================================
-- TESTE DEPOIS DE PUBLICAR O SITE (pelo app, no celular):
--   [ ] Manhã > Bater Ponto > "Só a Manhã"            -> igual a hoje
--   [ ] Manhã > Bater Ponto > "12 horas"              -> Manhã e Tarde no seu nome; aviso "Bater o fim"
--   [ ] Bater o fim antes das 19h                     -> desconto proporcional no valor da Tarde
--   [ ] Tarde com as vagas cheias > escolher 12 horas -> bloqueado, com aviso
--   [ ] Médico tenta apagar a Tarde do plantão         -> recusado
--   [ ] Não bater o fim até 2h depois                 -> "Esqueci de bater o fim" no aviso do plantão;
--                                                        admin aprova em Pedidos
--
-- VER OS PLANTÕES DE 12h/24h (SQL Editor):
--   SELECT j.id, j.data_dia, j.horas, COALESCE(m.medico, u.nome) AS medico,
--          j.fim_previsto AT TIME ZONE 'America/Sao_Paulo' AS fim_previsto,
--          j.fim_em AT TIME ZONE 'America/Sao_Paulo' AS fim, j.fim_origem,
--          j.minutos_antecipados, j.desconto_saida, round(j.fim_distancia_metros) AS distancia_m, j.fim_sem_gps
--   FROM public.ponto_jornada j
--   LEFT JOIN public.medicos_juju m ON m.user_id = j.user_id
--   LEFT JOIN public.usuarios u ON u.user_id = j.user_id
--   ORDER BY j.data_dia DESC, j.id DESC;
--
-- PARA DESFAZER (antes, encerre ou apague os plantões abertos: os turnos deles estão com valor zero):
--   1. Rode de novo sql/estender_regularizacao_04_12.sql só o item 1 (gatilho do atraso antigo)
--      e sql/adicionar_pedidos_ponto.sql só o item 3 (decidir_pedido antigo).
--   2. DROP TRIGGER IF EXISTS trg_ponto_jornada_proteger ON public.ponto_juju2;
--      DROP TRIGGER IF EXISTS trg_ponto_jornada_limpar ON public.ponto_juju2;
--      DROP FUNCTION IF EXISTS public.abrir_jornada(bigint, integer);
--      DROP FUNCTION IF EXISTS public.encerrar_jornada(bigint, double precision, double precision, double precision, text);
--      DROP FUNCTION IF EXISTS public.pedir_fim_esquecido(bigint, time, text);
--      (as colunas e a tabela ponto_jornada podem ficar: sem as funções, ninguém grava nelas)
-- ============================================================
