-- ============================================================
-- BATER O PONTO EM DATA QUE JÁ PASSOU: SÓ PARA QUEM ESTÁ AUTORIZADO
-- (rode DEPOIS de adicionar_ponto_sem_gps.sql, ajustar_pedido_um_por_plantao.sql e plantao_sem_bater_fim.sql)
-- ============================================================
-- PEDIDO DA NOEMI (14/12/2026): a Dra. Lélia pode bater o ponto dela em qualquer data que já passou.
--
-- A REGRA:
--   * Só quem está na tabela ponto_data_livre. Hoje: só a Dra. Lélia. Ser admin não basta.
--   * Só o próprio ponto, em qualquer dia antes de hoje. Hoje continua pela regra normal; futuro, nunca.
--   * Entra sem horário, sem GPS, sem atraso e com o valor cheio, igual a um "Esqueci de bater" aprovado.
--   * Fica marcado em ponto_sem_gps como "Lançado depois em DD/MM/AAAA" (tela Localização do admin).
--
-- O QUE ESTE ARQUIVO FAZ (não apaga nem altera nenhum ponto, nem troca nenhum gatilho):
--   1. Cria a tabela ponto_data_livre. Pelo app ninguém consegue se incluir nela.
--   2. Autoriza a Dra. Lélia. Se não achar exatamente 1 admin com o e-mail dela, nada é aplicado.
--   3. Cria a função registrar_presenca_passada.
--
-- Pode ser rodado mais de uma vez. Roda numa transação: se algo falhar, nada é aplicado.
-- ============================================================

BEGIN;

-- 1) Quem pode
CREATE TABLE IF NOT EXISTS public.ponto_data_livre (
  user_id uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  liberado_em timestamp with time zone NOT NULL DEFAULT now()
);

ALTER TABLE public.ponto_data_livre ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ponto_data_livre FROM anon, authenticated;
GRANT SELECT ON public.ponto_data_livre TO authenticated;

DROP POLICY IF EXISTS "Cada um vê só a própria liberação" ON public.ponto_data_livre;
CREATE POLICY "Cada um vê só a própria liberação"
  ON public.ponto_data_livre FOR SELECT TO authenticated
  USING (user_id = (select auth.uid()));

-- 2) Dra. Lélia. Guarda o user_id: o e-mail de "usuarios" pode ser editado, por isso só serve para achar agora.
DO $$
DECLARE
    v_ids uuid[];
BEGIN
    SELECT array_agg(DISTINCT user_id) INTO v_ids
    FROM public.usuarios
    WHERE lower(btrim(email)) = 'leliamachadobraga@gmail.com'
      AND role = 'admin'
      AND user_id IS NOT NULL;

    IF COALESCE(array_length(v_ids, 1), 0) <> 1 THEN
        RAISE EXCEPTION 'Esperava achar 1 cadastro de admin da Dra. Lélia e achei %. Nada foi alterado.',
            COALESCE(array_length(v_ids, 1), 0);
    END IF;

    INSERT INTO public.ponto_data_livre (user_id) VALUES (v_ids[1])
    ON CONFLICT (user_id) DO NOTHING;
END;
$$;

-- 3) Bater o próprio ponto em data passada
CREATE OR REPLACE FUNCTION public.registrar_presenca_passada(p_data_dia date, p_turno text, p_setor_id bigint)
RETURNS public.ponto_juju2
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
    v_ponto public.ponto_juju2;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Faça login novamente.' USING ERRCODE = 'PT400';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.ponto_data_livre WHERE user_id = v_user_id) THEN
        RAISE EXCEPTION 'O ponto só pode ser batido na data de hoje.' USING ERRCODE = 'PT400';
    END IF;

    IF p_data_dia IS NULL OR p_data_dia >= v_hoje THEN
        RAISE EXCEPTION 'Escolha uma data que já passou.' USING ERRCODE = 'PT400';
    END IF;

    IF p_turno IS NULL OR p_turno NOT IN ('Manhã', 'Tarde', 'Noite')
       OR NOT EXISTS (SELECT 1 FROM public.setor_juju WHERE id = p_setor_id) THEN
        RAISE EXCEPTION 'Turno ou setor inválido.' USING ERRCODE = 'PT400';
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

COMMIT;

-- Confirmação: tem que aparecer só o nome da Dra. Lélia.
SELECT 'Data passada liberada' AS resultado,
       (SELECT string_agg(DISTINCT u.nome, ', ')
          FROM public.ponto_data_livre d JOIN public.usuarios u ON u.user_id = d.user_id) AS liberado_para,
       (SELECT count(*) FROM public.ponto_juju2) AS pontos;

-- ============================================================
-- VER O QUE FOI LANÇADO DEPOIS:
--   SELECT u.nome, p.data_dia, p.turno, p.valor_plantao, s.motivo
--   FROM public.ponto_sem_gps s
--   JOIN public.ponto_juju2 p ON p.id = s.ponto_id
--   LEFT JOIN public.usuarios u ON u.user_id = s.user_id
--   WHERE s.motivo LIKE 'Lançado depois em%'
--   ORDER BY s.registrado_em DESC;
--
-- PARA TIRAR A LIBERAÇÃO (na hora, sem publicar o app; os pontos já lançados ficam):
--   DELETE FROM public.ponto_data_livre;
-- ============================================================
