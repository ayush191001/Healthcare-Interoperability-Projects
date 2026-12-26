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

/// Index on the vector column - required for Vector Search to use an approximate nearest-
/// neighbor index rather than a full table scan once the knowledge base grows past a
/// trivial number of rows. For this learning-scale knowledge base (a handful of chunks) a
/// scan would work fine without this, but the index is included because it's the piece that
/// actually demonstrates Vector Search's real feature, not just the VECTOR data type.
Index EmbeddingHNSW On Embedding As HNSW(Distance = "Cosine");

Storage Default
{
<Data name="KnowledgeChunkDefaultData">
<Value name="1">
<Value>%%CLASSNAME</Value>
</Value>
<Value name="2">
<Value>ChunkText</Value>
</Value>
<Value name="3">
<Value>SourceLabel</Value>
</Value>
<Value name="4">
<Value>Embedding</Value>
</Value>
</Data>
<DataLocation>^HOSPITAL.AIModernization.KnowledgeChunkD</DataLocation>
<DefaultData>KnowledgeChunkDefaultData</DefaultData>
<IdLocation>^HOSPITAL.AIModernization.KnowledgeChunkD</IdLocation>
<IndexLocation>^HOSPITAL.AIModernization.KnowledgeChunkI</IndexLocation>
<StreamLocation>^HOSPITAL.AIModernization.KnowledgeChunkS</StreamLocation>
<Type>%Storage.Persistent</Type>
}

}
