#!/bin/sh
# =====================================================================
# Trabalho 02 - Fundamentos de Redes de Computadores (UnB/FGA)
# Roteador NAT + DHCP + DNAT + firewall em FreeBSD (pf + isc-dhcpd)
#
# Uso (como root, no PC que vai ser o roteador):
#     sh setup-router.sh
#
# Pode rodar de novo quantas vezes precisar: ele sobrescreve as
# configurações anteriores (rc.conf, pf.conf, dhcpd.conf).
# =====================================================================
set -eu

# ------------------------ AJUSTE ANTES DE RODAR ------------------------
WAN_IF="em0"            # placa ligada na rede do laboratório (192.168.X.0/24)
LAN_IF="ue0"            # placa ligada na LAN nova (adaptador USB-Ethernet)

# WAN: "DHCP" (pega IP da rede do laboratório) ou "STATIC"
WAN_MODE="DHCP"
WAN_IP=""               # só se STATIC. Ex.: 192.168.X.200
WAN_MASK="255.255.255.0"
WAN_GW=""               # só se STATIC. Ex.: 192.168.X.1

# LAN: /16 privada (RFC 1918). Não usar 192.168.0.0/16: engloba a WAN.
LAN_IP="172.16.0.1"
LAN_MASK="255.255.0.0"
LAN_NET="172.16.0.0"
LAN_CIDR="172.16.0.0/16"
LAN_BCAST="172.16.255.255"
DHCP_INICIO="172.16.10.1"
DHCP_FIM="172.16.10.254"

# DNS entregue aos clientes (enunciado: 192.168.X.1, 164.41.101.4 ou 164.41.101.11)
DNS="164.41.101.4, 164.41.101.11"

# Máquina de testes da LAN: sempre recebe SRV_IP e é o alvo do DNAT 80 -> 8080.
# Pode deixar SRV_MAC vazio na 1a execução: o cliente pega IP dinâmico, você
# lê o MAC no log/leases, preenche aqui e roda o script de novo.
SRV_MAC="20:7b:d2:ae:05:ba"   # adaptador do Mac (máquina de testes)
SRV_IP="172.16.0.10"
SRV_PORTA="8080"
# -----------------------------------------------------------------------

msg()  { printf '\n==> %s\n' "$*"; }
erro() { printf '\nERRO: %s\n' "$*" >&2; exit 1; }

# ---------- Conferências ----------
[ "$(id -u)" -eq 0 ] || erro "rode como root (su -)"
[ "$WAN_IF" != "$LAN_IF" ] || erro "WAN_IF e LAN_IF são a mesma placa"
for i in "$WAN_IF" "$LAN_IF"; do
    ifconfig "$i" >/dev/null 2>&1 || erro "interface '$i' não existe (veja: ifconfig -l)"
done
if [ "$WAN_MODE" = "STATIC" ]; then
    [ -n "$WAN_IP" ] && [ -n "$WAN_GW" ] || erro "WAN_MODE=STATIC exige WAN_IP e WAN_GW"
elif [ "$WAN_MODE" != "DHCP" ]; then
    erro "WAN_MODE deve ser DHCP ou STATIC"
fi
if [ -n "$SRV_MAC" ]; then
    echo "$SRV_MAC" | grep -Eqi '^([0-9a-f]{2}:){5}[0-9a-f]{2}$' \
        || erro "SRV_MAC inválido: '$SRV_MAC' (formato aa:bb:cc:dd:ee:ff)"
fi

# ---------- 1. Interfaces e roteamento ----------
msg "1/6 Interfaces e encaminhamento de pacotes"
if [ "$WAN_MODE" = "DHCP" ]; then
    sysrc "ifconfig_${WAN_IF}=DHCP"
    sysrc -x defaultrouter >/dev/null 2>&1 || true
else
    sysrc "ifconfig_${WAN_IF}=inet ${WAN_IP} netmask ${WAN_MASK}"
    sysrc "defaultrouter=${WAN_GW}"
fi
sysrc "ifconfig_${LAN_IF}=inet ${LAN_IP} netmask ${LAN_MASK}"
sysrc gateway_enable=YES
sysctl net.inet.ip.forwarding=1

# LAN: aplica agora (e garante que não tem dhclient rodando nela)
service dhclient stop "$LAN_IF" >/dev/null 2>&1 || true
ifconfig "$LAN_IF" inet "$LAN_IP" netmask "$LAN_MASK" up

# WAN: se já tem IP, não mexe agora (não derruba o SSH); vale após reboot
if ifconfig "$WAN_IF" inet | grep -q 'inet '; then
    echo "WAN $WAN_IF já tem IP; mantido como está (rc.conf vale no próximo boot)."
elif [ "$WAN_MODE" = "DHCP" ]; then
    dhclient "$WAN_IF"
else
    ifconfig "$WAN_IF" inet "$WAN_IP" netmask "$WAN_MASK" up
    route delete default >/dev/null 2>&1 || true
    route add default "$WAN_GW"
fi
if [ "$WAN_MODE" = "STATIC" ] && ! grep -q '^nameserver' /etc/resolv.conf 2>/dev/null; then
    printf 'nameserver 164.41.101.4\nnameserver 164.41.101.11\n' > /etc/resolv.conf
fi

# ---------- 2. Pacote do servidor DHCP ----------
msg "2/6 Instalando isc-dhcp44-server (precisa de internet pela WAN)"
if ! pkg -N >/dev/null 2>&1 || ! pkg info -e isc-dhcp44-server; then
    env ASSUME_ALWAYS_YES=yes pkg install isc-dhcp44-server \
        || erro "pkg falhou: confira IP/rota/DNS da WAN (ifconfig $WAN_IF; cat /etc/resolv.conf)"
fi

# ---------- 3. Configuração do DHCP ----------
msg "3/6 Gerando /usr/local/etc/dhcpd.conf"
cat > /usr/local/etc/dhcpd.conf <<EOF
# /usr/local/etc/dhcpd.conf - gerado por setup-router.sh (Trabalho 02 FRC)
authoritative;
ddns-update-style none;
log-facility local7;

default-lease-time 600;
max-lease-time 7200;

option domain-name "trabalho02.lan";
option domain-name-servers ${DNS};

subnet ${LAN_NET} netmask ${LAN_MASK} {
    range ${DHCP_INICIO} ${DHCP_FIM};
    option routers ${LAN_IP};
    option subnet-mask ${LAN_MASK};
    option broadcast-address ${LAN_BCAST};
}
EOF
if [ -n "$SRV_MAC" ]; then
    cat >> /usr/local/etc/dhcpd.conf <<EOF

# Máquina de testes: sempre recebe o mesmo IP (também é o alvo do DNAT)
host maquina-testes {
    hardware ethernet ${SRV_MAC};
    fixed-address ${SRV_IP};
}
EOF
else
    echo "AVISO: SRV_MAC vazio -> ainda sem IP fixo para a máquina de testes."
fi
/usr/local/sbin/dhcpd -t -q -cf /usr/local/etc/dhcpd.conf \
    || erro "dhcpd.conf com erro de sintaxe"
sysrc dhcpd_enable=YES "dhcpd_ifaces=${LAN_IF}" dhcpd_conf=/usr/local/etc/dhcpd.conf

# ---------- 4. Log do DHCP em arquivo próprio ----------
msg "4/6 Log do DHCP em /var/log/dhcpd.log"
mkdir -p /etc/syslog.d /etc/newsyslog.conf.d
printf 'local7.*\t\t\t\t\t/var/log/dhcpd.log\n' > /etc/syslog.d/dhcpd.conf
touch /var/log/dhcpd.log
printf '/var/log/dhcpd.log\t\t\t644  7     1000 *     JC\n' > /etc/newsyslog.conf.d/dhcpd.conf
service syslogd restart

# ---------- 5. Firewall pf: NAT, DNAT e filtros ----------
msg "5/6 Gerando /etc/pf.conf e ativando o pf"
{
cat <<EOF
# /etc/pf.conf - gerado por setup-router.sh (Trabalho 02 FRC)
ext_if   = "${WAN_IF}"
int_if   = "${LAN_IF}"
lan_net  = "${LAN_CIDR}"
srv_lan  = "${SRV_IP}"
srv_port = "${SRV_PORTA}"
EOF
cat <<'EOF'

set skip on lo0
set block-policy drop

# ---------- Tradução de endereços ----------
# NAT de saída: o que sai da LAN pela WAN usa o IP WAN do roteador
nat on $ext_if inet from $lan_net to any -> ($ext_if)

# DNAT: TCP 80 no IP WAN do roteador -> TCP 8080 da máquina de testes da LAN
rdr pass log on $ext_if inet proto tcp from any to ($ext_if) port 80 -> $srv_lan port $srv_port

# ---------- Filtragem ----------
pass all

# Isolamento: a WAN não abre conexão direto para a LAN
# (só entra resposta de conexão iniciada na LAN, ou o DNAT acima)
block in log quick on $ext_if inet from any to $lan_net

# Ping (ICMP echo request) da LAN não é encaminhado para fora do segmento
block in log quick on $int_if inet proto icmp from $lan_net to ! $lan_net icmp-type echoreq
EOF
} > /etc/pf.conf
kldload -n pf    # no FreeBSD 15 o pfctl precisa do módulo carregado até para testar
pfctl -nf /etc/pf.conf || erro "pf.conf com erro de sintaxe"
sysrc pf_enable=YES pf_rules=/etc/pf.conf pflog_enable=YES
if pfctl -s info 2>/dev/null | grep -q 'Status: Enabled'; then
    pfctl -f /etc/pf.conf
else
    service pf start
fi
service pflog restart

# ---------- 6. Sobe o DHCP ----------
msg "6/6 Iniciando o servidor DHCP"
service isc-dhcpd restart

# ---------- Resumo ----------
WAN_ATUAL=$(ifconfig "$WAN_IF" inet | awk '/inet /{print $2; exit}')
msg "Pronto!"
echo "WAN ${WAN_IF}: ${WAN_ATUAL:-SEM IP}   <- use este IP nos testes de DNAT"
echo "LAN ${LAN_IF}: ${LAN_IP}/16   pool DHCP ${DHCP_INICIO} - ${DHCP_FIM}"
echo "Máquina de testes: ${SRV_IP} (MAC ${SRV_MAC:-não definido})"
echo
echo "Ver tudo:  sh verificar.sh"
echo "Recomendado: reboot e rodar 'sh verificar.sh' para provar que tudo volta sozinho."
