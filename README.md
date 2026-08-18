# User REST API

用户与账单管理 REST API（注册/登录/资料 + 记账/分享/点赞）。

MCP Server 已拆到独立仓库 [`my-mcp-servers`](../my-mcp-servers)：本服务只提供 HTTP API，不包含 MCP 代码。

## 架构

```
┌──────────────────────┐          HTTP           ┌──────────────────────┐
│  MCP Server :3001    │ ──────────────────────▶ │  User REST API :8000 │
│  (my-mcp-servers)    │                         │  FastAPI + SQLite    │
└──────────────────────┘                         └──────────────────────┘
```

## 快速开始

```bash
cd /Users/jasqia/00D_PythonProject/my-user-service
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env   # 可选

uvicorn app.main:app --host 127.0.0.1 --port 8000 --reload
```

- REST 文档：http://127.0.0.1:8000/docs
- 健康检查：http://127.0.0.1:8000/health

### 端口被占用（`Address already in use`）

启动时如果看到：

```text
ERROR:    [Errno 48] Address already in use
```

或 MCP 侧：

```text
ERROR:    [Errno 48] error while attempting to bind on address ('127.0.0.1', 3001): [errno 48] address already in use
```

说明对应端口已被占用（拆仓后常见原因：旧仓库 `my-mcp` 里残留的进程还在跑）。

| 服务 | 默认端口 | 启动命令 |
|------|----------|----------|
| User REST API（本仓库） | `8000` | `uvicorn app.main:app --host 127.0.0.1 --port 8000 --reload` |
| MCP Server（`my-mcp-servers`） | `3001` | `python -m mcp_server` |

1. 查出占用进程（把端口换成实际报错的那个）：

```bash
lsof -nP -iTCP:8000 -sTCP:LISTEN
lsof -nP -iTCP:3001 -sTCP:LISTEN
```

输出里的 `PID` 就是占用端口的进程号，例如：

```text
COMMAND   PID   USER   FD   TYPE  ...
Python  83383 jasqia   ...  TCP 127.0.0.1:8000 (LISTEN)
Python  83386 jasqia   ...  TCP 127.0.0.1:3001 (LISTEN)
```

2. 确认是哪个项目（可选）：

```bash
ps -p <PID> -o pid,command=
```

3. 停掉该进程后重试启动：

```bash
kill <PID>
# 若未退出：kill -9 <PID>

# API
uvicorn app.main:app --host 127.0.0.1 --port 8000 --reload

# MCP（在 my-mcp-servers 仓库）
python -m mcp_server
```

4. 确认端口已空闲：

```bash
lsof -nP -iTCP:8000 -sTCP:LISTEN || echo "port 8000 is free"
lsof -nP -iTCP:3001 -sTCP:LISTEN || echo "port 3001 is free"
```

如果不想停旧进程，也可以换端口：

```bash
# API 换端口后，MCP 侧需同步改 API_BASE_URL
uvicorn app.main:app --host 127.0.0.1 --port 8001 --reload

# MCP 换端口：MCP_PORT=3002 python -m mcp_server
```

## REST API

### 用户

| 方法 | 路径 | 说明 |
|------|------|------|
| POST | `/api/users/register` | 注册 |
| POST | `/api/users/login` | 登录，返回 JWT |
| GET | `/api/users/me` | 当前用户（需 Bearer Token） |
| PATCH | `/api/users/me` | 更新个人信息（需 Bearer Token） |

### 账单

| 方法 | 路径 | 说明 |
|------|------|------|
| POST | `/api/bills` | 创建自己的账单 |
| GET | `/api/bills` | 读取自己的账单列表 |
| GET | `/api/bills/shared-with-me` | 别人分享给自己的账单 |
| GET | `/api/bills/{id}` | 读取单条（自己的或分享给自己的） |
| PATCH | `/api/bills/{id}` | 更新自己的账单 |
| DELETE | `/api/bills/{id}` | 删除自己的账单 |
| POST | `/api/bills/{id}/share` | 分享给其他用户阅读 `{"username":"..."}` |
| DELETE | `/api/bills/{id}/share/{username}` | 取消分享 |
| POST | `/api/bills/{id}/like` | 点赞（自己的或已分享给自己的） |
| DELETE | `/api/bills/{id}/like` | 取消点赞 |

### 示例

```bash
# 登录拿 TOKEN 后创建账单
curl -s http://127.0.0.1:8000/api/bills \
  -H "Authorization: Bearer TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"title":"午餐","amount":"32.50","category":"food","spent_at":"2026-08-11"}'

# 分享给 bob
curl -s http://127.0.0.1:8000/api/bills/1/share \
  -H "Authorization: Bearer TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"username":"bob"}'
```

## 本地验证

两套检查覆盖的接口类似（用户注册/登录、账单 CRUD/分享/点赞），但跑法和副作用不同。日常改代码用 `make test`；手工脚本用来确认「当前正在跑的进程」真能通。

| | `make test` | 手工 E2E 冒烟 |
|---|---|---|
| 要不要先启动 API | 不用 | 要（先 `uvicorn`） |
| 怎么调 API | 进程内 `TestClient`，不走真实网络 | `httpx` 打 `http://127.0.0.1:8000` |
| 数据库 | 临时 SQLite，测完即丢 | 当前运行中的库（会写入真实数据） |
| 会不会留下测试用户 | 不会 | 会 |
| 典型用途 | 开发 / CI | 部署后、换端口后、或怀疑进程本身有问题 |

```bash
source .venv/bin/activate
pip install -r requirements-dev.txt   # 首次需要

# 自动化 API 测试（不需要先启动服务）
make test
# 或：
python -m pytest tests/api -q

# 手工 E2E 冒烟（必须先启动 API，会写入当前数据库）
python scripts/test_user_client.py
python scripts/test_bill_client.py
```

## API 契约（my-api-spec）

HTTP 契约维护在独立仓库 [`my-api-spec`](../my-api-spec)，约定对齐 LiveRamp `api-specs`：

- 权威 OpenAPI：[`specs-production/user-service/user-service.openapi.yaml`](../my-api-spec/specs-production/user-service/user-service.openapi.yaml)
- draft 版本：[`specs-draft/user-service/`](../my-api-spec/specs-draft/user-service/)（`1.1.0-proposed`）

改了本仓库的路由、请求/响应字段或错误码后，先导出 FastAPI 原始 OpenAPI，再对照 YAML 更新 `my-api-spec`：

```bash
cd /Users/jasqia/00D_PythonProject/my-user-service
source .venv/bin/activate
python /Users/jasqia/00D_PythonProject/my-api-spec/bin/export_user_service_openapi.py
```

导出文件在 `my-api-spec/generated/user-service.fastapi.openapi.json`（FastAPI 的 OpenAPI 3.1 原文）。对照后把变更同步到 `user-service.openapi.yaml`（仓库内权威契约是 OpenAPI 3.0.1，并含业务错误码）。

## 目录结构

```
my-user-service/
├── app/                      # FastAPI REST API
│   ├── main.py               # 应用入口
│   ├── config.py             # 配置（端口、数据库、JWT）
│   ├── database.py           # SQLAlchemy / SQLite
│   ├── models.py             # User / Bill / BillShare / BillLike
│   ├── schemas.py            # 请求/响应 Pydantic 模型
│   ├── auth.py               # 密码哈希、JWT、鉴权依赖
│   ├── services.py           # 用户业务逻辑
│   ├── bill_services.py      # 账单业务逻辑
│   └── routers/
│       ├── users.py          # /api/users
│       └── bills.py          # /api/bills
├── tests/api/
├── scripts/
│   ├── http_helpers.py
│   ├── test_user_client.py
│   └── test_bill_client.py
├── Makefile
├── pytest.ini
├── requirements.txt
└── README.md
```
