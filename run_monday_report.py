
import os
import argparse
from pathlib import Path
from datetime import date

import psycopg2


def export_report(connection, query, filename, params=None):
    """Export a PostgreSQL query to an Excel-compatible CSV file."""

    output_folder = Path(__file__).resolve().parent / "reports"
    output_folder.mkdir(parents=True, exist_ok=True)

    output_path = output_folder / filename

    with connection.cursor() as cursor:
        copy_query = cursor.mogrify(
            f"COPY ({query}) TO STDOUT WITH CSV HEADER",
            params or ()
        ).decode("utf-8")

        with open(output_path, "w", encoding="utf-8-sig", newline="") as file:
            cursor.copy_expert(copy_query, file)

    print(f"Created: {output_path}")


def main():
    parser = argparse.ArgumentParser(
        description="Generate Kloud Kart Monday customer reports."
    )

    parser.add_argument(
        "--as-of",
        default=date.today().isoformat(),
        help="Reporting date in YYYY-MM-DD format."
    )

    args = parser.parse_args()

    try:
        report_date = date.fromisoformat(args.as_of)
    except ValueError:
        parser.error("Invalid date. Use YYYY-MM-DD.")

    database_url = os.getenv("DATABASE_URL")

    if not database_url:
        raise RuntimeError(
            "DATABASE_URL is missing. Load config.env before running this script."
        )

    print(f"Generating reports as of {report_date}...")

    connection = psycopg2.connect(database_url)

    try:
        export_report(
            connection,
            "SELECT * FROM monday_report(%s)",
            f"customer_spending_{report_date}.csv",
            (report_date,)
        )

        export_report(
            connection,
            "SELECT * FROM monday_top100(%s)",
            f"top_100_{report_date}.csv",
            (report_date,)
        )

        export_report(
            connection,
            """
            SELECT *
            FROM v_customer_running_total
            ORDER BY person_id, order_date, order_id
            """,
            f"running_totals_{report_date}.csv"
        )

        export_report(
            connection,
            "SELECT * FROM monday_report_months(%s)",
            f"report_months_{report_date}.csv",
            (report_date,)
        )

        print("\nAll reports generated successfully.")

    finally:
        connection.close()


if __name__ == "__main__":
    main()
