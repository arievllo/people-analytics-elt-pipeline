CREATE OR REPLACE TABLE `stg.stg_espelho_ponto` AS
WITH ponto_tipado AS (
  SELECT
    COALESCE(
      SAFE.PARSE_DATE('%d/%m/%Y', TRIM(data_registro)),
      SAFE.PARSE_DATE('%Y-%m-%d', TRIM(data_registro))
    ) AS data_registro,
    TRIM(id_colaborador) AS id_colaborador,
    SAFE_CAST(REPLACE(TRIM(jornada_esperada_horas), ',', '.') AS FLOAT64) AS jornada_esperada_horas,
    GREATEST(SAFE_CAST(REPLACE(TRIM(horas_trabalhadas), ',', '.') AS FLOAT64), 0.0) AS horas_trabalhadas,
    SAFE_CAST(TRIM(flag_dsr) AS INT64) AS flag_dsr,
    NULLIF(NULLIF(TRIM(codigo_abono), ''), 'NULL') AS codigo_abono
  FROM `raw.espelho_ponto_marcaoes`
),

ponto_dedup AS (
  SELECT * EXCEPT(rn)
  FROM (
    SELECT
      *,
      ROW_NUMBER() OVER (
        PARTITION BY id_colaborador, data_registro
        ORDER BY horas_trabalhadas DESC, codigo_abono DESC
      ) AS rn
    FROM ponto_tipado
  )
  WHERE rn = 1
),

enriquecido AS (
  SELECT
    p.data_registro,
    DATE_TRUNC(p.data_registro, WEEK(MONDAY)) AS inicio_semana,
    EXTRACT(DAYOFWEEK FROM p.data_registro) AS dia_semana_bq, -- 1=Dom, 2=Seg ... 6=Sex, 7=Sab
    CASE EXTRACT(DAYOFWEEK FROM p.data_registro)
      WHEN 1 THEN 'Domingo'
      WHEN 2 THEN 'Segunda-feira'
      WHEN 3 THEN 'Terça-feira'
      WHEN 4 THEN 'Quarta-feira'
      WHEN 5 THEN 'Quinta-feira'
      WHEN 6 THEN 'Sexta-feira'
      WHEN 7 THEN 'Sábado'
    END AS dia_semana_nome,
    p.id_colaborador,
    c.nome,
    c.cargo,
    c.departamento,
    c.id_gestor,
    c.id_escala,
    e.descricao AS descricao_escala,
    e.divisor_folha,
    e.jornada_semanal_horas,
    c.salario_declarado,
    c.salario_mensal,
    c.origem_salario,
    p.jornada_esperada_horas,
    p.horas_trabalhadas,
    p.flag_dsr,
    p.codigo_abono,
    CASE
      WHEN p.jornada_esperada_horas > 0 AND p.horas_trabalhadas = 0 AND p.codigo_abono IS NULL
        THEN 'FALTA_INJUSTIFICADA'
      WHEN p.jornada_esperada_horas > 0 AND p.horas_trabalhadas = 0 AND p.codigo_abono IS NOT NULL
        THEN 'FALTA_ABONADA'
      WHEN p.jornada_esperada_horas > 0 AND (p.jornada_esperada_horas - p.horas_trabalhadas) > (10.0 / 60.0) AND p.codigo_abono IS NULL
        THEN 'ATRASO_OU_SAIDA_ANTECIPADA'
      WHEN p.jornada_esperada_horas = 0 AND p.flag_dsr = 1
        THEN 'DSR'
      WHEN p.jornada_esperada_horas = 0 AND p.flag_dsr = 0
        THEN 'FOLGA_OU_FERIADO'
      ELSE 'TRABALHADO'
    END AS status_dia
  FROM ponto_dedup p
  INNER JOIN `stg.stg_colaboradores` c
    ON p.id_colaborador = c.id_colaborador
  LEFT JOIN `stg.stg_escalas` e
    ON c.id_escala = e.id_escala
)

SELECT
  *,
  CASE WHEN status_dia = 'FALTA_INJUSTIFICADA' THEN 1 ELSE 0 END AS is_falta_injustificada,
  CASE WHEN status_dia = 'FALTA_ABONADA' THEN 1 ELSE 0 END AS is_falta_abonada,
  CASE WHEN status_dia = 'ATRASO_OU_SAIDA_ANTECIPADA' THEN 1 ELSE 0 END AS is_atraso_gt_10min,
  CASE
    WHEN status_dia = 'FALTA_INJUSTIFICADA' AND dia_semana_bq IN (2, 6) THEN TRUE
    ELSE FALSE
  END AS is_emenda_seg_sex,
  CASE
    WHEN status_dia = 'FALTA_INJUSTIFICADA' THEN jornada_esperada_horas
    ELSE 0.0
  END AS horas_faltadas_injustificadas,
  CASE
    WHEN jornada_esperada_horas > horas_trabalhadas AND codigo_abono IS NULL
      THEN ROUND(jornada_esperada_horas - horas_trabalhadas, 2)
    ELSE 0.0
  END AS horas_nao_trabalhadas_brutas
FROM enriquecido;