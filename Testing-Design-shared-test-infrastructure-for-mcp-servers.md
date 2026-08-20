# 测试设计 — `mcp-servers` 共享测试基础设施

> 原文：[Testing Design — shared test infrastructure for mcp-servers](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5720768530/Testing+Design+shared+test+infrastructure+for+mcp-servers)  
> 空间：CI · 页面 ID：5720768530 · **版本 16**（2026-08-18 20:39 UTC+8）  
> 子页面：[实施计划 — 共享测试库](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5721260659/Implementation+Plan+Shared+Testing+Library+for+mcp-servers)

**状态：** proposal · **Owner：** QENG · 页面标注 Last updated：2026-08-11（Confluence 版本时间为 2026-08-18）

如何用**一个共享库**测试 MCP server，而不是每个 server 各自重造。（这些测试强制执行的工具契约是 `TOOL_CONVENTIONS.md`。）

---

## 1. 问题

[mcp-servers](https://github.com/LiveRamp/mcp-servers) 里有很多 MCP server，用两种方式构建——手写 **FastMCP** 和 **OpenAPI 生成的 SDK**。今天有三个缺口：

1. **临时拼凑。** 每个 server 自己长出测试文件，没有对「测好一个 MCP server 该查什么」的共享定义。
2. **表面无人看守。** 一个 server 真正的契约是它的 `tools/list` 输出。没有人拦住工具被改名、改类型、删掉，或描述把 payload 撑爆（见 [PR #229](https://github.com/LiveRamp/mcp-servers/pull/229)），也没人查 LLM 是否真的会正确使用这些工具。
3. **无法复用。** 「怎么测一个 MCP server」大多是协议层、各 server 都一样，却按 server 重写一遍；`servers/template/` 不带任何测试。

## 2. 价值

* 无论怎么构建，每个 server 同一条质量杠。
* 表面漂移和 payload 膨胀会让测试失败，而不是在 prod 里把 agent 拖垮。
* 新 server 从 `template/` 继承套件——边际成本接近零。
* 失败会指回 `TOOL_CONVENTIONS.md`，改进的是设计，而不只是把门禁卡住。
* 除 L5 外全部本地、无凭证、可重复（hermetic），能进 CI 门禁。

## 3. 设计

### 3.1 分层模型 — 两条轴

一个 server 夹在两条边界之间，所以测试沿两条轴走，并在一条缝上汇合：

* **L 系列（MCP 表面，server ↔ agent）** — 本设计库就是为这条轴建的。机制由协议驱动、与具体 server 无关，因此能抽进共享包。
* **U 系列（上游边缘，server ↔ 上游 API）** — 弹性、spec 兼容、响应形态契约。这是 §3.4 为 L 系列去 **mock** 的那条边界；U 系列则直接测它。大多是按 server 的内容（钉死的 spec/契约），不是共享机制。
* **缝 — 优雅降级** — 下游错误被翻译成 MCP 原生的 `ToolError`。归 L 系列所有，用 L2 harness 测（在 httpx 边界用 respx 断言 `ToolError`）。

| **层** | **验证什么** | **进 CI 门禁？** | **优先级** |
| --- | --- | --- | --- |
| L0 Smoke | 进程能起来、`tools/list` 有返回、容器能答 `/health` —— 更深测试之前最低限度的「它真的在跑」。 | 是 | **P0** |
| L1 Tool contract | 每个工具名称唯一、符合 MCP 规范、≤64 字符；`inputSchema` 是合法 JSON Schema，且不是扁平的 `{type: object}` 一团；以及 `TOOL_CONVENTIONS.md` 里可机械检查的那一半（命名模式、annotations 自洽、分页用 `cursor`、有 `Returns:` 行、描述上限 + 总 payload 预算）。 | 是 | **P0** |
| L1b Surface drift | 整份 `tools/list`（外加 resources/prompts）的归一化指纹，对照已提交的 golden snapshot —— 拦住工具/字段被**改名、删掉、改类型、重排**，以及描述把 **payload 撑爆**。有意变更用 `--snapshot-update` 重新生成。 | 是 | **P0** |
| L2 Behaviour | 工具函数体跑起来，并在 `httpx` 边界构造出**正确的上游请求**（URL、query params、JSON body）；下游失败以带 service + status 的结构化 `ToolError` 浮出，而不是裸异常（优雅降级缝）。 | 是 | **P1** |
| L2b Capability completeness | 对 spec 生成的 server，**每个 OpenAPI operation 都映射到一个工具**——没有静默缺失——用 spec vs `tools/list` 的 diff 强制，并带显式排除列表。 | 是 | **P2** |
| L3 Permissions | 用假的 `PermissionChecker`，敏感工具对未授权调用者 **deny**、对授权者 **allow**；每个非 `readOnlyHint` 的工具都映射到一个权限（故意公开的工具进 allow-list）。 | 是 | **P0** |
| L4 / L4-lite | **L4-lite（内存）：** `tools/list` 有内容；未知工具和缺必填参数的调用被拒绝（schema 被强制执行，而不只是写在广告上）。**L4（ASGI 传输）：** 缺 token 返回 401、畸形 JSON-RPC 被拒绝、`initialize` 版本握手、host/origin 守卫、`/health` + `/metrics`。 | 是 | **P1**（L4-lite 为 **P0**） |
| L5 E2E | **同一套 L1 / L4-lite 套件改指向真实已部署环境**，带真实 token —— 鉴权、握手、真实上游调用端到端能通。不涉及模型。 | 不进门禁 | Defer |
| L6 Server eval | LLM 驱动工具时能**选对工具、排出多步工作流、传入正确参数、并从错误中恢复**（轨迹）；再加上答案**质量**（忠实、无幻觉），用 LLM judges。 | 不进门禁 | **P1** |
| **U0 Circuit breaker** | 共享熔断器的 `CLOSED → OPEN → HALF_OPEN` 转换、滚动窗口失败计数 + 过期、重试策略（只读工具可重试，mutation 永不重试），以及并发下的行为。 | 是 | Adopt（CR Server 已完成） |
| **U1 Spec compatibility** | **手写 parser 实际读取的那些字段** 仍存在于钉死的上游 OpenAPI spec —— 防止字段被改名/删除后静默变成 `None`（解析安全，**不是**能力覆盖 —— ≠ L2b）。 | 是 | **P1** |
| **U2 Consumer contract (Pact)** | 代码所依赖的**精确响应形态**（例如 `integrationID` 作为位置数组、destination 的 `name`/`logoUrl`、distribution-manager 的 `id`/`name`/`status`），发布为 consumer contract 供 provider 校验。 | 是（一旦 broker + provider 校验就绪） | **P1** |
| **U3 Nightly drift** | 上游 `latest` spec vs 我们钉死的版本 —— 尽早发现漂移并告警，cron 跑，不进 merge 门禁。 | 不进门禁 | **P2** |

### 3.2 核心想法：把**机制**和**内容**分开

* **机制** — _怎么_ 测。由协议驱动、与具体 server 无关，**只活一份**，在共享库里。
* **内容** — _测什么_。跟具体 server 走，**和每个 server 放在一起**。

### 3.3 适配器层（硬前置条件）

两种风格暴露的内存入口不同：

* **FastMCP** → `fastmcp.Client(mcp)`
* **SDK** → `mcp.shared.memory.create_connected_server_and_client_session`（不要用手搓的 `dispatch_mcp_method`，那会绕过真实协议路径）。

库提供一层薄 **adapter**，无论哪种风格都 yield 已连接的 client，这样共享套件永远不必按 server 类型分支。这会解锁全部协议层共享。

### 3.4 确定性 backend（L2 和 L6 共用）

除 L5 外，什么都不碰真实资源。server 会碰到三样外部东西，每一处都切断：

* **上游 API** → `respx` 在 `httpx` 边界拦截；真实的 URL/params/body 构造仍会跑，只假最后一跳。
* **Token/headers** → 把 `get_http_headers` monkeypatch 成假 token。
* **权限** → 通过 `LRAuth(cac_api_url, checker=...)` 注入假 `PermissionChecker`（`checker=` 这个注入点就是为这个存在的）。

L2 把 server **跑在进程内**（patch 本地 `httpx` 就够）；L6 把它当 **subprocess** 拉起来，所以 mock 必须活在**那个进程里面** —— 因此才有 `stub_server.py`（真实 server + 进程内 `respx` + header 注入 + stdout→stderr 日志重定向，因为 stdio 用 stdout 传 JSON-RPC）。两者消费同一个共享工厂。

## 4. 实现

### 4.1 交付形态

机制用三种方式交付，匹配每一层能共享到什么程度 —— **不是**做成一个扁平 helper 库再让每个 server 包一层：

* **完全共享的层（L1、L1b、L4-lite）→ 契约测试基类。** 测试函数在 `MCPContractSuite` 里**只写一次**（不要 `Test` 前缀，这样库模块自己不会被收集）。每个 server 用三行子类接入；fixtures 来自它的 `conftest.py`。这就去掉了否则会漂移的 per-server 包装文件。

```python
# shared/testing/liveramp_mcp_testing/suite.py   (只写一次)
class MCPContractSuite:
    async def test_tool_names_follow_conventions(self, mcp_client): ...
    async def test_surface_matches_snapshot(self, mcp_client, snapshot_json): ...
    async def test_init_and_bad_calls_rejected(self, mcp_client): ...

# servers/<name>/tests/protocol/test_contract.py  (每个 server 三行)
from liveramp_mcp_testing.suite import MCPContractSuite
class TestContract(MCPContractSuite):
    pass
```

* **内容层（L2、L3、L6）→ 共享 _helper_ 函数，不是测试。** stub 工厂、ASGI harness 和 L6 scorers 由各 server 的测试模块 import，再提供 fixtures/routes/dataset。这里不适用自动收集，因为内容本质上按 server 走。
* **适配器是 fixture，不是函数。** `mcp_client` 由共享层提供，依赖各 server 的 `server_app` fixture；它在内部选择 FastMCP 还是 SDK 连接，所以套件永远不必按 server 类型分支（§3.3）。

```python
@pytest.fixture
async def mcp_client(server_app):      # server_app 由各 server 定义
    async with connect(server_app) as client:   # 适配器选择 FastMCP / SDK
        yield client
```

### 4.2 打包

机制做成**自己的可安装包**，和现有的路径包（`liveramp_mcp_sdk`、`lrauth`）平级 —— **不要**塞进运行时 SDK，后者的 `install_requires` 必须保持没有 `respx` / `syrupy` / `inspect`。重依赖做成 optional extras，并懒加载 import：

```
shared/testing/liveramp_mcp_testing/     # 共享机制（仅开发依赖包）
  client.py    # 适配器 fixture：FastMCP / SDK -> 一个已连接 client（前置条件）
  suite.py     # MCPContractSuite：L1 + L1b + L4-lite 测试，只写一次
  surface.py   # L1b 指纹 + payload 预算
  stub.py      # L2 + L6 确定性 backend 工厂（respx + headers + logs）
  asgi.py      # L3/L4 ASGI harness + 假 PermissionChecker
  scorers.py   # L6 scorers（inspect 懒加载）

servers/<name>/tests/{protocol,eval}/    # 各 server 内容：conftest + data + fixtures
servers/template/tests/                  # 新 server 继承的脚手架
```

```python
# shared/testing extras — 核心轻，重依赖分层
extras_require = {
    "protocol": ["pytest>=8", "pytest-asyncio>=0.23", "syrupy>=5.3", "jsonschema>=4"],
    "backend":  ["respx>=0.21"],   # L2 / L6 确定性 backend
    "eval":     ["inspect-ai"],    # 仅 L6；scorers.py 懒加载
}
```

每个 server 在自己的 `pyproject.toml` 里钉这个包（`dev` → `[protocol,backend]`，`eval` group → `[eval]`）。这个钉死才让「按 server 滚动」成为现实：升级是 per-server bump，永远不是仓库级一刀切。运行时镜像什么都不装。

### 4.3 分阶段（低风险优先）

1. **L1b 垂直切片** — 让 surface-drift 成为 `MCPContractSuite` 里的第一个测试（`surface.py` + 基类 + `liveramp-product-mcp` 里的三行子类）；跑绿。一次性验证基类、适配器 fixture 和打包模式。
2. **适配器** — 用一个 FastMCP + 一个 SDK（`cleanroom-mcp`）证明 `mcp_client` fixture。
3. **其余协议层** — 把 L1 和 L4-lite 加进基类；铺到第 2 个 server。
4. **确定性 backend** — 抽出 `stub.py`；L2 和 L6 都消费它。
5. **L6 scorers** — 抽出 `scorers.py`；datasets/fixtures 留在各 server。
6. **模板** — 填上 `servers/template/tests/`，让新 server 继承 L0–L1b/L4-lite。

> 未来选项：注册 `pytest11` entry point，让 server 零行代码就继承共享层（不用子类）。暂缓 —— 需要 opt-in 守卫，以免对着还没接好 fixtures 的 server 自动收集。

### 4.4 CI 边界

* **进门禁：** L0–L4 走 `pytest`，hermetic，无凭证。
* **不进门禁：** L5（`@pytest.mark.e2e`，真实 token）和 L6（需要 LLM key；eval 目录被 pytest `--ignore`）。夜间/按需跑，当趋势跟踪，不当门禁。

### 4.5 非目标

* 不替代 server 自己的单元测试（helpers、formatters、parsers）——那些留下。
* 不把 L6 当 merge 门禁。
* 在 FastMCP/SDK 内存 client 够用的地方，不另造 harness。
* 不把 U 系列（上游边缘）抽进这个库 —— 它大多是 per-server 内容（钉死的 spec、必填字段列表、pact 期望）。唯一共享的一块是 U0（circuit breaker），它活在运行时 SDK 里，有自己的单元套件。本库只提供 L 系列的**机制**；U 系列另开轨道。

## 5. 后续 — Backstage scorecards

套件跑起来之后，把结果铺到 Backstage，让「这个 server 测得好不好」出现在每个 server 旁边，而不是埋在 CI 日志里。机制是 **Tech Insights**：收集 _facts_ → 跑 _checks_ → 收成一张 _scorecard_。这是后续，不是前置 —— 测试本身就有价值；scorecard 让价值可见，并推动采用。

### 5.1 前置：`mcp-servers` 还不在 catalog 里

其它每个仓库（`agentic-core`、`api-specs`、`skill-book`，…）都有 Terraform 管理的 `catalog-info.yaml`（`kind: Location`）；`mcp-servers` 没有。第 0 步是注册它。因为它是 monorepo，建模成一个 `System` + 每个 server 一个 `Component`（可选再给每个 server 一个 `API` 表示 `tools/list` 契约），这样每个 server 才有**自己的** scorecard。

> Terraform 管理的那一块手改会被覆盖，所以加仓库自有的 entity 文件（`kind: Component` + `backstage.io/techdocs-ref`），从 Location 的 `spec.targets` 引用，而不是去改被管理的那一块。（`agentic-core` 上 TechDocs 踩过同一条约束。）

### 5.2 Scorecard：「MCP Server Test Maturity」

每个 server 一张 scorecard，由这些 check 组成（控制在约 10–15 项）：

| Check | Fact 来源 |
| --- | --- |
| L1 契约测试存在且绿 | CI JUnit/JSON |
| L1b surface-drift snapshot 已提交且绿 | 仓库有 `__snapshots__/` + CI |
| L2 行为 + L3/L4 权限/传输绿 | CI JUnit/JSON |
| 覆盖率 ≥ 阈值 | `pytest-cov` 输出 |
| L6 eval 通过率（仅展示，不当 pass/fail） | eval runner JSON |
| 有 owner + TechDocs | 内置 `entityOwnership` / `techdocs` retrievers |

Ownership/TechDocs 检查用 Backstage 内置 retriever（成本接近零）；测试/eval 检查需要一个小的 **custom fact retriever**，去读套件已经产出的 CI artifacts（`pytest` 的 JUnit XML、eval runner 的 JSON）。

### 5.3 落地（低风险优先）

1. **Catalog** — 注册 `mcp-servers`（System + 各 server 的 Component，通过仓库自有 entity 文件）。
2. **TechDocs** — 发布 `docs/` 那一套（加 `mkdocs.yml`；`agentic-core` 的配置可当模板）。
3. **Scorecard v1** — 只用内置检查（owner、TechDocs、CI 已配置），这样零新增基础设施也能出一张卡。
4. **Custom retriever** — 喂入分层 pass/fail + 覆盖率 + L6 趋势；再升级成完整的「Test Maturity」scorecard。

> 范围说明：Backstage 回答的是 _「这个 server 测得好不好？」_（catalog 级状态）。它**不是**看 L6 eval **traces** 的地方 —— 那些去 Langfuse。两块表面，分开。

### 5.4 Skills / MCP-Server / API 依赖（TBD）
