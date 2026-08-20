# MCP 工具约定

> 原文：[docs/TOOL_CONVENTIONS.md](https://github.com/LiveRamp/mcp-servers/blob/main/docs/TOOL_CONVENTIONS.md)（`main` 分支）  
> 仓库：`LiveRamp/mcp-servers` · 索引更新时间：2026-05-28

本仓库各 MCP server 对外暴露工具时要遵守的约定。这些规则让 LLM agent **不必靠口口相传**就能用工具——命名可预测、schema 可信、响应可结构化渲染、分页能直接用。

本文讲的是 **是什么 / 为什么**，不是 **怎么做**。实现细节见 `ADD_TOOL_GUIDE.md` 以及各 server 的 `generator.py` / `config.yaml`。全文贯穿的实例是 [`cleanroom-mcp` PR #229](https://github.com/LiveRamp/mcp-servers/pull/229)，它把这些约定回装到了 36 个自动生成的工具上。

---

## 1. 命名

模式：`<server>_<verb>_<noun>`，snake_case，全小写。

| 好 | 差 |
|------|-----|
| `cleanroom_get_all` | `getAllCleanrooms` |
| `cleanroom_list_flow_runs` | `listCleanroomFlowRuns` |
| `cleanroom_create_question` | `createQuestion` |
| `cleanroom_get_flow_run_parameters` | `getCleanroomFlowRunparameters`（保留了上游 typo） |

**规则**

- 每个工具都以 server 身份做前缀（`cleanroom_`、`product_` 等）。同一会话里挂了多个 MCP server 时，agent 能看到的**唯一**命名空间就是这个。
- 动词来自一小套词汇：`get`（单个）、`list` / `get_all`（集合）、`create`、`update`、`delete`、`replay`、`resume`、`enable`、`configure`。选一个，并在整个 server 上保持一致。
- 名词是资源，**不是**操作：优先 `cleanroom_get_question`，而不是 `cleanroom_get_question_by_id`。工具带了 id 参数时，「按 id」是隐含的。
- 如果上游 spec 的名字是错的（typo、大小写别扭、含糊），覆盖它。工具名是面向 agent 的契约，不该复述后端的 bug。

---

## 2. Annotations

每个工具都要声明标准的 [MCP annotations](https://modelcontextprotocol.io/specification/server/tools#annotations)。从操作语义机械推导：

| 操作 | `readOnlyHint` | `destructiveHint` | `idempotentHint` |
|-----------|----------------|-------------------|------------------|
| `GET`（读） | true | false | true |
| `POST` / `PATCH`（创建 / 部分更新） | false | true | false |
| `PUT`（替换） | false | true | true |
| `DELETE` | false | true | true |

所有工具都设 `openWorldHint: true` —— 它们调用的是外部系统，状态不受 MCP session 边界约束。

为什么重要：annotations 让 client/agent 决定要不要确认、失败要不要重试、能不能并行跑。标错会**静默**搞坏 agent 行为——例如瞬时错误后，agent 把一个非幂等 POST 又跑了一遍。

---

## 3. 输入 schema

工具必须暴露**真实**的输入形态，不能是扁平的 `{type: object}` 一团。

**必须**

- 把 spec 里完整的 `requestBody` 形态传下去（或手写一份）。agent 应该看到真实字段——`filters`、`sortBy`、`search`——而不是靠猜。
- 把 `requestBody.required` 传到工具顶层的 `required` 列表。agent 漏了必填 body 字段，应该在 schema 层失败，而不是等上游 API 回 400。
- 保留 spec 提供的每一个 JSON Schema 校验关键字：
  - `enum`、`format`、`pattern`
  - `minLength`、`maxLength`
  - `minimum`、`maximum`、`multipleOf`
  - `minItems`、`maxItems`、`uniqueItems`
  - `items`、`additionalProperties`
  - `default`、`examples`

agent 用这些做校验、补全和自我纠正。剥掉它们，等于扔掉最便宜的一道 agent 护栏。

**参数别名，而不是漏水的参数**

如果上游 API 有大小写不一致或拼错的参数（例如 `cleanRoomID`），用规范 camelCase 名（`cleanroomId`）通过别名暴露，并在边界上做翻译。如果某个参数是 spec bug——API 根本不理它，或只在 body 里接受——直接排除，不要两个副本都暴露。agent 不该去跟后端的历史包袱谈判。

---

## 4. 输出 schema

如果工具会变换响应（JMESPath、手塑形等），就**必须**发出描述变换后形态的 `outputSchema`，并且同时返回：

- `content` — TOON 格式文本，给对话流
- `structuredContent` — 符合 `outputSchema` 的对象，给会校验或结构化渲染的 client

**规则：** MCP 要求 `outputSchema` 是 `type: object`。如果变换后的自然输出是数组或标量，包一层：`{result: [...]}` / `{result: 42}`。不要为了躲这条就丢掉 outputSchema。

为什么两个都要：文本保住对话模式；structuredContent 让下游 agent 和工具能可靠串联，而不必再解析散文。

---

## 5. 分页

每个 list 工具都用统一的一个 `cursor` 参数。**永远不要**把原始的 `limit` / `offset` / `page` / `pageSize` 暴露给 agent。

- 输入：可选 `cursor`（string）。第一次调用时 agent 省略它。
- 输出：`nextCursor`（string 或 null）和 `hasMore`（boolean）。
- 即使上游 API 在 request body 里分页，或用另一套方案，也套这条约定——在工具边界上翻译。

为什么：agent 不擅长管 offset。它们会弄丢、重复拉、或假设一个并不存在的稳定排序。不透明 cursor 是唯一能扛住循环里有 LLM 的分页契约。

---

## 6. 描述卫生

描述是 agent 判断*何时*调用该工具的主信号。按生产文案来写。

**必须**

- 每个工具以 `Returns:` 行结尾，点出 agent 会拿回哪些字段。要和工具实际返回的东西对齐——如果描述写 `{id, name, status}`，变换却产出一个裸列表，两边修一边。
- 约束变换。不要泄漏原始上游形态；只挑 agent 真正需要的字段。尤其是轮询状态的工具，永远不该把整坨 audit blob 返回去。
- 整个 server 的 ID 字段统一 camelCase：`displayId`、`runId`、`nodeId`。同一表面上永远不要混用 `displayID` / `runID` / `nodeID`。

**避免**

- 把长 enum 列表、examples、必填字段表塞进描述字符串。把它们挪到结构化的 `request_body_schema`（或 input schema）里，让 agent 能程序化内省。PR #229 单靠一个工具就把 `createQuestion` 的描述从整个 `tools/list` payload 里削掉了约 25%。
- 营销文案。描述是写给 agent 的，不是写给扫文档的开发者。

---

## 7. 能力完整性

如果 OpenAPI spec 里有某个 operation，却到不了工具层，agent 就根本用不了它——而且很少会有可见报错。

---

## 新增或评审工具的检查清单

- [ ] 名称遵循 `<server>_<verb>_<noun>` snake_case
- [ ] Annotations 与操作语义一致（`readOnlyHint` / `destructiveHint` / `idempotentHint`，`openWorldHint: true`）
- [ ] 输入 schema 暴露真实字段，保留 `required` 和全部校验关键字
- [ ] 给不一致的上游参数做别名；有 bug 的排除掉
- [ ] 若响应被变换，必须有 `outputSchema` 且为 `type: object`（需要时包成 `{result: ...}`）
- [ ] 同时返回 `content`（TOON）和 `structuredContent`
- [ ] List 工具使用 `cursor` / `nextCursor` / `hasMore` —— 不要原始 `limit`/`offset`
- [ ] 描述以 `Returns:` 行结尾，且与变换后形态一致
- [ ] ID 字段端到端都是 camelCase
- [ ] 长 enum / examples 放在 schema 里，不放描述里
- [ ] 没有静默丢掉任何 spec operation

---

## 参考

- [MCP spec — Tools](https://modelcontextprotocol.io/specification/server/tools)
- [`cleanroom-mcp` PR #229 — 工具接口总评审](https://github.com/LiveRamp/mcp-servers/pull/229)（实例）
- [`ADD_TOOL_GUIDE.md`](https://github.com/LiveRamp/mcp-servers/blob/main/docs/ADD_TOOL_GUIDE.md) — 实际如何加一个工具
