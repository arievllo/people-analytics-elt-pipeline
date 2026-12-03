from datetime import datetime, timezone
import os
from dotenv import load_dotenv
from google.cloud import bigquery
from google.oauth2.service_account import Credentials
import gspread
import pandas as pd

load_dotenv()

SCOPES = [
    "https://www.googleapis.com/auth/spreadsheets.readonly",
    "https://www.googleapis.com/auth/drive.readonly",
    "https://www.googleapis.com/auth/bigquery",
]


def get_clients():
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


def ensure_dataset(bq: bigquery.Client, dataset_id: str):
  full_id = f"{bq.project}.{dataset_id}"
  dataset = bigquery.Dataset(full_id)
  dataset.location = os.getenv("GCP_LOCATION", "southamerica-east1")
  bq.create_dataset(dataset, exists_ok=True)


def extract_sheet_as_raw_df(
    gc: gspread.Client, spreadsheet_id: str, worksheet_name: str
) -> pd.DataFrame:
  sh = gc.open_by_key(spreadsheet_id)
  try:
    ws = sh.worksheet(worksheet_name)
  except gspread.WorksheetNotFound:
    ws = sh.sheet1

  rows = ws.get_all_values()
  if not rows or len(rows) < 2:
    raise ValueError(
        f"Planilha '{spreadsheet_id}' (aba '{ws.title}') vazia ou sem"
        " registros."
    )

  headers = [h.strip() for h in rows[0]]
  df = pd.DataFrame(rows[1:], columns=headers, dtype=str)
  df["_ingested_at"] = datetime.now(timezone.utc).isoformat()
  df["_source_sheet"] = ws.title
  return df


def load_raw_table(
    bq: bigquery.Client, df: pd.DataFrame, dataset_id: str, table_name: str
):
  table_id = f"{bq.project}.{dataset_id}.{table_name}"
  schema = [
      bigquery.SchemaField(col, "STRING")
      for col in df.columns
      if col != "_ingested_at"
  ] + [bigquery.SchemaField("_ingested_at", "TIMESTAMP")]

  records = df.to_dict(orient="records")

  job_config = bigquery.LoadJobConfig(
      schema=schema,
      write_disposition=bigquery.WriteDisposition.WRITE_TRUNCATE,
  )
  job = bq.load_table_from_json(records, table_id, job_config=job_config)
  job.result()
  print(f"[RAW] {table_id}: {len(records)} registros carregados.")


def run():
  gc, bq = get_clients()
  raw_dataset = os.getenv("BQ_DATASET_RAW", "raw")
  ensure_dataset(bq, raw_dataset)

  # (env_var_id, nome_aba_esperado, nome_tabela_raw_bq)
  sources = [
      ("SHEET_ID_COLABORADORES", "base_colaboradores", "base_colaboradores"),
      ("SHEET_ID_ESCALAS", "escalas", "escalas"),
      (
          "SHEET_ID_ESPELHO_PONTO",
          "espelho_ponto_marcaoes",
          "espelho_ponto_marcaoes",
      ),
      (
          "SHEET_ID_ACOES_DISCIPLINARES",
          "acoes_disciplinares",
          "template_acoes_disciplinares",
      ),
  ]

  for env_key, tab_name, table_name in sources:
    sheet_id = os.getenv(env_key, "").strip()
    if not sheet_id:
      raise ValueError(f"Variável '{env_key}' não preenchida no .env.")
    df_raw = extract_sheet_as_raw_df(gc, sheet_id, tab_name)
    load_raw_table(bq, df_raw, raw_dataset, table_name)


if __name__ == "__main__":
  run()