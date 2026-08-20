# 不遵守 MCP Tool Conventions 会导致哪些失败

约定正文：[MCP Tool Conventions](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5731909688/MCP+Tool+Conventions)（与 [`TOOL_CONVENTIONS.md`](TOOL_CONVENTIONS.md) 同源）。

失败分两类：

1. **线上 agent 行为坏掉** — 往往没有明显报错，表现为选错工具、重试写操作、从散文里抽错字段。
2. **测试套件变红** — 只覆盖能从 `tools/list` 机械检查的部分。共享套件是 `MCPContractSuite`（`shared/testing/liveramp_mcp_testing/suite.py`）。

本文按约定章节对照：违规 → 线上会怎样 → 现有测试会怎样。

---

## 1. Naming

| 违规 | 线上会怎样 | 测试会怎样 |
|------|------------|------------|
| 同一 server 内工具名重复 | 客户端 `tools/call` 打到错误实现，或会话里名字冲突 | **会红**：`test_tool_names_are_unique` |
| 名字非法（空、超 64、含非法字符） | 不符合 MCP 工具名语法，部分客户端拒绝注册 | **会红**：`test_tool_names_are_mcp_legal` |
| 没有 `<server>_` 前缀 | 多 server 挂同一会话时名字撞车，agent 调错服务 | **默认不红**。只有设了 `TOOL_NAME_PREFIX` 才查（cleanroom / ae 已开；product / billing 未开） |
| 动词不在约定词表 / camelCase | agent 猜不出名字，会 hallucinate `getAllCleanrooms` | **默认不红**。`ENFORCE_APPROVED_VERBS` 目前只有 `ae-mcp` 打开 |
| 名字里带 `by_id`、或原样保留上游 typo | agent 把 typo 当合同，后续改名会静默选错工具 | 共享套件**不查**；surface snapshot 在改名时会红，但首次引入 typo 不会拦 |

**核心失败：** 前缀缺失是跨 server 会话级问题，不是单测能从「本 server 的 `tools/list`」看出来的。LLM 写再长的 description 也修不了两个工具同名。

---

## 2. Annotations

| 违规 | 线上会怎样 | 测试会怎样 |
|------|------------|------------|
| `readOnlyHint` 和 `destructiveHint` 同时为 true | 客户端确认 / 并行 / 重试逻辑自相矛盾 | **会红**：`test_annotations_are_self_consistent` |
| POST 标成可重试（idempotent） | 瞬时失败后 agent 重放 POST → **重复创建** | **不红**。套件不对照 HTTP 方法 |
| GET 标成 destructive | 只读操作被要求确认，或拒绝并行 | **不红**（缺 annotation 也不当失败） |
| 漏了 `openWorldHint: true` | 客户端可能把外部系统当会话内封闭世界 | snapshot 能看到 annotation 变了；**没有「必须为 true」的硬断言** |

**核心失败：** annotation 错了不会抛异常，会让 agent **该确认的不确认、不该重试的去重试**。

---

## 3. Input schemas

| 违规 | 线上会怎样 | 测试会怎样 |
|------|------------|------------|
| 扁平 `{type: object}`，`required` 却有字段 | agent 猜字段；失败发生在上游 400，而不是 schema | **会红**：`test_input_schemas_are_not_flat_object_blobs` |
| `inputSchema` 无效 / 缺失 | 客户端无法校验，autocomplete 崩 | **会红**：`test_input_schemas_are_valid_json_schema` |
| `required` 没从 spec 传到工具顶层 | agent 漏必填字段，先打到后端再 400 | FastMCP **会红**（L4-lite `test_missing_required_argument_is_rejected`）；SDK server 把 `EXPECT_SCHEMA_REJECTION=False`，**故意不红** |
| 丢掉 `enum` / `format` / `pattern` 等 | agent 没法自纠，乱填枚举 | **不红**。只验证 schema 合法，不对照 OpenAPI 关键字是否完整 |
| 把 `cleanRoomID` 这种漏参暴露给 agent | agent 要自己和后端历史谈判，大小写各试一遍 | **不红**。需要 L2：断言发出去的请求已 alias |

---

## 4. Output schemas

| 违规 | 线上会怎样 | 测试会怎样 |
|------|------------|------------|
| 做了 transform 却没有 `outputSchema` | 下游没法按结构消费，只能解析散文 | snapshot 里有 `output_object` 布尔值；**没有「transform 必须带 outputSchema」** |
| 数组/标量没包成 `{result: ...}` | 违反 MCP：`outputSchema` 必须是 `type: object` | **不红** |
| 只有 `content`、没有 `structuredContent` | 链式调用靠再解析 TOON/自然语言，容易抽错字段 | **共享套件不查**；要在 L2 对 `tools/call` 的返回形状断言 |
| `content` 不是 TOON | 对话流还能看，但结构渲染客户端对不上 | **不红** |

这是约定里**测试覆盖最薄**的一块：现在几乎全靠人工 review + 个别 server 自己的 handler 测试。

---

## 5. Pagination

| 违规 | 线上会怎样 | 测试会怎样 |
|------|------------|------------|
| 暴露 `limit` / `offset` / `page` / `pageSize` | agent 丢 offset、重复拉页、假设稳定排序 | **会红**，除非名字在 `PAGINATION_LEGACY_TOOLS`（product / intelligence / ae / shared-internal 都有祖父名单） |
| 祖父名单里**再加新工具** | 新 list 工具继续把分页泄漏给 agent | 新名字不在名单里就会红；名单本身不会自动缩小 |
| 有 `cursor` 入参，但返回没有 `nextCursor` / `hasMore` | agent 不知道还有没有下一页，停早或死循环 | **共享套件不查输出**；cleanroom 有自己的 pagination 单测 |

**核心失败：** offset 分页在 LLM 循环里几乎必然翻页错；这是约定写「Never」的原因。

---

## 6. Description hygiene

| 违规 | 线上会怎样 | 测试会怎样 |
|------|------------|------------|
| 没有结尾 `Returns:` | agent 不知道会拿到哪些字段 | **默认 skip**。`REQUIRE_RETURNS_LINE` 全仓库目前都是关的 |
| `Returns:` 和真实 transform 对不上 | agent 按描述抽 `{id, name}`，实际是裸 list | **不红**（套件只看有没有这行，不看内容是否匹配） |
| 把大段 enum / 必填表塞进 description | `tools/list` 膨胀，**每次请求都吃 context**，选工具变差 | **可能红**：`test_tools_list_within_byte_budget`（默认 40KB，cleanroom 60KB）、`test_no_description_exceeds_ceiling`（8KB） |
| 营销文案、ID 大小写混用（`runID` vs `runId`） | agent 选工具犹豫，或用错字段名 | snapshot 在文案改动时会红（hash）；**没有 ID camelCase 扫描** |

L1b snapshot 是这里的安全网：改名、改 schema、改 annotation、改描述都会逼一次人工看 diff。它抓的是**漂移**，不是「第一次就写对」。

---

## 7. Capability completeness

| 违规 | 线上会怎样 | 测试会怎样 |
|------|------------|------------|
| OpenAPI 里有的 operation 没做成 tool | agent **根本调不到**，也没有报错提示「缺这个能力」 | **共享套件完全不查**。需要 L2b：spec 路径 × method vs `tools/list` |

这是最阴的一类失败：功能缺失在运行时是静默的。

---

## 总图：违规 → 谁买单

```text
会立刻红（协议套件 always-on）
  重名 / 非法名 / 坏 JSON Schema / 扁平 blob
  readOnly∧destructive / 新工具泄漏 limit·offset
  tools/list 超预算 / 描述超长 / snapshot 漂移
  未知 tool 没被拒 / FastMCP 漏 required 没在 schema 层拒

opt-in 才红（多数 server 还没开）
  缺 server 前缀 / 动词不在词表 / 缺 Returns:

现在测不到、线上会静默坏
  annotation 与 HTTP 语义不一致（重试 POST）
  丢掉 enum/format、漏参 alias
  无 outputSchema / 无 structuredContent / 数组未包装
  list 无 nextCursor/hasMore
  Returns: 与真实返回不一致
  spec 有、tool 没有
```

如果目标是「不遵守约定就必须失败」，下一步不该把 B2 做成「每个工具写死一套断言」，而应把上面「测不到」的几条收成**窄的、可机械检查的规则**（例如：有 transform 则 `outputSchema.type == object`；`list` / `get_all` 必须有 `cursor`；OpenAPI 覆盖率），其余仍靠 snapshot + 代表性 L2，避免整表脆化。

---

## 相关文档

- [`TOOL_CONVENTIONS.md`](TOOL_CONVENTIONS.md) — 约定本身（what / why）
- [`TESTING_DESIGN.md`](TESTING_DESIGN.md) — L1 / L1b / B2 / L2b 分层
- [`ADD_TOOL_GUIDE.md`](ADD_TOOL_GUIDE.md) — 如何加工具
- Wiki：[MCP Tool Conventions](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5731909688/MCP+Tool+Conventions)
