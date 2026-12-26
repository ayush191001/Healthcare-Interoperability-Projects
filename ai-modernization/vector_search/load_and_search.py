"""Load the knowledge base into IRIS and search it with Vector Search - the piece that
actually depends on your IRIS instance, so it CANNOT be run or validated in the sandbox
this project was built in. Everything up to this point (embedding_stub.py) was validated
there; this script is validated by YOU running it, which is why the expected output is
spelled out below for you to compare against.

PREREQUISITES ON YOUR MACHINE:
  1. Compile KnowledgeChunk.cls (same way you've compiled every other .cls file in this
     repo - Studio/VS Code against your IRISHEALTH instance, namespace USER or wherever
     you've been working).
  2. Run this script with Embedded Python against that same instance:
         irispython load_and_search.py
     (adjust the irispython path the same way you did for the version check, if it's
     not on PATH: the full path from $system.Util.InstallDirectory() + \bin\irispython.exe)

WHAT "SUCCESS" LOOKS LIKE: this script prints the same four queries validated in
embedding_stub.py's own local run, but this time the ranking and the actual stored vectors
come from IRIS's VECTOR_COSINE function over the KnowledgeChunk table, not from Python
computing cosine similarity by hand. You should see the SAME top match for each query as
the sandbox's pure-Python run did (pv1_patient_class, ward3_location, fhir_encounter_class,
pid_administrative_sex) - if any of those differ, something about the insert or the SQL is
wrong, not something about the search concept.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from embedding_stub import embed_text, vector_to_iris_literal  # noqa: E402

import iris  # noqa: E402  (only importable inside Embedded Python / irispython)


TABLE = "HOSPITAL_AIModernization.KnowledgeChunk"
DIMS = 128  # must match KnowledgeChunk.cls's Embedding property LEN, and embedding_stub's default

KNOWLEDGE_BASE = {
    "pv1_patient_class": "PV1-2 Patient Class: I means Inpatient admission, O means Outpatient, E means Emergency visit.",
    "ward3_location": "WARD3 is a general medicine ward at General Hospital, assigned via PV1-3 patient location.",
    "fhir_encounter_class": "FHIR Encounter.class uses the v3 ActCode value set: IMP for inpatient encounter, AMB for ambulatory.",
    "pid_administrative_sex": "PID-8 Administrative Sex uses codes M, F, O, U which map to FHIR Patient.gender male, female, other, unknown.",
    "visit_number_meaning": "The visit number in PV1-19 uniquely identifies one hospital stay, distinct from the patient's permanent MRN.",
}


def load_knowledge_base() -> None:
    """Clears and repopulates the table, so this script is safe to re-run."""
    iris.sql.exec(f"DELETE FROM {TABLE}")
    for key, text in KNOWLEDGE_BASE.items():
        vec_literal = vector_to_iris_literal(embed_text(text, dims=DIMS))
        iris.sql.exec(
            f"INSERT INTO {TABLE} (ChunkText, SourceLabel, Embedding) "
            f"VALUES (?, ?, TO_VECTOR(?, DOUBLE, {DIMS}))",
            text, key, vec_literal,
        )
    print(f"Loaded {len(KNOWLEDGE_BASE)} knowledge chunks into {TABLE}.")


def search(query: str, top_n: int = 1):
    query_vec_literal = vector_to_iris_literal(embed_text(query, dims=DIMS))
    result = iris.sql.exec(
        f"SELECT TOP {int(top_n)} ChunkText, SourceLabel, "
        f"VECTOR_COSINE(Embedding, TO_VECTOR(?, DOUBLE, {DIMS})) AS Score "
        f"FROM {TABLE} ORDER BY Score DESC",
        query_vec_literal,
    )
    return list(result)


if __name__ == "__main__":
    load_knowledge_base()
    print()

    queries = [
        "what does patient class I mean",
        "what ward is WARD3",
        "how does FHIR represent an inpatient encounter",
        "what do the administrative sex codes mean",
    ]

    for query in queries:
        rows = search(query, top_n=1)
        print(f"Query: {query!r}")
        for row in rows:
            print(f"  Top match: {row[1]} (score={row[2]:.3f}) -> {row[0]}")
        print()
