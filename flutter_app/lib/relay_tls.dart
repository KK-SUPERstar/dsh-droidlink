import 'dart:convert';
import 'dart:io';

/// DroidLink 私有根 CA —— 私钥离线保存在开发机（C:\Users\admin\frp-deploy\pki），
/// 仓库与服务器上都只有这张根证书，用来在客户端建立信任锚点。
///
/// 信任策略：
/// 1. 只信任这张私有根 CA，系统内置公共 CA 全部不信任（withTrustedRoots: false）；
/// 2. 不注册 badCertificateCallback，任何校验失败直接失败，不做“忽略证书错误”；
/// 3. 因此新增中继节点、更换 IP 或轮换服务端证书时，只要用这张 CA 重新签发，
///    App 无需重新打包。
const String _rootCaPem = r'''
-----BEGIN CERTIFICATE-----
MIIFZDCCA0ygAwIBAgIUZ4GCtwnzoJSHen1x75j5Livn78gwDQYJKoZIhvcNAQEL
BQAwODEiMCAGA1UEAwwZRHJvaWRMaW5rIFByaXZhdGUgUm9vdCBDQTESMBAGA1UE
CgwJRHJvaWRMaW5rMB4XDTI2MTIyNzEzMjk1NVoXDTQ2MTIyMjEzMjk1NVowODEi
MCAGA1UEAwwZRHJvaWRMaW5rIFByaXZhdGUgUm9vdCBDQTESMBAGA1UECgwJRHJv
aWRMaW5rMIICIjANBgkqhkiG9w0BAQEFAAOCAg8AMIICCgKCAgEApLAn83dKCVQ0
Og1HtLDA8VndIgm4fbIkRSBJW225Qw8T0S6fheg7CNDdD+5ers5y63YU2UH4vxA0
AR8rdKJHZfOemsY0pOfN7I+PIVelsCod0lfqX/cBEk1ctVG/857hUntVeHTL5lVY
PeQyuWvCvQc1j8r+jOAlR9KWoXxjECxHLx9ytRB1e5RyW1PaEcKY/7LDxWoJkoP1
UVLr6mVplsActUtIqouRgGAn0Yl3ZAIDGnbs5R9t83nPk7ibl8LKtCJqVye6SFZ/
nOjjGJWDk4jTIcFsXm0a1uPbrRRu8BpTUrG8i5K7A+nYV5OUTS7L5T03QU/C6GRs
wS68b5QW06Bk8aIkBb4rvmuxYcHE9ExuX5cP40g6seYymsgzr+DAw8LDCt9XHpCM
3ntcM7KuaH009M9dQfuvYG+6vm58B4dbnj0NanQ5T1ckRJACukGdY2TX7pHlu7wJ
flsvaApJ2/ycbUW/T8RSNe3UXlx12nsMbJ4XS/d4FB5AmCOTIaIpTxO1HNwoImfi
RAr1FJESJEFATi+o1GWhtAaj4OhjBUiP/N3ZpzJmecAlDwO+I1V2E1m6sq3Bhhtm
6+Dt1jRXJ7q7TTiGbpvTDg+2vq4gay62m2rkleFA1SFjgwVvG9SG4FGR6juswLTg
0wpQyvnZoHDtJPNuVnS0ybMaaxKWsGcCAwEAAaNmMGQwHQYDVR0OBBYEFMziPgmJ
uujF3EU1P0G4/VDlEobpMB8GA1UdIwQYMBaAFMziPgmJuujF3EU1P0G4/VDlEobp
MBIGA1UdEwEB/wQIMAYBAf8CAQAwDgYDVR0PAQH/BAQDAgEGMA0GCSqGSIb3DQEB
CwUAA4ICAQBpIwYmSPvbYz6JJl0WabQkWhfkJjnYyIR1L2dRLEhL2NJqQzW9lcuB
hVy7SEagwCfTCzB6kHINnl4nTYnVWDkqKWk2TGcOXEe1kijnSloDymvaUbnT55xu
GJ9K9koUcUur/7grYeyua6N5nZLMSN+v09dZSCBSYWMf0Q+vNssPkSweGNJ++rha
jqdi1fzjX3snVysOWZvJx0zSvGXFTacwZH2IOAif3hAjfSOuMShV8KGoAiygl6SB
a534obgWvKCoN/oCncQspmVmjXMf49Cg9zLKxp07gojZ67/02IwpBahjvP3I/mst
XiWpZx6PaZ1z47sNvgnE2Kyv5C0H3gAep0lYNHY6eb387AJpQm3mXcWL+4DHJ/fE
r6w9N12XJ8N44GMk7WRDfAL3SQxeqS40dVeNHl3emPcNiq0jgckH/CpJF3XLoZxN
km6XJo1Nf8y4QO8IqtZa4+rQGRv8qoenciFzTFMADUbX0dtO5+LamhYzsjAfyi2y
Pc+os6fx32bwQCmQU3zcazxljZb8OSj+LsMmHRO3gLAB8i2R9NZfduxte/m8yjz7
0TBDyibsBxnVoDmZcpoboFjAUqulXjDNka/9H8vCVKEv/IUgX7EvPMojh/Wfsuqn
3oPYBziLIHRAzB3T/Fc/2DgERezVwO5usu8e4lomJkFuGpSx/6sm9A==
-----END CERTIFICATE-----
''';

class RelayTrustOverrides extends HttpOverrides {
  RelayTrustOverrides() : _ctx = SecurityContext(withTrustedRoots: false) {
    _ctx.setTrustedCertificatesBytes(utf8.encode(_rootCaPem));
  }

  final SecurityContext _ctx;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    // 统一策略：http.Client、SSE 长连接、WebSocket 全部走同一个 HttpClient。
    return super.createHttpClient(_ctx);
  }
}

/// 必须在 runApp 之前调用一次。
void installRelayTrust() {
  HttpOverrides.global = RelayTrustOverrides();
}
