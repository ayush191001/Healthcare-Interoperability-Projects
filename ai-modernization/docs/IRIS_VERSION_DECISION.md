# IRIS AI Hub availability — decision

**Checked:** 2026-12-26, via Management Portal (instance `IRISHEALTH`).

- Version: `2026.2` (confirmed via `##class(%SYSTEM.Version).GetNumber()`)
- License: **InterSystems IRIS Community**
- Management Portal top-level menu: Home, Health, Analytics, Interoperability,
  System Operation, System Explorer, System Administration — **no "AI Hub" or
  "AI/ML" entry present**.

**Conclusion:** AI Hub is not bundled with Community Edition, even on this
recent a build. We are not blocked by this — only the Orchestrator Agent and
the MCP-exposure mechanism depend on it.

**Decision:** build the MCP-serving layer ourselves, in Embedded Python,
rather than relying on IRIS's native AI Hub support. Embedded Python itself
is a standard (non-premium) IRIS capability since 2021.1 and is assumed
available on this instance without further checking.

**What this changes:** nothing about components 1-4 in ARCHITECTURE.md (AI
Mapping Agent, Validation/Golden-Record Agent, Security/Audit Layer, Vector
Search KB) — all of those were always planned as Embedded-Python-compatible
regardless. Only component 5 (Orchestrator Agent) is affected: instead of
registering tools with IRIS's native MCP service, we write a small Embedded
Python MCP server module ourselves, exposing the same tools (SQL queries,
vector search, interoperability message lookups) by hand. The concepts you
learn are the same either way — what AI Hub would give you natively, we're
building explicitly instead, which if anything makes the mechanics more
visible, not less.
