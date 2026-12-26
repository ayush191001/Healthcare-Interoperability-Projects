# Vector Search Knowledge Base

Replaces a hand-maintained legacy code dictionary with semantic search over indexed text
chunks, using IRIS's native Vector Search (`VECTOR` data type, `TO_VECTOR()`,
`VECTOR_COSINE()`).

## Files

| File | Validated where | Purpose |
|---|---|---|
| `embedding_stub.py` | Sandbox (already run, output below) | Free, local, deterministic stand-in for a real embedding model - the hashing trick, not a trained model. Swappable later without touching anything that calls it. |
| `KnowledgeChunk.cls` | **Your IRIS instance** - compile this | Persistent class storing each knowledge chunk's text + its 128-dim embedding vector, with an HNSW index on the vector column. |
| `load_and_search.py` | **Your IRIS instance** - run with `irispython` | Loads the sample knowledge base into IRIS, then runs the same 4 test queries validated in the sandbox, now via real `VECTOR_COSINE` search. |

## Setup on your machine

1. Compile `KnowledgeChunk.cls` into your `IRISHEALTH` instance (same way as every other
   `.cls` in this repo).
2. Find your `irispython` executable (same approach as the version check earlier):
   ```
   write $system.Util.InstallDirectory()
   ```
   then from PowerShell:
   ```
   & "C:\path\from\above\bin\irispython.exe" load_and_search.py
   ```
3. Compare the output's top matches against the sandbox run below - they should match
   exactly, since it's the same embedding function; only the search engine differs (Python
   loop vs. IRIS's `VECTOR_COSINE`).

## Sandbox validation (embedding_stub.py, 2026-12-26)

```
Query: 'what does patient class I mean'
  Top match: pv1_patient_class (score=0.187)

Query: 'what ward is WARD3'
  Top match: ward3_location (score=0.459)

Query: 'how does FHIR represent an inpatient encounter'
  Top match: fhir_encounter_class (score=0.338)

Query: 'what do the administrative sex codes mean'
  Top match: pid_administrative_sex (score=0.222)
```

## Next step: wiring this into the Mapping Agent

Once this is confirmed working on your instance, the Mapping Agent's `propose_mapping_stub()`
gets one more source to consult: instead of (or alongside) its hardcoded field-mapping
rules, it can call `search()` here for any field it isn't confident about, using whatever
the knowledge base says instead of guessing. That's the actual payoff of this component -
not yet wired in, so it doesn't change today's Mapping Agent behavior.
