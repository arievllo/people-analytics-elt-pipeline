/* ============================================================================
   Camada: MART (Consumo Analítico / BI)
   Modelo: mart.mart_dsr_semanal
   Origem: stg.stg_espelho_ponto
   Objetivo:
     - Apurar a perda do Descanso Semanal Remunerado (DSR) em ciclos semanais
       fechados de Segunda a Domingo (Lei nº 605/1949).
     - Identificar sequências de semanas consecutivas perdendo DSR via técnica
       de gaps-and-islands (critério de escalonamento para Suspensão Disciplinar).
     - Calcular o custo financeiro unitário e semanal de cada DSR perdido.
============================================================================ */

CREATE OR REPLACE TABLE `mart.mart_dsr_semanal` AS

-- 1. Consolida ocorrências por colaborador dentro de cada semana (Segunda a Domingo)
WITH apuracao_semanal AS (
  SELECT
    id_colaborador,
    ANY_VALUE(nome) AS nome,
    ANY_VALUE(departamento) AS departamento,
    ANY_VALUE(id_gestor) AS id_gestor,
    ANY_VALUE(id_escala) AS id_escala,
    ANY_VALUE(salario_declarado) AS salario_declarado,
    ANY_VALUE(salario_mensal) AS salario_mensal,
    ANY_VALUE(origem_salario) AS origem_salario,
    ANY_VALUE(divisor_folha) AS divisor_folha,
    ANY_VALUE(jornada_semanal_horas) AS jornada_semanal_horas,
    inicio_semana,
    SUM(is_falta_injustificada) AS faltas_injustificadas_semana,
    SUM(is_falta_abonada) AS faltas_abonadas_semana,
    SUM(is_atraso_gt_10min) AS atrasos_gt_10min_semana,
    SUM(horas_faltadas_injustificadas) AS horas_faltadas_semana,

    -- Basta 1 falta integral injustificada na semana para acarretar a perda do DSR
    CASE WHEN SUM(is_falta_injustificada) > 0 THEN 1 ELSE 0 END AS perdeu_dsr_semana
  FROM `stg.stg_espelho_ponto`
  GROUP BY id_colaborador, inicio_semana
),

-- 2. Gaps-and-islands: subtrai o índice sequencial do deslocamento em semanas
--    Semanas consecutivas com mesmo status geram o mesmo identificador (grp_consecutivo)
ilhas_dsr AS (
  SELECT
    *,
    DATE_DIFF(inicio_semana, DATE '2025-05-26', WEEK)
      - ROW_NUMBER() OVER (
          PARTITION BY id_colaborador, perdeu_dsr_semana
          ORDER BY inicio_semana
        ) AS grp_consecutivo
  FROM apuracao_semanal
)

SELECT
  id_colaborador,
  nome,
  departamento,
  id_gestor,
  id_escala,
  inicio_semana,
  faltas_injustificadas_semana,
  faltas_abonadas_semana,
  atrasos_gt_10min_semana,
  horas_faltadas_semana,
  perdeu_dsr_semana,

  -- Tamanho da sequência ininterrupta de semanas perdendo DSR (streak)
  CASE
    WHEN perdeu_dsr_semana = 1 THEN
      COUNT(*) OVER (PARTITION BY id_colaborador, perdeu_dsr_semana, grp_consecutivo)
    ELSE 0
  END AS tamanho_sequencia_dsr_perdido,

  -- Fórmula trabalhista: Valor DSR = Valor Hora * (Jornada Semanal / 6 dias úteis)
  ROUND(salario_mensal / divisor_folha, 4) AS valor_hora,
  ROUND((salario_mensal / divisor_folha) * (jornada_semanal_horas / 6.0), 4) AS valor_diaria_dsr,
  ROUND(
    perdeu_dsr_semana * ((salario_mensal / divisor_folha) * (jornada_semanal_horas / 6.0)),
    2
  ) AS custo_dsr_perdido_semana
FROM ilhas_dsr;