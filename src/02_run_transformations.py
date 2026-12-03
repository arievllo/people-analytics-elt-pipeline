"""Orquestrador SQL — Transformações das camadas STG e MART no BigQuery.

Decisões de arquitetura:
- ELT puro: toda lógica de limpeza, deduplicação e regras de negócio (DSR e
  régua disciplinar) reside em SQL versionado, facilitando auditoria e manutenção.
- Dependência determinística: os scripts são ordenados pelo prefixo numérico
  (01_, 02_, ...) e executados sequencialmente de stg para mart.
"""

import os
from pathlib import Path
from dotenv import load_dotenv
from google.cloud import bigquery
from google.oauth2.service_account import Credentials

load_dotenv()


def run() -> None:
  # Cria os datasets analíticos (se ausentes) e executa os modelos SQL em ordem.
  creds_path = os.getenv(
      "GOOGLE_APPLICATION_CREDENTIALS", "config/credentials.json"
  )
  creds = Credentials.from_service_account_file(creds_path)
  location = os.getenv("GCP_LOCATION", "southamerica-east1")
  bq = bigquery.Client(
      project=os.getenv("GCP_PROJECT_ID"),
      credentials=creds,
      location=location,
  )

  for ds in [
      os.getenv("BQ_DATASET_STG", "stg"),
      os.getenv("BQ_DATASET_MART", "mart"),
  ]:
    dataset = bigquery.Dataset(f"{bq.project}.{ds}")
    dataset.location = location
    bq.create_dataset(dataset, exists_ok=True)


  # A ordenação alfabética pelos prefixos (01_, 02_) garante que dimensões e fatos
  # sejam materializados antes das tabelas agregadas que dependem deles
  sql_files = sorted(Path("SQL/stg").glob("*.sql")) + sorted(
      Path("SQL/mart").glob("*.sql")
  )
  if not sql_files:
    raise FileNotFoundError(
        "Nenhum arquivo .sql encontrado em SQL/stg ou SQL/mart."
    )

  for sql_path in sql_files:
    query = sql_path.read_text(encoding="utf-8")
    job = bq.query(query)
    job.result() # Aguarda a conclusão síncrona do job antes de disparar o próximo modelo
    print(f"[SQL OK] {sql_path}")


if __name__ == "__main__":
  run()