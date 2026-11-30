# Trabalho 02: Camada de Rede, NAT + DHCP + DNAT

**Disciplina:** Fundamentos de Redes de Computadores (FGA0211), UnB, Prof. Tiago Alves

- **Integrantes:**

| Nome | Matrícula |
|---|---|
| Davi Severiano Freitas | 241011018 |
| João Felipe Oliveira Alves e Silva | 231011927 |
| Mateus Rodrigues Barreto | 241011466 |
| Samuel Afonso da Silva Santos | 211062473 |

- **Solução:** roteador FreeBSD num PC físico do laboratório, com NAT, DHCP (IP fixo para a máquina de testes), DNAT da TCP 80 para a TCP 8080 e firewall que bloqueia ping para fora do segmento
- **Testes realizados em:** 23/11/2026 (testes principais T1 a T6 e persistência após o reboot) e 24/11/2026 (testes adicionais pedidos pelo professor: bloqueio e liberação do ping e troca de IP)

**Conteúdo deste pacote**

| Arquivo | O que é |
|---|---|
| `README.md` | Esta documentação |
| `Trabalho02_Documentacao.pdf` | Esta documentação em PDF, com os prints |
| `scripts/setup-router.sh` | Script que configura o roteador (gera os arquivos de `configs/` e liga os serviços) |
| `scripts/verificar.sh` | Script que mostra o estado do roteador, sem alterar nada |
| `configs/pf.conf` | Regras de NAT, DNAT e firewall (`/etc/pf.conf`) |
| `configs/dhcpd.conf` | Servidor DHCP (`/usr/local/etc/dhcpd.conf`) |
| `configs/rc.conf.trecho` | Linhas do `/etc/rc.conf` que sobem os serviços no boot |
| `configs/syslog.d-dhcpd.conf` | Envio do log do DHCP para `/var/log/dhcpd.log` (`/etc/syslog.d/dhcpd.conf`) |
| `configs/newsyslog.conf.d-dhcpd.conf` | Rotação do `/var/log/dhcpd.log` (`/etc/newsyslog.conf.d/dhcpd.conf`) |
| `img/` | Prints dos testes |
| `enunciado.pdf` | Enunciado do trabalho (referência) |

Os arquivos de `configs/` são os que o `scripts/setup-router.sh` gera no roteador, com os valores da configuração usada nos testes principais de 23/11/2026 (máquina de testes em `172.16.0.10`). No teste adicional de 24/11/2026, o IP da máquina de testes foi trocado para `172.16.15.150` (seção 4.8).

## Sumário

1. Sistema operacional utilizado
2. Aplicações utilizadas na implementação da LAN
3. Como implementar a rede LAN
4. Como validar a configuração da rede LAN
5. Limitações conhecidas

---

## 1. Sistema operacional utilizado

- **FreeBSD 15.1-RELEASE (amd64)**, da família *BSD.
- Instalado num HD externo e iniciado num **PC OptiPlex do laboratório, sem virtualização**.
- Acesso ao roteador pelo teclado ou por SSH (usuário `netadmin`, depois `su -`; o FreeBSD não aceita login direto como root por SSH com senha).

### Dispositivos utilizados

| Dispositivo | Sistema operacional | Papel | Interfaces de rede |
|---|---|---|---|
| PC Dell OptiPlex do laboratório | FreeBSD 15.1-RELEASE (amd64), em HD externo | Roteador: NAT, DNAT, firewall (`pf`) e servidor DHCP (`isc-dhcp44-server`) | `em0`: placa integrada Intel, ligada na rede cabeada do laboratório (WAN). `ue0`: adaptador USB-Ethernet 2plug JL-U3101AP (Realtek RTL8153, driver `ure`), ligado por cabo direto ao Mac (LAN) |
| MacBook Air | macOS 27.2.1 | Máquina de testes da LAN: recebe o IP fixo por DHCP, origem dos testes de conectividade, NAT e bloqueio de ping, alvo do teste de isolamento e servidor TCP do DNAT (`nc -l 8080`) | `en5`: adaptador USB-Ethernet ASIX AX88179A, MAC `20:7b:d2:ae:05:ba`, ligado à `ue0` do roteador. `en0` (Wi-Fi) desligado durante os testes |
| PC Dell OptiPlex 7050 do laboratório (`aluno@1OptiPlex-7050`) | Ubuntu (instalação do laboratório) | Máquina do lado WAN: acesso ao roteador por SSH e cópia dos scripts (`scp`), origem do teste de isolamento (ping para a LAN) e cliente TCP do DNAT (`nc 192.168.133.246 80`) | Placa cabeada ligada na rede do laboratório, com IP `192.168.133.132` por DHCP; gateway `192.168.133.1` |

Topologia:

```
                  rede do laboratório 192.168.133.0/24
                                  |
   PC Ubuntu (lado WAN) ----------+---------------- gateway 192.168.133.1
   192.168.133.132                |
                                  | em0  192.168.133.246 (DHCP)
                       +----------+----------+
                       |  PC OptiPlex FreeBSD |   pf (NAT, DNAT, filtro)
                       |  roteador            |   isc-dhcp44-server
                       +----------+----------+
                                  | ue0  172.16.0.1/16
                                  |  (cabo direto)
                          MacBook Air (en5)
                          máquina de testes 172.16.0.10
```

Endereços e dispositivos:

| Item | Valor |
|---|---|
| WAN do roteador (`em0`) | `192.168.133.246`, por DHCP da rede do laboratório; gateway `192.168.133.1` |
| LAN do roteador (`ue0`) | `172.16.0.1/16` (faixa privada RFC 1918), adaptador USB-Ethernet Realtek RTL8153 |
| Faixa dinâmica do DHCP | `172.16.10.1` a `172.16.10.254`, lease de 600 s |
| Máquina de testes (LAN) | MacBook Air, adaptador USB AX88179A (`en5`), MAC `20:7b:d2:ae:05:ba` |
| IP fixo da máquina de testes | `172.16.0.10` (depois alterado para `172.16.15.150`, ver seção 4.8) |
| DNS entregue aos clientes | `164.41.101.4` e `164.41.101.11` (indicados pelo professor) |
| Lado WAN para testes | PC Ubuntu do laboratório (`aluno@1OptiPlex-7050`) |

Prompts usados nos comandos: **FreeBSD** `root@freebsd:/home/netadmin #`, **macOS** `daviseveriano@MacBook-Air-de-Davi ~ %`, **Linux** `aluno@1OptiPlex-7050:~$`.

## 2. Aplicações utilizadas na implementação da LAN

| Aplicação | Para que serve |
|---|---|
| `pf` (Packet Filter), do kernel do FreeBSD | NAT de saída, DNAT (`rdr`) e firewall (isolamento e bloqueio de ping) |
| `pflog` / `tcpdump -i pflog0` | Registro e leitura dos pacotes bloqueados ou redirecionados pelas regras com `log` |
| `isc-dhcp44-server` 4.4.3-P1 | Servidor DHCP da LAN, com IP fixo por MAC e log das leases |
| `rc.conf` e `sysctl` (`gateway_enable`) | Encaminhamento de pacotes e serviços ligados no boot |
| `ifconfig`, `netstat`, `service` | Conferência de interfaces, rotas e serviços |
| `sshd` | Acesso remoto ao roteador (opcional) |
| `ping`, `curl`, `nc` (netcat), `ipconfig`, `ip route` | Ferramentas de teste nos clientes (macOS e Linux) |
| `setup-router.sh` e `verificar.sh` | Scripts que configuram o roteador e mostram o estado dele |

## 3. Como implementar a rede LAN

### 3.1 Preparação (uma vez, com internet)

```sh
root@freebsd:~ # pkg install isc-dhcp44-server
root@freebsd:~ # adduser              # usuário netadmin, no grupo wheel
root@freebsd:~ # sysrc sshd_enable=YES
root@freebsd:~ # service sshd start
```

Ligações físicas: `em0` (placa da placa-mãe) na rede cabeada do laboratório; `ue0` (adaptador USB-Ethernet) por cabo direto até o adaptador do Mac.

### 3.2 Script de configuração

O script completo está em `scripts/setup-router.sh`; no roteador, ele fica em `/home/netadmin`. Para copiá-lo de outro computador da rede do laboratório:

```sh
aluno@1OptiPlex-7050:~$ scp scripts/setup-router.sh scripts/verificar.sh netadmin@192.168.133.246:
```

As variáveis do topo definem as placas, a LAN, o DNS e a máquina de testes. Antes de rodar, confira os nomes das placas com `ifconfig -l` (em outro PC, a WAN pode ter outro nome) e o MAC da máquina de testes:

```sh
WAN_IF="em0"            # placa ligada na rede do laboratório
LAN_IF="ue0"            # placa ligada na LAN nova
WAN_MODE="DHCP"         # a WAN pega IP da rede do laboratório
LAN_IP="172.16.0.1"
LAN_MASK="255.255.0.0"
DHCP_INICIO="172.16.10.1"
DHCP_FIM="172.16.10.254"
DNS="164.41.101.4, 164.41.101.11"
SRV_MAC="20:7b:d2:ae:05:ba"   # máquina de testes (adaptador do Mac)
SRV_IP="172.16.0.10"
SRV_PORTA="8080"
```

Execução (pode ser repetida; ela sobrescreve a configuração anterior):

```sh
root@freebsd:~ # cd ~netadmin
root@freebsd:/home/netadmin # kldload -n pf
root@freebsd:/home/netadmin # sh setup-router.sh
```

O `kldload -n pf` carrega o módulo do firewall antes de o script testar as regras. Em ordem, o script:

1. grava as placas e `gateway_enable="YES"` no `/etc/rc.conf` e liga o encaminhamento de pacotes (não reconfigura a WAN se ela já tem IP, para não derrubar o SSH);
2. instala o `isc-dhcp44-server`, se faltar;
3. gera o `/usr/local/etc/dhcpd.conf` e testa a sintaxe com `dhcpd -t`;
4. manda o log do DHCP para `/var/log/dhcpd.log` (arquivos `/etc/syslog.d/dhcpd.conf` e `/etc/newsyslog.conf.d/dhcpd.conf`);
5. gera o `/etc/pf.conf`, testa com `pfctl -nf` e liga o `pf` e o `pflog`;
6. reinicia o servidor DHCP, escutando só na `ue0`.

### 3.3 Relação entre o enunciado e a implementação

| Item do enunciado | Como foi feito |
|---|---|
| WAN com IP da rede de acesso | `ifconfig_em0="DHCP"` no `rc.conf` |
| LAN `/16` com faixa privada | `ue0` com `172.16.0.1/16` (RFC 1918) |
| NAT entre o IP da rede de acesso e a LAN | `nat on em0 inet from 172.16.0.0/16 to any -> (em0)` |
| Isolamento de segmento | `block in log quick on em0 inet from any to 172.16.0.0/16` |
| DHCP para os clientes da LAN | `isc-dhcp44-server`, faixa `172.16.10.1` a `172.16.10.254`, DNS do professor |
| IP fixo para a máquina de testes | bloco `host maquina-testes` (reserva por MAC) |
| Conferir leases em arquivos de log | `/var/log/dhcpd.log` e `/var/db/dhcpd/dhcpd.leases` (seção 4.7) |
| DNAT da TCP 80 (WAN) para a TCP 8080 de um cliente | `rdr pass log on em0 ... port 80 -> 172.16.0.10 port 8080` |
| Impedir ping para fora do segmento | `block in log quick on ue0 inet proto icmp from 172.16.0.0/16 to ! 172.16.0.0/16 icmp-type echoreq` |

### 3.4 Arquivos gerados

Cópias completas em `configs/`.

**`/etc/pf.conf`**

```
ext_if   = "em0"
int_if   = "ue0"
lan_net  = "172.16.0.0/16"
srv_lan  = "172.16.0.10"
srv_port = "8080"

set skip on lo0
set block-policy drop

nat on $ext_if inet from $lan_net to any -> ($ext_if)
rdr pass log on $ext_if inet proto tcp from any to ($ext_if) port 80 -> $srv_lan port $srv_port

pass all
block in log quick on $ext_if inet from any to $lan_net
block in log quick on $int_if inet proto icmp from $lan_net to ! $lan_net icmp-type echoreq
```

| Regra | Função |
|---|---|
| `nat on $ext_if ...` | NAT de saída: o que sai da LAN pela `em0` recebe o IP da `em0` |
| `rdr pass log on $ext_if ... port 80 -> $srv_lan port $srv_port` | DNAT: TCP 80 da WAN vai para a máquina de testes, porta 8080 |
| `pass all` | Libera o restante |
| `block in log quick on $ext_if ... to $lan_net` | Isolamento: a WAN não abre conexão direto para a LAN |
| `block in log quick on $int_if ... icmp-type echoreq` | Bloqueia ping (echo request) da LAN para fora da LAN |

As regras com `quick` vencem o `pass all`. As regras com `log` copiam os pacotes para a interface `pflog0`, lida com `tcpdump`.

**`/usr/local/etc/dhcpd.conf`**

```
authoritative;
ddns-update-style none;
log-facility local7;
default-lease-time 600;
max-lease-time 7200;
option domain-name "trabalho02.lan";
option domain-name-servers 164.41.101.4, 164.41.101.11;

subnet 172.16.0.0 netmask 255.255.0.0 {
    range 172.16.10.1 172.16.10.254;
    option routers 172.16.0.1;
    option subnet-mask 255.255.0.0;
    option broadcast-address 172.16.255.255;
}

host maquina-testes {
    hardware ethernet 20:7b:d2:ae:05:ba;
    fixed-address 172.16.0.10;
}
```

O bloco `host maquina-testes` faz o servidor reconhecer o Mac pelo MAC e entregar sempre o mesmo IP, fora da faixa dinâmica.

**`/etc/rc.conf` (linhas relevantes)**

```
ifconfig_em0="DHCP"
ifconfig_ue0="inet 172.16.0.1 netmask 255.255.0.0"
gateway_enable="YES"
pf_enable="YES"
pf_rules="/etc/pf.conf"
pflog_enable="YES"
dhcpd_enable="YES"
dhcpd_ifaces="ue0"
dhcpd_conf="/usr/local/etc/dhcpd.conf"
sshd_enable="YES"
```

### 3.5 Persistência

O `rc.conf` liga encaminhamento, pf, pflog e DHCP no boot. Depois de `reboot` e 1 a 2 minutos, o roteador volta sozinho com tudo ativo (prova na seção 4.9).

## 4. Como validar a configuração da rede LAN

### 4.1 Lista de testes

| Teste | Requisito | Onde roda | Resultado esperado |
|---|---|---|---|
| T1 | Validar conectividade | macOS | Ping ao roteador responde; `curl` recebe resposta de um site |
| T2 | Tradução de endereço (NAT) | FreeBSD | Conexões do Mac saem com o IP da WAN `192.168.133.246` |
| T6 | Bloquear ping para fora do segmento | macOS + FreeBSD | Ping ao roteador responde; ping para fora tem 100% de perda; `pflog0` mostra `block in on ue0` |
| T3 | Isolamento de segmento | Linux + FreeBSD | Ping da WAN para a LAN tem 100% de perda; `pflog0` mostra `block in on em0` |
| T4 | DHCP com IP fixo e leases em log | FreeBSD + macOS | O Mac recebe sempre o mesmo IP; o log mostra DISCOVER, OFFER, REQUEST e ACK |
| T5 | DNAT da TCP 80 (WAN) para a TCP 8080 | macOS + Linux + FreeBSD | Texto digitado no `nc` do lado WAN aparece no Mac |

Ordem de execução: T1, T2, T6, T3, T4, T5 (o `tcpdump` aberto no T6 continua rodando para o T3).

### 4.2 Conferir o estado do roteador (`verificar.sh`)

O `verificar.sh` (cópia em `scripts/verificar.sh`) só lê o estado, sem alterar nada: endereços das interfaces, rota padrão, encaminhamento de pacotes, status do pf, regras de NAT/DNAT e de filtro com contadores, estados ativos, serviço DHCP, leases e últimas linhas do log.

```sh
root@freebsd:/home/netadmin # cat verificar.sh
root@freebsd:/home/netadmin # sh ~netadmin/verificar.sh
```

![verificar.sh](img/verificar-sh.png)

Interfaces, rota padrão, encaminhamento, pf ativo e regras carregadas:

![verificar.sh, parte 1](img/verificar-1.png)

Traduções ativas, serviço DHCP e leases:

![verificar.sh, parte 2](img/verificar-2.png)

Últimas linhas do log do DHCP:

![verificar.sh, parte 3](img/verificar-3.png)

### 4.3 Preparar o Mac (máquina de testes)

O Wi-Fi é desligado para que o único caminho do Mac seja o cabo até o roteador. Depois pede-se o IP por DHCP:

```sh
% networksetup -setairportpower en0 off
% networksetup -listallhardwareports      # a placa com cabo: AX88179A, en5
% sudo ipconfig set en5 DHCP
% ipconfig getifaddr en5                  # esperado: 172.16.0.10
% netstat -rn -f inet | grep default      # esperado: 172.16.0.1 pela en5
% scutil --dns | grep nameserver          # esperado: 164.41.101.4 e 164.41.101.11
```

### 4.4 T1: conectividade (macOS)

```sh
% ping -c3 172.16.0.1
% curl -I http://www.unb.br
```

O ping ao roteador responde e o `curl` recebe `301 Moved Permanently` da UnB: o Mac chegou à internet pelo roteador e o DNS funcionou. Usa-se `curl` e não `ping` para o site porque o ping para fora da LAN é bloqueado de propósito (T6).

![T1: ping ao roteador e curl](img/t1-ping-curl.png)

### 4.5 T2: NAT (FreeBSD, logo depois do `curl`)

```sh
root@freebsd:/home/netadmin # pfctl -s state | grep 172.16.0.10
root@freebsd:/home/netadmin # pfctl -s state | grep '(172.16.0.10' | head -15
```

Cada conexão aparece em duas linhas. A linha com `<-` é a entrada pela LAN, com o IP original. A linha com `->` é a saída pela WAN, já traduzida: o endereço entre parênteses é o original (`172.16.0.10`) e o que vem antes é o IP da WAN (`192.168.133.246`), com outra porta.

![T2: estados do pf](img/t2-estados-completo.png)

Recorte só com as linhas traduzidas (lado da WAN):

![T2: linhas traduzidas](img/t2-estados-nat.png)

### 4.6 T6: bloqueio de ping para fora, T3: isolamento, T4: DHCP e T5: DNAT

**T6 (macOS + FreeBSD).** No FreeBSD, o log do firewall fica rodando (e continua para o T3):

```sh
root@freebsd:/home/netadmin # tcpdump -n -e -ttt -i pflog0
```

No Mac:

```sh
% ping -c3 172.16.0.1     # responde: o destino está dentro da LAN
% ping -c3 8.8.8.8        # 100% de perda
```

![T6: ping do Mac](img/t6-ping-mac.png)

O log do FreeBSD mostra que foi a regra do roteador que barrou (`block in on ue0: 172.16.0.10 > 8.8.8.8: ICMP echo request`):

![T6: pflog0](img/t6-pflog.png)

> A rede da UnB também bloqueia ping para a internet. O que prova o requisito é a linha do `pflog0`: o pacote foi barrado pela regra do roteador, antes de sair para a rede do laboratório. A demonstração com liberação e bloqueio está na seção 4.8.

**T3 (Linux + FreeBSD).** Com o `tcpdump -n -e -ttt -i pflog0` rodando no FreeBSD, o Linux simula uma máquina da WAN tentando entrar na LAN. A rota é forçada pelo roteador, senão o pacote iria ao gateway do laboratório, que não conhece a LAN:

```sh
aluno@1OptiPlex-7050:~$ sudo ip route add 172.16.0.0/16 via 192.168.133.246
aluno@1OptiPlex-7050:~$ ping -c3 172.16.0.10        # 100% de perda
```

![T3: ping do Linux](img/t3-linux-ping.png)

O log mostra `block in on em0: 192.168.133.x > 172.16.0.10: ICMP echo request`:

![T3: pflog0](img/t3-pflog.png)

Desfazer a rota no Linux: `sudo ip route del 172.16.0.0/16` (conferir com `ip route | grep 172.16`, que não deve mostrar nada).

**T4 (FreeBSD + macOS).**

```sh
root@freebsd:/home/netadmin # grep -A3 'host maquina-testes' /usr/local/etc/dhcpd.conf
root@freebsd:/home/netadmin # grep 20:7b:d2:ae:05:ba /var/log/dhcpd.log | tail
% ipconfig getifaddr en5
```

O log mostra `DHCPDISCOVER`, `DHCPOFFER on 172.16.0.10`, `DHCPREQUEST for 172.16.0.10` e `DHCPACK on 172.16.0.10 to 20:7b:d2:ae:05:ba`:

![T4: log do DHCP](img/t4-dhcp-log.png)

IP recebido no Mac:

![T4: IP do Mac](img/t4-ip-mac.png)

**T5 (macOS + Linux + FreeBSD).** No Mac abre-se um servidor TCP na 8080; no Linux conecta-se na porta 80 da WAN do roteador (também funciona com `telnet 192.168.133.246 80`):

```sh
% nc -l 8080                                    # macOS
aluno@1OptiPlex-7050:~$ nc 192.168.133.246 80    # Linux
```

As mensagens digitadas de um lado aparecem do outro:

![T5: nc no Mac](img/t5-nc-mac.png)

![T5: nc no Linux](img/t5-nc-linux.png)

No FreeBSD, o redirecionamento aparece na tabela de estados:

```sh
root@freebsd:/home/netadmin # pfctl -s state | grep 8080
```

O endereço entre parênteses é o destino pedido pelo cliente (porta 80 da WAN); o da esquerda é para onde o roteador entregou (porta 8080 do Mac).

![T5: estados com 8080](img/t5-estado-8080.png)

### 4.7 Como conferir as leases do DHCP em arquivos de log

| Arquivo | Conteúdo |
|---|---|
| `/var/log/dhcpd.log` | Todas as mensagens do servidor, inclusive o IP fixo: `grep DHCPACK /var/log/dhcpd.log` ou `tail -f /var/log/dhcpd.log` para acompanhar ao vivo |
| `/var/db/dhcpd/dhcpd.leases` | Empréstimos da faixa dinâmica, com início, fim, MAC e nome do cliente. O IP fixo por MAC **não** é gravado aqui, só no log |

```sh
root@freebsd:/home/netadmin # tail -f /var/log/dhcpd.log
root@freebsd:/home/netadmin # cat /var/db/dhcpd/dhcpd.leases
```

![dhcpd.log](img/dhcp-log-restart.png)

![dhcpd.leases](img/dhcp-leases.png)

### 4.8 Testes adicionais pedidos pelo professor

**Bloquear e liberar o ping.** Com o Mac ainda em `172.16.0.10`:

![IP do Mac antes da troca](img/ping-ip-antes.png)

Bloquear (FreeBSD, como root):

```sh
(grep -v echoreq /etc/pf.conf; echo 'block in log quick on ue0 inet proto icmp from 172.16.0.0/16 to ! 172.16.0.0/16 icmp-type echoreq') | pfctl -f - && pfctl -k 172.16.0.10
```

- `grep -v echoreq /etc/pf.conf` remove do conjunto qualquer regra de echo request que já exista, para não duplicar.
- O `echo` acrescenta a regra de bloqueio de ping da LAN para fora da LAN.
- `pfctl -f -` carrega as regras lidas da entrada padrão. Só a memória do pf muda; o arquivo `/etc/pf.conf` não é alterado.
- `pfctl -k 172.16.0.10` derruba os estados da máquina de testes. O pf mantém o estado das conexões já aceitas, então sem isso um ping que já estava em andamento continuaria passando.

No Mac, o ping para um destino fora da LAN que responde (o gateway do laboratório) fica sem resposta:

```sh
% ping 192.168.133.1
```

![Ping bloqueado](img/ping-bloqueado.png)

Liberar (FreeBSD):

```sh
grep -v echoreq /etc/pf.conf | pfctl -f -
```

Carrega as mesmas regras sem a linha do `echoreq`; NAT, DNAT e isolamento continuam valendo. Com o ping rodando no Mac, as respostas voltam, com **TTL 63** (64 menos 1 salto, o roteador FreeBSD):

![Ping liberado](img/ping-liberado.png)

Bloquear de novo (mesmo comando de bloqueio): o ping volta a dar timeout.

![Ping bloqueado novamente](img/ping-bloqueado-2.png)

Para voltar ao estado do arquivo (com o bloqueio): `pfctl -f /etc/pf.conf`.

**Trocar o IP da máquina conectada.** O IP fixo vem do `SRV_IP` do script, que alimenta o `fixed-address` do `dhcpd.conf` e o destino do DNAT no `pf.conf` (`srv_lan`). Para trocar, altera-se a variável e roda-se o script de novo:

```sh
root@freebsd:~ # cd ~netadmin
root@freebsd:/home/netadmin # sed -i '' 's/^SRV_IP=.*/SRV_IP="172.16.15.150"/' setup-router.sh
root@freebsd:/home/netadmin # sh setup-router.sh
```

O script regenera o `dhcpd.conf` (bloco `host maquina-testes` com `fixed-address 172.16.15.150`), regenera o `pf.conf` e reinicia o DHCP. O novo IP está dentro da `/16` da LAN e fora da faixa dinâmica. No Mac, solta-se o IP atual e pede-se um novo por DHCP:

```sh
% sudo ipconfig set en5 NONE
% sudo ipconfig set en5 DHCP
% ipconfig getifaddr en5
172.16.15.150
```

![Novo IP do Mac](img/novo-ip-mac.png)

Consequências da troca: o DNAT (porta 80 para 8080) passa a apontar para `172.16.15.150`, e o `nc -l 8080` deve rodar nessa máquina; o `pfctl -k` do bloqueio de ping deve usar o novo IP (`pfctl -k 172.16.15.150`).

### 4.9 Persistência após o reboot

```sh
root@freebsd:/home/netadmin # reboot
# depois de 1 a 2 minutos, entrar de novo (SSH) e rodar:
root@freebsd:/home/netadmin # sh ~netadmin/verificar.sh
```

Resultado esperado: tudo ativo sem configuração manual. Interfaces, rota, encaminhamento, pf ativo e regras carregadas de novo:

![Após o reboot, parte 1](img/reboot-1.png)

Traduções ativas, serviço DHCP e leases:

![Após o reboot, parte 2](img/reboot-2.png)

Log do DHCP: o servidor subiu sozinho (16:50:44) e entregou de novo o `172.16.0.10` ao Mac:

![Após o reboot, parte 3](img/reboot-3.png)

### 4.10 Encerramento dos testes

```sh
root@freebsd:/home/netadmin # shutdown -p now        # esperar desligar antes de tirar o HD externo
% networksetup -setairportpower en0 on               # religar o Wi-Fi do Mac
```

## 5. Limitações conhecidas

- Somente IPv4; não há regras `inet6` nem DHCPv6.
- O DNAT atende uma porta (TCP 80 para 8080) e um destino.
- Clientes da própria LAN não alcançam o serviço pelo IP da WAN (sem hairpin NAT).
- O IP fixo está ligado ao MAC do adaptador do Mac. Outra máquina de testes exige trocar `SRV_MAC` no script e rodá-lo de novo.
- O bloqueio vale só para ICMP echo request da LAN para fora da LAN. TCP e UDP passam, inclusive o traceroute por UDP.
- O nome `ue0` depende de o adaptador USB-Ethernet estar conectado no boot.
- O pf mantém o estado das conexões: uma regra nova de bloqueio não corta conexões já abertas até elas expirarem ou serem derrubadas com `pfctl -k`.
- A rede da UnB também bloqueia ping para a internet; por isso a prova do bloqueio é o log do `pflog0`, e a demonstração com liberação usa o gateway do laboratório.
- O ISC DHCP não recebe manutenção da ISC desde 2022 (o sucessor é o Kea), mas o pacote segue disponível no FreeBSD.
