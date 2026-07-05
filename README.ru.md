# naive-installer

Один скрипт разворачивает NaiveProxy на Ubuntu 22.04 / 24.04.

Скрипт собирает свежий Caddy с плагином `klzgrad/forwardproxy@naive`, получает сертификат Let's Encrypt для вашего домена, ставит systemd-юнит, открывает файервол и печатает готовый клиентский URL:

```
naive+https://user:password@your.domain:443
```

- **English version:** [README.md](README.md)
- **Ролик на YouTube:** *ссылка появится позже*

---

## Что такое NaiveProxy?

[NaiveProxy](https://github.com/klzgrad/naiveproxy) переиспользует сетевой стек Chromium, чтобы трафик через прокси был неотличим от обычного Chrome. Тот же TLS-фингерпринт, то же поведение HTTP/2, тот же padding. На сервере обычный Caddy показывает обычный HTTPS-сайт; запросы с правильным `basic_auth` уходят наружу через [`klzgrad/forwardproxy`](https://github.com/klzgrad/forwardproxy).

Скрипт-установщик просто автоматизирует ручную установку из [официального wiki](https://github.com/klzgrad/naiveproxy/wiki/Run-Caddy-as-a-daemon).

---

## Требования

- Ubuntu **22.04** или **24.04** LTS (проще всего — свежий VPS)
- Root-доступ (`sudo`)
- Домен с уже настроенной **A-записью** на публичный IP этого сервера
- Свободные порты **80** и **443** (иначе скрипт не запустится)
- Исходящий доступ к GitHub, `go.dev` и Let's Encrypt

Скрипт скачивает Go 1.23 в `/usr/local/go`, собирает Caddy через `xcaddy` и качает последний релиз `naive` с [naiveproxy releases](https://github.com/klzgrad/naiveproxy/releases).

---

## Установка

```bash
git clone https://github.com/finney-hall/naive-installer.git
cd naive-installer
sudo bash install.sh
```

Скрипт спросит интерактивно:

| Поле         | Пример               | Комментарий                                                       |
|--------------|----------------------|-------------------------------------------------------------------|
| Домен        | `vpn.example.com`    | Должен резолвиться на эту машину                                  |
| Email        | `you@example.com`    | Нужен Let's Encrypt для уведомлений об истечении                  |
| Пользователь | `alice`              | 3-32 символа, `[a-zA-Z0-9_]`                                       |
| Пароль       | *(пусто — сгенерировать)* | Введите свой или нажмите Enter для случайного 16-символьного |

Полный прогон — 3-5 минут (сборка Caddy + выпуск сертификата).

### Не-интерактивный режим

```bash
sudo NON_INTERACTIVE=1 \
    DOMAIN=vpn.example.com \
    EMAIL=you@example.com \
    PROXY_USER=alice \
    PROXY_PASS='s3cret-please-change' \
    bash install.sh
```

### Пиннинг версий

```bash
sudo NAIVE_VERSION=v150.0.7871.63-1 GO_VERSION=1.23.4 bash install.sh
```

---

## Когда всё закончилось

Скрипт напечатает что-то вроде:

```
┌──────────────────────────────────────────────────────────────
│  NaiveProxy is up and running
├──────────────────────────────────────────────────────────────
│  Domain    : vpn.example.com
│  User      : alice
│  Password  : hUnter2/nice+try
│
│  Client URL:
│    naive+https://alice:hUnter2%2Fnice%2Btry@vpn.example.com:443
│
│  Full log: /var/log/naive-installer.log
└──────────────────────────────────────────────────────────────
```

Скопируйте строку `naive+https://…` — её вставляют в любой клиент.

---

## Клиенты

Формат `naive+https://` понимают:

| Клиент             | Платформа           | Как                                                       |
|--------------------|---------------------|-----------------------------------------------------------|
| [v2rayN](https://github.com/2dust/v2rayN) | Windows | Добавить сервер → вставить URL                     |
| [NekoBox](https://github.com/MatsuriDayo/NekoBoxForAndroid) | Android | Добавить профиль → вставить URL   |
| [sing-box](https://sing-box.sagernet.org) | Linux/macOS/роутер | Перегнать URL в JSON-outbound `type: naive` |
| CLI `naive`        | любая               | `naive --listen=socks://127.0.0.1:1080 --proxy='naive+https://…'` |

### Быстрая проверка прямо на сервере

Клиентский URL идёт со схемой `naive+https://` (её понимает v2rayN / NekoBox).
Сам CLI `naive` берёт «сырую» `https://` — те же кредлы, но без префикса:

```bash
naive --listen=socks://127.0.0.1:1080 \
      --proxy='https://alice:PASS@vpn.example.com:443' &
curl -sx socks5h://127.0.0.1:1080 https://ifconfig.me/ip
# должен вернуть публичный IP VPS
kill %1
```

---

## Удаление

```bash
sudo bash uninstall.sh              # оставляет системного пользователя caddy
sudo bash uninstall.sh --purge-user # удаляет и пользователя, и /var/lib/caddy
```

Правила UFW и `/var/log/naive-installer.log` намеренно не трогаются — файервол может защищать другие сервисы.

---

## Что делать, если не работает

**Сертификат не выпускается**
- Проверьте, что `getent hosts your.domain` возвращает публичный IP сервера.
- Смотрите `journalctl -u caddy -f` пока скрипт работает.
- Let's Encrypt лимитит 5 попыток в час на домен; подождите или попробуйте поддомен.

**502 / connection refused на клиенте**
- `systemctl status caddy` — активен?
- UFW пропускает 443? `ufw status`
- У облачного провайдера может быть отдельный файервол (Hetzner Cloud Firewall, AWS Security Group…) — проверьте и там.

**Долго собирается**
- xcaddy тянет Go-модули; первый прогон 2-4 минуты, последующие быстрее за счёт кеша.

**Где логи?**
- Логи установщика: `/var/log/naive-installer.log`
- Логи Caddy:       `journalctl -u caddy`

---

## Безопасность

- Клиентский URL содержит пароль **в открытом виде**. Никогда не публикуйте его в чатах, issue-трекерах, гистах.
- Меняйте пароль периодически: `/etc/caddy/Caddyfile` → `systemctl reload caddy`.
- Если ждёте перебор паролей — поставьте fail2ban на 443.
- Скрипт сам кладёт в `/var/www/html/index.html` **рандомизированную камуфляжную страницу** — небольшой сайт «личных заметок» с одной из пяти тем, случайной палитрой и встроенной игрой в крестики-нолики. Каждая установка выглядит по-разному, так что активные пробы видят реальный сайт, а не `403 Forbidden` или `It works!`. При желании заменяете своим `index.html`.

---

## Чем этот проект **не** является

- Не клиент. Клиент — `naive`, v2rayN, NekoBox или sing-box на вашем устройстве.
- Не универсальный менеджер конфигов Caddy. Если у вас уже крутится Caddy для настоящего сайта — адаптируйте установку руками.
- Не аудирован для враждебных сред. Это учебный компаньон к YouTube-ролику.

## Лицензия

MIT — см. [LICENSE](LICENSE).
