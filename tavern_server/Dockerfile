FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /srv/tavern_server

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app

RUN mkdir -p /srv/tavern_server/data/uploads

EXPOSE 8000

# 保持单进程以兼容进程内 SSE 任务中心，同时调优高并发队列与长连接上限
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--backlog", "2048", "--timeout-keep-alive", "30", "--limit-concurrency", "500"]
