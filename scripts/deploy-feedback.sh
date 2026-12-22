#!/bin/bash
# Развернуть приём отзывов Dictor на личном Hetzner рядом с каналом обновлений.
#
#   ./scripts/deploy-feedback.sh
#
# Контейнер dictor-feedback (python:3.12-alpine) в сети coolify, за Traefik:
# https://dictor.raulgumerov.com/api/feedback. Код — только для чтения,
# данные — /opt/dictor-feedback/data (база SQLite и архивы, вне веб-корня).
# Смотреть отчёты:
#   ssh hetzner docker exec dictor-feedback python3 /app/feedback.py list
set -euo pipefail
HOST="${DICTOR_FEEDBACK_HOST:-hetzner}"
ROOT=/opt/dictor-feedback
HERE="$(cd "$(dirname "$0")/.." && pwd)"

name="$(ssh "$HOST" hostname)"
if [[ "$name" != "raulgumerov" ]]; then
    echo "Не тот сервер: $name (нужен raulgumerov — личный Hetzner)" >&2
    exit 1
fi

python3 "$HERE/server/feedback/test_feedback.py" >/dev/null 2>&1 || {
    echo "Тесты сервера не проходят: python3 server/feedback/test_feedback.py" >&2
    exit 1
}

ssh "$HOST" "mkdir -p $ROOT/app $ROOT/data && chmod 700 $ROOT/data"
# Прежний файл остаётся рядом: если новый не ответит, скрипт сам вернёт его.
ssh "$HOST" "[ ! -f $ROOT/app/feedback.py ] || cp -p $ROOT/app/feedback.py $ROOT/feedback.py.previous"
scp -q "$HERE/server/feedback/feedback.py" "$HOST:$ROOT/app/feedback.py"

start_container() {
ssh "$HOST" bash -s <<REMOTE
set -euo pipefail
docker rm -f dictor-feedback >/dev/null 2>&1 || true
docker run -d --name dictor-feedback --restart unless-stopped --network coolify \
  --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges \
  --memory 256m --pids-limit 64 \
  -v $ROOT/app:/app:ro -v $ROOT/data:/data \
  -e FEEDBACK_DATA=/data -e FEEDBACK_PORT=8080 -e PYTHONDONTWRITEBYTECODE=1 \
  -l traefik.enable=true \
  -l 'traefik.http.routers.dictor-feedback.rule=Host(\`dictor.raulgumerov.com\`) && PathPrefix(\`/api/feedback\`)' \
  -l traefik.http.routers.dictor-feedback.entryPoints=https \
  -l traefik.http.routers.dictor-feedback.priority=1000 \
  -l traefik.http.routers.dictor-feedback.tls=true \
  -l traefik.http.routers.dictor-feedback.tls.certresolver=letsencrypt \
  -l traefik.http.routers.dictor-feedback.service=dictor-feedback \
  -l traefik.http.services.dictor-feedback.loadbalancer.server.port=8080 \
  python:3.12-alpine python3 /app/feedback.py serve >/dev/null
REMOTE
}

healthy() {
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        curl -fsS https://dictor.raulgumerov.com/api/feedback/health >/dev/null 2>&1 && return 0
        sleep 2
    done
    return 1
}

if start_container && healthy; then
    echo "dictor-feedback работает: https://dictor.raulgumerov.com/api/feedback"
    curl -fsS -o /dev/null https://dictor.raulgumerov.com/update.json && echo "update.json отвечает"
    exit 0
fi

echo "Новая версия не отвечает. Последние строки её журнала:" >&2
ssh "$HOST" "docker logs --tail 20 dictor-feedback" >&2 || true
if ssh "$HOST" "[ -f $ROOT/feedback.py.previous ] && cp -p $ROOT/feedback.py.previous $ROOT/app/feedback.py" \
    && start_container && healthy; then
    echo "Возвращена прежняя версия, приём отзывов работает." >&2
else
    echo "Прежняя версия тоже не ответила — смотри: ssh $HOST docker logs dictor-feedback" >&2
fi
exit 1
