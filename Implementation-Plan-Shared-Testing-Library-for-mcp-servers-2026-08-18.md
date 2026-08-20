# 实施计划 — `mcp-servers` 共享测试库（2026-08-18 更新）

> 原文：[Implementation Plan — Shared Testing Library for mcp-servers](https://liveramp.atlassian.net/wiki/spaces/CI/pages/5721260659/Implementation+Plan+Shared+Testing+Library+for+mcp-servers)  
> 空间：CI · 页面 ID：5721260659 · **版本 4**（2026-08-18，说明：Record Phase B (L1/B2/L4-lite + all six servers) as implemented）  
> 上一份译文：`Implementation-Plan-Shared-Testing-Library-for-mcp-servers.md`（对应版本 3）

**状态：** Phase A 和 B 已在分支 `feature/shared-mcp-testing-suite` 上实现——L1 / L1b / B2 / L4-lite 现已集中在同一个 `MCPContractSuite` 中；同一份子类已在全部六个 server 上运行（FastMCP：`liveramp-product-mcp`、`cleanroom-mcp`、`cleanroom-intelligence-mcp`、`billing-oc-mcp`；SDK：`shared-internal-tools-mcp`、`ae-mcp`），共享套件中**没有任何**按服务类型分支的逻辑。Phase D 为部分完成（已有 `Test liveramp-product-mcp` Jenkins stage）。Phase C 和 E **尚未开始**。B4 遗留：把 `cleanroom-mcp/tests/test_server.py` 里两个 `@pytest.mark.skip("Requires running server")` 转成内存测试。

## 背景

`mcp-servers` 是 LiveRamp 的单体仓库，为各产品团队提供构建 MCP server 的框架，把 LiveRamp 能力暴露给**客户的 AI agent**。消费者是 LLM agent 而不是人，所以质量必须覆盖普通服务测试测不到的维度：工具契约稳定性、表面漂移（surface drift）、权限执行，以及 agent 能否真正**选对并按正确顺序调用**工具。

`test design mcp-servers/` 下已有两份设计文档：`TESTING_DESIGN.md`（共享库架构）和 `TESTING_IMPROVEMENT_PLAN.md`（当前实测状态 + 分阶段落地）。本计划实现该设计中的 **L 系列**：共享包 `liveramp_mcp_testing`——机制只写一次，每个 server 只提供内容。

### 相对设计文档，实际探查后的差异

下表是**撰写本计划时**（2026-08-13）`main` 的状态，保留它是为了说明：为什么要在 `shared/testing/` 里重建，而不是去合并旧分支。当前实现进度见页面顶部状态栏。

| 文档声称 | `main` 上的实际情况（2026-08-13） |
| --- | --- |
| L1/L1b/L4-lite「Done (reference)」——49 个测试 | 只存在于未合并分支 `test/liveramp-product-mcp-protocol-suite`（tip `04c40c6`）。`tests/protocol/` **只有过期的** `.pyc` |
| L6 eval 骨架「已验证，能连上 10 个工具」 | **源码丢失。** 只剩 `tests/eval/__pycache__/stub_server.cpython-311.pyc`；从未提交到任何分支 |
| U0 circuit breaker「Done (branch)」 | 仓库里**任何地方都不存在** |
| `shared/testing/`、`shared/sdk/tests/` | 当时不存在 |
| 测试工具可用 | `jsonschema` 只是传递依赖；`syrupy` / `respx` / `mcp-eval` 是在 `.venv` 里临时装的，**所有** `pyproject.toml` **和** `uv.lock` 里都没有 |

**设计文档未提到的两个阻塞项：**

1. **SDK server 没有可 import 的 server 对象。** `shared-internal-tools-mcp/server.py` 和 `ae-mcp/server.py` 当时都是在 `async def main()` **内部**构造 `LiveRampMCPServer(...)`，并在那里注册工具。适配器（设计 §3.3，「硬前置条件」）在它们暴露模块级工厂之前完全绑不上。**两个 SDK server 均已修复：** 从 `main()` 抽出 `build_server()`。FastMCP server 没问题——四个都导出了模块级 `mcp`（`liveramp-product-mcp`、`billing-oc-mcp`、`cleanroom-mcp`、`cleanroom-intelligence-mcp`）。
2. **SDK 路径不能用** `dispatch_mcp_method` **来测。** `LiveRampMCPServer` 有两套分叉的协议实现（`shared/sdk/liveramp_mcp_sdk/core/server.py` 的 handlers vs. dispatcher）。真正服务 stdio 的只有 handlers——也就是真实客户端走的路径。应使用 `mcp.shared.memory.create_connected_server_and_client_session(server._server)`。

**已拍板的决策**（已与提出人确认）：在共享库里从头重建（分支 `04c40c6` 只作**参考**，不是 merge base）；先交付一条垂直切片；L6 选用 `inspect_ai`；本计划范围仅限 **L 系列**（U 系列另开轨道）。

---

## 做法

把 `shared/testing/liveramp_mcp_testing` 做成仅开发依赖的包。**机制**（怎么测）只放这一处；**内容**（测什么）留在各 server。完全共享的层（L1、L1b、L4-lite，外加机械性的 B2 检查）以可继承的 `MCPContractSuite` 基类交付——server 用三行子类即可接入。内容层（L2、L3、L6）以辅助函数交付，由各 server 模块 import。

**目录选择：** 包目录放在 `shared/testing/` **下面**，这样把 `shared/testing/` 加到 `PYTHONPATH` 就能用（与仓库现有 CI 约定一致：`PYTHONPATH=.:/app/shared/sdk`），同时 `pip install -e shared/testing` 也可用。这避开了今天搞坏 `liveramp_mcp_sdk` 和 `lrauth` 的 hatchling bug：`packages = ["."]`（见 `shared/sdk/liveramp_mcp_sdk/pyproject.toml`、`shared/sdk/lrauth/pyproject.toml`）——落地本工作**不必先修那个 bug**。

**当前包布局**

* `client.py` — FastMCP / SDK 适配器 + `ProtocolError` 归一化
* `surface.py` — L1b 指纹 + payload 预算
* `contract.py` — 针对 `tools/list` payload 的纯 L1 / B2 检查
* `suite.py` — `MCPContractSuite`（L1 / L1b / B2 / L4-lite）
* `fixtures.py` — 共享的 `mcp_client` + `snapshot_json`

---

## Phase A — 垂直切片（第一个里程碑）

**已完成。**

目标：在最窄但有用的一层（L1b）上，一次性证明「基类 + 适配器 + 打包」在**两种**框架形态上都成立。在这一阶段变绿之前，其它工作不开始。

**A1. 包骨架**

* `shared/testing/pyproject.toml` — 包名 `liveramp-mcp-testing`，`requires-python >=3.11`，`[tool.hatch.build.targets.wheel] packages = ["liveramp_mcp_testing"]`（写法正确，不像 SDK 那样）。extras 与设计一致：`protocol`（pytest、pytest-asyncio、syrupy、jsonschema）、`backend`（respx）、`eval`（inspect-ai）。
* `shared/testing/liveramp_mcp_testing/__init__.py`

**A2.** `surface.py` **— L1b 机制**

把分支 `04c40c6` 中 `test_surface_drift.py` 的指纹算法移植过来（已验证的逻辑值得原样复用）：`_desc_fp`（长度 + 8 位 sha256，不要整段描述原文）、`_fp_tool` / `_fp_resource` / `_fp_resource_template` / `_fp_prompt`，丢掉框架易变字段（`title`、`icons`、`execution`、`meta.fastmcp`）。预算做成**类属性**，方便 server 覆盖：`MAX_TOTAL_TOOLS_LIST_BYTES = 40_000`，`MAX_DESCRIPTION_CHARS = 8_000`。

**A3.** `client.py` **— 适配器（硬前置条件）**

一个异步 `connect(server_app)` 上下文管理器，无论框架如何都 yield 同一个已连接 client，外加**错误归一化**——没有它，基类只是**假装**可复用：

* FastMCP → `fastmcp.Client(mcp)`；抛 `fastmcp.exceptions.ToolError`
* SDK → `create_connected_server_and_client_session(obj._server)`；抛 `ValueError` / `RuntimeError`（或返回 `isError=True`——适配器把这两种都归一成 `ProtocolError`）
* 导出归一化后的 `ProtocolError` 供套件断言，这样 L4-lite 只需写一次。

**A4.** `suite.py` **—** 含 L1b 的 `MCPContractSuite`

不要用 `Test` 前缀（永远不要被自行收集）。L1b 测试：`test_surface_matches_snapshot`，再加上预算/上限守卫，以及「没有意外的 resources 或 prompts」检查。L1 / B2 / L4-lite 是在 Phase B 加进**同一个类**的（见下文）——不是按 server 复制。

**A5. 接入** `liveramp-product-mcp` **（FastMCP 证明）**

* `tests/protocol/conftest.py` — 各 server 自己的 `server_app` fixture（`import server; return server.mcp`）+ 共享的 `mcp_client` 和 `snapshot_json` fixtures。
* `tests/protocol/test_contract.py` — 那三行子类。
* 生成 `__snapshots__/`（10 个工具；`.dockerignore` 已排除 `tests/`）。
* 在 `pyproject.toml` 声明依赖：加入 `jsonschema`、`syrupy`，以及通过 `[tool.uv.sources]` 的路径依赖。**重新生成** `uv.lock`。

**A6. 接入一个 SDK server（真正的适配器证明）——包含阻塞项修复**

* 重构 `servers/shared-internal-tools-mcp/server.py`：把 `main()` 里 transport 调用之上的全部逻辑抽成模块级 `build_server() -> LiveRampMCPServer`；`main()` 再调用它。纯重构、行为不变——这才让该 server 变得可测。
* 补上它的 `tests/protocol/conftest.py` + 子类 + 自己的 snapshot。
* **这一步验证整套设计。** 如果套件在这里需要 `if fastmcp:` 分支，说明适配器错了——修 `client.py`，不要改套件。

**退出标准：** 同一份三行子类在一个 FastMCP 和一个 SDK server 上变绿；`suite.py` 中零 server 类型分支；两套套件都能在干净的 `uv sync` 后跑起来。**已达成。**

---

## Phase B — 补齐协议层，再铺开

**已完成**（B1–B3 在共享套件中；B4 已铺到全部六个 server）。一处遗留：两个被 skip 的 `cleanroom-mcp` 内存测试转换。

机制放在 `shared/testing/liveramp_mcp_testing/contract.py`（纯函数），由 `suite.py` 断言。server 只设置类属性——**从不复制测试**。

**B1. L1 工具契约** — **已完成。** 在 `MCPContractSuite` 中：

* `test_tool_names_are_unique`
* `test_tool_names_are_mcp_legal` — `^[a-zA-Z0-9_-]{1,64}$`
* `test_input_schemas_are_valid_json_schema` — `jsonschema.validators.validator_for(...).check_schema`
* `test_input_schemas_are_not_flat_object_blobs` — 声明了 `required` 的工具必须暴露真正的 `properties`

**B2. 机械执行** `TOOL_CONVENTIONS.md` — **已完成**，按计划保持**收窄**（skill-book / agentic-core 已经从「给每个工具名做一刀切检查」退回来）。

默认开启：

* annotations 自洽（`readOnlyHint` ⇒ 不是 `destructiveHint`）；缺少 annotations **不算失败**
* 分页用 `cursor` — 绝不用 `limit` / `offset` / `page` / `pageSize`；已有泄漏记在 `PAGINATION_LEGACY_TOOLS` 里grandfather（新名字仍会失败）
* 描述**上限**（`test_no_description_exceeds_ceiling`，已在 A4 交付）

可选类属性（在表面真正命名空间化 / 改造完成前默认关闭）：

* `TOOL_NAME_PREFIX` — `<server>_` 前缀。已对 `cleanroom-mcp`、`cleanroom-intelligence-mcp`、`ae-mcp` 开启
* `ENFORCE_APPROVED_VERBS` — 前缀后的白名单动词（`get` / `list` / `get_all` / …）。仅对 `ae-mcp` 开启
* `REQUIRE_RETURNS_LINE` — 每条描述以 `Returns:` 结尾。**全部关闭**——当前没有任何 server 完成改造；某个子类改好后再单独打开

**B3. L4-lite** — **已完成**，使用 A3 的 `ProtocolError`：

* `tools/list` 有内容（`test_server_exposes_tools`）
* 未知工具被拒绝（`test_unknown_tool_is_rejected`）
* 缺必填参数在 schema 层被拒绝，**进入函数体之前**（`test_missing_required_argument_is_rejected`）

**SDK 缺口（已记录，没有在套件里糊弄过去）：** `LiveRampMCPServer` 的 handlers 在进入函数体前**不校验** `inputSchema`。SDK server 将 `EXPECT_SCHEMA_REJECTION = False`，直到 SDK 长出校验器。FastMCP server 跑的是真实检查。

**B4. 铺到其余四个 server** — **已完成**：每个 server 都有三行子类 + snapshot。`ae-mcp` 还做了 `build_server()` 重构，并新建了 `pyproject.toml`。

| Server | 框架 | 协议套件 |
| --- | --- | --- |
| `liveramp-product-mcp` | FastMCP | A5 + B1–B3 |
| `shared-internal-tools-mcp` | SDK | A6 + B1–B3；`EXPECT_SCHEMA_REJECTION = False` |
| `cleanroom-mcp` | FastMCP | B4；`TOOL_NAME_PREFIX = cleanroom`；预算 60_000 |
| `cleanroom-intelligence-mcp` | FastMCP | B4；前缀 + `EXPECTS_RESOURCES` / `EXPECTS_PROMPTS` |
| `billing-oc-mcp` | FastMCP | B4 |
| `ae-mcp` | SDK | B4；`build_server()` + `pyproject.toml`；前缀 `ae`；`ENFORCE_APPROVED_VERBS` |

**B4 仍未关闭：** 把 `cleanroom-mcp/tests/test_server.py` 里两个 `@pytest.mark.skip("Requires running server")` 转成真正的内存测试。

---

## Phase C — 内容层（按 server，共享辅助函数）

**尚未开始。** `stub.py` / `asgi.py` 还不在包里（只在 `pyproject.toml` 里声明了 extras）。

* `stub.py` — 确定性 backend 工厂：在 `httpx` 边界用 `respx`，并把 `get_http_headers` monkeypatch 成假 token。L2 和 L6 共用。
* **L2 行为 + 优雅降级缝** — 断言工具构造了正确的上游请求（URL、params、body），且下游失败以带 service + status 的结构化 `ToolError` 浮出，而不是裸异常。
* `asgi.py` **+ L3 权限** — 对 `mcp.http_app(middleware=[auth.middleware()])` 使用 `httpx.ASGITransport`，通过 `LRAuth(cac_api_url, checker=...)` 注入假的 `PermissionChecker`（`shared/sdk/lrauth/lrauth.py:67` Protocol、`:133` class、`:377` `require_permission`；`checker=` 这个 kwarg 就是专门给测试用的）。**这是仓库目前最大的安全缺口——现在一个权限测试都没有。** 注意框架差异：FastMCP 在 ASGI 中间件里执行权限（所以内存中的 `Client(mcp)` 会按设计绕过它）；SDK 通过装饰器按工具执行。
* **L4 传输层** — 缺 token 返回 401、畸形 JSON-RPC、`initialize` 握手、`HostOriginGuardMiddleware`（`cleanroom-intelligence-mcp` 用 `fastmcp==3.4.3` 钉住了但未测试）、`/health`、`/metrics`（与 L3 deny 测试配对——见 `docs/METRICS.md`）。

---

## Phase D — 让它站得住

**部分完成。** 缺失的 `Test liveramp-product-mcp` Jenkins stage 已经存在，并使用 `uv sync --frozen`（路径依赖无法在 `--require-hashes` 下用 `uv export` + pip）。D 的其余部分尚未开始。

* `servers/template/tests/` — 脚手架化 L1 / L1b / L4-lite，让新 server 天生带测试。`template/` 今天没有 `tests/`，且完全被排除在 CI 之外。更新根目录 `create-server.sh` 来生成它们。
* **CI** — `Test liveramp-product-mcp` **已在** `Jenkinsfile` 中。剩余：给每一个 test stage 的 `PYTHONPATH` 加上 `/app/shared/testing`（今天大多数 stage 仍是 `PYTHONPATH=.:/app/shared/sdk`，依赖各 server `conftest.py` 里的 `sys.path` 插入）。
* **根目录** `Makefile` — `make test` 跑每个 server 的套件（实测总计 <20s）。**还不存在。**

---

## Phase E — L6 agent eval（不进 CI 门禁）

**尚未开始。** `eval` extra（`inspect-ai`）只在 `shared/testing/pyproject.toml` 里声明；没有 `scorers.py`，也没有 tasks。

基于 `inspect_ai` 重建（不用 `mcp-eval`：约 31 star，2025-11 后无提交；`0.1.10` 已安装但未声明）。`inspect_ai` 有一等公民级的 MCP 支持（`mcp_server_stdio()`、`mcp_connection()`），scorer 可读 `TaskState.messages` 做工具调用/顺序检查，OTEL 输出还能喂给 Langfuse。

* **重建** `stub_server.py`（源码丢失；设计可从 `.pyc` 恢复）：真实 `server.py` + 进程内 `respx` + 注入的 `Bearer` / `lr-org-id` headers + **stdout→stderr 日志重定向**（stdio 用 stdout 传 JSON-RPC）。必须消费与 C 相同的 `stub.py` 工厂。fixtures 也要重写——引用过的 `fixtures/*.json` 同样没了。
* **轨迹** — 8–15 个任务（单步、多步排序、错误恢复、只读不得写）。`temperature=0`，带日期的模型快照。跟踪通过率和工具选择趋势；**不要作为 merge 门禁**。
* **质量** — 复用 `agentic-core` 的 Langfuse judges，不要重造：`ResponseCorrectnessEvaluator`、`HallucinationDetectionEvaluator`、`FormattingCorrectnessEvaluator`（`agentic-core/core/evaluation/evaluators/generic.py`）。
* 任务失败时，修复通常是**工具描述**，而不是代码——把发现回流到 `TOOL_CONVENTIONS.md`。

---

## 关键文件

**新增（已落地）：** `shared/testing/pyproject.toml`；`shared/testing/liveramp_mcp_testing/{__init__,client,surface,contract,suite,fixtures}.py`；全部六个 server 的 `servers/<name>/tests/protocol/{conftest.py,test_contract.py}` + `__snapshots__/`；`servers/ae-mcp/pyproject.toml`。

**仍在计划中：** `stub.py`、`asgi.py`、`scorers.py`；`servers/template/tests/`；根目录 `Makefile`；`create-server.sh` 脚手架。

**修改（已落地）：** `servers/shared-internal-tools-mcp/server.py` + `servers/ae-mcp/server.py`（`build_server()`）；`servers/liveramp-product-mcp/pyproject.toml` + `uv.lock`；`servers/billing-oc-mcp/pyproject.toml` + `uv.lock`；`Jenkinsfile`（`Test liveramp-product-mcp` stage）。

**参考（只读，不要 merge）：** 分支 `test/liveramp-product-mcp-protocol-suite` @ `04c40c6` — `test_surface_drift.py` 的指纹算法、`conftest.py` fixtures，以及 183 行、10 个工具的 snapshot，是 A2/A5 已验证的先前实现。

**被强制执行的契约：** `docs/TOOL_CONVENTIONS.md`、`docs/METRICS.md`。

---

## 验证

**Phase A / B 门禁** — 同一份子类（现已包含 L1 / B2 / L4-lite）在两种框架形态上变绿（以及四个铺开的 server）：

```shell
cd servers/liveramp-product-mcp && PYTHONPATH=".:../../shared/sdk:../../shared/testing" uv run pytest tests/protocol/ -v
cd servers/shared-internal-tools-mcp && PYTHONPATH=".:../../shared/sdk:../../shared/testing" uv run pytest tests/protocol/ -v
cd servers/cleanroom-mcp && PYTHONPATH=".:../../shared/sdk:../../shared/testing" pytest tests/protocol/ -v --no-cov
cd servers/cleanroom-intelligence-mcp && PYTHONPATH=".:../../shared/sdk:../../shared/testing" pytest tests/protocol/ -v
cd servers/billing-oc-mcp && PYTHONPATH=".:../../shared/sdk:../../shared/testing" uv run pytest tests/protocol/ -v
cd servers/ae-mcp && PYTHONPATH=".:../../shared/sdk:../../shared/testing" pytest tests/protocol/ -v
```

本地已验证（2026-08-18）：product 13 passed / 3 skipped；shared-internal 12 passed / 4 skipped；两个 cleanroom 均为 14 passed / 2 skipped；billing 13 passed / 3 skipped；ae 13 passed / 3 skipped（打开 `ENFORCE_APPROVED_VERBS` 时为 14/2）。skip 来自收窄的 opt-in 检查（`TOOL_NAME_PREFIX`、`ENFORCE_APPROVED_VERBS`、`REQUIRE_RETURNS_LINE`）以及 SDK schema 校验缺口。

**漂移检查是真的** — 在 `server.py` 里改一个工具名，确认 L1b 以可读 diff 失败，再还原。有意变更用 `pytest --snapshot-update` 重新生成（永远不要在 CI 里做）。

**无回归** — 全量套件保持绿色。根目录 `make test` 仍属 Phase D（还没有 Makefile）；改为分别跑每个 server 的 `pytest tests/`。

**干净安装检查** — 临时 `.venv` 目前掩盖了未声明依赖，所以要在全新环境里确认仅 `uv sync` 就够：

```shell
cd servers/liveramp-product-mcp && rm -rf .venv && uv sync && uv run pytest tests/protocol/ -q
```

**CI** — 确认一次真实的 Jenkins 运行会执行新的 `Test liveramp-product-mcp` stage。

---

## 未决问题（不阻塞）

1. **SDK 是否废弃** — `LiveRampMCPServer` 会不会被 FastMCP 取代？如果会，A6/B4 的 `build_server()` 重构和双形态适配器就是一次性废活；如果不会，它们就是承重结构。这是范围上杠杆最高的一个答案。**相关新事实：** 在 SDK 的 handler 路径开始校验 `inputSchema` 之前，L4-lite 的 schema 拒绝检查无法在 SDK server 上跑。
2. `ae-mcp` **现在既有协议套件，也有原来的单元测试** — 旧的「3 个测试 / 只搭脚手架」问题已部分回答；行为测试是否补全仍开放。
3. **覆盖率门禁** — 要不要 `pytest-cov` 阈值，阈值设在哪一层？注意：只跑 `tests/protocol/` 时，`cleanroom-mcp` 的 `fail-under=65` 会失败（该子集请用 `--no-cov`）。
4. **Snapshot 所有权** — 谁审 `__snapshots__/` 的 diff？它们就是漂移信号；橡皮图章式的 `--snapshot-update` 会悄悄废掉 L1b。
