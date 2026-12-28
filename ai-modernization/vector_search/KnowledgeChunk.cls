Class HOSPITAL.AIModernization.KnowledgeChunk Extends %Persistent
{

/// One chunk of knowledge-base text: a legacy field-dictionary entry, a FHIR
/// implementation-guide excerpt, or similar. This is the thing Vector Search replaces a
/// hand-maintained lookup table with - instead of an if/else chain of codes, the Mapping
/// Agent searches these chunks semantically.
Property ChunkText As %String(MAXLEN = 2000);

/// Where this chunk came from - a file name, a guide section, etc. Kept so a search result
/// can be traced back to its source, not just returned as unattributed text.
Property SourceLabel As %String(MAXLEN = 200);

/// The embedding vector for ChunkText. DATATYPE=DOUBLE, LEN=128 must match embedding_stub.py's
/// `dims` parameter exactly (128) - the Python side and the IRIS side have to agree on the
/// vector's length or VECTOR_COSINE will refuse to compare them.
Property Embedding As %Vector(DATATYPE = "DOUBLE", LEN = 128);

/// An HNSW vector index belongs here once the basic class is confirmed compiling cleanly -
/// deliberately left out of this first version rather than guess at exact syntax and risk
/// the same parse error twice. For a knowledge base this small, a full-table VECTOR_COSINE
/// scan (no index at all) works correctly; the index only matters for scale. Added back in
/// as a follow-up once load_and_search.py is confirmed working without it.

Storage Default
{
<Type>%Storage.Persistent</Type>
}

}
