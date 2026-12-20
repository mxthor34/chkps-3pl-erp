FROM python:3.12-slim
WORKDIR /app
COPY . /app
RUN pip install --no-cache-dir -r requirements.txt 2>/dev/null || true
VOLUME ["/data"]
CMD ["python3", "agent.py", "--config", "/data/config.json"]