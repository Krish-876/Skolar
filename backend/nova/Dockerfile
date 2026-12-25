# Nova API image (nova.api.main only). Build from backend/, which holds the
# .dockerignore that keeps .env, tests and everything but nova/ and shared/ out:
#
#   docker build -f nova/Dockerfile -t skolar-nova .
#
# RUN EXACTLY ONE PROCESS: one uvicorn worker, one container, no autoscaling.
# Chat sessions, plan locks and rate limits live in this process's memory. A
# second worker or replica would let one student save two plans at once and
# would double every rate limit. A restart is safe: chat history and the last
# plan are reloaded from the database (see DEPLOY.md).

FROM python:3.14-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    # Never read a .env file, even one mounted by mistake: settings come from the host.
    PYTHON_DOTENV_DISABLED=1 \
    # Turns off /docs, /redoc and /openapi.json. Override only for local testing.
    ENV=production \
    TIKTOKEN_CACHE_DIR=/opt/tiktoken \
    PORT=8080

WORKDIR /app

COPY nova/requirements.txt /tmp/requirements.txt
RUN pip install -r /tmp/requirements.txt \
    && rm /tmp/requirements.txt \
    # Fetch the token-counting table now, so a running container never downloads it.
    && python -c "import tiktoken; tiktoken.get_encoding('cl100k_base')" \
    && useradd --system --uid 10001 --no-create-home --shell /usr/sbin/nologin nova

# Code stays owned by root, so the app user can read it but not change it.
COPY shared/ shared/
COPY nova/ nova/

USER 10001
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD ["python", "-c", "import os, urllib.request; urllib.request.urlopen('http://127.0.0.1:%s/health' % os.environ.get('PORT', '8080'), timeout=4)"]

# One worker on purpose (see the top of this file). exec makes uvicorn PID 1 so
# it gets the host's stop signal and shuts down cleanly.
CMD ["sh", "-c", "exec uvicorn nova.api.main:app --host 0.0.0.0 --port \"${PORT:-8080}\" --workers 1 --no-server-header"]
