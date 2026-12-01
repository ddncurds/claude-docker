#!/usr/bin/env bash
# Команда контейнера (Dockerfile CMD) для одноразового лаунчера start.sh:
# баннер → проверка логина → подготовка venv (setup-python-env.sh) →
# активация venv → exec агента (claude по умолчанию, `--agent codex` — Codex).
# С флагом --shell: баннер → exec bash, без venv и без агента.
# Devcontainer это НЕ выполняет — он зовёт setup-python-env.sh напрямую из postCreateCommand.
set -uo pipefail

# Режим --shell (claude-docker --shell): только баннер и адрес хоста, дальше bash.
# Окружение не настраиваем и агента не стартуем — пользователь ставит всё руками.
SHELL_MODE=0
AGENT="claude"
while [ $# -gt 0 ]; do
    case "$1" in
        --shell) SHELL_MODE=1 ;;
        --agent) AGENT="${2:-claude}"; shift ;;
    esac
    shift
done

echo
echo "🐧 Ubuntu:"; grep PRETTY_NAME /etc/os-release; echo

if [ "$SHELL_MODE" = 0 ] && [ "$AGENT" = "codex" ]; then
    # Codex хранит логин в $CODEX_HOME/auth.json (start.sh монтирует туда <env>/codex-state).
    # Обычный вход в TUI ждёт OAuth-callback на localhost:1455 внутри контейнера — из браузера
    # на хосте он недостижим, поэтому логинимся device-code'ом: ссылка + код, без callback'а.
    if [ ! -f "${CODEX_HOME:-/root/.codex}/auth.json" ] && [ -z "${OPENAI_API_KEY:-}" ]; then
        echo "🔑 В этом окружении Codex ещё не залогинен — вход по device-коду."
        echo "   Открой ссылку в браузере на хосте и введи показанный код. Дальше логин сохранится."
        echo
        codex login --device-auth || echo "⚠️  Логин не удался — Codex всё равно стартует, войди из него."
        echo
    fi
elif [ ! -f /root/.claude/.credentials.json ]; then
    echo "🔑 В этом окружении Claude ещё не залогинен."
    echo "   Запусти /login, открой ссылку в браузере Mac, подтверди вход"
    echo "   и вставь код обратно. Дальше логин сохранится."
    echo
fi

# setup-python-env.sh возвращает 0, только если venv готов к активации
# (есть pyproject.toml и Python встал). Иначе просто стартуем агента.
if [ "$SHELL_MODE" = 0 ] && setup-python-env.sh; then
    # активируем venv: python/pytest/ruff видят его напрямую
    VENV="$(poetry env info --path)"
    export VIRTUAL_ENV="$VENV"
    export PATH="$VENV/bin:$PATH"
    echo; echo "🐍 Python: $(python --version 2>&1) [$(command -v python)]"; echo
fi

# Сервисы проекта (БД, Redis) живут в docker на хосте: localhost внутри контейнера — это
# сам контейнер, поэтому в адресах нужен host.docker.internal. Показываем, куда он смотрит
# (на Linux имя заводит start.sh через --add-host; если его нет — просто молчим).
HOST_IP="$(getent hosts host.docker.internal 2>/dev/null | head -n1 | cut -d' ' -f1)"
if [ -n "$HOST_IP" ]; then
    echo "🌐 Хост: host.docker.internal → $HOST_IP (по этому имени доступны сервисы проекта)"; echo
fi

if [ "$SHELL_MODE" = 1 ]; then
    echo "🐚 Shell: окружение не настроено, агент не запущен."
    echo "   Python: poetry env use … && poetry install --no-root; агент: claude или codex. Выход — exit."
    echo
    exec bash
fi

# Codex: свой конфиг MCP ($CODEX_HOME/config.toml), mcp.json Claude ему не скармливаем.
if [ "$AGENT" = "codex" ]; then
    # Поднимаем app-server демон с remote control (управление сессией извне). Стартуем после
    # активации venv, чтобы демон унаследовал PATH/VIRTUAL_ENV. Сбой не фатален — Codex стартует.
    echo "📡 Codex remote control: codex remote-control start"
    codex remote-control start || echo "⚠️  remote-control не запустился — Codex стартует без него."
    echo
    exec codex
fi

# MCP-серверы: если start.sh примонтировал /root/mcp.json — подключаем его.
# Без --strict-mcp-config, чтобы серверы из файла дополняли (а не заменяли)
# всё, что уже настроено в state/.claude.json.
if [ -f /root/mcp.json ]; then
    echo "🔌 MCP: подключаю серверы из /root/mcp.json"; echo
    exec claude --mcp-config /root/mcp.json
fi

exec claude
