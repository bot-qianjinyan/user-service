# Testing Framework for MCP Tool Conventions

This page is **how to test** each rule in [MCP Tool Conventions](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5731909688/MCP+Tool+Conventions).

It is not the conventions themselves (`TOOL_CONVENTIONS.md`). It is not “what breaks if you skip a rule” (`TOOL_CONVENTIONS_FAILURES.md`).

**Status:** design note · **Date:** 2026-08-19  
**Code:** `shared/testing/liveramp_mcp_testing/` and each server’s `tests/protocol/test_contract.py`

Canonical source in GitHub: [docs/TOOL_CONVENTIONS.md](https://github.com/LiveRamp/mcp-servers/blob/main/docs/TOOL_CONVENTIONS.md).

---

## 0. Do not write one hardcoded test per tool

We want “break a convention → test fails”. We do **not** want a giant table of per-tool golden asserts. That gets brittle (same lesson as `skill-book` v2.0).

Put each check in the right layer:

| What you can check | Where it lives |
| --- | --- |
| True or false from `tools/list` alone | Shared **L1 / B2** (`contract.py` + `MCPContractSuite`) |
| Did the whole agent surface drift? (rename, drop a tool, bloated description) | **L1b** snapshot |
| Does the schema **actually reject** a bad call — not only advertise the fields? | **L4-lite** (`call_tool`) |
| Need to see the outbound HTTP request or the return shape | **L2** (respx + a few fixtures) |
| OpenAPI has an operation, but there is no tool | **L2b** (`spec − exclusions == tools/list`) |
| Will an LLM pick the right tool and paginate correctly? | **L6** (out of the merge gate) |

**Mechanism vs content:** “how to check a prefix / cursor / `Returns:` line” is written once. “This server’s prefix is `cleanroom_`; these old tools are grandfathered” stays with that server.

Each server supplies a `server_app` fixture and a three-line subclass:

```python
from liveramp_mcp_testing.suite import MCPContractSuite

class TestContract(MCPContractSuite):
    TOOL_NAME_PREFIX = "cleanroom"
```

The adapter must hide FastMCP vs SDK behind one `mcp_client`. Failures become `ProtocolError`. The suite must never `if fastmcp`.

The L1b snapshot is a safety net: it catches **drift**. It does not prove the first version was correct. First-time correctness comes from the narrow rules below.

**What “not only advertised” means:** `tools/list` can *claim* `required: ["cleanroomId"]`. L4-lite actually calls the tool with `{}` and expects a protocol error *before* the handler runs. If the call still hits the upstream API and comes back as HTTP 400, the schema was only a label — the contract was not enforced.

---

## 1. Naming — `<server>_<verb>_<noun>`

Pattern: `snake_case`, lower-case. The prefix is the only namespace an agent sees when several servers share a session.

Approved verbs: `get`, `list`, `get_all`, `create`, `update`, `delete`, `replay`, `resume`, `enable`, `configure`.

The noun is the resource, not the operation (no `by_id`). If the upstream name is a typo, override it. Do not expose the bug to the agent.

### How to test it

| Rule | Input | Assert | Layer | Default |
| --- | --- | --- | --- | --- |
| Names are unique on one server | `tools/list` | `duplicate_tool_names` is empty | L1 | **always-on** |
| MCP-legal: `^[a-zA-Z0-9_-]{1,64}$` | same | `illegal_tool_names` is empty | L1 | **always-on** |
| Name starts with `{prefix}_` | same + `TOOL_NAME_PREFIX` | `names_missing_prefix` is empty | B2 | **opt-in** |
| Token after the prefix is an approved verb (`get_all` is two tokens) | same + `ENFORCE_APPROVED_VERBS` | `unapproved_verbs` is empty | B2 | **opt-in** |
| Name must not end with `_by_id` | same | narrow regex | B2 | add this |
| Do not copy an upstream typo | cannot tell from one server’s list | snapshot fails on a **rename**; first-time typos slip through | L1b | human review of the snapshot |

### Notes

- Prefix checks must be **opt-in**. A mixed surface that is not namespaced yet will fail everything. New servers should set `TOOL_NAME_PREFIX` from `template/`.
- Extend the verb list with a `frozenset` union. Do not add per-tool exceptions.
- Failure messages should point at conventions §1, e.g. `unapproved verbs (see docs/TOOL_CONVENTIONS.md §1)`.
- A missing prefix is a **cross-server** problem. One server’s tests cannot see that another server also named a tool `get_all`. A longer description does not fix a name collision.

### Gaps today

Unique / legal names are always-on. `cleanroom` and `ae` turned on the prefix. Verb checks are off by default (mainly `ae-mcp` has them on). `_by_id` and typo overrides are not checked in the shared suite.

---

## 2. Annotations — derive them from HTTP semantics

| Operation | `readOnlyHint` | `destructiveHint` | `idempotentHint` |
| --- | --- | --- | --- |
| GET (read) | true | false | true |
| POST / PATCH | false | true | false |
| PUT (replace) | false | true | true |
| DELETE | false | true | true |

Every tool gets `openWorldHint: true` — these calls hit external systems, not session-local state.

Wrong annotations do **not** throw. They make the agent confirm the wrong things, or retry a non-idempotent POST after a blip — and create a duplicate.

### How to test it

Keep two layers separate:

**A. Self-consistency (no spec needed, L1)**

- `readOnlyHint` and `destructiveHint` both true → always fail.
- Missing annotations are not a failure yet (many surfaces still omit them). Once present, they must not contradict.
- Add a narrow assert: if a tool declares annotations, `openWorldHint` must be `true`. Do not rely on the snapshot alone.

**B. Match the real HTTP method**

- **Spec-generated servers:** map OpenAPI `GET/POST/PUT/PATCH/DELETE` to the table above. This is a generator / L2b test, not a pure `tools/list` function.
- **Hand-written FastMCP:** attach `http_method` metadata on `@mcp.tool`, or read the method respx recorded in L2, then compare hints.

Do not hardcode “every `create_*` is destructive”. A `get_all` tool might be a POST search. Use the **real HTTP method**.

### Gaps today

We only catch self-contradiction. A POST marked idempotent does **not** fail. That is one of the most dangerous production holes. Next step: method → hints. Not a golden annotation blob per tool.

---

## 3. Input schemas — the real shape, not a flat blob

Propagate the full `requestBody`, top-level `required`, and every validation keyword the spec provides (`enum`, `format`, `pattern`, `minLength`, `maxLength`, `minimum`, `maximum`, `multipleOf`, `minItems`, `maxItems`, `uniqueItems`, `items`, `additionalProperties`, `default`, `examples`).

Alias leaky names (`cleanRoomID` → `cleanroomId`). Drop spec-bug params instead of exposing both copies.

### How to test it

| Rule | How | Layer |
| --- | --- | --- |
| `inputSchema` exists and is valid JSON Schema | `jsonschema` `check_schema` | L1 |
| If `required` is set, matching `properties` must exist (not `{type: object}` with no fields) | `flat_object_blobs` | L1 |
| Missing required args fail at the **schema layer**, not as an upstream 400 | Call the first tool with `required` using `{}`; expect `ProtocolError` | L4-lite |
| Spec keywords ⊆ tool `inputSchema` | Keyword diff per operation | **generator tests / L2b** |
| Agent only sees canonical names | `inputSchema.properties` must not contain the leaky-name denylist | L1 denylist (optional) |
| Translation at the boundary | respx: the outbound URL/body still uses the upstream name | L2 `assert_upstream_request` |

A no-arg tool (`properties` empty and `required` empty) is fine. Do not flag it as a blob.

### Notes

- Keyword completeness is mechanical only for **OpenAPI-generated** servers. Hand-written FastMCP has no spec source of truth — use L1 “not a blob” plus a human snapshot review.
- The SDK `LiveRampMCPServer` path does not validate `inputSchema` before the handler. Those servers must set `EXPECT_SCHEMA_REJECTION = False` and label it an **SDK gap**. Turn the flag on after the runtime is fixed. Do not skip the test and pretend validation exists.
- Alias checks are L2 content. The shared piece is `assert_upstream_request`. “This tool maps `cleanroomId` to `cleanRoomID`” is that server’s fixture.

### Gaps today

Blob / valid schema / FastMCP missing-arg rejection exist. The shared suite does not check that spec keywords survived, or that leaky params were aliased.

---

## 4. Output schemas — `type: object` + TOON + structuredContent

If a tool transforms its response (JMESPath, hand-shaping), it must:

- Publish an `outputSchema` with `type: object`. Wrap arrays/scalars as `{result: [...]}` / `{result: 42}`.
- Return both `content` (TOON text for chat) and `structuredContent` (object matching the schema, for chaining).

Do not drop `outputSchema` just to dodge the `type: object` rule.

### How to test it

This is the **thinnest** coverage today — and the easiest way for a chaining agent to pull the wrong field out of prose. Do not golden-list every field in L1.

**Narrow rules (add to `contract.py`):**

- If `outputSchema` exists → `type` must be `object` (an unwrapped array fails).
- Heuristic for “has a transform”: it declares `outputSchema`, or config has jmespath. Pass-through tools can skip. Once a schema is declared, the call must include `structuredContent`.

**L2 helper (shared mechanism; each server feeds one typical tool):**

```text
assert_toon_and_structured(call_result, output_schema)
  - content is TOON text
  - structuredContent is an object that validates against outputSchema
  - both describe the same data (do not ship two different shapes)
```

Sample 1–2 pass-through tools. For generated tools with JMESPath, sample at least one list, one get, and one create.

### Gaps today

The L1b snapshot only stores `output_object: bool`. There is no “transform requires outputSchema”, no “must return structuredContent”, no “content must be TOON”. Add first: `if outputSchema → type==object` and the call includes `structuredContent`.

---

## 5. Pagination — only `cursor` / `nextCursor` / `hasMore`

Input: optional `cursor` (string). Output: `nextCursor` (string or null) and `hasMore` (boolean).

**Never** expose `limit` / `offset` / `page` / `pageSize` to the agent. If the upstream API uses offset or body pagination, translate at the tool boundary.

Agents are bad at offsets: they lose them, double-fetch, or assume a stable order. An opaque cursor is the only pagination contract that survives an LLM in the loop.

### How to test it

| Rule | How | Layer |
| --- | --- | --- |
| Do not expose raw pagination params | `properties ∩ {limit, offset, page, pageSize, page_size, pageNum, page_num}` | L1 **always-on** |
| Not-yet-migrated names | `PAGINATION_LEGACY_TOOLS` grandfather list; **shrink only, never grow** | optional CI alert if the list grows |
| `list` / `get_all` tools must take optional `cursor: string` | naming heuristic | B2 — add this |
| Response has `nextCursor` + `hasMore` | respx serves two pages: first call omits cursor, second uses `nextCursor` | L2 |
| Translation at the boundary | agent schema has no offset; outbound request still uses upstream paging | L2 |

The grandfather list may only contain names that **already exist**. A new list tool not on the list must use `cursor`, or the test fails.

### Gaps today

Leaked input params fail (product / intelligence / ae / shared-internal have grandfather lists). The shared suite does not check output `nextCursor` / `hasMore`. `cleanroom-mcp` has its own pagination tests — lift those into a shared L2 helper.

---

## 6. Description hygiene — production prose for the agent

The description is the agent’s main signal for **when** to call the tool.

**Required:**

- Every tool ends with a `Returns:` line. The fields listed must match the real transform.
- Bound the transform. Status-polling tools must not dump whole upstream audit blobs.
- ID fields are camelCase across the server: `displayId`, `runId`, `nodeId`. Never mix `displayID` and `runId`.

**Avoid:**

- Long enum lists, examples, or required-field tables in the description string. Put them in `inputSchema`. [PR #229](https://github.com/LiveRamp/mcp-servers/pull/229) cut ~25% of the `tools/list` payload by doing this for `createQuestion` alone.
- Marketing copy.

### How to test it

| Rule | How | Layer |
| --- | --- | --- |
| Last line starts with `Returns:` | `missing_returns_lines` | B2 **opt-in** (`REQUIRE_RETURNS_LINE`) |
| Fields in `Returns:` ⊆ `outputSchema.properties` (or the `{result}` wrapper) | parse `Returns: {id, name, status}` | add this |
| Total `tools/list` byte budget | default 40KB; large generated catalogs can use 60KB | L1b |
| Single description character ceiling | default 8KB | L1b |
| Any wording/schema change needs a human-reviewed diff | `desc_len` + `desc_sha` fingerprint; **do not** snapshot the full prose | L1b |
| IDs are camelCase on the whole surface | scan `inputSchema` / `outputSchema` property names: `*ID` / `*_ID` fail; bare `id` is ok | add this |
| Long enums live in the schema, not the description | heuristic: a long backtick enum list in the description fails | later; the budget already catches the fattest regressions |

Keep `REQUIRE_RETURNS_LINE` off until existing descriptions are retrofitted. New servers and retrofitted ones (cleanroom after PR #229) should turn it on. Checking that the line *exists* is not enough — it must match the real shape.

The L1b budget catches **payload bloat** (the PR #229 class of bug). The hash forces the author to look at the description diff. CI should not try to grade writing quality.

### Gaps today

Budget + snapshot exist. `REQUIRE_RETURNS_LINE` is still off everywhere. No camelCase ID scan. No Returns ↔ schema field match.

---

## 7. Capability completeness — if the spec has it, there must be a tool

If an OpenAPI operation is not a tool, the agent **cannot call it**, and there is usually no error. This is the quietest failure.

### How to test it (L2b, generated servers only)

```text
OpenAPI operations  −  explicit exclusion list  ==  tools/list names
```

Rules:

- Every exclusion needs a reason (deprecated / internal / unpublished). An unexplained exclusion is a silent drop.
- New operation in the pinned spec, not excluded, not in `tools/list` → CI fails.
- **U1 is not L2b.** U1 = “fields our parser reads still exist in the spec” (parse safety). L2b = “every operation has a tool” (capability). Do not merge them.

Hand-written FastMCP has no OpenAPI source. Use a product capability YAML vs `tools/list`, still with explicit exclusions.

Do **not** put L2b inside `MCPContractSuite` — not every server has a spec. Ship a shared helper plus one `exclusions.yaml` per server.

### Gaps today

The shared suite does not check this at all. Schedule it on its own. It is on the “untested, fails silently in prod” list.

---

## 8. Checklist → where the test lives

The 11 items at the bottom of the conventions page should become the narrow rules above — not 11 golden files per tool.

| Checklist item | Test |
| --- | --- |
| Name is `<server>_<verb>_<noun>` | L1 unique/legal + turn on `TOOL_NAME_PREFIX` / `ENFORCE_APPROVED_VERBS` |
| Annotations match semantics | L1 self-consistency + method → hints (generator or L2) |
| Real input schema + required + keywords | L1 blob + L4-lite + generator keyword diff |
| Alias leaky params; drop buggy ones | L2 request shape + denylist of names the agent must not see |
| Transform ⇒ `outputSchema` with `type: object` | narrow L1: if schema exists, it is an object |
| `content` (TOON) + `structuredContent` | L2 `assert_toon_and_structured` |
| List tools use cursor; no raw limit/offset | L1 leaked inputs + L2 `nextCursor` / `hasMore` |
| `Returns:` matches the transform | opt-in line exists + fields ⊆ outputSchema |
| IDs camelCase end-to-end | schema property scan |
| Long enums in the schema, not the description | budget + optional heuristic |
| No spec operation dropped in silence | **L2b** |

Failure messages should point at the conventions section (the suite already does this). A red test should mean a design miss, not a mysterious assert.

---

## 9. Package layout and how a server opts in

Already in `mcp-servers`:

```text
shared/testing/liveramp_mcp_testing/
  client.py     FastMCP / SDK → one connected client + ProtocolError
  contract.py   pure functions: dicts in, violation strings out (no pytest import)
  surface.py    L1b fingerprint + 40KB / 8KB budgets
  suite.py      MCPContractSuite: L1 + L1b + B2 + L4-lite
  behavior.py   L2: assert_upstream_request / assert_structured_tool_error
  stub.py       fake headers + respx (shared by L2 and L6)
  asgi.py       L3 / L4 ASGI + fake PermissionChecker
  scorers.py    L6 (inspect_ai loaded lazily)

servers/<name>/tests/protocol/test_contract.py   three-line subclass
servers/<name>/tests/protocol/conftest.py        server_app fixture
servers/template/tests/                          new servers are born with L1–L4-lite
```

Register `pytest.register_assert_rewrite(...)` in the package `__init__`, or snapshot failures have no diff.

Root `make test` runs every server. L6 is `make test-eval-harness` / `make eval-product` and stays out of the merge gate.

---

## 10. What to build next (close holes on the existing skeleton)

If the bar is “break a convention → fail”, fill the **untested, silent-in-prod** holes first. Do not grow per-tool tables.

1. **Turn on existing opt-ins**  
   Set `TOOL_NAME_PREFIX` on each server. After descriptions are retrofitted, turn on `REQUIRE_RETURNS_LINE`. Turn on `ENFORCE_APPROVED_VERBS` where names already follow the vocabulary.
2. **Add narrow rules to `contract.py` / `suite.py`**
   - `openWorldHint == true` when annotations are present
   - `list` / `get_all` must have `cursor`
   - if `outputSchema` exists, `type == object`
   - ID properties are camelCase
   - tool names must not end with `_by_id`
3. **Grow L2 helpers a little**  
   `assert_toon_and_structured`, `assert_pagination_page`. Keep using `assert_upstream_request` for aliases.
4. **L2b**  
   Generated servers: `spec_operations − exclusions == tool names`.
5. **Drop the SDK skip**  
   After handlers validate the schema, delete `EXPECT_SCHEMA_REJECTION = False`.

### What fails today vs what we still miss

```text
Fails now (protocol suite, always-on)
  duplicate / illegal names / bad JSON Schema / flat blobs
  readOnly ∧ destructive / new tools leaking limit·offset
  tools/list over budget / description too long / snapshot drift
  unknown tool not rejected / FastMCP missing required not rejected at schema layer

Fails only if the server opts in (most have not)
  missing server prefix / verb not in the vocabulary / missing Returns:

Untested — fails silently in prod  ← section 10 is for these
  annotations do not match HTTP semantics (retrying POST)
  dropped enum/format, leaky param aliases
  no outputSchema / no structuredContent / array not wrapped
  list tools with no nextCursor/hasMore
  Returns: does not match the real payload
  spec has it, tool does not
```

---

## Related docs

| Doc | Role |
| --- | --- |
| [MCP Tool Conventions](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5731909688/MCP+Tool+Conventions) | What / why (this page’s parent) |
| `TOOL_CONVENTIONS.md` | Same contract, canonical in git |
| `TOOL_CONVENTIONS_FAILURES.md` | Skip a rule → what breaks in prod vs what turns tests red |
| [Testing Design](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5720768530/Testing+Design+shared+test+infrastructure+for+mcp-servers) | L0–L6 / U0–U3 layers and the shared library |
| [Implementation Plan](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5721260659/Implementation+Plan+Shared+Testing+Library+for+mcp-servers) | How the shared library landed (Phases A–D done) |
| This page | **Per convention:** what to assert, which layer, current gaps |

**Worked example:** [cleanroom-mcp PR #229](https://github.com/LiveRamp/mcp-servers/pull/229) (36 generated tools retrofitted). **Spec:** [MCP Tools](https://modelcontextprotocol.io/specification/server/tools).
