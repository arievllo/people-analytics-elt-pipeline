/* ============================================================================
   Camada: STG (Staging)
   Modelo: stg.stg_escalas
   Origem: raw.escalas
   Objetivo:
     - Tipar e higienizar a tabela dimensional de jornadas de trabalho.
     - Tratar separadores decimais vindos do Google Sheets em locale PT-BR.
     - Derivar a carga horária semanal exata (jornada_semanal_horas) usada na
       camada mart para calcular o valor unitário do DSR (jornada / 6 dias).
============================================================================ */

CREATE OR REPLACE TABLE `stg.stg_escalas` AS
SELECT
  TRIM(id_escala) AS id_escala,
  TRIM(descricao) AS descricao,
  TRIM(dias_trabalho) AS dias_trabalho,
  TRIM(dia_dsr) AS dia_dsr,

  -- Normaliza vírgula decimal (ex.: "8,8") antes do cast para FLOAT64
  SAFE_CAST(REPLACE(TRIM(horas_diarias), ',', '.') AS FLOAT64) AS horas_diarias,
  SAFE_CAST(REPLACE(TRIM(horas_sabado), ',', '.') AS FLOAT64) AS horas_sabado,
  SAFE_CAST(TRIM(divisor_folha) AS INT64) AS divisor_folha,

  -- Carga horária semanal padrão por escala (base para cálculo do DSR na mart)
  CASE TRIM(id_escala)
    WHEN 'ESC_44H' THEN 44.0
    WHEN 'ESC_40H' THEN 40.0
    WHEN 'ESC_36H_NOT' THEN 36.0
    WHEN 'ESC_12x36' THEN 44.0
    ELSE (SAFE_CAST(REPLACE(TRIM(horas_diarias), ',', '.') AS FLOAT64) * 5)
       + SAFE_CAST(REPLACE(TRIM(horas_sabado), ',', '.') AS FLOAT64)
  END AS jornada_semanal_horas
FROM `raw.escalas`
WHERE TRIM(id_escala) != '';
