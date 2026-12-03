CREATE OR REPLACE TABLE `stg.stg_colaboradores` AS
WITH template_ref AS (
  SELECT DISTINCT
    TRIM(ID_Colaborador) AS id_colaborador,
    TRIM(Nome) AS nome_template
  FROM `raw.template_acoes_disciplinares`
),

limpeza_inicial AS (
  SELECT
    TRIM(c.id_colaborador) AS id_colaborador,
    TRIM(c.nome) AS nome,
    TRIM(c.cargo) AS cargo,
    TRIM(c.departamento) AS departamento,
    NULLIF(TRIM(c.salario_mensal), 'NULL') AS salario_raw,
    NULLIF(TRIM(c.id_escala), 'NULL') AS id_escala_raw,
    COALESCE(
      SAFE.PARSE_DATE('%d/%m/%Y', TRIM(c.data_admissao)),
      SAFE.PARSE_DATE('%Y-%m-%d', TRIM(c.data_admissao))
    ) AS data_admissao,
    COALESCE(
      SAFE.PARSE_DATE('%d/%m/%Y', NULLIF(TRIM(c.data_desligamento), 'NULL')),
      SAFE.PARSE_DATE('%Y-%m-%d', NULLIF(TRIM(c.data_desligamento), 'NULL'))
    ) AS data_desligamento,
    NULLIF(TRIM(c.id_gestor), 'NULL') AS id_gestor,
    CASE WHEN TRIM(c.nome) = t.nome_template THEN 1 ELSE 2 END AS prioridade_dedup
  FROM `raw.base_colaboradores` c
  LEFT JOIN template_ref t
    ON TRIM(c.id_colaborador) = t.id_colaborador
),

deduplicados AS (
  SELECT * EXCEPT(prioridade_dedup, rn)
  FROM (
    SELECT
      *,
      ROW_NUMBER() OVER (
        PARTITION BY id_colaborador
        ORDER BY prioridade_dedup ASC, data_admissao ASC
      ) AS rn
    FROM limpeza_inicial
  )
  WHERE rn = 1
    AND (data_desligamento IS NULL OR data_desligamento >= DATE '2025-06-01')
),

ponto_datas AS (
  SELECT
    TRIM(id_colaborador) AS id_colaborador,
    COALESCE(
      SAFE.PARSE_DATE('%d/%m/%Y', TRIM(data_registro)),
      SAFE.PARSE_DATE('%Y-%m-%d', TRIM(data_registro))
    ) AS dt_reg,
    SAFE_CAST(REPLACE(TRIM(jornada_esperada_horas), ',', '.') AS FLOAT64) AS jor_esp
  FROM `raw.espelho_ponto_marcaoes`
),

escala_inferida_ponto AS (
  SELECT
    id_colaborador,
    CASE
      WHEN MAX(CASE WHEN EXTRACT(DAYOFWEEK FROM dt_reg) = 7 AND jor_esp = 4.4 THEN 1 ELSE 0 END) = 1
        THEN 'ESC_44H'
      WHEN MAX(CASE WHEN EXTRACT(DAYOFWEEK FROM dt_reg) = 2 AND jor_esp = 0.0 THEN 1 ELSE 0 END) = 1
        THEN 'ESC_36H_NOT'
      ELSE 'ESC_40H'
    END AS id_escala_inferida
  FROM ponto_datas
  GROUP BY 1
),

salarios_parseados AS (
  SELECT
    d.id_colaborador,
    d.nome,
    d.cargo,
    d.departamento,
    d.salario_raw,
    CASE
      WHEN d.salario_raw IS NULL OR LOWER(d.salario_raw) = 'a combinar' THEN NULL
      -- Formato brasileiro com vírgula decimal: "R$ 2.721,03" ou "2301,08"
      WHEN STRPOS(TRIM(REPLACE(d.salario_raw, 'R$', '')), ',') > 0 THEN
        SAFE_CAST(
          REPLACE(REPLACE(TRIM(REPLACE(d.salario_raw, 'R$', '')), '.', ''), ',', '.')
          AS FLOAT64
        )
      -- Ponto usado como separador de milhar exato (3 casas decimais): "5.036" ou "2.400"
      WHEN REGEXP_CONTAINS(TRIM(REPLACE(d.salario_raw, 'R$', '')), r'^\d+\.\d{3}$') THEN
        SAFE_CAST(
          REPLACE(TRIM(REPLACE(d.salario_raw, 'R$', '')), '.', '')
          AS FLOAT64
        )
      -- Formato decimal padrão ou inteiro: "2589.9", "R$5614", "5585"
      ELSE
        SAFE_CAST(TRIM(REPLACE(d.salario_raw, 'R$', '')) AS FLOAT64)
    END AS salario_declarado,
    COALESCE(d.id_escala_raw, e.id_escala_inferida) AS id_escala,
    d.data_admissao,
    d.data_desligamento,
    d.id_gestor
  FROM deduplicados d
  LEFT JOIN escala_inferida_ponto e
    ON d.id_colaborador = e.id_colaborador
),

medianas AS (
  SELECT
    *,
    PERCENTILE_CONT(salario_declarado, 0.5) OVER (PARTITION BY cargo) AS mediana_cargo,
    PERCENTILE_CONT(salario_declarado, 0.5) OVER (PARTITION BY departamento) AS mediana_depto
  FROM salarios_parseados
)

SELECT
  id_colaborador,
  nome,
  cargo,
  departamento,
  salario_raw,
  salario_declarado,
  ROUND(COALESCE(salario_declarado, mediana_cargo, mediana_depto), 2) AS salario_mensal,
  CASE
    WHEN salario_declarado IS NOT NULL THEN 'Declarado'
    ELSE 'Imputado (Mediana Cargo)'
  END AS origem_salario,
  id_escala,
  data_admissao,
  data_desligamento,
  COALESCE(id_gestor, 'SEM_GESTOR') AS id_gestor
FROM medianas;