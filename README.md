# Pipeline ELT & Reverse ETL — Gestão de Absenteísmo e Impacto em Folha

Solução ponta a ponta de Engenharia de Dados e Business Intelligence construída para auditar a assiduidade operacional (Junho a Agosto/2025), mensurar o impacto financeiro de faltas e perda de Descanso Semanal Remunerado (DSR) e automatizar a aplicação da Política de Consequências diretamente na planilha operacional dos gestores.

---

## 1. Arquitetura e Mapas Mentais da Aplicação

### 1.1. Fluxo Ponta a Ponta (Arquitetura Medallion + Reverse ETL)

```mermaid
flowchart LR
    subgraph Fontes["1. Fontes Operacionais (Google Sheets)"]
        S1["base_colaboradores<br/>(Cadastro & Salários)"]
        S2["escalas<br/>(Jornadas & Divisores)"]
        S3["espelho_ponto_marcaoes<br/>(Batidas Diárias)"]
        S4["acoes_disciplinares<br/>(Template Oficial RH)"]
    end

    subgraph Ingest["2. Extração & Carga (Python)"]
        P1["src/01_ingest_raw.py<br/>Extração textual + Metadados<br/>Carga idempotente (WRITE_TRUNCATE)"]
    end

    subgraph DW["3. Data Warehouse (BigQuery — Medallion)"]
        RAW[("Camada RAW<br/>4 tabelas 100% STRING")]
        STG[("Camada STG<br/>Limpeza, Tipagem e Dedup")]
        MART[("Camada MART<br/>DSR Semanal, Custos e Régua")]
        RAW --> STG --> MART
    end

    subgraph Entrega["4. Consumo Analítico & Operacional"]
        BI["Looker Studio<br/>Dashboard Executivo (3 Páginas)"]
        P3["src/03_reverse_etl_sheets.py<br/>Batch Update por ID_Colaborador"]
        S4_OUT["acoes_disciplinares<br/>Colunas E:H atualizadas<br/>(Notas manuais intactas)"]
    end

    S1 & S2 & S3 & S4 --> P1 --> RAW
    MART --> BI
    MART --> P3 --> S4_OUT
```

---

### 1.2. Linhagem de Dados e Transformações (`RAW` → `STG` → `MART`)

```mermaid
flowchart TD
    R_ESC["raw.escalas (4)"] --> S_ESC["stg.stg_escalas (4)<br/>Tipagem PT-BR + Jornada Semanal"]

    R_COL["raw.base_colaboradores (46)"] --> S_COL["stg.stg_colaboradores (40)<br/>Dedup EMP_019 + Filtro Ativos<br/>Padronização Salarial + Imputação"]
    R_TMP["raw.template_acoes_disciplinares (40)"] --> S_COL
    R_PON["raw.espelho_ponto_marcaoes (3.779)"] --> S_COL

    R_PON --> S_PON["stg.stg_espelho_ponto (3.680)<br/>Dedup Diária + Correção -0.5h<br/>Classificação de Status & Abonos"]
    S_COL --> S_PON
    S_ESC --> S_PON

    S_PON --> M_DIA["mart.mart_absenteismo_diario<br/>Tabela Fato Diária + Emendas Seg/Sex"]
    S_COL --> M_DIA

    S_PON --> M_DSR["mart.mart_dsr_semanal<br/>Ciclos Seg–Dom + Gaps-and-Islands"]

    M_DSR --> M_RES["mart.mart_resumo_colaborador (40)<br/>Custo Folha + Régua Disciplinar"]
    S_COL --> M_RES
    S_ESC --> M_RES
    S_PON --> M_RES
```

---

### 1.3. Mapa Mental das Regras Trabalhistas e Régua Disciplinar

```mermaid
flowchart TD
    REG["Registro Diário de Ponto"] --> JOR{"Jornada Esperada > 0?"}

    JOR -- "Não" --> FDSR{"flag_dsr = 1?"}
    FDSR -- "Sim" --> D1["DSR (Descanso Remunerado)"]
    FDSR -- "Não" --> D2["FOLGA_OU_FERIADO<br/>(Inclui feriado 09/07 e folgas de escala)"]

    JOR -- "Sim" --> HTRAB{"Horas Trabalhadas = 0?"}
    HTRAB -- "Sim" --> ABONO{"Possui Código de Abono?"}
    ABONO -- "Sim" --> D3["FALTA_ABONADA<br/>(Atestado / Declaração / Folga — Sem desconto)"]
    ABONO -- "Não" --> D4["FALTA_INJUSTIFICADA"]

    HTRAB -- "Não" --> TOL{"Déficit > 10 min sem abono?<br/>(CLT Art. 58 § 1º)"}
    TOL -- "Sim" --> D5["ATRASO_OU_SAIDA_ANTECIPADA"]
    TOL -- "Não" --> D6["TRABALHADO"]

    D4 --> CICLO["Apuração Semanal (Seg a Dom — Lei 605/1949)<br/>1+ falta injustificada = Perda do DSR da semana"]
    CICLO --> CUSTO["Impacto em Folha<br/>Horas Faltadas + Diária DSR (Jornada Semanal / 6)"]
    CICLO --> REGUA{"Política de Consequências (Trimestre)"}

    REGUA -- "0 faltas" --> A0["Sem ação requerida"]
    REGUA -- "1 falta" --> A1["Alinhamento em 1-on-1"]
    REGUA -- "2 a 3 faltas (sem DSR consecutivo)" --> A2["Advertência Escrita"]
    REGUA -- ">= 4 faltas OU >= 2 DSRs consecutivos" --> A3["Suspensão Disciplinar (1 a 3 dias)"]
```

---

## 2. Estrutura do Repositório

```text
people-analytics-elt-pipeline/
├── config/
│   └── credentials.json                 # Credencial Service Account GCP (ignorada no Git)
├── SQL/
│   ├── stg/
│   │   ├── 01_stg_escalas.sql           # Tipagem de jornadas e cálculo de carga semanal
│   │   ├── 02_stg_colaboradores.sql     # Deduplicação, filtro de ativos, salários e escalas
│   │   └── 03_stg_espelho_ponto.sql     # Deduplicação diária, sanitização e status do dia
│   └── mart/
│       ├── 01_mart_absenteismo_diario.sql   # Tabela fato diária granularizada para BI
│       ├── 02_mart_dsr_semanal.sql          # Apuração semanal de DSR e sequências consecutivas
│       └── 03_mart_resumo_colaborador.sql   # Consolidação financeira e régua disciplinar
├── src/
│   ├── 01_ingest_raw.py                 # Extração Google Sheets -> BigQuery (camada raw)
│   ├── 02_run_transformations.py        # Executor sequencial dos modelos SQL (stg -> mart)
│   └── 03_reverse_etl_sheets.py         # Sincronização em lote BigQuery -> Google Sheets
├── main.py                              # Orquestrador ponta a ponta (Ingestão + SQL + Reverse ETL)
├── .env.example                         # Modelo das variáveis de ambiente necessárias
├── .gitignore                           # Proteção contra vazamento de credenciais e venv
├── requirements.txt                     # Dependências Python do projeto
└── README.md                            # Documentação técnica e de negócio
```

---

## 3. Como o Código Funciona na Prática

### 3.1. Ingestão Bruta (`src/01_ingest_raw.py`)
* **Schema-on-write flexível:** Todas as colunas extraídas do Google Sheets são gravadas no BigQuery como `STRING`. Isso impede falhas de tipagem na entrada causadas por textos livres (ex.: `"A combinar"` na coluna de salário) ou datas em formatos mistos, mantendo o dado bruto fiel à origem.
* **Linhagem e Idempotência:** Injeta `_ingested_at` (UTC) e `_source_sheet` em cada registro e carrega via `load_table_from_json` com `WRITE_TRUNCATE`, garantindo que reexecuções nunca dupliquem registros na `raw`.

### 3.2. Transformações ELT em SQL (`src/02_run_transformations.py` + `SQL/`)
Toda regra de limpeza e negócio reside em SQL versionado, ordenado numericamente (`01_`, `02_`, `03_`) e executado de forma síncrona (`job.result()`):
* **Camada `stg`:** Higieniza strings, converte separadores decimais (`8,8` → `8.8`), trata datas mistas (`DD/MM/YYYY` e `YYYY-MM-DD`) e aplica as premissas de qualidade de dados.
* **Camada `mart`:**
  * `mart_absenteismo_diario`: Tabela fato diária enriquecida com dimensões organizacionais, gestor e indicador de emenda (`is_emenda_seg_sex`) para consumo no Looker Studio (sem particionamento físico por data histórica para evitar expiração automática no BigQuery Sandbox).
  * `mart_dsr_semanal`: Agrupa batidas em semanas fechadas (`DATE_TRUNC(..., WEEK(MONDAY))`) e utiliza a técnica de **gaps-and-islands** (`DATE_DIFF - ROW_NUMBER()`) para detectar sequências ininterruptas de semanas com perda de DSR.
  * `mart_resumo_colaborador`: Consolida as métricas trimestrais dos 40 colaboradores ativos, calcula o desconto financeiro exato ($\text{Valor Hora} = \frac{\text{Salário}}{\text{Divisor}}$ e $\text{Diária DSR} = \text{Valor Hora} \times \frac{\text{Jornada Semanal}}{6}$) e classifica cada colaborador na régua disciplinar.

### 3.3. Reverse ETL (`src/03_reverse_etl_sheets.py`)
* **Atualização por Chave de Negócio:** Lê a `mart.mart_resumo_colaborador` e localiza cada linha na aba `acoes_disciplinares` pelo `ID_Colaborador`, sem depender da ordenação física da planilha.
* **Preservação de Anotações Manuais:** Atualiza exclusivamente as colunas calculadas (`E:H` — faltas, DSRs perdidos, desconto total e ação recomendada), deixando intactas as observações e status preenchidos manualmente pelos gestores nas colunas seguintes.
* **Batch Update:** Agrupa todas as células alteradas em uma única requisição `ws.batch_update()`, evitando estouro de cota da API do Google Sheets.

---

## 4. Saneamento de Dados e Premissas Tratadas

| Problema Identificado na Origem | Impacto / Risco se Ignorado | Tratamento Aplicado na Camada `stg` |
| :--- | :--- | :--- |
| **PK `EMP_019` duplicada** (`Gustavo Carvalho` vs. `Ana Lima Santos`) e 184 batidas duplicadas no ponto | Contagem dupla de headcount e duplicação de faltas/horas | Cruzamento com o template oficial do RH (`Gustavo Carvalho`) + deduplicação diária via `ROW_NUMBER()` |
| **5 colaboradores desligados pré-Jun/2025** (`EMP_051` a `EMP_055`), com 7 batidas residuais do `EMP_051` em junho | Distorção da taxa de absenteísmo com inativos | Filtro `data_desligamento IS NULL OR data_desligamento >= '2025-06-01'` + `INNER JOIN` no ponto |
| **6 formatos de salário** (`R$ 2.721,03`, `5.036`, `2589.9`, `R$5614`, etc.) + **9 cadastros sem valor** (`NULL` / `"A combinar"`) | Quebra de cast numérico e subestimação do passivo financeiro | Parsing via `REGEXP_CONTAINS` e imputação pela mediana do `cargo`, mantendo a flag `origem_salario` |
| **Escalas nulas** (`EMP_016` e `EMP_023`) | Divisão por zero no cálculo de valor-hora e DSR | Inferência pela jornada esperada real no ponto (`ESC_44H` para sábado de 4.4h; `ESC_36H_NOT` para folga na segunda) |
| **Horas trabalhadas negativas** (`EMP_011` com `-0.5h` em `10/06/2025`) | Inflação artificial do déficit de horas | Sanitização via `GREATEST(horas_trabalhadas, 0.0)` |
| **Feriado/Recesso em `09/07/2025`** (`jornada_esperada_horas = 0`) | Penalização indevida de toda a operação como falta | Classificação explícita como `FOLGA_OU_FERIADO` sempre que `jornada_esperada_horas = 0` |
| **Atrasos pontuais vs. Tolerância legal** | Penalização por variações mínimas de relógio | Aplicação da tolerância de 10 minutos diários (CLT Art. 58 § 1º) para sinalizar atrasos sem gerar perda de DSR |

---

## 5. Resultados Consolidados (Junho a Agosto/2025)

* **Quadro Ativo Auditado:** **40** colaboradores ativos (de 46 registros brutos).
* **Ocorrências Injustificadas:** **31** faltas injustificadas concentradas em **10** colaboradores (30 colaboradores tiveram 100% de assiduidade sem faltas injustificadas).
* **Perda de DSR:** **31** DSRs perdidos (todas as 31 faltas ocorreram em ciclos semanais distintos).
* **Impacto Financeiro Total em Folha:** **R$ 10.226,29** (somando desconto direto das horas faltadas + reflexo dos DSRs perdidos).
* **Aplicação da Régua Disciplinar:**
  * **7** colaboradores enquadrados em **Suspensão Disciplinar (1 a 3 dias)** (tanto por acúmulo de $\ge 4$ faltas quanto pelo gatilho de $\ge 2$ semanas consecutivas perdendo DSR).
  * **3** colaboradores em **Advertência Escrita**.
  * **0** colaboradores em **Alinhamento em 1-on-1**.
  * **30** colaboradores em **Sem ação requerida**.

---

## 6. Como Executar Localmente

### Pré-requisitos
* Python 3.11+
* Projeto ativo no Google Cloud Platform com **BigQuery API**, **Google Sheets API** e **Google Drive API** habilitadas.
* Chave JSON de Service Account salva em `config/credentials.json` com permissão de *BigQuery Data Editor* e *BigQuery Job User*, além de acesso compartilhado nas planilhas do Google Drive (*Leitor* nas fontes e *Editor* em `acoes_disciplinares`).

### Passo a passo

1. **Crie e ative o ambiente virtual:**
   ```bash
   python3 -m venv .venv
   source .venv/bin/activate
   python -m pip install --upgrade pip
   python -m pip install -r requirements.txt
   ```

2. **Configure as variáveis de ambiente:**
   ```bash
   cp .env.example .env
   ```
   Preencha o `.env` com o `GCP_PROJECT_ID` e os IDs das 4 planilhas no Google Sheets.

3. **Execute o pipeline completo (ou etapa por etapa):**
   ```bash
   # Execução unificada (Ingestão + Transformações + Reverse ETL)
   python main.py

   # Ou execução modular:
   python src/01_ingest_raw.py
   python src/02_run_transformations.py
   python src/03_reverse_etl_sheets.py
   ```
---

## 7. Dashboard Executivo (Looker Studio)

O painel analítico está conectado diretamente às tabelas da camada `mart` no BigQuery e foi estruturado em três visões para apoiar a diretoria e os BPs de RH:

* **Link Público do Relatório:** [Acessar Dashboard no Looker Studio](https://datastudio.google.com/reporting/0862e0a0-7377-4e2a-add8-2ec219e5f126)

### Visão Executiva & Impacto Financeiro
![Visão Executiva e Impacto Financeiro](docs/images/01_visao_executiva.png)

### Padrões Temporais & Comportamento de Emendas (Seg/Sex)
![Padrões Temporais e Emendas](docs/images/02_padroes_temporais.png)

### Auditoria de DSR (Lei 605/1949) & Recorrência Disciplinar
![Auditoria de DSR e Régua Disciplinar](docs/images/03_auditoria_dsr.png)
