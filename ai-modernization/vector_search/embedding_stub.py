"""Embedding stub — a free, local, deterministic stand-in for a real embedding model.

NO PAID API, SAME PATTERN AS THE REST OF THIS PROJECT: a real semantic embedding would come
from a model (OpenAI, a local sentence-transformers model, etc.). Rather than add a paid
dependency or a large model download, this uses the "hashing trick" (a legitimate, real
technique, not a toy): each word hashes deterministically to one of N dimensions with a
random but deterministic sign, and a document's vector is the (normalized) sum over its
words. This is genuinely how some production systems built lightweight vector features
before dense embeddings were standard - it is a real technique, just a lower-quality one
than a trained model. It will rank documents by *word overlap*, not true meaning, which is
enough to prove out the IRIS Vector Search SQL mechanics (TO_VECTOR / VECTOR_COSINE) end to
end. Swapping this for a real embedding model later changes ONE function - embed_text() -
not anything that calls it, exactly like call_llm_stub() elsewhere in this project.

WHY SHA-256 AND NOT PYTHON'S BUILT-IN hash(): Python randomizes str hash() per process
(PYTHONHASHSEED) for security reasons, so the same word would hash to a different dimension
every run - useless for anything you need to search against consistently later. SHA-256 is
stable across processes and machines, which is the actual requirement here.
"""

from __future__ import annotations

import hashlib
import math
import re


def _tokenize(text: str) -> list[str]:
    return re.findall(r"[a-z0-9]+", text.lower())


def _hash_index_and_sign(token: str, dims: int) -> tuple[int, float]:
    digest = hashlib.sha256(token.encode("utf-8")).digest()
    index = int.from_bytes(digest[:4], "big") % dims
    sign = 1.0 if digest[4] % 2 == 0 else -1.0
    return index, sign


def embed_text(text: str, dims: int = 128) -> list[float]:
    """Return a dims-length vector for the given text. Deterministic: same text always
    produces the same vector, on any machine, which is what makes it usable as a stand-in
    for a real stored embedding."""
    vec = [0.0] * dims
    for token in _tokenize(text):
        index, sign = _hash_index_and_sign(token, dims)
        vec[index] += sign
    norm = math.sqrt(sum(v * v for v in vec))
    if norm > 0:
        vec = [v / norm for v in vec]
    return vec


def cosine_similarity(a: list[float], b: list[float]) -> float:
    dot = sum(x * y for x, y in zip(a, b))
    norm_a = math.sqrt(sum(x * x for x in a))
    norm_b = math.sqrt(sum(y * y for y in b))
    if norm_a == 0 or norm_b == 0:
        return 0.0
    return dot / (norm_a * norm_b)


def vector_to_iris_literal(vec: list[float]) -> str:
    """Format a Python vector as the comma-separated string IRIS's TO_VECTOR() SQL function
    expects, e.g. TO_VECTOR('0.123,-0.456,...', DOUBLE, 128). This is the one place where
    the Python side and the IRIS SQL side have to agree on a format."""
    return ",".join(f"{v:.6f}" for v in vec)


if __name__ == "__main__":
    # Local validation: a small knowledge base of HL7/FHIR field-dictionary chunks (the
    # kind of thing that currently lives in someone's head or a hand-maintained wiki page),
    # searched by a natural-language question, proving the ranking actually works before
    # any of this touches IRIS.
    knowledge_base = {
        "pv1_patient_class": "PV1-2 Patient Class: I means Inpatient admission, O means Outpatient, E means Emergency visit.",
        "ward3_location": "WARD3 is a general medicine ward at General Hospital, assigned via PV1-3 patient location.",
        "fhir_encounter_class": "FHIR Encounter.class uses the v3 ActCode value set: IMP for inpatient encounter, AMB for ambulatory.",
        "pid_administrative_sex": "PID-8 Administrative Sex uses codes M, F, O, U which map to FHIR Patient.gender male, female, other, unknown.",
        "visit_number_meaning": "The visit number in PV1-19 uniquely identifies one hospital stay, distinct from the patient's permanent MRN.",
    }

    embeddings = {key: embed_text(text) for key, text in knowledge_base.items()}

    queries = [
        "what does patient class I mean",
        "what ward is WARD3",
        "how does FHIR represent an inpatient encounter",
        "what do the administrative sex codes mean",
    ]

    for query in queries:
        query_vec = embed_text(query)
        ranked = sorted(
            knowledge_base.keys(),
            key=lambda k: cosine_similarity(query_vec, embeddings[k]),
            reverse=True,
        )
        top = ranked[0]
        score = cosine_similarity(query_vec, embeddings[top])
        print(f"Query: {query!r}")
        print(f"  Top match: {top} (score={score:.3f}) -> {knowledge_base[top]}")
        print()
