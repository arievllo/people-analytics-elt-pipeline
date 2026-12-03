"""Camada Reverse ETL — Sincronização operacional (BigQuery mart -> Google Sheets).

Decisões de arquitetura:
- Chave de negócio (ID_Colaborador): atualiza cada colaborador por correspondência
  exata de ID, sem depender da ordenação física das linhas na planilha.
- Preservação de input manual: grava apenas nas colunas calculadas (E:H — faltas,
  DSRs perdidos, ação recomendada e timestamp), mantendo intactas as anotações e
  status preenchidos pelos gestores (colunas I:K).
- Performance e cota de API: envia todas as atualizações em uma única requisição
  em lote (batch_update), evitando estouro de rate limit (HTTP 429) da API Sheets.
"""

import os
from dotenv import load_dotenv
from google.cloud import bigquery
from google.oauth2.service_account import Credentials
import gspread
from gspread.utils import rowcol_to_a1

load_dotenv()

# Escopo de leitura/escrita no Sheets necessário para devolver os resultados da mart
SCOPES = [
    "https://www.googleapis.com/auth/spreadsheets",
    "https://www.googleapis.com/auth/bigquery",
]


def get_clients() -> tuple[gspread.Client, bigquery.Client]:
  # Inicializa e autentica os clientes do Google Sheets (escrita) e BigQuery.
  creds_path = os.getenv(
      "GOOGLE_APPLICATION_CREDENTIALS", "config/credentials.json"
  )
  creds = Credentials.from_service_account_file(creds_path, scopes=SCOPES)
  gc = gspread.authorize(creds)
  bq = bigquery.Client(
      project=os.getenv("GCP_PROJECT_ID"),
      credentials=creds,
      location=os.getenv("GCP_LOCATION", "southamerica-east1"),
  )
  return gc, bq


def fetch_mart_summary(bq: bigquery.Client, mart_dataset: str) -> dict[str, dict]:
  """Busca os indicadores consolidados por colaborador na mart do BigQuery."""
  query = f"""
    SELECT
      id_colaborador,
      total_faltas_injustificadas,
      total_dsr_perdido,
      acao_disciplinar_recomendada,
      FORMAT_DATETIME('%d/%m/%Y %H:%M', data_ultimo_processamento) AS atualizado_em
    FROM `{bq.project}.{mart_dataset}.mart_resumo_colaborador`
    """
  rows = bq.query(query).result()
  return {row["id_colaborador"].strip(): dict(row) for row in rows}


def sync_disciplinary_sheet(
    gc: gspread.Client,
    spreadsheet_id: str,
    worksheet_name: str,
    mart_data: dict[str, dict],
) -> None:
  # Atualiza as colunas calculadas da planilha de ações disciplinares em lote.
  sh = gc.open_by_key(spreadsheet_id)
  try:
    ws = sh.worksheet(worksheet_name)
  except gspread.WorksheetNotFound:
    ws = sh.sheet1

  all_values = ws.get_all_values()
  if not all_values or len(all_values) < 2:
    raise ValueError(f"Planilha '{worksheet_name}' vazia ou sem cabeçalho.")

  headers = [h.strip() for h in all_values[0]]
  if "ID_Colaborador" not in headers:
    raise ValueError(
        f"Coluna 'ID_Colaborador' não encontrada nos cabeçalhos: {headers}"
    )

  id_col_idx = headers.index("ID_Colaborador")

  # Mapeia exclusivamente as colunas automatizadas (E:H), preservando I:K dos gestores
  header_map = {
      "Total_Faltas_Injustificadas": "total_faltas_injustificadas",
      "Total_DSR_Perdido": "total_dsr_perdido",
      "Acao_Disciplinar_Recomendada": "acao_disciplinar_recomendada",
      "Data_Ultimo_Processamento": "atualizado_em",
  }

  target_columns: list[tuple[int, str]] = []
  for sheet_col, bq_field in header_map.items():
    if sheet_col in headers:
      target_columns.append((headers.index(sheet_col) + 1, bq_field))
    elif sheet_col == "Total_DSR_Perdido":
      dsr_idx = next(
          (i for i, h in enumerate(headers) if h.startswith("Total_DSR_Perd")),
          5,
      )
      target_columns.append((dsr_idx + 1, bq_field))

  if not target_columns:
    # Fallback posicional padrão do template (colunas E, F, G, H -> índices 1-based 5, 6, 7, 8)
    target_columns = [
        (5, "total_faltas_injustificadas"),
        (6, "total_dsr_perdido"),
        (7, "acao_disciplinar_recomendada"),
        (8, "atualizado_em"),
    ]

  batch_payload = []
  updated_rows = 0

  for row_idx, row in enumerate(all_values[1:], start=2):
    colab_id = row[id_col_idx].strip() if len(row) > id_col_idx else ""
    if not colab_id or colab_id not in mart_data:
      continue

    record = mart_data[colab_id]
    for col_1based, bq_field in target_columns:
      value = record[bq_field]
      if isinstance(value, float):
        value = round(value, 2)
      cell_a1 = rowcol_to_a1(row_idx, col_1based)
      batch_payload.append({"range": cell_a1, "values": [[value]]})

    updated_rows += 1

  if batch_payload:
    ws.batch_update(batch_payload, value_input_option="USER_ENTERED")

  print(
      f"[REVERSE ETL] '{ws.title}': {updated_rows} colaboradores atualizados "
      f"({len(batch_payload)} células gravadas; colunas manuais preservadas)."
  )


def run() -> None:
  # Orquestra a leitura da mart e a devolução operacional para o Google Sheets.
  gc, bq = get_clients()
  mart_dataset = os.getenv("BQ_DATASET_MART", "mart")
  target_sheet_id = os.getenv("SHEET_ID_ACOES_DISCIPLINARES", "").strip()
  if not target_sheet_id:
    raise ValueError(
        "Variável 'SHEET_ID_ACOES_DISCIPLINARES' não preenchida no .env."
    )

  mart_data = fetch_mart_summary(bq, mart_dataset)
  sync_disciplinary_sheet(
      gc=gc,
      spreadsheet_id=target_sheet_id,
      worksheet_name="acoes_disciplinares",
      mart_data=mart_data,
  )


if __name__ == "__main__":
  run()