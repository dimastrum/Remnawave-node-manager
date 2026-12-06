#!/usr/bin/env bash
# Remnawave Node Manager v0.2.9 — установка, аудит и настройка NET_ADMIN
set -Eeuo pipefail
umask 077
readonly NODE_DIR=/opt/remnanode
readonly COMPOSE_FILE="$NODE_DIR/docker-compose.yml"
readonly LOG_DIR=/var/log/remnanode
readonly ROTATE_FILE=/etc/logrotate.d/remnanode
readonly UFW_BEFORE=/etc/ufw/before.rules
readonly BBR_FILE=/etc/sysctl.d/99-zz-remnanode-bbr.conf
info() {
  if [[ "${REPORT_ACTIVE:-false}" == true && "$*" =~ ^ШАГ\ ([1-9]|10)/10 ]]; then
    REPORT_CURRENT=${BASH_REMATCH[1]}
  fi
  printf '\n[REMNAWAVE] %s\n' "$*"
}
fail() { REPORT_ERROR="$*"; printf '\n[REMNAWAVE] ОШИБКА: %s\n' "$*" >&2; exit 1; }
on_error() {
  printf '\n[REMNAWAVE] Ошибка в строке %s (код %s).\n' "$2" "$1" >&2
  REPORT_ERROR="Ошибка команды в строке $2 (код $1)."
}
trap 'on_error "$?" "$LINENO"' ERR
trap 'finish_report "$?"' EXIT

report_init() {
  REPORT_ACTIVE=true REPORT_CURRENT=0 REPORT_ERROR=''
  REPORT_LABELS=('' 'Пакеты Ubuntu' 'Docker и Compose' 'Конфигурация ноды' 'Logrotate' 'Firewall' 'Защита SSH' 'RemnaNode' 'Соединение с панелью' 'BBR' 'Итоговая проверка')
  REPORT_STATES=('' SKIP SKIP SKIP SKIP SKIP SKIP SKIP SKIP SKIP SKIP)
  REPORT_MESSAGES=('' 'Не выполнено' 'Не выполнено' 'Не выполнено' 'Не выполнено' 'Не выполнено' 'Не выполнено' 'Не выполнено' 'Не проверено' 'Не выполнено' 'Не выполнено')
}
report_done() {
  REPORT_STATES[$1]=OK
  REPORT_MESSAGES[$1]="$2"
  REPORT_CURRENT=0
}
print_report() {
  local code="$1" i symbol label
  local LC_CTYPE=C.UTF-8
  printf '\n╭──────────────────────────────────────────────────╮\n│             REMNAWAVE NODE MANAGER               │\n│              Результат установки                 │\n╰──────────────────────────────────────────────────╯\n\n'
  for ((i=1; i<=10; i++)); do
    case "${REPORT_STATES[$i]}" in
      OK) symbol='✓' ;;
      FAIL) symbol='✗' ;;
      *) symbol='·' ;;
    esac
    label=${REPORT_LABELS[$i]}
    printf '  %s  %2s/10  %s%*s %s\n' "$symbol" "$i" "$label" "$((22-${#label}))" '' "${REPORT_MESSAGES[$i]}"
  done
  printf '\n  ────────────────────────────────────────────────\n'
  if (( code == 0 )); then
    local ping='Не определён'
    if command -v iptables >/dev/null 2>&1; then
      if iptables -w 2 -C ufw-before-input -p icmp --icmp-type echo-request -j DROP >/dev/null 2>&1; then ping='Запрещён'
      elif iptables -w 2 -C ufw-before-input -p icmp --icmp-type echo-request -j ACCEPT >/dev/null 2>&1; then ping='Разрешён'; fi
    fi
    printf '  Ping IPv4       %s\n  API ноды        2222/TCP\n  Защита SSH      5 ошибок → блокировка на 24 часа\n' "$ping"
    printf '  BBR             Активен (fq)\n'
    printf '  ────────────────────────────────────────────────\n\n  ✓ Установка завершена\n\n'
    if [[ -f /var/run/reboot-required ]]; then printf '  ! Требуется перезагрузка Ubuntu.\n'; fi
  else
    printf '\n  ✗ Установка не завершена\n  Причина: %s\n' "${REPORT_ERROR:-Выполнение прервано (код $code).}"
    printf '\n  Исправьте причину ошибки. Если Compose уже создан,\n  выберите пункт 3 — «Продолжить установку».\n'
  fi
}
finish_report() {
  # Subshell failures propagate to the parent; print the summary only once.
  [[ "${REPORT_ACTIVE:-false}" == true && "$BASH_SUBSHELL" -eq 0 ]] || return 0
  local code="$1"
  if (( code != 0 && REPORT_CURRENT > 0 )); then
    REPORT_STATES[$REPORT_CURRENT]=FAIL
    REPORT_MESSAGES[$REPORT_CURRENT]='Ошибка'
  fi
  REPORT_ACTIVE=false
  print_report "$code"
}

is_supported_ubuntu() {
  [[ "${ID:-}" == ubuntu ]] || return 1
  case "${VERSION_ID:-}" in
    24.04|26.04) return 0 ;;
    *) return 1 ;;
  esac
}

require_supported_ubuntu() {
  local ID='' VERSION_ID='' PRETTY_NAME=''
  [[ -r /etc/os-release ]] || fail 'Не удалось определить операционную систему.'
  # shellcheck source=/dev/null
  . /etc/os-release
  is_supported_ubuntu || fail "Поддерживаются Ubuntu 24.04 и 26.04 LTS. Обнаружена: ${PRETTY_NAME:-неизвестная ОС}."
}

install_mode() {
report_init
[[ "$EUID" -eq 0 ]] || fail 'Запустите от root или через sudo.'
[[ -t 0 ]] || fail 'Нужен интерактивный терминал для ввода SECRET_KEY и IP панели.'
require_supported_ubuntu
info 'Сначала введите параметры подключения Remnawave...'
read -r -s -p 'Введите SECRET_KEY из панели Remnawave: ' SECRET_KEY
printf '\n'
[[ -n "$SECRET_KEY" && "$SECRET_KEY" != *$'\r'* && "$SECRET_KEY" != *$'\n'* ]] || fail 'SECRET_KEY пустой или содержит недопустимые символы.'
read -r -p 'Публичный IPv4 панели (доступ к API ноды, порт 2222): ' PANEL_IP


[[ ! -e "$COMPOSE_FILE" && ! -e "$NODE_DIR/.env" && ! -e "$NODE_DIR/docker-compose.override.yml" ]] || fail 'Обнаружена существующая конфигурация RemnaNode; перезапись запрещена.'
[[ ! -e "$ROTATE_FILE" ]] || fail "Файл $ROTATE_FILE уже существует; перезапись запрещена."

info 'ШАГ 1/10 — Обновление пакетов Ubuntu...'
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get upgrade -y
apt-get install -y ca-certificates curl python3 python3-systemd openssh-server iproute2 ufw logrotate fail2ban procps kmod
report_done 1 'Обновлены'

# Avoid locking out an active SSH session when enabling the firewall.
if [[ -n "${SSH_CONNECTION:-}" ]]; then
  read -r _ _ _ ssh_port <<< "$SSH_CONNECTION"
  [[ "$ssh_port" == '22' ]] || fail "Текущая SSH-сессия использует порт $ssh_port вместо 22."
fi
ss -H -ltn '( sport = :22 )' | grep -q . || fail 'SSH не слушает TCP-порт 22.'
validate_panel_ip "$PANEL_IP" || fail 'Укажите корректный публичный IPv4 панели.'

info 'ШАГ 2/10 — Установка и проверка Docker...'
if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  installer=$(mktemp /tmp/remnanode-docker.XXXXXXXX)
  curl -fsSL https://get.docker.com -o "$installer" || fail 'Не удалось скачать установщик Docker.'
  sh "$installer"
  rm -f "$installer"
fi
docker compose version >/dev/null || fail 'Плагин Docker Compose отсутствует.'
systemctl enable --now docker
systemctl is-active --quiet docker || fail 'Служба Docker не запущена.'
report_done 2 'Работают'

info 'ШАГ 3/10 — Создание конфигурации RemnaNode...'
mkdir -p "$NODE_DIR" "$LOG_DIR"
chmod 700 "$NODE_DIR"
# Insert secret as a YAML-quoted scalar, not as shell-expanded text.
# Secret is passed over stdin, not command-line arguments or a .env file.
export REMNAWAVE_COMPOSE_FILE="$COMPOSE_FILE"
# Build file without placing the secret in argv or in a secondary file.
# The here-document contains only code; the key comes from the Bash variable via a pipe.
printf '%s' "$SECRET_KEY" | python3 -c '
import json
import os
import sys

secret = sys.stdin.read().replace("$", "$$")
secret_entry = json.dumps("SECRET_KEY=" + secret, ensure_ascii=True)
with open(os.environ["REMNAWAVE_COMPOSE_FILE"], "x", encoding="utf-8") as compose:
    compose.write(
        "services:\n"
        "  remnanode:\n"
        "    container_name: remnanode\n"
        "    hostname: remnanode\n"
        "    image: remnawave/node:latest\n"
        "    network_mode: host\n"
        "    restart: always\n"
        "    cap_add:\n"
        "      - NET_ADMIN\n"
        "    ulimits:\n"
        "      nofile:\n"
        "        soft: 1048576\n"
        "        hard: 1048576\n"
        "    environment:\n"
        "      - NODE_PORT=2222\n"
        f"      - {secret_entry}\n"
        "    volumes:\n"
        "      - /var/log/remnanode:/var/log/remnanode\n"
    )
'
chmod 600 "$COMPOSE_FILE"
unset SECRET_KEY
unset REMNAWAVE_COMPOSE_FILE
(cd "$NODE_DIR" && docker compose config -q) || fail 'Ошибка проверки конфигурации Docker Compose.'
report_done 3 'Создана'

# Apply firewall restrictions before exposing the node's host-network API.
configure_security

info 'ШАГ 7/10 — Загрузка образа и запуск RemnaNode...'
(cd "$NODE_DIR" && docker compose pull && docker compose up -d)
(cd "$NODE_DIR" && docker compose ps)
container_has_net_admin || fail 'Контейнер remnanode запущен без NET_ADMIN. Проверьте cap_add в Docker Compose.'
report_done 7 'Запущена с NET_ADMIN'

info 'ШАГ 8/10 — Проверка TCP-соединения с панелью после настройки UFW (до 60 секунд)...'
if ! check_panel_connection "$PANEL_IP" 60; then
  fail 'Нет активного TCP-соединения rw-node с указанным IP панели. UFW уже включён. Проверьте IP, настройки панели и firewall провайдера, затем используйте пункт 3.'
fi
report_done 8 'Подтверждено'
verify_installation
}

# Confirm a live connection owned by rw-node, from the expected panel IP.
# This verifies the TCP channel, not full application-level health.
check_panel_connection() {
  local panel_ip="$1" max_wait="${2:-60}" i count
  command -v ss >/dev/null 2>&1 || fail 'Для проверки панели требуется ss (iproute2).'
  command -v python3 >/dev/null 2>&1 || fail 'Для проверки панели требуется python3.'
  for ((i=0; i<max_wait; i+=2)); do
    [[ "$(docker inspect -f '{{.State.Status}}' remnanode 2>/dev/null || true)" == running ]] || fail 'Контейнер RemnaNode не запущен.'
    count=$(ss -Htnp state established '( sport = :2222 )' 2>/dev/null | python3 -c '
import ipaddress,sys
expected=ipaddress.IPv4Address(sys.argv[1]); count=0
for line in sys.stdin:
    if "rw-node" not in line: continue
    parts=line.split()
    if len(parts)<5: continue
    remote=parts[3].rsplit(":",1)[0].strip("[]")
    if remote.lower().startswith("::ffff:"): remote=remote[7:]
    try:
        if ipaddress.ip_address(remote)==expected: count+=1
    except ValueError: pass
print(count)
' "$panel_ip")
    if (( count > 0 )); then
      printf '[OK] TCP-соединение rw-node с панелью %s подтверждено (соединений: %s).\n' "$panel_ip" "$count"
      return 0
    fi
    sleep 2
  done
  return 1
}

validate_panel_ip() {
  python3 - "$1" <<'PYIP'
import ipaddress,sys
try:
    ip=ipaddress.ip_address(sys.argv[1]); assert ip.version==4 and ip.is_global
except (ValueError, AssertionError): sys.exit(1)
PYIP
}

configure_security() {
info 'ШАГ 4/10 — Настройка Logrotate...'
if [[ ! -e "$ROTATE_FILE" ]]; then
cat > "$ROTATE_FILE" <<'ROTATE'
/var/log/remnanode/*.log {
    size 50M
    rotate 5
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
ROTATE
fi
logrotate -d "$ROTATE_FILE" >/dev/null 2>&1 || fail 'Ошибка проверки Logrotate.'
report_done 4 'Настроен'

info 'ШАГ 5/10 — Настройка UFW до запуска RemnaNode...'
# Existing rules may weaken the intended policy. Refuse to proceed rather
# than resetting the firewall or deleting the user's existing rules.
if ufw status | grep -Eiq '^2222(/tcp)?[[:space:]]+ALLOW[[:space:]]+Anywhere'; then
  fail 'Обнаружено правило UFW, открывающее порт 2222 для всех. Удалите его вручную.'
fi
[[ -f "$UFW_BEFORE" ]] || fail "Файл $UFW_BEFORE отсутствует."
# No backup by request. Stage changes in memory and atomically replace the file.
python3 - "$UFW_BEFORE" <<'PY'
import os,re,sys,tempfile
p=sys.argv[1]
with open(p,encoding='utf-8') as f: text=f.read()
lines=text.splitlines(keepends=True)
heads={'INPUT':'# ok icmp codes for INPUT','FORWARD':'# ok icmp code for FORWARD'}
chains={'INPUT':'ufw-before-input','FORWARD':'ufw-before-forward'}
expected={'INPUT':['destination-unreachable','time-exceeded','parameter-problem','echo-request','source-quench'],
          'FORWARD':['destination-unreachable','time-exceeded','parameter-problem','echo-request']}
for section in ('INPUT','FORWARD'):
    matches=[i for i,l in enumerate(lines) if l.strip()==heads[section]]
    if len(matches)!=1: raise SystemExit(f'Expected exactly one {section} ICMP heading; unchanged.')
    start=matches[0]+1
    end=next((i for i in range(start,len(lines)) if lines[i].strip()=='' or lines[i].lstrip().startswith('#')),len(lines))
    block=lines[start:end]
    chain=chains[section]
    pat=re.compile(r'^(-A\s+'+re.escape(chain)+r'\s+-p\s+icmp\s+--icmp-type\s+)([\w-]+)(\s+-j\s+)(ACCEPT|DROP)(\s*)$')
    found=set(); revised=[]
    for line in block:
        raw=line.rstrip('\r\n'); m=pat.fullmatch(raw)
        if m:
            typ=m.group(2)
            if typ in found: raise SystemExit(f'Duplicate {section} ICMP type {typ}; unchanged.')
            found.add(typ)
            revised.append(m.group(1)+typ+m.group(3)+'DROP'+m.group(5)+'\n')
        else:
            revised.append(line)
    missing=[typ for typ in expected[section] if typ not in found]
    if any(typ not in ('echo-request','source-quench') for typ in missing):
        raise SystemExit(f'Missing standard {section} ICMP rules: {missing}; unchanged.')
    for typ in ('echo-request','source-quench'):
        if typ in missing and (section=='INPUT' or typ=='echo-request'):
            revised.append(f'-A {chain} -p icmp --icmp-type {typ} -j DROP\n')
    lines[start:end]=revised
# Verify both blocks before writing any changes.
result=''.join(lines)
for section in ('INPUT','FORWARD'):
    for typ in expected[section]:
        rule=f'-A {chains[section]} -p icmp --icmp-type {typ} -j DROP'
        if result.count(rule+'\n')!=1: raise SystemExit(f'Unexpected {section} {typ} rule; unchanged.')
stat=os.stat(p)
fd,tmp=tempfile.mkstemp(prefix='.before.rules.',dir=os.path.dirname(p))
try:
    with os.fdopen(fd,'w',encoding='utf-8') as f:
        f.write(result); f.flush(); os.fsync(f.fileno())
    os.chmod(tmp,stat.st_mode & 0o7777)
    os.replace(tmp,p)
finally:
    if os.path.exists(tmp): os.unlink(tmp)
PY
# Check the iptables syntax of UFW's edited IPv4 rules.
if command -v iptables-restore >/dev/null 2>&1; then
  iptables-restore --test < "$UFW_BEFORE" || fail 'Ошибка синтаксиса UFW before.rules.'
fi
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp comment 'SSH'
ufw allow 80/tcp comment 'HTTP'
ufw allow 443/tcp comment 'Remnawave Xray Inbound'
ufw allow from "$PANEL_IP" to any port 2222 proto tcp comment 'Remnawave Node API'
ufw --force enable
ufw reload
ufw status | grep -q '^Status: active' || fail 'UFW неактивен; запуск ноды запрещён.'
report_done 5 'Включён'

# Start/restart Fail2Ban after UFW has finished applying its rules.
info 'ШАГ 6/10 — Включение защиты SSH через Fail2Ban...'
configure_fail2ban
report_done 6 'Включена'
}

container_has_net_admin() {
  local capabilities
  capabilities=$(docker inspect -f '{{range .HostConfig.CapAdd}}{{println .}}{{end}}' remnanode 2>/dev/null) || return 1
  grep -Exq '(CAP_)?NET_ADMIN' <<< "$capabilities"
}

compose_has_net_admin() {
  docker compose config --format json | python3 -c '
import json, sys

node = json.load(sys.stdin)["services"]["remnanode"]
sys.exit(not any(cap in ("NET_ADMIN", "CAP_NET_ADMIN") for cap in node.get("cap_add", [])))
'
}

repair_net_admin() (
  local container_id compose_id image running_image_id local_image_id
  local override_file=docker-compose.override.yml
  cd "$NODE_DIR" || return 1
  command -v python3 >/dev/null 2>&1 || { info 'Для проверки Compose требуется Python 3.'; return 1; }
  docker compose config -q || return 1
  container_id=$(docker inspect -f '{{.Id}}' remnanode) || return 1
  compose_id=$(docker compose ps -q remnanode) || return 1
  if [[ -z "$compose_id" || "$container_id" != "$compose_id"* ]]; then
    info "Сервис remnanode из $NODE_DIR не соответствует запущенному контейнеру."
    return 1
  fi

  image=$(docker compose config --images remnanode) || return 1
  running_image_id=$(docker inspect -f '{{.Image}}' remnanode) || return 1
  local_image_id=$(docker image inspect -f '{{.Id}}' "$image") || return 1
  if [[ "$local_image_id" != "$running_image_id" ]]; then
    info 'Локальный образ из Compose отличается от запущенного. Проверьте тег образа перед пересозданием.'
    return 1
  fi

  if ! compose_has_net_admin; then
    if [[ -e "$override_file" || -L "$override_file" ]]; then
      info "Добавьте NET_ADMIN в существующий $override_file и повторите проверку."
      return 1
    fi
    if ! (set -o noclobber; printf '%s\n' 'services:' '  remnanode:' '    cap_add:' '      - NET_ADMIN' > "$override_file"); then
      info "Не удалось создать $override_file."
      return 1
    fi
    if ! compose_has_net_admin; then
      rm -- "$override_file"
      info 'Docker Compose не применил override с NET_ADMIN.'
      return 1
    fi
  fi

  info 'Пересоздаём только remnanode с NET_ADMIN. Подключения к этой ноде кратко прервутся.'
  docker compose up -d --force-recreate --no-deps --pull never --no-build remnanode || return 1
  [[ "$(docker inspect -f '{{.State.Running}}' remnanode)" == true ]] && container_has_net_admin
)

align_compose_mode() {
  local docker_path
  docker_path=$(type -P docker) || fail 'Docker не найден.'
  command -v python3 >/dev/null 2>&1 || fail 'Для проверки Compose требуется Python 3.'
  python3 - "$NODE_DIR" "$COMPOSE_FILE" "$docker_path" <<'PYREFERENCE'
import copy
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

directory, path = map(Path, sys.argv[1:3])
docker = sys.argv[3]
limits = {"soft": 1048576, "hard": 1048576}
net_admin = {"NET_ADMIN", "CAP_NET_ADMIN"}


def capture(args):
    result = subprocess.run(args, cwd=directory, text=True, capture_output=True)
    if result.returncode:
        raise SystemExit(f"Команда завершилась с ошибкой: {' '.join(args)}")
    return result.stdout.strip()


def compose(files=()):
    return [docker, "compose", *[arg for file in files for arg in ("-f", str(file))]]


def config(files=()):
    return json.loads(capture([*compose(files), "config", "--format", "json"]))


def node(model):
    return model["services"]["remnanode"]


def without_managed_settings(model):
    result = copy.deepcopy(model)
    settings = node(result)
    caps = [cap for cap in settings.pop("cap_add", []) if cap not in net_admin]
    other_limits = settings.pop("ulimits", {})
    other_limits.pop("nofile", None)
    if caps:
        settings["cap_add"] = caps
    if other_limits:
        settings["ulimits"] = other_limits
    return result


def update_yaml(source, settings):
    matches = list(re.finditer(r"(?m)^([ ]+)remnanode:[ ]*(?:#[^\n]*)?\n", source))
    if len(matches) != 1:
        raise SystemExit("В основном Compose нужен один обычный YAML-блок remnanode.")
    match = matches[0]
    depth = len(match[1])
    end = match.end()
    for line in source[end:].splitlines(keepends=True):
        if line.strip() and not line.lstrip().startswith("#") and len(line) - len(line.lstrip(" ")) <= depth:
            break
        end += len(line)
    block = source[match.end():end]
    keys = list(re.finditer(r"(?m)^([ ]+)([a-zA-Z_][\w-]*):", block))
    if not keys:
        raise SystemExit("В YAML-блоке remnanode отсутствуют поля сервиса.")
    padding = min((m[1] for m in keys), key=len)
    caps = settings.get("cap_add", [])
    other_limits = settings.get("ulimits", {})
    updates = {}
    if "NET_ADMIN" not in caps:
        desired_caps = [cap for cap in caps if cap != "CAP_NET_ADMIN"] + ["NET_ADMIN"]
        updates["cap_add"] = f"{padding}cap_add:\n" + "".join(
            f"{padding}  - {json.dumps(cap) if cap != 'NET_ADMIN' else cap}\n" for cap in desired_caps
        )
    if other_limits.get("nofile") != limits:
        updates["ulimits"] = (
            f"{padding}ulimits:\n"
            f"{padding}  nofile:\n"
            f"{padding}    soft: 1048576\n"
            f"{padding}    hard: 1048576\n"
        ) + "".join(
            f"{padding}  {json.dumps(key)}: {json.dumps(value)}\n"
            for key, value in other_limits.items() if key != "nofile"
        )
    for key, value in updates.items():
        fields = list(re.finditer(rf"(?m)^{padding}([a-zA-Z_][\w-]*):", block))
        for index, field in enumerate(fields):
            if field[1] == key:
                following = fields[index + 1].start() if index + 1 < len(fields) else len(block)
                block = block[:field.start()] + value + block[following:]
                break
        else:
            marker = next((field.start() for field in fields if field[1] == "environment"), len(block))
            if marker == len(block) and block and not block.endswith("\n"):
                block += "\n"
                marker += 1
            block = block[:marker] + value + block[marker:]
    return source[:match.end()] + block + source[end:]


if not path.is_file() or path.is_symlink():
    raise SystemExit(f"Ожидался обычный файл Compose: {path}.")

override = directory / "docker-compose.override.yml"
overrides = [override] if override.is_file() else []
files = [path, *overrides]
current = config()
if current != config(files):
    raise SystemExit("Набор Compose-файлов отличается от ожидаемого. Основной файл оставлен как есть.")

container_id = capture([*compose(files), "ps", "-a", "-q", "remnanode"])
if not container_id or "\n" in container_id:
    raise SystemExit("Compose должен видеть ровно один существующий контейнер remnanode.")

inspect_format = "{{.State.Running}}|{{.Image}}|{{json .HostConfig.CapAdd}}|{{json .HostConfig.Ulimits}}"


def inspect(container):
    running, image, caps, ulimits = capture(
        [docker, "inspect", "-f", inspect_format, container]
    ).split("|")
    return running == "true", image, json.loads(caps) or [], json.loads(ulimits) or []


def applied(caps, ulimits):
    return bool(net_admin.intersection(caps)) and any(
        item["Name"] == "nofile" and item["Soft"] == limits["soft"] and item["Hard"] == limits["hard"]
        for item in ulimits
    )


running, image, caps, ulimits = inspect(container_id)
recreate = running and not applied(caps, ulimits)
if recreate:
    local_image = capture([docker, "image", "inspect", "-f", "{{.Id}}", node(current)["image"]])
    if local_image != image:
        raise SystemExit("Локальный тег Compose указывает на другой образ. Контейнер оставлен как есть.")

source = path.read_text(encoding="utf-8")
updated = update_yaml(source, node(config([path])))
with tempfile.NamedTemporaryFile(
    mode="w", encoding="utf-8", prefix=".compose-reference-", dir=directory, delete=False
) as tmp:
    tmp.write(updated)
    stage = Path(tmp.name)

try:
    candidate = config([stage, *overrides])
    target = node(candidate)
    if not net_admin.intersection(target.get("cap_add", [])) or target.get("ulimits", {}).get("nofile") != limits:
        raise SystemExit("Итоговый Compose не применяет настройки эталона. Проверьте override.")
    if without_managed_settings(current) != without_managed_settings(candidate):
        raise SystemExit("Проверка обнаружила другие изменения в Compose. Основной файл оставлен как есть.")
    if source != updated:
        if path.read_text(encoding="utf-8") != source:
            raise SystemExit("Compose-файл изменился во время проверки. Запустите пункт повторно.")
        original_stat = path.stat()
        os.chown(stage, original_stat.st_uid, original_stat.st_gid)
        os.chmod(stage, stat.S_IMODE(original_stat.st_mode))
        os.replace(stage, path)
        print(f"Обновлён {path}.", flush=True)
finally:
    stage.unlink(missing_ok=True)

if not running:
    print("Контейнер остановлен. Новые настройки применятся при следующем docker compose up -d.")
elif not recreate:
    print("Настройки уже действуют. Пересоздание не требуется.")
else:
    unit = "remnanode-compose-reference"
    print("Пересоздаём remnanode через systemd. Подключения кратко прервутся.", flush=True)
    try:
        subprocess.run(
            ["systemd-run", "--wait", "--collect", "--service-type=exec", f"--unit={unit}",
             f"--working-directory={directory}", *compose(files), "--project-name", current["name"],
             "up", "-d", "--force-recreate", "--no-deps", "--pull", "never", "--no-build", "remnanode"],
            cwd=directory, check=True,
        )
    except (OSError, subprocess.CalledProcessError):
        raise SystemExit(f"Проверьте журнал: journalctl -u {unit} -n 40 --no-pager")
    new_id = capture([*compose(files), "ps", "-q", "remnanode"])
    running, new_image, caps, ulimits = inspect(new_id)
    if not running or new_image != image or not applied(caps, ulimits):
        raise SystemExit("Проверка запущенного контейнера не подтвердила параметры эталона.")
    print("RemnaNode работает с NET_ADMIN и nofile 1048576/1048576.")
PYREFERENCE
}

verify_installation() {
configure_bbr
info 'ШАГ 10/10 — Итоговая проверка...'
systemctl is-active --quiet docker || fail 'Docker не запущен.'
systemctl is-active --quiet fail2ban || fail 'Fail2Ban не запущен.'
systemctl is-enabled --quiet fail2ban || fail 'Автозапуск Fail2Ban не включён.'
fail2ban-client status sshd >/dev/null || fail 'Защита SSH (jail sshd) не работает.'
[[ "$(docker inspect -f '{{.State.Running}}' remnanode)" == true ]] || fail 'RemnaNode остановлена.'
ufw status | grep -q '^Status: active' || fail 'UFW неактивен.'
mount_ok=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/log/remnanode"}}{{.Source}}{{end}}{{end}}' remnanode)
[[ "$mount_ok" == "$LOG_DIR" ]] || fail 'Каталог логов не примонтирован в RemnaNode.'
logrotate -d "$ROTATE_FILE" >/dev/null 2>&1 || fail 'Ошибка проверки Logrotate.'
bbr_active || fail 'BBR не активен.'
[[ "$(sysctl -n net.core.default_qdisc)" == fq ]] || fail 'Очередь fq не включена.'
report_done 10 'Пройдена'
finish_report 0
unset PANEL_IP

}

bbr_active() {
  [[ "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || true)" == bbr ]]
}

configure_bbr() {
  info 'ШАГ 9/10 — Включение BBR и очереди fq...'
  command -v sysctl >/dev/null 2>&1 || fail 'Для настройки BBR требуется sysctl (пакет procps).'
  local available old_cc old_qdisc tmp
  available=$(sysctl -n net.ipv4.tcp_available_congestion_control)
  if [[ " $available " != *' bbr '* ]]; then
    command -v modprobe >/dev/null 2>&1 || fail 'BBR недоступен; для загрузки модуля tcp_bbr требуется modprobe (пакет kmod).'
    modprobe tcp_bbr || fail 'Не удалось загрузить tcp_bbr. Проверьте поддержку BBR ядром сервера.'
    available=$(sysctl -n net.ipv4.tcp_available_congestion_control)
    [[ " $available " == *' bbr '* ]] || fail 'Ядро сервера не предоставило BBR после загрузки модуля.'
  fi
  if command -v modprobe >/dev/null 2>&1; then
    modprobe sch_fq >/dev/null 2>&1 || true
  fi
  old_cc=$(sysctl -n net.ipv4.tcp_congestion_control)
  old_qdisc=$(sysctl -n net.core.default_qdisc)
  mkdir -p /etc/sysctl.d
  [[ ! -L "$BBR_FILE" ]] || fail 'Файл настроек BBR является символической ссылкой; проверьте его вручную.'
  tmp=$(mktemp "${BBR_FILE}.XXXXXXXX")
  cat > "$tmp" <<'BBR'
# Managed by Remnawave Node Manager.
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
BBR
  # Apply only our settings; do not reload unrelated sysctl configuration.
  if ! sysctl -p "$tmp" || ! bbr_active || [[ "$(sysctl -n net.core.default_qdisc)" != fq ]]; then
    sysctl -w "net.core.default_qdisc=$old_qdisc" "net.ipv4.tcp_congestion_control=$old_cc" >/dev/null 2>&1 || true
    rm -f "$tmp"
    fail 'Не удалось включить BBR/fq. Проверьте ограничения ядра или виртуализации сервера.'
  fi
  chmod 644 "$tmp"
  mv -f "$tmp" "$BBR_FILE"
  report_done 9 'Активен (fq)'
}

configure_fail2ban() {
  # Resume also supports installations made before Fail2Ban was enabled.
  if ! command -v fail2ban-client >/dev/null 2>&1 || ! python3 -c 'import systemd.journal' >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban python3-systemd
  fi
  # Configure only sshd; preserve jail.local and settings for other services.
  # An explicit multiport action limits this jail's bans to SSH TCP port 22.
  mkdir -p /etc/fail2ban/jail.d
  cat > /etc/fail2ban/jail.d/99-remnanode-sshd.local <<'FAIL2BAN'
# Managed by Remnawave Node Manager: SSH protection only.
[sshd]
enabled = true
backend = systemd
journalmatch = _SYSTEMD_UNIT=ssh.service
port = 22
protocol = tcp
bantime = 24h
findtime = 10m
maxretry = 5
action = iptables-multiport[name=sshd, port="22", protocol=tcp]
FAIL2BAN
  chmod 600 /etc/fail2ban/jail.d/99-remnanode-sshd.local
  fail2ban-client -t || fail 'Конфигурация Fail2Ban некорректна; служба не перезапущена.'
  systemctl enable fail2ban || fail 'Не удалось включить автозапуск Fail2Ban.'
  systemctl restart fail2ban || fail 'Не удалось запустить Fail2Ban.'
  # systemctl restart may return before the client socket/jail is ready.
  local attempt
  for ((attempt=0; attempt<10; attempt++)); do
    if fail2ban-client status sshd >/dev/null 2>&1; then
      printf '[OK] Fail2Ban: защита SSH включена (5 ошибок за 10 минут, блокировка на 24 часа).\n'
      return 0
    fi
    sleep 1
  done
  fail 'Fail2Ban не подтвердил запуск защиты SSH (jail sshd).'
}

resume_node() {
  local state mount image
  state=$(docker inspect -f '{{.State.Status}}' remnanode 2>/dev/null || true)
  if [[ -n "$state" ]]; then
    mount=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/log/remnanode"}}{{.Source}}{{end}}{{end}}' remnanode)
    [[ "$mount" == "$LOG_DIR" ]] || fail 'У существующего контейнера remnanode отсутствует ожидаемый каталог логов; автоматический запуск запрещён.'
  fi
  if [[ "$state" == running ]]; then
    info 'RemnaNode уже работает; скачивание образа и повторный запуск не требуются.'
    return 0
  fi
  [[ "$state" != paused ]] || fail 'RemnaNode приостановлена. Сначала снимите паузу вручную.'
  mkdir -p "$LOG_DIR"
  image=$(cd "$NODE_DIR" && docker compose config --images remnanode)
  [[ -n "$image" && "$image" != *$'\n'* ]] || fail 'Не удалось однозначно определить образ сервиса remnanode.'
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    info 'ШАГ 7/10 — Повторная загрузка отсутствующего образа RemnaNode...'
    (cd "$NODE_DIR" && docker compose pull remnanode) || fail 'Не удалось скачать образ. Проверьте доступ к registry и повторите пункт 3.'
  fi
  info 'ШАГ 7/10 — Создание или запуск остановленной RemnaNode...'
  # Reuse the local image; resuming must not implicitly pull a newer latest.
  (cd "$NODE_DIR" && docker compose up -d --pull never --no-build remnanode) || fail 'Не удалось запустить RemnaNode. Исправьте причину ошибки и повторите пункт 3.'
  [[ "$(docker inspect -f '{{.State.Status}}' remnanode 2>/dev/null || true)" == running ]] || fail 'RemnaNode не перешла в состояние running. Проверьте docker logs remnanode.'
}

resume_mode() {
  report_init
  REPORT_MESSAGES[1]='Не обновлялись'
  [[ "$EUID" -eq 0 && -t 0 ]] || fail 'Требуется root и интерактивный терминал.'
  require_supported_ubuntu
  [[ -f "$COMPOSE_FILE" ]] || fail "Конфигурация $COMPOSE_FILE отсутствует. Используйте пункт 1."
  for cmd in docker python3 ss ufw logrotate iptables-restore sysctl; do
    command -v "$cmd" >/dev/null 2>&1 || fail "Не найдена команда $cmd. Для завершения сначала установите необходимый пакет вручную."
  done
  docker compose version >/dev/null 2>&1 || fail 'Docker Compose отсутствует.'
  info 'ШАГ 3/10 — Проверка существующей конфигурации RemnaNode...'
  (cd "$NODE_DIR" && docker compose config -q) || fail 'Конфигурация Compose некорректна.'
  report_done 3 'Проверена'
  ss -H -ltn '( sport = :22 )' | grep -q . || fail 'SSH не слушает порт 22.'
  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    local a b c ssh_port
    read -r a b c ssh_port <<< "$SSH_CONNECTION"
    [[ "$ssh_port" == 22 ]] || fail "Текущая SSH-сессия использует порт $ssh_port вместо 22."
  fi
  read -r -p 'Публичный IPv4 панели Remnawave: ' PANEL_IP
  validate_panel_ip "$PANEL_IP" || fail 'Некорректный публичный IPv4 панели.'
  info 'Применяем настройки безопасности и проверяем соединение после включения UFW.'
  configure_security
  info 'ШАГ 7/10 — Восстановление запуска RemnaNode...'
  systemctl enable --now docker || fail 'Не удалось запустить Docker.'
  systemctl is-active --quiet docker || fail 'Docker не запущен.'
  report_done 2 'Работают'
  REPORT_CURRENT=7
  resume_node
  report_done 7 'Работает'
  info 'ШАГ 8/10 — Проверка текущего TCP-соединения с панелью (до 60 секунд)...'
  if ! check_panel_connection "$PANEL_IP" 60; then
    fail 'Не удалось подтвердить TCP-соединение с панелью после настройки UFW. Проверьте IP, настройки панели и firewall провайдера.'
  fi
  report_done 8 'Подтверждено'
  verify_installation
}

mark() {
  local status="$1" description="$2"
  case "$status" in
    OK) printf '  [OK]   %s\n' "$description"; PASS=$((PASS+1));;
    WARN) printf '  [WARN] %s\n' "$description"; WARN=$((WARN+1));;
    FAIL) printf '  [FAIL] %s\n' "$description"; FAIL=$((FAIL+1));;
  esac
}
check_service() {
  local name="$1"
  if systemctl is-active --quiet "$name" 2>/dev/null; then mark OK "$name: работает"; else mark FAIL "$name неактивен или отсутствует"; fi
}

audit_ports() {
  python3 - "$1" "$2" <<'PYPORTS'
import ipaddress,re,subprocess,sys

def run(*args):
    try: return subprocess.run(args,capture_output=True,text=True,check=False)
    except OSError: return None

ss=run('ss','-H','-tulnp')
ufw=run('ufw','status','verbose')
fw=ufw.stdout if ufw else ''
active=bool(re.search(r'^Status:\s*active\s*$',fw,re.M))
# Parse both numbered and unnumbered UFW output; do not assume English comments.
rules=[]
unparsed=[]
for line in fw.splitlines():
    line=re.sub(r'^\s*\[\s*\d+\]\s*','',line)
    m=re.match(r'^\s*(\d+(?:/(?:tcp|udp))?(?:\s+\(v6\))?)\s+(ALLOW|DENY|REJECT)\s+IN\s+(.+?)\s*$',line)
    if not m:
        if re.search(r'\b(?:ALLOW|DENY|REJECT|LIMIT)\s+IN\b',line): unparsed.append(line.strip())
        continue
    dest,action,source=m.groups()
    source=source.split(' #',1)[0].strip()
    ipv6='(v6)' in dest or '(v6)' in source
    dest=dest.replace('(v6)','').strip()
    # Port ranges, application profiles, interface rules and addresses are not guessed.
    port_match=re.fullmatch(r'(\d+)(?:/(tcp|udp))?',dest,re.I)
    if port_match:
        rules.append((int(port_match.group(1)),(port_match.group(2) or '').lower(),action,source,ipv6))

def family_of(addr):
    if addr.startswith('[::ffff:'): return 4
    if addr.startswith('['): return 6
    if addr in ('*','::'): return 0
    if ':' in addr: return 6
    return 4

def scope_of(addr):
    clean=addr.strip('[]').split('%',1)[0]
    try:
        ip=ipaddress.ip_address(clean)
        if ip.is_loopback: return 'локальный'
        if ip.is_unspecified: return 'все адреса'
        return 'конкретный IP'
    except ValueError:
        return 'все адреса' if clean=='*' else 'неизвестно'

def firewall_state(port,proto,family,scope):
    if scope=='локальный': return 'локальный'
    if not active: return 'UFW выключен' if ufw else 'неизвестно'
    # Wildcard dual-stack listeners may serve both families: show both independently.
    families=(4,6) if family==0 else (family,)
    def one(fam):
        applicable=[(act,src) for p,pr,act,src,v6 in rules
                    if p==port and (not pr or pr==proto) and v6==(fam==6)]
        if not applicable: return 'нет явного ALLOW'
        # Conservative: don't claim access when deny and allow rules coexist.
        if any(act!='ALLOW' for act,_ in applicable): return 'смешанные правила'
        if any(src in ('Anywhere','Anywhere (v6)') for _,src in applicable): return 'ALLOW всем'
        return 'ALLOW по IP'
    results=[one(fam) for fam in families]
    if len(results)==1: return results[0]
    return 'v4:'+results[0]+' / v6:'+results[1]

if not ss or ss.returncode:
    print('Не удалось получить список портов: '+(ss.stderr.strip() if ss else 'ss отсутствует'))
else:
    entries=[]
    for line in ss.stdout.splitlines():
        fields=line.split(maxsplit=6)
        if len(fields)<5: continue
        proto,_,_,_,local=fields[:5]
        if proto.lower() not in ('tcp','udp'): continue
        names=list(dict.fromkeys(re.findall(r'\("([^"]+)"',fields[6] if len(fields)>6 else '')))
        proc=', '.join(names) if names else 'не определён'
        try: port=int(local.rsplit(':',1)[-1])
        except ValueError: continue
        addr=local.rsplit(':',1)[0]
        family=family_of(addr)
        scope=scope_of(addr)
        state=firewall_state(port,proto.lower(),family,scope)
        entries.append((proto.upper(),local,proc,scope,state))
    if sys.argv[2]=='details':
        print('\n========== ПОЛНЫЙ СПИСОК СОКЕТОВ (TCP/UDP) ==========')
        headers=['ПРОТОКОЛ','АДРЕС:ПОРТ','ПРОЦЕСС','ПРИВЯЗКА','UFW (оценка)']
        widths=[9,27,22,15,43]
        print('  '.join(f'{h:<{w}}' for h,w in zip(headers,widths)))
        print('-'*125)
        for entry in entries:
            print('  '.join(f'{str(x)[:w]:<{w}}' for x,w in zip(entry,widths)))
    else:
        print('\n========== КРАТКО О ПОРТАХ ==========')
        def row(label,value): print(f'  {label:<24} {value}')
        def ports(values):
            return ', '.join(f'{p}/{pr.upper() if pr else "TCP+UDP"}' for p,pr in sorted(set(values))) or 'Нет'
        if not ufw or ufw.returncode:
            row('Правила UFW','Не удалось получить')
        elif not active:
            row('Правила UFW','UFW выключен — доступ не ограничен его правилами')
        else:
            public=[]; restricted={}
            for p,pr,act,src,v6 in rules:
                if act!='ALLOW': continue
                clean=src.replace('(v6)','').strip()
                if clean=='Anywhere': public.append((p,pr))
                else: restricted.setdefault(clean,set()).add((p,pr))
            row('Доступ разрешён всем',ports(public))
            default_deny=bool(re.search(r'^Default:\s*(deny|reject)\s*\(incoming\)',fw,re.M))
            api_sources={src.replace('(v6)','').strip() for p,pr,act,src,v6 in rules
                         if p==2222 and pr in ('','tcp') and act=='ALLOW'}
            api_denies=any(p==2222 and pr in ('','tcp') and act!='ALLOW' for p,pr,act,src,v6 in rules)
            for src,allowed in sorted(restricted.items()):
                label='Доступ по IP'
                api={(p,pr) for p,pr in allowed if p==2222 and pr=='tcp'}
                if src==sys.argv[1] and api:
                    exclusive=default_deny and api_sources=={src} and not api_denies and not unparsed
                    row('Только панели' if exclusive else 'Правило для панели',ports(api)+' → '+src)
                    allowed=allowed-api
                if allowed: row(label,ports(allowed)+' → '+src)
            if not restricted: row('Доступ по IP','Нет явных разрешений')
            if not default_deny:
                row('Внимание','Запрет входящих по умолчанию не подтверждён')
            if any(act!='ALLOW' for _,_,act,_,_ in rules):
                row('Внимание','Есть DENY/REJECT; учитывайте порядок правил')
            if unparsed:
                row('Дополнительные правила',f'{len(unparsed)} шт. — не включены в сводку')
        row('Локальный',ports((int(local.rsplit(':',1)[-1]),proto.lower())
                               for proto,local,proc,scope,state in entries if scope=='локальный'))
        core_udp=[entry for entry in entries if entry[0]=='UDP' and 'rw-core' in entry[2].split(', ')]
        row('UDP-сокеты rw-core',f'{len(core_udp)} шт.')
        other_udp=[entry for entry in entries if entry[0]=='UDP' and entry not in core_udp and entry[3]!='локальный']
        if other_udp:
            row('Другие UDP-сокеты',ports((int(entry[1].rsplit(':',1)[-1]),'udp') for entry in other_udp))
    risky=[(proto,local,proc) for proto,local,proc,scope,_ in entries if scope=='все адреса' and local.rsplit(':',1)[-1] in ('1080','3306','5432','6379','27017','2375','9200')]
    if risky:
        print('\n[!] СЛУЖБЫ, ТРЕБУЮЩИЕ ВНИМАНИЯ (привязаны ко всем адресам):')
        for proto,local,proc in risky: print(f'    {proto} {local} — {proc}')
        print('    Проверьте авторизацию и ограничения доступа. Это не доказывает доступность извне.')
PYPORTS
}

# Audit repairs missing NET_ADMIN on a running node before checking its other settings.
audit_mode() {
  PASS=0 WARN=0 FAIL=0
  printf '\n========== АУДИТ REMNAWAVE NODE v0.2.9 ==========\n'
  if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    if is_supported_ubuntu; then mark OK "Ubuntu ${VERSION_ID} LTS"; else mark WARN "ОС: ${PRETTY_NAME:-неизвестна} (поддерживаются Ubuntu 24.04 и 26.04 LTS)"; fi
  else mark WARN 'Не удалось определить ОС'; fi
  if command -v docker >/dev/null 2>&1; then
    mark OK "Docker установлен ($(docker --version 2>/dev/null || echo unknown))"
    check_service docker
    if docker compose version >/dev/null 2>&1; then mark OK 'Docker Compose доступен'; else mark FAIL 'Docker Compose отсутствует'; fi
  else mark FAIL 'Docker отсутствует'; fi
  if [[ -f "$COMPOSE_FILE" ]]; then
    mark OK "Файл Compose найден: $COMPOSE_FILE"
    if command -v docker >/dev/null 2>&1 && (cd "$NODE_DIR" && docker compose config -q >/dev/null 2>&1); then
      mark OK 'Конфигурация Compose корректна'
    else mark WARN 'Проверка Compose не удалась'; fi
  else mark FAIL "Файл Compose отсутствует: $COMPOSE_FILE"; fi
  if command -v docker >/dev/null 2>&1; then
    local state
    state=$(docker inspect -f '{{.State.Status}}' remnanode 2>/dev/null || true)
    if [[ "$state" == running ]]; then
      mark OK 'RemnaNode запущена'
      if container_has_net_admin; then
        mark OK 'NET_ADMIN добавлен контейнеру RemnaNode'
      elif repair_net_admin; then
        mark OK 'RemnaNode пересоздана с NET_ADMIN'
      else
        mark FAIL 'Не удалось включить NET_ADMIN для RemnaNode. См. сообщение выше.'
      fi
    else
      mark FAIL "Состояние RemnaNode: ${state:-не найден}"
    fi
    # TCP state is more reliable than a log line that may have aged out.
    # The panel IP is detected below from the UFW rule for 2222/tcp.
    local mount
    mount=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/log/remnanode"}}{{.Source}}{{end}}{{end}}' remnanode 2>/dev/null || true)
    if [[ "$mount" == "$LOG_DIR" ]]; then mark OK 'Каталог логов примонтирован'; else mark WARN 'Каталог логов не примонтирован или путь отличается'; fi
  fi
  if [[ -f "$ROTATE_FILE" ]]; then
    if command -v logrotate >/dev/null 2>&1 && logrotate -d "$ROTATE_FILE" >/dev/null 2>&1; then mark OK 'Конфигурация Logrotate корректна'; else mark WARN 'Logrotate не установлен или конфигурация некорректна'; fi
  else mark FAIL 'Конфигурация Logrotate отсутствует'; fi
  check_service fail2ban
  if systemctl is-enabled --quiet fail2ban 2>/dev/null; then mark OK 'Автозапуск Fail2Ban включён'; else mark FAIL 'Автозапуск Fail2Ban отключён'; fi
  if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client status sshd >/dev/null 2>&1; then
    mark OK 'Защита SSH через Fail2Ban (jail sshd) работает'
  else mark FAIL 'Защита SSH через Fail2Ban (jail sshd) не работает'; fi
  if bbr_active; then mark OK 'BBR активен'; else mark WARN 'BBR не активен или недоступен'; fi
  if command -v ufw >/dev/null 2>&1; then
    local rules panel_ip
    rules=$(ufw status numbered 2>&1 || true)
    if printf '%s\n' "$rules" | grep -q '^Status: active'; then mark OK 'UFW активен'; else mark FAIL 'UFW неактивен'; fi
    # Only a single IPv4 host (/32 is equivalent) can identify the panel.
    local panel_candidates
    panel_ip=''
    panel_candidates=$(printf '%s\n' "$rules" | sed -nE 's/^\[[[:space:]]*[0-9]+\][[:space:]]+2222\/tcp[[:space:]]+ALLOW[[:space:]]+IN[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)(\/32)?([[:space:]]+.*)?$/\1/p' | sort -u)
    if [[ "$panel_candidates" == *$'\n'* ]]; then
      mark WARN 'Для 2222/TCP разрешены несколько IPv4; однозначно определить панель нельзя'
    elif [[ -z "$panel_candidates" ]]; then
      mark WARN 'IPv4 панели не найден в правиле UFW для 2222/TCP'
    else
      panel_ip="$panel_candidates"
      printf '\n  [INFO] IPv4 панели определён автоматически по UFW: %s\n' "$panel_ip"
    fi
    printf '\n--- СОЕДИНЕНИЕ С ПАНЕЛЬЮ ---\n'
    if [[ -n "$panel_ip" ]] && command -v ss >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
      local established count
      established=$(ss -Htnp state established '( sport = :2222 )' 2>/dev/null || true)
      count=$(PANEL_CONNECTIONS="$established" python3 - "$panel_ip" <<'PYCONN'
import ipaddress,os,re,sys
try: expected=ipaddress.IPv4Address(sys.argv[1])
except ValueError: print(0); sys.exit(0)
n=0
for line in os.environ.get('PANEL_CONNECTIONS','').splitlines():
    if '"rw-node"' not in line: continue
    fields=line.split()
    if len(fields)<5: continue
    remote=fields[3].rsplit(':',1)[0].strip('[]')
    if remote.lower().startswith('::ffff:'): remote=remote[7:]
    try:
        if ipaddress.ip_address(remote)==expected: n+=1
    except ValueError: pass
print(n)
PYCONN
)
      if (( count > 0 )); then
        mark OK "Активных TCP-соединений rw-node с $panel_ip: $count"
      else
        mark WARN "Нет текущих TCP-соединений rw-node с $panel_ip на 2222 (не доказывает отключение)"
      fi
    else
      mark WARN 'Невозможно проверить TCP-соединение: не определён IP панели или отсутствует ss/python3'
    fi
    if command -v python3 >/dev/null 2>&1; then
      local result
      result=$(UFW_AUDIT_RULES="$rules" python3 - "$panel_ip" <<'PYUFW'
import ipaddress,os,re,sys
ip=sys.argv[1].strip()
if ip:
    try:
        a=ipaddress.ip_address(ip)
        if a.version!=4: raise ValueError()
    except ValueError:
        print('WARN|Введён некорректный IPv4 панели'); sys.exit(0)
rows=[]
for line in os.environ.get('UFW_AUDIT_RULES','').splitlines():
    m=re.match(r'^\[\s*\d+\]\s+(\S+)\s+(ALLOW|DENY|REJECT)\s+IN\s+(\S+)',line)
    if not m: continue
    dest,action,source=m.groups()
    if re.fullmatch(r'2222(?:/tcp)?(?:\s*\(v6\))?',dest,re.I):
        rows.append((dest,action,source))
if not rows:
    print('WARN|Нет явного правила UFW для 2222/tcp'); sys.exit(0)
allows=[(d,a,src) for d,a,src in rows if a=='ALLOW']
if any(src.lower() in ('anywhere','anywhere (v6)') for _,_,src in allows):
    print('FAIL|Порт 2222 открыт для всех адресов в UFW'); sys.exit(0)
if any('/tcp' not in d.lower() for d,_,_ in allows):
    print('WARN|Есть правило 2222 без указания TCP; проверьте протокол'); sys.exit(0)
if ip:
    if len(allows)==1 and allows[0][2]==ip:
        print('OK|Порт 2222/TCP разрешён только IPv4 панели '+ip)
    else:
        print('WARN|Разрешения 2222/TCP не совпадают однозначно с IPv4 панели '+ip)
else:
    print('WARN|Порт 2222 ограничен в UFW, но IPv4 панели не указан для сравнения')
PYUFW
)
      case "$result" in
        OK\|*) mark OK "${result#*|}" ;;
        FAIL\|*) mark FAIL "${result#*|}" ;;
        *) mark WARN "${result#*|}" ;;
      esac
    else mark WARN 'Для проверки правил 2222 нужен Python 3'; fi
  else mark FAIL 'UFW отсутствует'; fi
  if [[ -r "$UFW_BEFORE" ]]; then
    if python3 - "$UFW_BEFORE" <<'PYCHECK'
import sys,re
s=open(sys.argv[1]).read()
for chain,types in [('ufw-before-input',['destination-unreachable','time-exceeded','parameter-problem','echo-request','source-quench']),('ufw-before-forward',['destination-unreachable','time-exceeded','parameter-problem','echo-request'])]:
    for t in types:
        pattern=r'^-A '+chain+r' -p icmp --icmp-type '+t+r' -j DROP\s*$'
        if len(re.findall(pattern,s,re.M))!=1: sys.exit(1)
PYCHECK
    then mark OK 'Правила ICMP INPUT/FORWARD соответствуют ожидаемым'; else mark WARN 'Правила ICMP отличаются от ожидаемых'; fi
  else mark WARN 'Файл UFW before.rules недоступен'; fi

  if command -v ss >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    audit_ports "${panel_ip:-}" summary
  else mark WARN 'Для сводки портов нужны ss (iproute2) и Python 3'; fi
  printf '\n========== ИТОГ АУДИТА ==========\n'
  printf 'УСПЕШНО: %s | ПРЕДУПРЕЖДЕНИЯ: %s | ОШИБКИ: %s\n' "$PASS" "$WARN" "$FAIL"

}

ui_init() {
  UI_RESET='' UI_BOLD='' UI_CYAN='' UI_BLUE='' UI_GREEN='' UI_YELLOW='' UI_RED='' UI_GRAY=''
  if [[ -t 1 && "${TERM:-dumb}" != dumb && -z "${NO_COLOR+x}" ]]; then
    UI_RESET=$'\033[0m' UI_BOLD=$'\033[1m'
    UI_CYAN=$'\033[96m' UI_BLUE=$'\033[94m' UI_GREEN=$'\033[32m'
    UI_YELLOW=$'\033[33m' UI_RED=$'\033[31m' UI_GRAY=$'\033[90m'
  fi
}

menu_status() {
  MENU_LABELS+=("$1")
  MENU_LEVELS+=("$2")
  MENU_MESSAGES+=("$3")
}

menu_border() {
  local line
  printf -v line '%*s' "$MENU_WIDTH" ''
  line=${line// /─}
  printf '%s%s%s%s%s\n' "$UI_CYAN" "$1" "$line" "$2" "$UI_RESET"
}

menu_row() {
  local plain="$1" styled="${2-$1}"
  local LC_CTYPE=C.UTF-8
  printf '%s│%s%s%*s%s│%s\n' "$UI_CYAN" "$UI_RESET" "$styled" "$((MENU_WIDTH-${#plain}))" '' "$UI_CYAN" "$UI_RESET"
}

menu_center() {
  local text="$1" style="$2" padding plain
  local LC_CTYPE=C.UTF-8
  printf -v padding '%*s' "$(((MENU_WIDTH-${#text})/2))" ''
  plain="$padding$text"
  menu_row "$plain" "$padding$style$text$UI_RESET"
}

render_menu() {
  local i label padding plain styled color
  local LC_CTYPE=C.UTF-8
  # Size the frame from plain text; ANSI escapes never affect its width.
  local MENU_WIDTH=42
  for ((i=0; i<${#MENU_LABELS[@]}; i++)); do
    (( 21+${#MENU_MESSAGES[$i]} <= MENU_WIDTH )) || MENU_WIDTH=$((21+${#MENU_MESSAGES[$i]}))
  done
  printf '\n'
  menu_border '╭' '╮'
  menu_center 'REMNAWAVE NODE MANAGER' "$UI_BOLD$UI_CYAN"
  menu_center 'v0.2.9' "$UI_GRAY"
  menu_border '├' '┤'
  menu_row ''
  for ((i=0; i<${#MENU_LABELS[@]}; i++)); do
    label=${MENU_LABELS[$i]}
    printf -v padding '%*s' "$((14-${#label}))" ''
    case "${MENU_LEVELS[$i]}" in
      OK) color=$UI_GREEN ;;
      FAIL) color=$UI_RED ;;
      *) color=$UI_YELLOW ;;
    esac
    plain="  $label$padding ● ${MENU_MESSAGES[$i]}"
    styled="  $UI_BOLD$label$UI_RESET$padding $color● ${MENU_MESSAGES[$i]}$UI_RESET"
    menu_row "$plain" "$styled"
  done
  menu_row ''
  menu_border '├' '┤'
  menu_row ''
  menu_row '  1  Установить ноду' "  $UI_BOLD${UI_BLUE}1$UI_RESET  Установить ноду"
  menu_row '  2  Проверить ноду и NET_ADMIN' "  $UI_BOLD${UI_BLUE}2$UI_RESET  Проверить ноду и NET_ADMIN"
  menu_row '  3  Продолжить установку' "  $UI_BOLD${UI_BLUE}3$UI_RESET  Продолжить установку"
  menu_row '  4  Привести Compose к эталону' "  $UI_BOLD${UI_BLUE}4$UI_RESET  Привести Compose к эталону"
  menu_row ''
  menu_row '  0  Выход' "  ${UI_GRAY}0  Выход$UI_RESET"
  menu_row ''
  menu_border '╰' '╯'
  printf '\n'
}

show_menu() {
  local state firewall_active=false
  local -a MENU_LABELS=() MENU_LEVELS=() MENU_MESSAGES=()
  ui_init
  if ! command -v docker >/dev/null 2>&1; then
    menu_status 'Нода' WARN 'Не установлена'
  elif ! docker info >/dev/null 2>&1; then
    menu_status 'Нода' WARN 'Не определён (Docker недоступен)'
  else
    state=$(docker inspect -f '{{.State.Status}}' remnanode 2>/dev/null || true)
    case "$state" in
      running) menu_status 'Нода' OK 'Работает' ;;
      '') menu_status 'Нода' WARN 'Не установлена' ;;
      restarting) menu_status 'Нода' WARN 'Перезапускается' ;;
      paused) menu_status 'Нода' WARN 'Приостановлена' ;;
      *) menu_status 'Нода' FAIL 'Остановлена' ;;
    esac
  fi
  if ! command -v ufw >/dev/null 2>&1; then
    menu_status 'Firewall' WARN 'Не установлен'
  elif ufw status 2>/dev/null | grep -q '^Status: active'; then
    firewall_active=true
    menu_status 'Firewall' OK 'Включён'
  else
    menu_status 'Firewall' FAIL 'Выключен или недоступен'
  fi
  if systemctl is-active --quiet fail2ban 2>/dev/null && command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client status sshd >/dev/null 2>&1; then
    menu_status 'Защита SSH' OK 'Включена'
  else
    menu_status 'Защита SSH' FAIL 'Выключена или недоступна'
  fi
  # Read applied UFW IPv4 rules, rather than an unapplied before.rules file.
  # This describes UFW's ping rule, not reachability through a provider firewall.
  if [[ "$firewall_active" == true ]] && command -v iptables >/dev/null 2>&1; then
    if iptables -w 2 -C ufw-before-input -p icmp --icmp-type echo-request -j DROP >/dev/null 2>&1; then
      menu_status 'Ping (IPv4)' OK 'Запрещён'
    elif iptables -w 2 -C ufw-before-input -p icmp --icmp-type echo-request -j ACCEPT >/dev/null 2>&1; then
      menu_status 'Ping (IPv4)' WARN 'Разрешён'
    else
      menu_status 'Ping (IPv4)' WARN 'Не определён'
    fi
  else
    menu_status 'Ping (IPv4)' WARN 'Не определён'
  fi
  if [[ ! -f "$ROTATE_FILE" ]]; then
    menu_status 'Logrotate' WARN 'Не настроен'
  elif ! command -v logrotate >/dev/null 2>&1; then
    menu_status 'Logrotate' WARN 'Не установлен'
  elif logrotate -d "$ROTATE_FILE" >/dev/null 2>&1; then
    menu_status 'Logrotate' OK 'Настроен'
  else
    menu_status 'Logrotate' FAIL 'Ошибка конфигурации'
  fi
  if ! command -v sysctl >/dev/null 2>&1; then
    menu_status 'BBR' WARN 'Не определён'
  else
    state=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || true)
    case "$state" in
      bbr) menu_status 'BBR' OK 'Активен' ;;
      '') menu_status 'BBR' WARN 'Не определён' ;;
      *) menu_status 'BBR' WARN 'Не активен' ;;
    esac
  fi
  render_menu
}

[[ "$EUID" -eq 0 ]] || fail 'Запустите от root или через sudo.'
[[ -t 0 ]] || fail 'Нужен интерактивный терминал.'
show_menu
read -r -p "${UI_BOLD}${UI_CYAN}  Выберите пункт: ${UI_RESET}" choice
case "$choice" in
  1) install_mode ;;
  2) audit_mode ;;
  3) resume_mode ;;
  4) align_compose_mode ;;
  0) exit 0 ;;
  *) fail 'Неверный пункт меню.' ;;
esac
