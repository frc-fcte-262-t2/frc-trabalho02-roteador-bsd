#!/bin/sh
# Trabalho 02 FRC - mostra o estado do roteador FreeBSD.
# Uso (como root, no roteador):  sh verificar.sh

t() { printf '\n========== %s ==========\n' "$*"; }

t "Interfaces (IPv4)"
ifconfig -a inet

t "Rota padrão"
netstat -rn -f inet | grep -E '^(Destination|default)'

t "Encaminhamento de pacotes (1 = ligado)"
sysctl net.inet.ip.forwarding

t "pf: status"
pfctl -s info 2>/dev/null | head -3

t "pf: regras de tradução (NAT e DNAT)"
pfctl -s nat 2>/dev/null

t "pf: regras de filtro (com contadores)"
pfctl -v -s rules 2>/dev/null

t "pf: traduções ativas agora (estados)"
pfctl -s state 2>/dev/null

t "DHCP: serviço"
service isc-dhcpd status

t "DHCP: leases concedidas (/var/db/dhcpd/dhcpd.leases)"
grep -E '^lease|starts|ends|binding state|hardware ethernet|client-hostname' \
    /var/db/dhcpd/dhcpd.leases 2>/dev/null | tail -n 40

t "DHCP: últimas linhas do log (/var/log/dhcpd.log)"
tail -n 20 /var/log/dhcpd.log 2>/dev/null
