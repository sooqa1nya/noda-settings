#!/bin/bash

# Остановка скрипта в случае критической ошибки
set -e

# Данные для установки и настройки remnanode на сервере
read -p "IP панели: " panel_ip
echo "Введите содержимое для docker-compose.yml:"
echo "(Для завершения ввода нажмите Ctrl+D)"
echo ""

docker_compose=$(cat)

# Полное обновление системы и установка необходимых пакетов (nftables и curl)
apt update
apt full-upgrade -y
apt install nftables curl -y

# Включаем BBR и отключаем IPv6
configs=(
    "net.core.default_qdisc = fq"
    "net.ipv4.tcp_congestion_control = bbr"
    "net.ipv6.conf.all.disable_ipv6 = 1"
    "net.ipv6.conf.default.disable_ipv6 = 1"
    "net.ipv6.conf.lo.disable_ipv6 = 1"
)

for conf in "${configs[@]}"; do
    key=$(echo "$conf" | cut -d' ' -f1)
    if grep -q "^$key" /etc/sysctl.conf; then
        sed -i "s/^$key.*/$conf/" /etc/sysctl.conf
    else
        echo "$conf" >> /etc/sysctl.conf
    fi
done

# Применяем сетевые настройки
sysctl -p

# Если на сервере был ufw — отключаем, чтобы не конфликтовал с nftables
if command -v ufw >/dev/null 2>&1; then
    ufw --force disable || true
fi

# Настройка nftables
cat > /etc/nftables.conf <<'EOF'
#!/usr/sbin/nft -f

define PORTS = { 22, 443 }
define PANEL_IP =

# Идемпотентно пересоздаём ТОЛЬКО свою таблицу (Docker не трогаем)
table inet filter
delete table inet filter

table inet filter {
    chain input {
        type filter hook input priority filter; policy drop;

        # Уже установленные соединения
        ct state established,related accept
        ct state invalid drop

        # Loopback
        iif "lo" accept

        # Трафик от docker-сетей к хосту (DNS, обращения к хосту и т.д.)
        iifname "docker0" accept
        iifname "br-*" accept

        # ICMP / ICMPv6 (ping, PMTU, IPv6 NDP)
        ip protocol icmp accept
        ip6 nexthdr icmpv6 accept

        # SSH, HTTP, HTTPS
        tcp dport $PORTS accept

        # Порт связи панели с нодой (по умолчанию 2222),
        # разрешён только с IP панели.
        ip saddr $PANEL_IP tcp dport 2222 accept
    }
}
EOF

# Подставляем IP панели
sed -i "s|^define PANEL_IP =.*|define PANEL_IP = ${panel_ip}|" /etc/nftables.conf

# Проверяем синтаксис до применения (чтобы не потерять доступ по SSH из-за ошибки)
nft -c -f /etc/nftables.conf

# Применяем правила и включаем автозагрузку при перезапуске сервера
nft -f /etc/nftables.conf
systemctl enable nftables

# Установка Docker
curl -fsSL https://get.docker.com | sh

# Настройка и запуск remnanode
mkdir -p /opt/remnanode
cd /opt/remnanode
echo "$docker_compose" > docker-compose.yml

# Запуск контейнеров и вывод логов
docker compose up -d
docker compose logs -f -t
