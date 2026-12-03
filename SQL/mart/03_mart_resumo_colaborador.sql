/* ============================================================================
   Camada: MART (Consumo Analítico / BI & Reverse ETL)
   Modelo: mart.mart_resumo_colaborador
   Origens:
     - stg.stg_colaboradores
     - stg.stg_escalas
     - mart.mart_dsr_semanal
     - stg.stg_espelho_ponto
   Objetivo:
     - Consolidar os indicadores trimestrais (Jun–Ago/2025) na granularidade de
       1 linha por colaborador ativo (40 registros).
     - Calcular o desconto total em folha (horas faltadas + DSRs perdidos).
     - Aplicar a Política de Consequências (régua disciplinar) para alimentar o
       dashboard executivo e o script de Reverse ETL no Google Sheets.
============================================================================ */

CREATE OR REPLACE TABLE `mart.mart_resumo_colaborador` AS

-- 1. Agrega totais de faltas, DSRs perdidos e maior sequência consecutiva de perda
WITH consolidado_semanal AS (
  SELECT
    id_colaborador,
    SUM(faltas_injustificadas_semana) AS total_faltas_injustificadas,
    SUM(faltas_abonadas_semana) AS total_faltas_abonadas,
    SUM(atrasos_gt_10min_semana) AS total_atrasos_gt_10min,
    SUM(horas_faltadas_semana) AS total_horas_faltadas_injustificadas,
    SUM(perdeu_dsr_semana) AS total_dsr_perdido,
    MAX(tamanho_sequencia_dsr_perdido) AS max_dsr_perdidos_consecutivos
  FROM `mart.mart_dsr_semanal`
  GROUP BY id_colaborador
),

-- 2. Contabiliza ocorrências de emenda (faltas injustificadas às segundas e sextas)
emendas AS (
  SELECT
    id_colaborador,
    SUM(CASE WHEN is_emenda_seg_sex THEN 1 ELSE 0 END) AS faltas_emenda_seg_sex
  FROM `stg.stg_espelho_ponto`
  GROUP BY id_colaborador
)

SELECT
  c.id_colaborador,
  c.nome,
  c.cargo,
  c.departamento,
  c.id_gestor,
  COALESCE(g.nome, 'Sem Gestor Definido') AS nome_gestor,
  c.id_escala,
  c.origem_salario,
  c.salario_declarado,
  c.salario_mensal,
  e.divisor_folha,
  e.jornada_semanal_horas,
  COALESCE(s.total_faltas_injustificadas, 0) AS total_faltas_injustificadas,
  COALESCE(s.total_faltas_abonadas, 0) AS total_faltas_abonadas,
  COALESCE(s.total_atrasos_gt_10min, 0) AS total_atrasos_gt_10min,
  COALESCE(em.faltas_emenda_seg_sex, 0) AS faltas_emenda_seg_sex,
  ROUND(COALESCE(s.total_horas_faltadas_injustificadas, 0.0), 2) AS total_horas_faltadas_injustificadas,
  COALESCE(s.total_dsr_perdido, 0) AS total_dsr_perdido,
  COALESCE(s.max_dsr_perdidos_consecutivos, 0) AS max_dsr_perdidos_consecutivos,

  -- Decomposição financeira: valor-hora, diária de DSR e descontos acumulados no trimestre
  ROUND(c.salario_mensal / e.divisor_folha, 4) AS valor_hora,
  ROUND((c.salario_mensal / e.divisor_folha) * (e.jornada_semanal_horas / 6.0), 4) AS valor_diaria_dsr,
  ROUND(
    COALESCE(s.total_horas_faltadas_injustificadas, 0.0) * (c.salario_mensal / e.divisor_folha),
    2
  ) AS desconto_horas_faltadas,
  ROUND(
    COALESCE(s.total_dsr_perdido, 0) * ((c.salario_mensal / e.divisor_folha) * (e.jornada_semanal_horas / 6.0)),
    2
  ) AS desconto_dsr_perdido,
  ROUND(
    (COALESCE(s.total_horas_faltadas_injustificadas, 0.0) * (c.salario_mensal / e.divisor_folha))
    + (COALESCE(s.total_dsr_perdido, 0) * ((c.salario_mensal / e.divisor_folha) * (e.jornada_semanal_horas / 6.0))),
    2
  ) AS desconto_total_folha,

  -- Régua formal da Política de Consequências (Jun a Ago/2025):
  --   0 faltas                           -> Sem ação requerida
  --   1 falta                            -> Alinhamento em 1-on-1
  --   2 a 3 faltas (sem DSR consecutivo) -> Advertência Escrita
  --   >= 4 faltas OU >= 2 DSRs seguidos  -> Suspensão Disciplinar (1 a 3 dias)

  CASE
    WHEN COALESCE(s.total_faltas_injustificadas, 0) = 0
      THEN 'Sem ação requerida'
    WHEN COALESCE(s.total_faltas_injustificadas, 0) >= 4
      OR COALESCE(s.max_dsr_perdidos_consecutivos, 0) >= 2
      THEN 'Suspensão Disciplinar (1 a 3 dias)'
    WHEN COALESCE(s.total_faltas_injustificadas, 0) BETWEEN 2 AND 3
      THEN 'Advertência Escrita'
    ELSE 'Alinhamento em 1-on-1'
  END AS acao_disciplinar_recomendada,

  -- Timestamp de processamento gravado na planilha operacional pelo Reverse ETL
  CURRENT_DATETIME('America/Sao_Paulo') AS data_ultimo_processamento
FROM `stg.stg_colaboradores` c
LEFT JOIN `stg.stg_colaboradores` g
  ON c.id_gestor = g.id_colaborador
LEFT JOIN `stg.stg_escalas` e
  ON c.id_escala = e.id_escala
LEFT JOIN consolidado_semanal s
  ON c.id_colaborador = s.id_colaborador
LEFT JOIN emendas em
  ON c.id_colaborador = em.id_colaborador;