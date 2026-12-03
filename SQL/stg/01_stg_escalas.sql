CREATE OR REPLACE TABLE `stg.stg_escalas` AS
SELECT
  TRIM(id_escala) AS id_escala,
  TRIM(descricao) AS descricao,
  TRIM(dias_trabalho) AS dias_trabalho,
  TRIM(dia_dsr) AS dia_dsr,
  SAFE_CAST(REPLACE(TRIM(horas_diarias), ',', '.') AS FLOAT64) AS horas_diarias,
  SAFE_CAST(REPLACE(TRIM(horas_sabado), ',', '.') AS FLOAT64) AS horas_sabado,
  SAFE_CAST(TRIM(divisor_folha) AS INT64) AS divisor_folha,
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
