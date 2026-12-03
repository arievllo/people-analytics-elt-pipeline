/* ============================================================================
   Camada: MART (Consumo Analítico / BI)
   Modelo: mart.mart_absenteismo_diario
   Origens:
     - stg.stg_espelho_ponto
     - stg.stg_colaboradores (auto-junção para resolver nome do gestor)
   Objetivo:
     - Entregar a tabela fato diária otimizada para o Looker Studio.
     - Particionar por data_registro e clusterizar por departamento/colaborador
       para acelerar filtros temporais e organizacionais com baixo scan.
     - Alimentar séries temporais mensais e o mapa de calor de emendas (Seg/Sex).
============================================================================ */


CREATE OR REPLACE TABLE `mart.mart_absenteismo_diario`
PARTITION BY data_registro
CLUSTER BY departamento, id_colaborador AS
SELECT
  p.data_registro,
  FORMAT_DATE('%Y-%m', p.data_registro) AS ano_mes, -- Eixo temporal para evolução mensal no BI
  p.inicio_semana,
  p.dia_semana_bq,
  p.dia_semana_nome,
  p.id_colaborador,
  p.nome,
  p.cargo,
  p.departamento,
  p.id_gestor,

  -- Enriquece o ID do gestor com o nome legível (cobre o time de TI sem gestor definido)
  COALESCE(g.nome, 'Sem Gestor Definido') AS nome_gestor,
  p.id_escala,
  p.jornada_esperada_horas,
  p.horas_trabalhadas,
  p.flag_dsr,
  p.codigo_abono,
  p.status_dia,
  p.is_falta_injustificada,
  p.is_falta_abonada,
  p.is_atraso_gt_10min,
  p.is_emenda_seg_sex,
  p.horas_faltadas_injustificadas,

  -- Custo direto das horas não trabalhadas no dia (sem o reflexo do DSR, apurado na semana)
  ROUND(p.salario_mensal / p.divisor_folha, 4) AS valor_hora,
  ROUND(p.horas_faltadas_injustificadas * (p.salario_mensal / p.divisor_folha), 2) AS custo_horas_faltadas
FROM `stg.stg_espelho_ponto` p
LEFT JOIN `stg.stg_colaboradores` g
  ON p.id_gestor = g.id_colaborador;