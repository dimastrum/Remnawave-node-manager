<p align="center">
  <img src="banner.png" alt="Remnawave Node Manager" width="100%">
</p>

# Remnawave Node Manager

[![License: MIT](https://img.shields.io/badge/License-MIT-2ea44f?style=flat-square)](LICENSE)
![Version](https://img.shields.io/badge/Version-v0.2.9%20Beta-7957d5?style=flat-square)
![Ubuntu](https://img.shields.io/badge/Ubuntu-24.04%20%2F%2026.04-E95420?style=flat-square&logo=ubuntu&logoColor=white)
![Bash](https://img.shields.io/badge/Shell-Bash-293137?style=flat-square&logo=gnubash&logoColor=white)

Установка, восстановление и аудит RemnaNode — из одного терминального меню.

## 🧩 Технологический стек

<p align="center">
  <img alt="Remnawave" src="https://img.shields.io/badge/Remnawave-RemnaNode-635BFF?style=for-the-badge">
  <img alt="Xray-core" src="https://img.shields.io/badge/Xray--core-0088CC?style=for-the-badge">
  <img alt="Docker" src="https://img.shields.io/badge/Docker-2496ED?style=for-the-badge&logo=docker&logoColor=white">
  <img alt="Docker Compose" src="https://img.shields.io/badge/Docker_Compose-2496ED?style=for-the-badge&logo=docker&logoColor=white">
  <img alt="Ubuntu" src="https://img.shields.io/badge/Ubuntu-E95420?style=for-the-badge&logo=ubuntu&logoColor=white">
  <img alt="Bash" src="https://img.shields.io/badge/Bash-293137?style=for-the-badge&logo=gnubash&logoColor=white">
</p>
<p align="center">
  <img alt="UFW" src="https://img.shields.io/badge/UFW-Firewall-0E7490?style=for-the-badge">
  <img alt="Fail2Ban" src="https://img.shields.io/badge/Fail2Ban-SSH%20Protection-B45309?style=for-the-badge">
  <img alt="Logrotate" src="https://img.shields.io/badge/Logrotate-Logs-64748B?style=for-the-badge">
  <img alt="BBR" src="https://img.shields.io/badge/BBR%20%2B%20fq-TCP-2563EB?style=for-the-badge">
</p>

RemnaNode использует Xray-core; установщик управляет окружением Docker и системными настройками Ubuntu.

## 🚀 Быстрый запуск

Откройте терминал сервера от **root** и выполните:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/dimastrum/Remnawave-node-manager/main/install-v0.2.9.sh)
```

Для установки нужны **SECRET_KEY из панели** и её **публичный IPv4**.
Используйте ссылку с `main` выше: ссылка на конкретный коммит запускает закреплённую версию.

## 🧭 Меню

| Пункт | Действие |
|:---:|---|
| **1** | Установка новой ноды |
| **2** | Проверка ноды. При отсутствии `NET_ADMIN` добавляет право и пересоздаёт только контейнер `remnanode` |
| **3** | Продолжение установки после сбоя скачивания или запуска |
| **4** | Добавить `NET_ADMIN` и `nofile` 1048576/1048576 в основной Compose существующей ноды |
| **0** | Выход |

Меню показывает состояние ноды, UFW, защиты SSH, Ping IPv4, Logrotate и BBR.
После установки — отчёт по **10 шагам** с результатами и причинами ошибок.

## ⚙️ Что настраивается

| Компонент | Результат |
|---|---|
| **Docker + Compose** | Установка и запуск RemnaNode с `NET_ADMIN` для списка подключений |
| **UFW** | Включается до запуска ноды; разрешения TCP: **22, 80, 443**, **2222** — для IP панели |
| **Fail2Ban** | Защита SSH и автозапуск: **5 ошибок за 10 минут → бан на 24 часа** |
| **Ping IPv4** | Блокировка входящих echo-request |
| **Logrotate** | Ротация файлов `/var/log/remnanode/*.log` |
| **BBR + fq** | Последняя настройка перед итоговой проверкой; сохранение для загрузки системы |

Для ранее установленных нод запустите скрипт и выберите **2**. Если `NET_ADMIN` отсутствует, скрипт добавит его через `docker-compose.override.yml` и кратко прервёт подключения к этой ноде при пересоздании контейнера с текущим образом. При наличии `NET_ADMIN` перезапуска не будет. Если текущий образ отличается от локального тега или уже есть override без `NET_ADMIN`, скрипт покажет причину.

Пункт **4** проверяет итоговую конфигурацию Compose перед сохранением. Если запущенный контейнер ещё не получил эти настройки, скрипт пересоздаст `remnanode` через systemd с текущим образом. На время пересоздания подключения к ноде прервутся. Ход операции можно проверить командой `journalctl -u remnanode-compose-reference -n 40 --no-pager`.

Аудит сам определяет IP панели по правилу UFW для **2222/TCP** и показывает краткую сводку портов. Если адрес не найден или их несколько — выводит предупреждение. UDP-сокеты `rw-core` отображаются одним счётчиком.

## Лицензия

Проект распространяется под лицензией [MIT](LICENSE). Copyright © 2026 dimastrum.
