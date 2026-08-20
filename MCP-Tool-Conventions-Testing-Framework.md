# 按 MCP Tool Conventions 建测试框架

> 约定正文：[MCP Tool Conventions](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5731909688/MCP+Tool+Conventions)  
> 与 `mcp-servers` 仓库 [`docs/TOOL_CONVENTIONS.md`](https://github.com/LiveRamp/mcp-servers/blob/main/docs/TOOL_CONVENTIONS.md) 同源（Wiki 于 2026-08-19 从 `main` 镜像）。  
> 本文是 **how to test**：针对每一条约定，测试框架该查什么、放哪一层、怎么断言。  
> 不是约定本身（见 `TOOL_CONVENTIONS.md`），也不是「违规后线上/测试会怎样」（见 `TOOL_CONVENTIONS_FAILURES.md`）。

**状态：** 设计备忘 · **日期：** 2026-08-19  
**对照实现：** `mcp-servers` 的 `shared/testing/liveramp_mcp_testing/` + 各 server 的 `tests/protocol/test_contract.py`

---

## 0. 总原则：不要每个工具写死一套断言

目标是「不遵守约定就必须失败」，但 **不要** 把 B2 做成「每个工具一套硬编码断言」。那样会和 `skill-book` v2.0 一样脆化。

正确切法：

| 能机械检查的 | 放哪 |
|---|---|
| 只看 `tools/list` 就能判定 | 共享 **L1 / B2**（`contract.py` + `MCPContractSuite`） |
| 整个 agent 表面有没有漂移 | **L1b** snapshot（改名/丢工具/描述膨胀） |
| schema 是否真的会拒非法调用 | **L4-lite**（`call_tool`，不只是广告） |
| 必须看见发出去的 HTTP / 返回形状 | **L2**（respx + 代表性夹具） |
| OpenAPI 有、tool 没有 | **L2b**（spec − 排除名单 == `tools/list`） |
| agent 会不会选对工具、乱翻页 | **L6**（出 CI 门禁） |

**Mechanism vs content：** 「怎么查前缀 / cursor / Returns:」只写一次；「这个 server 的前缀是 `cleanroom_`、祖父名单里有哪些旧工具」跟着各 server。每个 server 只提供 `server_app` fixture，再三行继承：

```python
from liveramp_mcp_testing.suite import MCPContractSuite

class TestContract(MCPContractSuite):
    TOOL_NAME_PREFIX = "cleanroom"
```

适配器必须把 FastMCP / SDK 统一成一个 `mcp_client`，失败一律变成 `ProtocolError`。套件里不能出现 `if fastmcp`。

L1b snapshot 是安全网：它抓 **漂移**，不保证 **第一次就写对**。第一次写对要靠下面各节的窄规则。

---

## 1. Naming — `<server>_<verb>_<noun>`

Pattern: snake_case、小写；前缀是多 server 挂同一会话时 agent 能看到的唯一命名空间。动词词表：`get` / `list` / `get_all` / `create` / `update` / `delete` / `replay` / `resume` / `enable` / `configure`。名词是资源，不是操作（不要 `by_id`）。上游 typo 要 override，不要原样暴露。

### 框架怎么建

| 规则 | 输入 | 断言 | 层 | 默认开关 |
|---|---|---|---|---|
| 同一 server 内名字唯一 | `tools/list` | `duplicate_tool_names` 为空 | L1 | **always-on** |
| MCP 合法：`^[a-zA-Z0-9_-]{1,64}$` | 同上 | `illegal_tool_names` 为空 | L1 | **always-on** |
| 必须以 `{prefix}_` 开头 | 同上 + `TOOL_NAME_PREFIX` | `names_missing_prefix` 为空 | B2 | **opt-in** |
| 前缀后第一段必须是词表动词（`get_all` 按双 token） | 同上 + `ENFORCE_APPROVED_VERBS` | `unapproved_verbs` 为空 | B2 | **opt-in** |
| 禁止名字以 `_by_id` 结尾 | 同上 | 窄正则 | B2 | 建议新开 |
| 禁止原样保留上游 typo | 无法从本 server 的 list 单独判定 | snapshot 在 **改名** 时红；首次引入 typo 拦不住 | L1b | 人工 review snapshot |

### 实现要点

- 前缀必须 **opt-in**。混排表面（还没 namespaced）一开全红。新 server 从 `template/` 出生时就设 `TOOL_NAME_PREFIX`。
- 动词表只允许 `frozenset` 并集扩展，不允许「这个工具例外」。
- 失败信息指回约定 §1，例如：`unapproved verbs (see docs/TOOL_CONVENTIONS.md §1)`。
- 前缀缺失是 **跨 server 会话级** 问题；单测看不到「另一个 server 也叫 `get_all`」。所以前缀检查不能省，也不能用更长的 description 代替。

### 现状缺口

重名 / 非法名已 always-on。`cleanroom` / `ae` 已开前缀；动词检查默认关，目前主要 `ae-mcp` 打开。`by_id` 与 typo override 共享套件仍不查。

---

## 2. Annotations — 从操作语义机械推导

Wiki 表：

| Operation | `readOnlyHint` | `destructiveHint` | `idempotentHint` |
|---|---|---|---|
| GET（读） | true | false | true |
| POST / PATCH | false | true | false |
| PUT（替换） | false | true | true |
| DELETE | false | true | true |

全部工具 `openWorldHint: true`（调用的是会话外的外部系统）。

Annotation 错了 **不会抛异常**，会让 agent 该确认的不确认、不该重试的去重试（例如瞬时失败后重放非幂等 POST → 重复创建）。

### 框架怎么建

分两层，不要混：

**A. 自洽（不需要 spec，L1）**

- `readOnlyHint ∧ destructiveHint` → 永远失败。
- 缺 annotation 先不当失败（存量还没填全）；一旦填了就不能自相矛盾。
- 建议新增窄硬断言：凡是声明了 annotations 的工具，`openWorldHint` 必须为 `true`。不要只靠 snapshot 才发现漏了。

**B. 语义对照（需要知道 HTTP 方法）**

- **生成型 server：** 用 OpenAPI 的 `GET/POST/PUT/PATCH/DELETE` 对上表四元组断言。这是生成器 / L2b 单测，不是 `tools/list` 纯函数。
- **手写 FastMCP：** 每个 `@mcp.tool` 带 `http_method` 元数据，或在 L2 里看 respx 记录到的真实 method，再对照 hints。

不要按工具名写死「`create_*` 必须 destructive」——`get_all` 也可能是 POST search。以 **真实 HTTP 语义** 为准。

### 现状缺口

只查自相矛盾。POST 被标成 idempotent **不会红**。这是线上最危险、测试最空的洞之一。下一步是 method → hints 对照，而不是给每个工具写 annotation 金样。

---

## 3. Input schemas — 真 shape，不是扁平 blob

必须把完整 `requestBody`、顶层 `required`、以及 spec 里的校验关键字（`enum` / `format` / `pattern` / `minLength` / `maxLength` / `minimum` / `maximum` / `multipleOf` / `minItems` / `maxItems` / `uniqueItems` / `items` / `additionalProperties` / `default` / `examples`）传播到工具 schema。漏参（`cleanRoomID`）用 alias 译成 `cleanroomId`；spec bug 参数直接排除，不要双份暴露。

### 框架怎么建

| 规则 | 测法 | 层 |
|---|---|---|
| `inputSchema` 存在且是合法 JSON Schema | `jsonschema` `check_schema` | L1 |
| 有 `required` 就必须有对应 `properties`（不是 `{type: object}` 空壳） | `flat_object_blobs` | L1 |
| 漏必填必须在 **schema 层** 被拒，而不是上游 400 | 抽第一个声明了 `required` 的工具，`call_tool(name, {})` 期望 `ProtocolError` | L4-lite |
| spec 关键字 ⊆ tool `inputSchema` | 对每个 operation 做 schema 关键字 diff | **生成器测试 / L2b** |
| agent 侧只见 canonical 名 | `inputSchema.properties` 不得出现漏参黑名单（如 `cleanRoomID`） | L1 黑名单（可选） |
| 边界已翻译 | respx：发出去的 URL/body 仍是上游名字 | L2 `assert_upstream_request` |

无参工具（`properties` 空且 `required` 空）合法，不要误判成 blob。

### 实现要点

- 关键字完整性只能对 **OpenAPI 生成型** server 机械做。手写 FastMCP 没有「源 of truth」，只能靠 L1「非空壳」+ 人工 snapshot。
- SDK 的 `LiveRampMCPServer` handler 路径目前不在进 body 前校验 `inputSchema`。这些 server 必须显式 `EXPECT_SCHEMA_REJECTION = False`，并在文档里标成 **SDK gap**。修好 runtime 后再打开，不要用跳过假装已经校验。
- Alias 测试是 L2 内容：共享的是 `assert_upstream_request`；「这个工具把 `cleanroomId` 译成 `cleanRoomID`」是该 server 的夹具。

### 现状缺口

blob / 合法 schema / FastMCP 缺参拒绝已有。关键字是否从 spec 完整保留、漏参是否 alias，共享套件不查。

---

## 4. Output schemas — `type: object` + TOON + structuredContent

若工具 transform 了响应（JMESPath、手塑形），必须：

- 发出 `outputSchema`，且 MCP 要求 `type: object`；自然结果是数组/标量时包成 `{result: [...]}` / `{result: 42}`。
- 同时返回 `content`（TOON 文本，对话流）和 `structuredContent`（匹配 schema，给下游链式调用）。

不要为了躲 `type: object` 而丢掉 `outputSchema`。

### 框架怎么建

这是约定里 **覆盖最薄** 的一块，也是链式 agent 最容易从散文里抽错字段的地方。不要试图在 L1 对每个工具的字段列表写金样。

**窄规则（建议进 `contract.py`）：**

- 若 `outputSchema` 存在 → `type` 必须是 `object`（数组未包装会红）。
- 启发式「有 transform」：声明了 `outputSchema`，或 config 里有 jmespath。没 transform 的透传工具可豁免；一旦声明了 schema，调用就必须带 `structuredContent`。

**L2 helper（共享机制，每 server 喂一个代表性工具）：**

```text
assert_toon_and_structured(call_result, output_schema)
  - content 是 TOON 文本
  - structuredContent 是 object，且通过该 outputSchema 校验
  - 两者描述同一份数据（不要 TOON 一套、structured 另一套）
```

透传工具可以只抽 1–2 个做抽样；有 JMESPath 的生成型工具应至少各抽一个 list / get / create。

### 现状缺口

L1b snapshot 只有 `output_object: bool`。没有「transform 必须带 outputSchema」「必须返回 structuredContent」「content 必须是 TOON」。应优先加：`if outputSchema → type==object and call 带 structuredContent`。

---

## 5. Pagination — 只暴露 `cursor` / `nextCursor` / `hasMore`

统一可选输入 `cursor`（string）；输出 `nextCursor`（string 或 null）+ `hasMore`（boolean）。**Never** 把 `limit` / `offset` / `page` / `pageSize` 暴露给 agent。上游用 offset 或 body 分页时，在工具边界翻译。

原因：agent 管不好 offset——会丢、会双拉、会假设稳定排序。不透明 cursor 是唯一能在 LLM 循环里活下来的分页合同。

### 框架怎么建

| 规则 | 测法 | 层 |
|---|---|---|
| 输入禁止 raw 分页参数 | `properties ∩ {limit, offset, page, pageSize, page_size, pageNum, page_num}` | L1 **always-on** |
| 存量未迁移的名字 | `PAGINATION_LEGACY_TOOLS` 祖父名单；**只减不增** | 名单本身可加「不得变长」CI 告警 |
| 动词为 `list` / `get_all` 必须有可选 `cursor: string` | 按命名启发式 | B2 建议新开 |
| 返回带 `nextCursor` + `hasMore` | respx 喂两页上游数据：第一次 omit cursor，第二次带上次的 `nextCursor` | L2 |
| 边界翻译 | agent schema 里看不到 offset；发出去的请求仍是上游分页参数 | L2 |

祖父名单只允许 **当前已存在** 的名字。新 list 工具不在名单里就必须用 cursor，否则红。

### 现状缺口

输入泄漏会红（product / intelligence / ae / shared-internal 有祖父名单）。输出 `nextCursor` / `hasMore` 共享套件不查；`cleanroom-mcp` 有自己的分页单测，应抽成共享 L2 helper 再给其它 list 工具复用。

---

## 6. Description hygiene — 给 agent 的生产散文

Description 是 agent 决定 **何时调用** 的主信号。

**必须：**

- 每个工具以 `Returns:` 行结尾，且列出的字段与真实 transform 一致。
- 限制 transform 范围，不要把上游审计大 blob 泄漏给状态轮询工具。
- 全 server ID 字段 camelCase：`displayId` / `runId` / `nodeId`，禁止 `displayID` 与 `runId` 混用。

**禁止：**

- 把长 enum、例子、必填表塞进 description 字符串（放进 `inputSchema`）。PR #229 单是 `createQuestion` 就砍了约 25% 的 `tools/list` payload。
- 营销文案。

### 框架怎么建

| 规则 | 测法 | 层 |
|---|---|---|
| 最后一行以 `Returns:` 开头 | `missing_returns_lines` | B2 **opt-in**（`REQUIRE_RETURNS_LINE`） |
| `Returns:` 列出的字段 ⊆ `outputSchema.properties`（或 `{result}` 包装） | 解析 `Returns: {id, name, status}` | 建议新开窄规则 |
| 总 `tools/list` 字节上限 | 默认 40KB；生成型大目录可调到 60KB | L1b |
| 单条 description 字符上限 | 默认 8KB | L1b |
| 任意文案/schema 改动必须人工看 diff | `desc_len` + `desc_sha` fingerprint，**不要**把全文放进 snapshot | L1b |
| ID 全表面 camelCase | 扫 `inputSchema` / `outputSchema` 属性名：`*ID`、`*_ID` 失败；裸 `id` 允许 | 建议新开 |
| 长 enum 在 schema 不在 description | 启发式：description 里出现长 `` `a` \| `b` \| ... `` 则红 | 可后做；预算已能抓住最肥的回归 |

`REQUIRE_RETURNS_LINE` 在存量没改完前必须关。新 server / 已 retrofit 的 server（如 cleanroom PR #229 之后）应打开。套件只查「有没有这行」不够——对齐真实 shape 才是约定原文。

L1b 的预算是为了抓住 PR #229 那类 **payload 膨胀**；hash 是为了强迫 PR 作者看 description diff，不是为了在 CI 里自动判断文案好坏。

### 现状缺口

预算 + snapshot 已有。`REQUIRE_RETURNS_LINE` 全仓库仍关。没有 ID camelCase 扫描，也没有 Returns ↔ schema 字段对齐。

---

## 7. Capability completeness — spec 有则 tool 必须有

OpenAPI 里存在的 operation 如果没做成 tool，agent **根本调不到**，而且几乎不会有可见错误。这是最阴的一类失败。

### 框架怎么建（L2b，只对生成型 server）

```text
OpenAPI operations  −  explicit exclusion list  ==  tools/list names
```

规则：

- 排除名单必须带理由（deprecated / 内部 / 未发布）。无理由的排除等于静默丢能力。
- 新 operation 进了 pinned spec、不在排除名单、也不在 `tools/list` → CI 红。
- **U1 ≠ L2b。** U1 是「手写 parser 读的字段还在 spec 里」（parse safety）；L2b 是「每个 operation 都有对应 tool」（capability）。不要做成一个测试。

手写 FastMCP 没有 OpenAPI 源时，改成「产品能力清单 YAML vs `tools/list`」，仍然要有显式排除。

共享套件 **不要** 把 L2b 塞进 `MCPContractSuite`：不是每个 server 都有 spec。做成共享 helper + 每 server 一份 `exclusions.yaml`。

### 现状缺口

共享套件完全不查。这是「测不到、线上静默坏」清单里必须单独排期的一项。

---

## 8. Checklist → 测试落点

Wiki 文末 11 条，对应不要做成 11 个 per-tool 金样，而要收成上面的窄规则：

| Checklist | 框架落点 |
|---|---|
| 名字 `<server>_<verb>_<noun>` | L1 合法/唯一 + 打开 `TOOL_NAME_PREFIX` / `ENFORCE_APPROVED_VERBS` |
| Annotations 匹配语义 | 自洽 L1 + method→hints 对照（生成器或 L2） |
| 真 input schema + required + 关键字 | L1 blob + L4-lite + 生成器关键字 diff |
| Alias 漏参 / 排除 bug 参 | L2 请求形状 + 禁止暴露的参数名集合 |
| transform ⇒ `outputSchema` 且 `type: object` | 窄 L1：有 schema 则必须 object |
| `content`（TOON）+ `structuredContent` | L2 `assert_toon_and_structured` |
| list 用 cursor，禁止 limit/offset | L1 输入泄漏 + L2 输出 `nextCursor`/`hasMore` |
| `Returns:` 匹配 transform | opt-in 行存在 + 字段 ⊆ outputSchema |
| ID camelCase 端到端 | schema 属性扫描 |
| 长 enum 在 schema 不在 description | 预算 + 可选启发式 |
| 没有静默丢掉 spec operation | **L2b** |

失败信息一律指回约定章节（现有 suite 已有这种写法），这样红的是设计，不是神秘断言。

---

## 9. 包布局与接入方式

已有（`mcp-servers`）：

```text
shared/testing/liveramp_mcp_testing/
  client.py     FastMCP / SDK → 一个 connected client + ProtocolError
  contract.py   纯函数：dicts in, violation strings out（不 import pytest）
  surface.py    L1b 指纹 + 40KB / 8KB 预算
  suite.py      MCPContractSuite：L1 + L1b + B2 + L4-lite
  behavior.py   L2：assert_upstream_request / assert_structured_tool_error
  stub.py       假 header + respx（L2 / L6 共用确定性后端）
  asgi.py       L3 / L4 ASGI + 假 PermissionChecker
  scorers.py    L6（inspect_ai 懒加载）

servers/<name>/tests/protocol/test_contract.py   三行 subclass
servers/<name>/tests/protocol/conftest.py        server_app fixture
servers/template/tests/                          新 server 天生带 L1–L4-lite
```

断言重写必须在包 `__init__` 里 `pytest.register_assert_rewrite(...)`，否则 snapshot 失败没有 diff。

根 `Makefile` 的 `make test` 跑完全部 server；L6 单独 `make test-eval-harness` / `make eval-product`，不进 merge gate。

---

## 10. 落地顺序（在已有骨架上补洞）

若目标是「不遵守约定就必须失败」，优先补 **现在测不到、线上会静默坏** 的几条，而不是再扩 per-tool 表：

1. **打开已有 opt-in**  
   各 server 设 `TOOL_NAME_PREFIX`；描述 retrofit 后开 `REQUIRE_RETURNS_LINE`；命名已规范的开 `ENFORCE_APPROVED_VERBS`。
2. **窄规则进 `contract.py` / `suite.py`**  
   - `openWorldHint == true`（已声明 annotations 时）  
   - `list` / `get_all` 必须有 `cursor`  
   - 有 `outputSchema` 则 `type == object`  
   - ID 属性 camelCase  
   - 禁止工具名 `_by_id`
3. **L2 helper 扩一点**  
   `assert_toon_and_structured`、`assert_pagination_page`；alias 继续用 `assert_upstream_request`。
4. **L2b**  
   生成型 server：`spec_operations − exclusions == tool names`。
5. **关掉 SDK 豁免**  
   handler 真正做 schema 校验后，删除 `EXPECT_SCHEMA_REJECTION = False`。

### 现在会立刻红 vs 测不到

```text
会立刻红（协议套件 always-on）
  重名 / 非法名 / 坏 JSON Schema / 扁平 blob
  readOnly ∧ destructive / 新工具泄漏 limit·offset
  tools/list 超预算 / 描述超长 / snapshot 漂移
  未知 tool 没被拒 / FastMCP 漏 required 没在 schema 层拒

opt-in 才红（多数 server 还没开）
  缺 server 前缀 / 动词不在词表 / 缺 Returns:

现在测不到、线上会静默坏  ← 第 10 节要收的
  annotation 与 HTTP 语义不一致（重试 POST）
  丢掉 enum/format、漏参 alias
  无 outputSchema / 无 structuredContent / 数组未包装
  list 无 nextCursor/hasMore
  Returns: 与真实返回不一致
  spec 有、tool 没有
```

---

## 相关文档

| 文档 | 角色 |
|---|---|
| [MCP Tool Conventions](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5731909688/MCP+Tool+Conventions) | 约定 what / why（Wiki） |
| `TOOL_CONVENTIONS.md` | 同上，仓库 canonical |
| `TOOL_CONVENTIONS_FAILURES.md` | 违规 → 线上坏什么 → 现有测试红不红 |
| `Testing-Design-shared-test-infrastructure-for-mcp-servers.md` | L0–L6 / U0–U3 分层与共享库架构 |
| `Implementation-Plan-Shared-Testing-Library-for-mcp-servers-v6.md` | 共享库如何落地（Phase A–D 已做） |
| 本文 | **按约定章节** 设计测试：每条规则的输入、断言、层、缺口 |

**参考实现：** [cleanroom-mcp PR #229](https://github.com/LiveRamp/mcp-servers/pull/229)（把约定 retrofit 到 36 个生成工具）；[MCP spec — Tools](https://modelcontextprotocol.io/specification/server/tools)。
