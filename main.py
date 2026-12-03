"""Orquestrador ponta a ponta do pipeline ELT + Reverse ETL (People Analytics).

Executa sequencialmente:
1. Ingestão bruta (Google Sheets -> BigQuery raw)
2. Transformações SQL (camadas stg e mart no BigQuery)
3. Reverse ETL (BigQuery mart -> Google Sheets operacional)
"""

from importlib import import_module
import time


def main() -> None:
  start = time.perf_counter()

  # Importação dinâmica necessária porque os módulos iniciam com prefixo numérico (01_, 02_, 03_)
  ingest = import_module("src.01_ingest_raw")
  transform = import_module("src.02_run_transformations")
  reverse_etl = import_module("src.03_reverse_etl_sheets")

  print("=== [1/3] Ingestão RAW (Sheets -> BigQuery) ===")
  ingest.run()

  print("\n=== [2/3] Transformações SQL (STG -> MART) ===")
  transform.run()

  print("\n=== [3/3] Reverse ETL (BigQuery MART -> Sheets) ===")
  reverse_etl.run()

  elapsed = time.perf_counter() - start
  print(f"\nPipeline concluído com sucesso em {elapsed:.2f}s.")


if __name__ == "__main__":
  main()