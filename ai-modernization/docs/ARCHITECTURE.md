# AI-Driven Legacy Modernization Platform — Architecture

## The problem this solves

Hospitals, insurers, and EHR vendors (Epic included) have mapping logic between
legacy formats (HL7 v2) and modern ones (FHIR) that was hand-written years ago,
rule by rule, by developers who have since moved on. Nobody fully trusts it,
nobody wants to touch it, and every change risks silently corrupting clinical
data. That is the actual "legacy code" problem — not the age of the data
format, but the fact that the *translation logic* is brittle, undocumented,
and manually maintained.

The goal of this project is **not** "let an LLM write patient records." It is:
use AI to do the parts of this problem that are currently slow, manual, and
error-prone — proposing mappings, explaining old code, catching data-quality
problems — while keeping a deterministic, human-approved, fully audited path
for anything that actually touches clinical data. Every design decision below
follows from that split.

## The five components

```
┌─────────────────────────────────────────────────────────────────────┐
│                         Orchestrator Agent                          │
│   natural-language front door: "why was this mapping flagged?"      │
│   (native IRIS AI Hub/MCP if available, else a thin Python MCP       │
│   layer we write ourselves — see docs/IRIS_VERSION_DECISION.md)     │
└───────────────┬───────────────────────────────────────┬─────────────┘
                │                                       │
    ┌───────────▼───────────┐                ┌──────────▼───────────┐
    │   AI Mapping Agent     │                │  Validation / Golden- │
    │  HL7 → FHIR field-     │───proposes────▶│  Record Agent         │
    │  level mapping with    │   mapping      │  diffs AI output vs.  │
    │  reasoning + confidence│                │  legacy/expected      │
    └───────────┬───────────┘                └───────────┬───────────┘
                │ searches                                │ flags
    ┌───────────▼───────────┐                ┌───────────▼───────────┐
    │  Vector Search KB      │                │  Security / Audit      │
    │  (legacy field dicts,  │                │  Layer                 │
    │  FHIR implementation   │                │  who/what/when on      │
    │  guides, embedded)     │                │  every decision; no    │
    └────────────────────────┘                │  silent writes, ever   │
                                               └────────────────────────┘
```

### 1. AI Mapping Agent (`mapping_agent/mapping_agent.py`)
Reads a raw HL7 v2 message, parses it field-by-field, and *proposes* a FHIR
mapping for each field: which FHIR resource/path it goes to, why, and how
confident the proposal is. Ambiguous or unusual fields (missing data, unknown
codes) are flagged `needs_human_review: true` rather than guessed at. This
replaces the step where a developer hand-writes a static mapping rule — the
agent does it, explains itself, and a human signs off once, not per-message.

This is the piece we are building first, because it has **no dependency on
IRIS at all** — it is pure Python today, and becomes an IRIS Embedded Python
module later without changing its logic.

### 2. Validation / Golden-Record Agent
Before anyone trusts the AI Mapping Agent's output in place of a legacy
mapping, this agent runs the *same* message through both paths (where a
legacy/expected mapping exists) and diffs the result. This is how a real
migration earns trust — you never cut over blind. It also runs standing
data-quality checks (missing required fields, malformed codes) independent of
any particular message.

### 3. Security / Audit Layer
Every mapping decision and every access to a record is logged — who, what,
when. Role-based access on PHI fields. Most importantly: **the AI agent never
writes a changed clinical record on its own** — this mirrors the
human-approval gate already built in the IHIP project (`IntegrationRecommendation`,
`ApprovalStatus` PENDING/APPROVED/REJECTED). That pattern is reused here
deliberately, because it is the actual mechanism that makes "AI-driven" safe
to say in a healthcare context.

### 4. Vector Search Knowledge Base
The piece that actually retires legacy lookup tables. Instead of a
hand-maintained code dictionary ("what does this hospital's custom status
code mean?"), legacy field dictionaries and FHIR implementation guides are
embedded and searched semantically — using IRIS Vector Search once we're
IRIS-side. The Mapping Agent queries this instead of a static if/else table.

### 5. Orchestrator Agent
The natural-language layer on top: "show me today's flagged mappings," "why
did this field fail validation." This is the one piece whose implementation
depends on whether the installed IRIS edition has native AI Hub/MCP support.
See `docs/IRIS_VERSION_DECISION.md` (to be filled in once the version check
comes back) — either way, components 1–4 underneath it don't change.

## Build order

1. **AI Mapping Agent**, validated locally against `test-messages/*.hl7` — in
   progress now.
2. **Validation/Golden-Record Agent**, diffing Mapping Agent output against
   hand-written expected mappings for the same sample messages.
3. **Security/Audit Layer** — reuses and extends the IHIP approval-gate
   pattern rather than inventing a new one.
4. **Vector Search Knowledge Base** — once on IRIS, ingest sample field
   dictionaries + FHIR guide excerpts.
5. **Orchestrator Agent** — last, once the AI Hub question is settled.

## Relationship to the IHIP project

This is a new, broader project, not a continuation of IHIP's BPL-based
pipeline. It reuses two things from IHIP deliberately: the sample HL7
messages in `test-messages/`, and the human-approval-gate safety pattern. It
does **not** reuse IHIP's BPL business processes, `MessageRegistry`, or
`IntegrationException` — this project's "legacy system" is simulated by the
hand-written mapping expectations we define in step 2, not by IHIP's
production.
