# Tavern Server (Phase 1 待接入)

本目录用于存放前后端分离架构的 **Python + FastAPI + PostgreSQL** 独立酒馆后端服务，计划在 Phase 0 前端 UI/手势打磨满意后启动。

## 规划模块
- `app/engine/`：Character Card V2/V3 PNG 解析、世界书触发、预设组装、宏与正则管道
- `app/workers/`：异步生成任务与 SSE 断线续传中心
- `deploy/`：Docker Compose 与自动部署至 `tavern.moyubooks.icu` 脚本
