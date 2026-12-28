"""Load the knowledge base into IRIS and search it with Vector Search.

CONNECTION APPROACH: this connects from an ORDINARY external Python process (your existing
Python 3.15 install) to IRIS over its superserver port, using the official DB-API driver
(`intersystems-irispython`, imported as `iris` - same module name as Embedded Python's
built-in module, but a different package, installed via pip). This is the standard way
outside applications talk to IRIS, and - importantly for you right now - it needs NO
Embedded Python configuration on the IRIS side at all, sidestepping the "Can't get python
path from CPF" error entirely.

This script still cannot be run or validated in the sandbox this project was built in (no
IRIS instance there) - it's validated by you running it, same as before. The expected
output (to compare against) is in README.md.

SETUP ON YOUR MACHINE:
    cd ai-modernization/vector_search
    "C:\\Users\\ADMIN\\AppData\\Local\\Python\\pythoncore-3.15-64\\python.exe" -m pip install -r requirements.txt
    copy .env.example .env
    # edit .env: set IRIS_PASSWORD to your real _SYSTEM password, confirm IRIS_NAMESPACE
    # matches where you compiled KnowledgeChunk.cls (USER, based on your Terminal prompt)
    "C:\\Users\\ADMIN\\AppData\\Local\\Python\\pythoncore-3.15-64\\python.exe" load_and_search.py
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from embedding_stub import embed_text, vector_to_iris_literal  # noqa: E402

from dotenv import load_dotenv  # noqa: E402
import iris  # noqa: E402  (the intersystems-irispython pip package, NOT Embedded Python's built-in module)

load_dotenv()

TABLE = "HOSPITAL_AIModernization.KnowledgeChunk"
DIMS = 128  # must match KnowledgeChunk.cls's Embedding property LEN, and embedding_stub's default

KNOWLEDGE_BASE = {
    "pv1_patient_class": "PV1-2 Patient Class: I means Inpatient admission, O means Outpatient, E means Emergency visit.",
    "ward3_location": "WARD3 is a general medicine ward at General Hospital, assigned via PV1-3 patient location.",
    "fhir_encounter_class": "FHIR Encounter.class uses the v3 ActCode value set: IMP for inpatient encounter, AMB for ambulatory.",
    "pid_administrative_sex": "PID-8 Administrative Sex uses codes M, F, O, U which map to FHIR Patient.gender male, female, other, unknown.",
    "visit_number_meaning": "The visit number in PV1-19 uniquely identifies one hospital stay, distinct from the patient's permanent MRN.",
}


def get_connection():
    return iris.connect(
        os.environ.get("IRIS_HOSTNAME", "localhost"),
        int(os.environ.get("IRIS_PORT", "1972")),
        os.environ.get("IRIS_NAMESPACE", "USER"),
        os.environ.get("IRIS_USERNAME", "_SYSTEM"),
        os.environ.get("IRIS_PASSWORD", ""),
    )


def load_knowledge_base(cursor) -> None:
    """Clears and repopulates the table, so this script is safe to re-run."""
    cursor.execute(f"DELETE FROM {TABLE}")
    for key, text in KNOWLEDGE_BASE.items():
        vec_literal = vector_to_iris_literal(embed_text(text, dims=DIMS))
        cursor.execute(
            f"INSERT INTO {TABLE} (ChunkText, SourceLabel, Embedding) "
            f"VALUES (?, ?, TO_VECTOR(?, DOUBLE, {DIMS}))",
            [text, key, vec_literal],
        )
    print(f"Loaded {len(KNOWLEDGE_BASE)} knowledge chunks into {TABLE}.")


def search(cursor, query: str, top_n: int = 1):
    query_vec_literal = vector_to_iris_literal(embed_text(query, dims=DIMS))
    cursor.execute(
        f"SELECT TOP {int(top_n)} ChunkText, SourceLabel, "
        f"VECTOR_COSINE(Embedding, TO_VECTOR(?, DOUBLE, {DIMS})) AS Score "
        f"FROM {TABLE} ORDER BY Score DESC",
        [query_vec_literal],
    )
    return cursor.fetchall()


if __name__ == "__main__":
    connection = get_connection()
    cursor = connection.cursor()
    try:
        load_knowledge_base(cursor)
        connection.commit()
        print()

        queries = [
            "what does patient class I mean",
            "what ward is WARD3",
            "how does FHIR represent an inpatient encounter",
            "what do the administrative sex codes mean",
        ]

        for query in queries:
            rows = search(cursor, query, top_n=1)
            print(f"Query: {query!r}")
            for row in rows:
                print(f"  Top match: {row[1]} (score={row[2]:.3f}) -> {row[0]}")
            print()
    finally:
        cursor.close()
        connection.close()
