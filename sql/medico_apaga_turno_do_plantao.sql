-- ============================================================
-- PLANTÃO DE 12h/18h/24h MARCADO ERRADO: O PRÓPRIO MÉDICO APAGA O TURNO QUE NÃO VAI FAZER
-- (rode DEPOIS de plantao_sem_bater_fim.sql)
-- ============================================================
-- PEDIDO DA NOEMI (16/12/2026): médicos marcam 12h (Manhã e Tarde) sem querer e precisam
-- apagar um dos turnos para ficar só com um.
--
-- A REGRA:
--   * O médico apaga os turnos do PRÓPRIO plantão longo, como já apaga um ponto comum que bateu.
--     Turno de outro médico continua bloqueado (a regra de quem pode apagar não muda).
--   * Sobrou um turno só: ele volta a ser um ponto comum. O médico pode marcar 12h/18h/24h de novo
--     (pelo botão "Vou ficar...", se ainda estiver no horário).
--   * Plantão de troca continua protegido (só o admin apaga).
--
-- O QUE ESTE ARQUIVO FAZ (não apaga nem altera nenhum ponto):
--   1. Troca fn_ponto_jornada_proteger: o dono do ponto pode apagar.
--   2. Troca fn_ponto_jornada_limpar: com 1 turno ou nenhum, o plantão longo some
--      (o turno que sobrou fica como ponto comum, com o mesmo valor e o mesmo horário).
--
-- Pode ser rodado mais de uma vez. Roda numa transação: se algo falhar, nada é aplicado.
-- ============================================================

BEGIN;

-- 1) Só o dono do ponto (ou o admin) apaga um turno do plantão longo
CREATE OR REPLACE FUNCTION public.fn_ponto_jornada_proteger()
RETURNS TRIGGER AS $$
BEGIN
    IF OLD.jornada_id IS NOT NULL
       AND current_user IN ('anon', 'authenticated')
       AND OLD.user_id IS DISTINCT FROM auth.uid()
       AND NOT public.is_admin_user() THEN
        RAISE EXCEPTION 'Este turno faz parte do plantão de 12h, 18h ou 24h de outro médico.'
        USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql;

-- 2) Sobrou 1 turno (ou nenhum): o plantão longo some. A ligação é ON DELETE SET NULL,
--    então o turno que sobrou vira ponto comum sozinho.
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
          AND (SELECT count(*) FROM public.ponto_juju2 p WHERE p.jornada_id = OLD.jornada_id) <= 1;
    END IF;
    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_ponto_jornada_limpar() FROM PUBLIC, anon, authenticated;

COMMIT;

-- Confirmação: se aparecer esta linha no resultado, deu certo.
SELECT 'Médico pode apagar turno do plantão longo' AS resultado,
       (SELECT count(*) FROM public.ponto_juju2) AS pontos;

-- ============================================================
-- PARA DESFAZER: rode de novo os itens 4 e 5 de sql/plantao_sem_bater_fim.sql.
-- ============================================================
