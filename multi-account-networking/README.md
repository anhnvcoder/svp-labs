# multi-account-networking

Bài lab dựng mạng nhiều account của svp: account `svp-network` giữ Transit Gateway nối VPC của `svp-network`, `svp-stg`,
`svp-prd`, tách prd khỏi non-prd, cho một lối ra Internet chung qua một NAT Gateway, chia sẻ subnet và DNS riêng qua AWS RAM.
Phần hybrid thêm một site on-prem mô phỏng nối Transit Gateway qua Site-to-Site VPN, DNS hai chiều qua Route 53 Resolver, và
PrivateLink cho stg gọi một dịch vụ của prd. Bài đo cái giá và cái được của mô hình hub, để có số khi svp cần quyết lại cách nối VPC;
Direct Connect và Cloud WAN chỉ so trên giấy ở [`docs/direct-connect-cloud-wan.md`](docs/direct-connect-cloud-wan.md).

| | |
| --- | --- |
| Dựng | Root `account` một lần; mỗi buổi `core` (Transit Gateway, bốn VPC, NAT, DNS) rồi `hybrid` (VPN, Resolver, PrivateLink) |
| Trả lời | prd tách non-prd thật không; NAT, DNS dùng chung thế nào; on-prem và PrivateLink tới được env nào |
| Phí | [~$1,12 mỗi giờ lõi, ~$1,80 cả hybrid; buổi 3 giờ ~$4,1 lõi, ~$6,4 cả hybrid, gồm phần GuardDuty](#chi-phí); account để không ~$2,2 mỗi tháng |
| Thời gian | Ước tính, chưa đo: dựng ~30 phút, đo ~2 giờ, gỡ và quét ~30 phút ([cách tính](#chi-phí)); tạo account `svp-network` một lần, trước ngày buổi ([Điều kiện trước](#điều-kiện-trước)) |
| Trần giờ | 4 giờ 30 phút từ mốc `session-start` (30 + 120 + 30 = 180 phút × 1,5 = 270, đã là bội của 15); **mốc gỡ** 240 phút: tới đó thì sang [Dọn dẹp](#dọn-dẹp) dù phép đo chưa xong; bước 9 tuỳ chọn chỉ bắt đầu khi chưa qua phút 225 ([Trần giờ và mốc gỡ][sc-cap]) |

## Câu hỏi

Một account mạng riêng nối VPC của nhiều account qua Transit Gateway thì gói tin đi đường nào, prd và non-prd có thật sự
không tới được nhau, một NAT Gateway dùng chung có phục vụ được mọi VPC, DNS riêng chia sẻ thế nào giữa account, và tất
cả tốn bao nhiêu mỗi giờ? Phần hybrid hỏi thêm: một mạng on-prem nối hub qua Site-to-Site VPN thì tới được env nào,
DNS riêng phân giải hai chiều giữa on-prem và AWS ra sao, và PrivateLink có nối được hai account mà Transit Gateway cố
ý tách không?

svp đang quyết: mỗi env một account theo AWS SRA
([ADR-0059](https://github.com/anhnvcoder/svp-backend/blob/main/docs/adr/0059-org-structure-guardrails.md)), mỗi env một
VPC không nối VPC nào khác, NAT và endpoint interface riêng trong VPC của env; bộ endpoint chung ở VPC shared-services
qua Transit Gateway là phương án đã cân nhắc và không chọn vì lab chỉ có một VPC mỗi account
([ADR-0064](https://github.com/anhnvcoder/svp-backend/blob/main/docs/adr/0064-interface-endpoints.md)). Bài này đo cái
giá và cái được của mô hình hub khi số VPC, account hay đường hybrid tăng, để có số khi svp cần quyết lại.

## Thiết kế

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../docs/diagrams/multi-account-networking/overview-dark.svg">
  <img src="../docs/diagrams/multi-account-networking/overview.svg"
    alt="Bốn account nối nhau qua Transit Gateway thế nào, và prd tách non-prd ở đâu?">
</picture>

Mỗi khối ghi root và module Terraform dựng nó; route table, egress và DNS của lõi ở sơ đồ của mục
[Transit Gateway và route table](#transit-gateway-và-route-table), phần hybrid ở sơ đồ của mục
[Phần hybrid](#phần-hybrid-on-prem-mô-phỏng-vpn-dns-hai-chiều-privatelink).

Đường đi của một gói stg → Internet và đường về:

```mermaid
sequenceDiagram
  participant S as probe-stg
  participant RN as TGW rt-nonprd
  participant T as subnet tgw (VPC egress)
  participant N as NAT Gateway
  participant I as Internet gateway
  participant W as checkip.amazonaws.com
  participant RE as TGW rt-egress
  S->>RN: route 0.0.0.0/0 của subnet workload trỏ TGW
  RN->>T: 0.0.0.0/0 tới attachment egress
  T->>N: route 0.0.0.0/0 của subnet tgw trỏ NAT
  N->>I: đổi IP nguồn thành EIP của NAT
  I->>W: yêu cầu HTTPS
  W-->>I: trả lời tới EIP
  I-->>N: trả lời
  N->>RE: đổi đích về IP probe-stg; subnet public route 10.64.0.0/16 trỏ TGW
  RE-->>S: 10.64.32.0/20 tới attachment stg
```

### Account và quyền

- Root `account/` tạo OU `Infrastructure` dưới root của org và account `svp-network` trong đó. AWS SRA đặt account mạng
  ở OU Infrastructure để tách dịch vụ mạng khỏi workload, bảo mật và hạ tầng khác [N1]. Root chạy bằng `anhnv-sso`
  (management), không đụng tài nguyên nào của [`aws/org`](https://github.com/anhnvcoder/svp-infra/tree/main/aws/org);
  email root của account ở `account.auto.tfvars` (gitignore, mẫu ở
  [`account/account.auto.tfvars.example`](account/account.auto.tfvars.example)).
- Account sống qua các buổi, `close_on_deletion = false` và `prevent_destroy`: đóng account là thủ tục riêng ở mục [Đóng
  account `svp-network`](#đóng-account-svp-network). Mỗi buổi chỉ dựng và gỡ root `core/` và, khi buổi có phần hybrid,
  root `hybrid/`.
- Root `core/` chạy bằng `anhnv-sso`, có một provider cho management và một provider cho mỗi account `svp-network`,
  `svp-stg`, `svp-prd` qua `OrganizationAccountAccessRole` (cùng khuôn
  [`aws/baseline/providers.tf`](https://github.com/anhnvcoder/svp-infra/blob/main/aws/baseline/providers.tf)); mỗi
  provider `allowed_account_ids` đúng account của nó. Mỗi module dưới `modules/` chỉ có provider mặc định; root chọn
  account bằng `providers`. Root `hybrid/` cùng khuôn, không có provider management (không bật gì ở cấp org).

### Truy cập dịch vụ trong org

Hai công tắc cấp org, bật đầu buổi, tắt cuối buổi:

- **Chia sẻ RAM trong org**: tài nguyên `aws_ram_sharing_with_organization` của root `core/` (provider management). Bật
  thì account trong org nhận tài nguyên chia sẻ không cần lời mời, RAM tạo service-linked role
  `AWSServiceRoleForResourceAccessManager` ở management [N2]; destroy của provider tắt trusted access
  `ram.amazonaws.com` [N3]. Mọi share của bài (`svp-lab-net-tgw`, `svp-lab-net-subnet`, `svp-lab-net-dns`) có
  `depends_on` tới nó: apply bật trước khi share, destroy gỡ share trước khi tắt. Subnet chỉ chia sẻ được cho account
  trong cùng org [N4].
- **Trusted access của Reachability Analyzer** (`reachabilityanalyzer.networkinsights.amazonaws.com`): bật bằng lệnh của
  bước 1 ở mục Chạy buổi, tạo service-linked role ở các account thành viên; người ở management chạy được phân tích với
  nguồn, đích ở mọi account của org, tài nguyên account khác ghi bằng ARN [N5].

Khi hai công tắc bật, plan của [`aws/org`](https://github.com/anhnvcoder/svp-infra/tree/main/aws/org) đòi gỡ
`ram.amazonaws.com` và `reachabilityanalyzer.networkinsights.amazonaws.com` khỏi `aws_service_access_principals` (danh
sách đó là toàn bộ): không apply `aws/org` cho tới khi bài tắt chúng. Đưa chúng lên đường chính cần ADR riêng.

### Transit Gateway và route table

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../docs/diagrams/multi-account-networking/core-dark.svg">
  <img src="../docs/diagrams/multi-account-networking/core.svg"
    alt="Route table nào đưa gói của mỗi VPC đi đâu, và zone riêng nào tới VPC nào?">
</picture>

- Một Transit Gateway ở `svp-network`: không bảng mặc định (`default_route_table_association`,
  `default_route_table_propagation` tắt), nên không attachment nào tự vào bảng chung; `auto_accept_shared_attachments`
  bật vì attachment tới từ account trong org qua share RAM [N6].
- Ba bảng, mọi route là route tĩnh (không propagation), plan cho thấy toàn bộ định tuyến:

| Bảng | Attachment gắn vào | Route |
| --- | --- | --- |
| `svp-lab-net-rt-prd` | prd | `0.0.0.0/0` → egress; `10.64.48.0/20` → prd; `10.64.16.0/20`, `10.64.32.0/20` blackhole |
| `svp-lab-net-rt-nonprd` | stg, shared | `0.0.0.0/0` → egress; `10.64.16.0/20` → shared; `10.64.32.0/20` → stg; `10.64.48.0/20` blackhole |
| `svp-lab-net-rt-egress` | egress | `10.64.16.0/20` → shared; `10.64.32.0/20` → stg; `10.64.48.0/20` → prd (đường về) |

- VPC dùng chung ở bảng non-prd vì subnet của nó chỉ chia sẻ cho stg.
- **Vì sao cần blackhole:** bảng env có `0.0.0.0/0` tới VPC egress. Không có blackhole, gói prd → stg khớp `0.0.0.0/0`,
  vào VPC egress, NAT Gateway chuyển tiếp nó ra subnet public, route `10.64.0.0/16` đưa nó lại TGW, bảng egress đưa nó
  tới stg: hai env thông nhau qua lối ra chung. Route blackhole CIDR của env kia cụ thể hơn `0.0.0.0/0` nên TGW bỏ gói
  từ đầu. Whitepaper multi-VPC của AWS dùng cùng cách: route blackhole để hai VPC không nói chuyện với nhau qua egress
  [N7].
- Mỗi VPC một AZ (cùng zone ID ở mọi account, mặc định `apse1-az1`), attachment ở một subnet `/28` riêng. Tài nguyên ở
  AZ không có subnet của attachment không tới được TGW [N8]; hướng dẫn thiết kế khuyên subnet riêng nhỏ `/28` cho mỗi
  attachment [N9].

Phương án nối VPC (trạng thái ngành theo AWS SRA [N1]); chỉ phương án đầu được dựng:

- **Transit Gateway trong account mạng (chọn)**, current: SRA khuyên Transit Gateway khi nối từ 10 VPC trở lên. Được:
  hub-spoke, route table tách env, một chỗ cho egress và hybrid. Mất: phí mỗi attachment-giờ và mỗi GB (mục [Chi
  phí](#chi-phí)).
- **VPC peering**, current khi dưới 10 VPC đều được kiểm soát. Được: không phí giờ. Mất: không bắc cầu [N10], mỗi cặp
  VPC một peering, không lối ra chung.
- **Cloud WAN**, current cho mạng nhiều region quản bằng một policy [N25]. Được: segment, policy một chỗ. Mất: thêm phí
  core network edge mỗi region; svp chỉ có một region. So trên giấy ở
  [`docs/direct-connect-cloud-wan.md`](docs/direct-connect-cloud-wan.md).
- **VPC Lattice**, current, nối service với service ở tầng ứng dụng qua VPC và account [N1]. Không thay định tuyến IP,
  egress, DNS của bài.

### Egress tập trung

VPC `svp-lab-net-egress` có subnet `public` (NAT Gateway, route `0.0.0.0/0` → Internet gateway, `10.64.0.0/16` → TGW),
`tgw` (attachment, `0.0.0.0/0` → NAT) và `probe`. Một NAT Gateway cho cả bài: rẻ hơn mỗi VPC một NAT, cái giá là một AZ
hỏng thì mọi VPC mất Internet; whitepaper khuyên mỗi AZ một NAT Gateway khi cần sẵn sàng cao [N7]. Phương án khác là mỗi
VPC một NAT như đường chính của svp: không cần TGW cho Internet, nhưng mỗi VPC trả phí NAT riêng. AWS SRA còn đòi kiểm
gói ở cả hai chiều vào, ra tại account mạng [N1]; bài không dựng tường lửa (AWS Network Firewall): đây là khoảng trống
có chủ đích, không phải thiết kế cho prd.

### VPC dùng chung

VPC `svp-lab-net-shared` thuộc `svp-network`; subnet `svp-lab-net-shared-workload` chia sẻ cho stg qua share
`svp-lab-net-subnet`. stg chạy instance `svp-lab-net-probe-shared` trong subnet đó, với security group của chính stg.
Account tham gia không tạo, xoá, gắn route table hay thay NACL của subnet chia sẻ, nhưng sở hữu ENI, security group của
mình [N4]: route table của subnet chia sẻ nằm trong module `spoke-vpc` chạy ở `svp-network`.

### DNS riêng chéo account

- Hai private hosted zone ở `svp-network`, tạo cùng VPC dùng chung: `net.svp.example` (bản ghi `egress-probe`,
  `shared-probe`) và `nonprd.svp.example` (bản ghi `shared-probe`).
- **Route 53 Profile** `svp-lab-net` gom zone `net` (sau này cả rule Resolver), chia sẻ qua share `svp-lab-net-dns` cho
  stg, prd; mỗi account gắn Profile vào VPC spoke của mình. Một VPC gắn tối đa hai Profile; khi cấu hình gắn thẳng VPC
  và cấu hình trong Profile cùng khớp một truy vấn, cấu hình gắn thẳng thắng [N11].
- **Cách cũ, authorization + association**: chủ zone `nonprd.svp.example` cho phép VPC stg
  (`aws_route53_vpc_association_authorization`), account stg tự gắn VPC vào zone (`aws_route53_zone_association`) [N12].
  prd không có cặp này nên không phân giải được tên trong zone đó.
- Profile, current: AWS mô tả nó làm việc quản DNS của nhiều VPC dễ như của một VPC, đổi Profile thì mọi VPC gắn nó nhận
  thay đổi [N11]. Cặp authorization + association vẫn được hỗ trợ, không phí giờ, nhưng mỗi VPC mỗi zone một cặp.
  Profile tính phí theo giờ (mục [Chi phí](#chi-phí)).

### Instance thử

Mỗi VPC một instance `t4g.nano` (AMI Amazon Linux 2023 arm64 từ tham số SSM công khai, có sẵn SSM Agent [N13]): IMDSv2,
hop limit 1 (theo declarative policy của org), ổ gốc mã hoá, không key pair, không IP công khai. Vào bằng Session
Manager; security group chỉ nhận ping và TCP 80 từ `10.64.0.0/16` (không gì nghe cổng 80: kết nối bị từ chối vẫn chứng
minh có đường), ra HTTPS mọi nơi và mọi thứ trong `10.64.0.0/16`. SSM Agent cần HTTPS ra endpoint `ssm`, `ssmmessages`,
`ec2messages` hay endpoint interface của chúng [N14]: ở đây nó ra qua egress tập trung như mọi gói khác.

### Account `svp-network` và đường chính

Đường chính không đổi trong bài này; khi account còn sống:

- Mọi policy gắn root của org áp lên nó: SCP (`deny-other-regions` chỉ cho `ap-southeast-1`, `us-east-1`;
  `protect-baseline`; `deny-iam-users`…), RCP data perimeter, declarative policy EC2, tag policy
  ([`aws/modules/org-policies/main.tf`](https://github.com/anhnvcoder/svp-infra/blob/main/aws/modules/org-policies/main.tf))
  [N15]. Backup policy chỉ gắn OU `Prod`, `NonProd` nên không áp. Bài chỉ dùng hai region đó và tag ở mục [Tham
  chiếu](#tham-chiếu).
- Dịch vụ phát hiện tự bật theo cấu hình org: GuardDuty với `auto_enable_organization_members = "ALL"`
  ([`aws/security/guardduty.tf`](https://github.com/anhnvcoder/svp-infra/blob/main/aws/security/guardduty.tf)) bật cho
  cả account mới vào org [N16]; configuration policy Security Hub CSPM gắn root, account mới thừa hưởng [N17]; Inspector
  tự bật quét ECR cho account mới
  ([`aws/security/inspector.tf`](https://github.com/anhnvcoder/svp-infra/blob/main/aws/security/inspector.tf)). Module
  `paid-features` không biết account này nên không tắt được các dịch vụ đó cho nó.
- [`aws/baseline`](https://github.com/anhnvcoder/svp-infra/tree/main/aws/baseline) không dựng baseline cho account này
  (Config recorder, mã hoá EBS mặc định): instance của bài tự mã hoá ổ gốc.
- [`aws/org`](https://github.com/anhnvcoder/svp-infra/tree/main/aws/org) không biết account này: alternate contact `SECURITY`
  chỉ đặt cho các account liệt kê trong `contacts.tf`, nên AWS gửi thư về bảo mật của `svp-network` tới email root ở
  `account.auto.tfvars`; Identity Center không gán permission set nào cho nó, nên người học vào bằng
  `OrganizationAccountAccessRole` (profile `anhnv-network` ở [Điều kiện trước](#điều-kiện-trước)). Root access tập trung
  (`root-access.tf`) bật cho cả tổ chức, nên account tạo qua Organizations không có mật khẩu root; việc chỉ root làm được chạy
  từ management qua `sts:AssumeRoot` [N47].
- Tài nguyên của bài trong `svp-stg`, `svp-prd` theo luật của account đó: OU `Prod` chặn Spot (instance của bài là
  on-demand); backup policy `backup-prd`, `backup-stg` chỉ chọn tài nguyên tag `Backup`, bài không đặt tag đó; tag policy ép giá
  trị `Project`, `ManagedBy` mà `default_tags` của bài đặt đúng (`svp`, `terraform`).
- Plan kế tiếp của [`aws/security`](https://github.com/anhnvcoder/svp-infra/tree/main/aws/security) thêm
  `aws_inspector2_member_association.members["<id svp-network>"]` và đổi `account_ids` của
  `aws_inspector2_enabler.members`, vì danh sách thành viên Inspector là mọi account `ACTIVE` của org.
- Phí của account để không: mục [Chi phí](#chi-phí).

Người học chọn sau mỗi buổi: **giữ account** cho buổi sau (chịu phí để không và diff plan ở trên; apply plan
`aws/security` lúc đó thì Inspector bật cho account, không có image ECR nên không quét gì), hay **đóng account** ngay
(bài không còn buổi nào). Đóng account là đường duy nhất để gỡ nó; đưa account thứ bảy lên đường chính là một thay đổi
riêng của `svp-infra`.

### Phần hybrid: on-prem mô phỏng, VPN, DNS hai chiều, PrivateLink

Root `hybrid/` dựng trên root `core/`, tra tài nguyên của `core/` bằng data source theo tên và tag ở mục
[Tham chiếu](#tham-chiếu), không đọc state của nó.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../docs/diagrams/multi-account-networking/hybrid-dark.svg">
  <img src="../docs/diagrams/multi-account-networking/hybrid.svg"
    alt="On-prem tới được gì qua VPN, DNS đi hai chiều ra sao, và stg gọi prd bằng đường nào?">
</picture>

Truy vấn DNS từ on-prem tới private hosted zone của bài:

```mermaid
sequenceDiagram
  participant H as host (on-prem)
  participant B as BIND trên router
  participant T as TGW rt-nonprd
  participant I as Resolver inbound 10.64.18.4
  participant Z as PHZ net.svp.example
  H->>B: dig shared-probe.net.svp.example tới 192.168.0.10
  B->>T: zone forward, nguồn 192.168.0.10, qua vti1 và tunnel 1
  T->>I: 10.64.16.0/20 tới attachment shared
  I->>Z: zone gắn VPC shared
  Z-->>I: bản ghi A của probe-shared
  I-->>T: route 192.168.0.0/20 của subnet resolver trỏ TGW
  T-->>B: 192.168.0.0/20 tới attachment VPN
  B-->>H: trả lời
```

Gói tin từ on-prem tới spoke stg và đường về:

```mermaid
sequenceDiagram
  participant H as host 192.168.1.10
  participant R as router
  participant V as VPN svp-lab-net-vpn
  participant T as TGW
  participant S as probe-stg
  H->>R: route 10.64.0.0/16 của subnet lan trỏ ENI của router
  R->>V: vti1, ESP trong UDP 4500 từ EIP; selector 192.168.0.0/20 tới 10.64.0.0/16
  V->>T: attachment VPN gắn rt-nonprd
  T->>S: 10.64.32.0/20 tới attachment stg
  S-->>T: route 0.0.0.0/0 của subnet workload trỏ TGW
  T-->>V: rt-nonprd, 192.168.0.0/20 tới attachment VPN
  V-->>R: tunnel 1 hay tunnel 2, phía AWS chọn
  R-->>H: chuyển ra subnet lan
```

#### Site-to-Site VPN tới on-prem mô phỏng

- **On-prem là một VPC** `svp-lab-net-onprem` (`192.168.0.0/20`) ở `svp-network`, không gắn Transit Gateway: chỉ nối
  phần còn lại của bài qua Internet và VPN, như một văn phòng thật. Subnet `edge` giữ router, route `0.0.0.0/0` ra
  Internet gateway; subnet `lan` giữ host, route `10.64.0.0/16` trỏ ENI của router. Router và host là `t4g.nano` Amazon
  Linux 2023 như instance thử của lõi (IMDSv2, ổ gốc mã hoá, không key pair, vào bằng Session Manager).
- **Router** chạy Libreswan 4.12 (IPsec) và BIND 9.18 (DNS), cài từ kho của Amazon Linux 2023 [N34]. Script khởi động
  ở [`modules/onprem-site/templates/router.sh.tftpl`](modules/onprem-site/templates/router.sh.tftpl). Router chuyển
  gói không phải của nó nên ENI tắt source/destination check, như NAT instance [N35].
- **Thứ tự tạo** không vòng: EIP và customer gateway theo EIP, rồi VPN connection (AWS cấp địa chỉ hai tunnel), rồi
  router, vì cấu hình và security group của router cần địa chỉ tunnel. EIP nằm ở module `site-vpn` (địa chỉ của site,
  ở site thật là IP của nhà mạng); module `onprem-site` gắn nó vào ENI của router trước khi instance khởi động.
- **VPN gắn thẳng Transit Gateway**: whitepaper multi-VPC của AWS khuyên gom VPN về Transit Gateway thay vì mỗi VPC một
  VPN trên virtual private gateway hay tự dựng VPN trên EC2 [N38]. Hai phương án kia không dựng.
- **Định tuyến tĩnh, không BGP.** AWS khuyên BGP khi thiết bị hỗ trợ vì BGP dò được tunnel chết để chuyển sang tunnel
  kia [N26]; router ở đây là host IPsec không có daemon BGP, và bài đo đường đi chứ không đo hội tụ định tuyến. Cái giá:
  không bên nào tự rút route khỏi tunnel hỏng (mục [Đo gì](#đo-gì) có phép đo chuyển tunnel bằng tay). VPN tĩnh trên
  Transit Gateway không quảng bá gì: route tới on-prem là route tĩnh trong route table của Transit Gateway [N27].
- **On-prem thuộc phía non-prd.** Attachment VPN gắn `svp-lab-net-rt-nonprd`; bảng đó có `192.168.0.0/20` tới VPN, bảng
  `svp-lab-net-rt-prd` có blackhole cho dải đó. Cho prd thấy on-prem thì site thành đường vòng giữa prd và stg (gói prd
  vào VPN, site chuyển nó sang stg): cần một route table riêng cho VPN với route tới cả hai env và tường lửa ở site; bài
  không dựng phần đó.
- **Hai tunnel cố định thuật toán.** Mặc định AWS cho cả IKEv1 lẫn IKEv2 [N30]; bài ghim IKEv2, AES256, SHA2-256, DH
  group 14 cho cả hai phase, vòng đời 8 giờ và 1 giờ (trong khoảng AWS cho phép [N30]), router dùng đúng bộ đó. Traffic
  selector của VPN là `192.168.0.0/20` tới `10.64.0.0/16`: tunnel không chở dải nào khác.
- **Khoá PSK.** `aws_vpn_connection` đặt `preshared_key_storage = "SecretsManager"`: AWS sinh khoá cho từng tunnel và
  giữ trong một secret Secrets Manager của account [N29]; Terraform, state và user data chỉ có ARN (`preshared_key_arn`).
  Role của router chỉ có `secretsmanager:GetSecretValue` trên đúng secret đó; script khởi động đọc khoá, ghi
  `/etc/ipsec.d/svp-lab-net.secrets` (quyền 600). Tài liệu AWS không tả cấu trúc giá trị của secret: script lấy chuỗi
  nằm dưới địa chỉ ngoài hay số thứ tự của tunnel, khác thì dừng và chỉ in tên các khoá JSON (bước 6 của mục Chạy buổi).
- **Security group của router** chỉ nhận UDP 500 và 4500 từ đúng hai địa chỉ tunnel, cùng mọi thứ từ dải `192.168.0.0/20`
  của site. Router nằm sau NAT 1:1 của EIP nên IPsec đi trong UDP 4500 (NAT traversal), không cần luật ESP [N28].
  Không cổng 22, không gì khác từ Internet.
- **Giới hạn của mô phỏng:** một router là một điểm hỏng; không BGP nên không tự chuyển tunnel; không kẹp MSS (truyền
  TCP lớn qua tunnel có thể kẹt, bài chỉ dùng ping, DNS và `curl` nhỏ); cấu hình VTI, route chỉ chạy một lần lúc khởi
  động, khởi động lại router thì mất (thay instance theo bẫy của bước 6, `-replace=module.site.aws_instance.router`).

#### DNS hai chiều

- Hai Resolver endpoint ở VPC dùng chung, nơi hai private hosted zone của lõi đã gắn: whitepaper multi-VPC khuyên gom
  endpoint vào một VPC trung tâm của account mạng và gắn mọi PHZ vào VPC đó, thay vì endpoint ở mỗi VPC [N39].
- Endpoint nằm ở subnet `/28` riêng `svp-lab-net-resolver` (`10.64.18.0/28`), route table chỉ có `192.168.0.0/20` tới
  Transit Gateway: địa chỉ cố định (inbound `.4`, `.5`; outbound `.6`, `.7`), không instance nào chiếm trước. Mỗi
  endpoint tối thiểu hai địa chỉ; AWS khuyên đặt ở hai AZ [N31], bài dùng một AZ như mọi VPC khác.
- **On-prem hỏi AWS:** BIND trên router forward `net.svp.example` và `nonprd.svp.example` tới hai địa chỉ inbound;
  security group của inbound chỉ nhận cổng 53 từ `192.168.0.0/20`. Resolver của VPC (`.2`) không tới được từ on-prem
  [N39].
- **AWS hỏi on-prem:** rule `FORWARD` `onprem.svp.example` tới `192.168.0.10:53` qua endpoint outbound; security group
  của outbound chỉ cho cổng 53 tới `192.168.0.10`.
- **Rule đi qua Profile.** Rule được gắn vào Route 53 Profile `svp-lab-net` của lõi (Profile nhận cả rule Resolver
  [N11]); Profile đã chia sẻ qua share RAM `svp-lab-net-dns`, nên rule tới VPC stg, prd mà không cần share riêng. Hệ quả:
  prd cũng phân giải tên on-prem dù không có route tới đó. Cách cũ là share rule qua RAM rồi gắn rule vào từng VPC
  [N39]: chọn được VPC nào nhận, đổi lại mỗi VPC một association.
- BIND trả lời cả hai phía nhưng chỉ đệ quy cho site (`allow-recursion`), không là open resolver; security group cũng
  không mở cổng 53 ra Internet. `dnssec-validation no`: `example.` không có trong root zone đã ký, nên kiểm DNSSEC sẽ loại
  mọi câu trả lời của `svp.example`.
- Quota: mỗi account mỗi region 4 Resolver endpoint, tối đa 6 địa chỉ mỗi endpoint, 1 000 rule; mỗi account mỗi region 5
  Profile, mỗi VPC tối đa 2 Profile, mỗi Profile 1 000 rule [N32]. Giá theo giờ ở mục [Chi phí](#chi-phí).

#### PrivateLink chéo account

- **Provider ở prd:** NLB internal `svp-lab-net-svc` ở subnet workload của prd, target là probe-prd cổng 80. Dịch vụ HTTP
  là `python3 -m http.server` có sẵn trong image, chạy bằng user động của systemd, khởi động qua một SSM association
  (`AWS-RunShellScript`) của root `hybrid`, nên instance của lõi không bị thay. Không gì nghe cổng 80 của probe-stg,
  probe-shared: phép đo của lõi không đổi.
- **Hai lớp cho phép:** endpoint service chỉ cho principal `arn:aws:iam::<id stg>:root`, và `acceptance_required = true`
  với một `aws_vpc_endpoint_connection_accepter` chấp nhận đúng endpoint của stg. Cho phép cả account nghĩa là mọi role
  của stg có quyền tạo endpoint đều nối được; bước chấp nhận ghim từng endpoint. AWS tả đúng hai núm này: cho phép
  principal nào, và chấp nhận tự động hay tay [N33].
- **Consumer ở stg:** interface endpoint `svp-lab-net-svc-stg` ở subnet workload của stg, security group chỉ nhận TCP 80
  từ VPC stg. Endpoint chỉ dùng được ở AZ chung với service, so theo AZ ID [N33]: mọi VPC của bài cùng zone ID.
- **Không private DNS name:** đặt tên riêng cho endpoint service phải xác minh quyền sở hữu domain bằng bản ghi TXT ở DNS
  công khai [N33]; bài chỉ có `svp.example`, nên client gọi tên DNS vùng của endpoint (output `service_dns_name`).
- PrivateLink cho truy cập một chiều từ consumer tới một dịch vụ cụ thể, kể cả khi hai VPC trùng dải địa chỉ [N40]: gói
  không đi qua Transit Gateway, nên bảng route vẫn chặn prd và stg. Phương án khác: VPC Lattice nối service với service
  qua nhiều account bằng service network và auth policy [N41]; bài không dựng.
- Quota: mỗi VPC tối đa 50 interface endpoint (cộng cả endpoint Gateway Load Balancer); mỗi endpoint 10 Gbps mỗi AZ, tự
  tăng tới 100 Gbps [N42].

## Đo gì

Mỗi số đo: định nghĩa, cách đo (bước của mục [Chạy buổi](#chạy-buổi)), kết quả mong đợi. Nơi ghi, trong thư mục buổi: dòng
của `reachability.sh` và trạng thái tunnel vào `measure.txt` (`tee -a`, mỗi dòng có giờ UTC và tên đường); mỗi phiên SSM nguyên văn
vào `ssm-<máy>.log` (lệnh `script`, phiên mở bằng `date -u`); mốc giờ của từng pha vào `timeline.tsv`; phí thật theo mục
[Sau buổi](#sau-buổi). Các file đó và phí thật vào phụ lục số đo của ADR kết luận.

- **Cách ly env.** Có đường TCP 80 giữa prd và non-prd không. Đo: `reachability.sh` với `stg-to-prd`, `prd-to-stg`,
  `prd-to-shared` (bước 3); ping và `curl` trong phiên SSM (bước 4). Mong đợi: `found=unreachable` kèm mã giải thích
  (khác `-`); ping mất 100%; `curl` hết giờ.
- **Egress tập trung.** Spoke ra được Internet qua NAT dùng chung không. Đo: `reachability.sh` với `stg-to-internet`,
  `prd-to-internet` (đích là Internet gateway); `curl https://checkip.amazonaws.com` từ probe-stg, probe-shared,
  probe-prd. Mong đợi: `found=reachable`; cả ba `curl` in đúng output `nat_public_ip`.
- **VPC dùng chung.** stg tới được instance của chính nó trong subnet của `svp-network` không. Đo: `reachability.sh` với
  `stg-to-shared`; ping từ probe-stg; `describe-subnets` từ stg đọc chủ subnet. Mong đợi: `found=reachable`; ping mất
  0%; `OwnerId` là id của `svp-network`.
- **DNS chéo account.** Tên của hai zone phân giải ở VPC nào. Đo: `getent hosts` trong phiên SSM của probe-stg,
  probe-prd. Mong đợi: stg phân giải cả hai zone; prd phân giải `net.svp.example`, không ra địa chỉ nào cho
  `nonprd.svp.example`.
- **Chi phí mỗi giờ.** USD theo account và usage type của ngày buổi. Đo: Cost Explorer 24–48 giờ sau buổi (mục
  [Sau buổi](#sau-buổi)). Mong đợi: gần bảng của mục [Chi phí](#chi-phí).

Reachability Analyzer chỉ nhận TCP hay UDP [N18], nên mọi đường dùng TCP (80 giữa instance, 443 tới Internet gateway và
ở `prd-to-site` của phần hybrid).
Mỗi lần chạy script tạo một path và một phân tích ở management, in một dòng (mốc UTC, kết quả mong đợi, kết quả thật,
`verdict=PASS|FAIL`, số giây, mã giải thích), xoá cả hai khi thoát, và trả mã 1 khi kết quả khác mong đợi.

Phần hybrid (bước 5 tới 9 của mục [Chạy buổi](#chạy-buổi)):

- **Tunnel UP.** Trạng thái hai tunnel phía AWS và phía router. Đo: `describe-vpn-connections` đọc `VgwTelemetry` (bước
  6); `ipsec trafficstatus` trên router. Mong đợi: hai tunnel `UP`, router có SA cho `tunnel1` và `tunnel2`.
- **Gói tin hai chiều qua VPN.** host on-prem với probe-stg. Đo: ping và `curl` từ host tới probe-stg, rồi từ probe-stg
  tới host (bước 7). Mong đợi: ping mất 0% cả hai chiều; `curl` báo `Connection refused` cả hai chiều (gói tới nơi,
  không gì nghe cổng 80).
- **prd không thấy on-prem.** Đường từ probe-prd tới host dừng ở transit gateway. Đo: `reachability.sh prd-to-site`
  trên TCP 443 (bước 8): security group của probe-prd chỉ cho ra ngoài dải lab cổng 443, nên phân tích qua được nó và
  đi tới transit gateway; ping hay cổng 80 chết ngay ở security group, không đo được route. Mong đợi:
  `found=unreachable` kèm mã giải thích (khác `-`), khớp route blackhole `192.168.0.0/20` của `svp-lab-net-rt-prd`.
- **Phân giải hai chiều.** Đo: trên host `dig @192.168.0.10 shared-probe.net.svp.example +short`; trên probe-stg,
  probe-prd `getent hosts router.onprem.svp.example` (bước 7). Mong đợi: host nhận địa chỉ của probe-shared; probe-stg và
  probe-prd nhận `192.168.0.10` (rule đi theo Profile tới cả prd, mục DNS hai chiều).
- **PrivateLink.** stg gọi được dịch vụ của prd qua endpoint, còn đường IP giữa hai env vẫn chặn. Đo: `curl` tới
  `service_dns_name` từ probe-stg; `reachability.sh prd-to-stg-hybrid` (bước 8); ping probe-prd từ probe-stg (bước 4).
  Mong đợi: `curl` in `svp-lab-net-svc`; `found=unreachable` kèm mã giải thích; ping mất 100%.
- **Chuyển tunnel (tuỳ chọn).** Số giây ping mất khi tunnel 1 ngừng và router chuyển route sang tunnel 2 (bước 9). Định
  tuyến tĩnh không tự chuyển: phép đo cho thấy cái BGP làm hộ.
- **Chi phí mỗi giờ phần hybrid.** USD theo usage type của ngày buổi. Đo: Cost Explorer 24–48 giờ sau buổi (mục
  [Sau buổi](#sau-buổi)). Mong đợi: gần bảng hybrid của mục [Chi phí](#chi-phí).

## Tài nguyên

Mỗi root một dòng; số tài nguyên theo phần và theo loại, cùng sơ đồ, ở trang [inventory](docs/inventory.md), sinh từ plan trên provider
giả.

- [`account`](docs/inventory.md#multi-account-networkingaccount): OU `Infrastructure` và account `svp-network`, chạy từ management
  một lần, trước ngày buổi ([Điều kiện trước](#điều-kiện-trước)); account sống qua các buổi.
- [`core`](docs/inventory.md#multi-account-networkingcore): chia sẻ RAM trong org, Transit Gateway và route table, bốn VPC, NAT
  Gateway, share RAM, instance thử, private hosted zone và Route 53 Profile; dựng mỗi buổi (bước 2).
- [`hybrid`](docs/inventory.md#multi-account-networkinghybrid): on-prem mô phỏng, Site-to-Site VPN, Resolver endpoint, PrivateLink;
  dựng sau `core` trong cùng buổi (bước 5), tra tài nguyên của `core` theo tên.

## Chi phí

Region `ap-southeast-1`, USD, on-demand; Free Tier không tính. Buổi lõi 3 giờ. Nguồn là file Price List công khai của
AWS ([P1]–[P7]) và trang giá; mọi dòng đọc 2026-11-17, trừ dòng GuardDuty đọc 2026-12-02.

| Tài nguyên | Lượng | Đơn giá | Nguồn | USD/giờ |
| --- | --- | --- | --- | --- |
| TGW VPC attachment | 4 (egress, shared, stg, prd) | $0,07 mỗi attachment-giờ | [P1] `APS1-TransitGateway-Hours` | 0,280 |
| NAT Gateway | 1 | $0,059 mỗi giờ | [P2] | 0,059 |
| IPv4 công khai (EIP của NAT) | 1 | $0,005 mỗi IP-giờ | [P1] `APS1-PublicIPv4:InUseAddress` | 0,005 |
| EC2 `t4g.nano` Linux | 4 | $0,0053 mỗi giờ | [P2] | 0,021 |
| EBS gp3 ổ gốc | ~32 GB (4 × ~8 GB, ước lượng) | $0,096 mỗi GB-tháng (730 giờ) | [P2] | 0,004 |
| Route 53 Profiles | 1 account chủ, 2 association | $0,75 mỗi giờ, tới 100 association | [P3], [N19] | 0,750 |
| Private hosted zone | 2 | $0,50 mỗi zone-tháng; xoá trong 12 giờ thì không tính | [P4], [N19] | 0 |
| **Mỗi giờ** | | | | **~1,12** |

| Theo lượng dùng | Lượng (ước lượng) | Đơn giá | Nguồn | USD/buổi |
| --- | --- | --- | --- | --- |
| Reachability Analyzer | 6 phân tích | $0,10 mỗi phân tích | [P1] `APS1-Analysis-Runs` | 0,60 |
| Dữ liệu qua TGW | ~0,1 GB (SSM Agent, ping, curl) | $0,02 mỗi GB | [P1] `APS1-TransitGateway-Bytes` | ~0,002 |
| Dữ liệu qua NAT | ~0,1 GB | $0,059 mỗi GB | [P2] | ~0,006 |
| GuardDuty (phí ẩn) | ≤ 20 000 event CloudTrail, < 0,05 GB flow log và DNS log ở ba account | $4,60 mỗi triệu event; $1,15 mỗi GB | [P5] `APS1-PaidEventsAnalyzed`, `APS1-PaidEventsAnalyzed-Bytes` | < 0,15 |

**Một buổi lõi 3 giờ: ~$4,1** (3 × 1,12 + 0,61 + 0,15). Route 53 Profiles chiếm 2/3 phí mỗi giờ; cặp authorization +
association không tốn phí giờ. Ai trả phí attachment và dữ liệu giữa ba account thì đọc ở mục [Sau buổi](#sau-buổi).

Dòng GuardDuty là phần tài nguyên của bài kéo theo ([Phí ẩn của nền tổ chức][sc-hidden]): tổ chức bật mọi gói bảo vệ cho mọi
account, nên GuardDuty đọc CloudTrail của các lệnh Terraform, SSM ở ba account, cùng flow log và DNS log của sáu instance. Gói
Runtime Monitoring EC2 không tính vì GuardDuty không tự cài agent lên instance; quét malware EBS chỉ chạy khi có finding. Trong 30
ngày đầu của `svp-network`, phần của account đó bằng 0 (dùng thử [N20]).

Phần hybrid, chạy cùng lõi; Secrets Manager và Elastic Load Balancing từ [P8], [P9], đọc 2026-11-17:

| Tài nguyên | Lượng | Đơn giá | Nguồn | USD/giờ |
| --- | --- | --- | --- | --- |
| Resolver endpoint ENI | 4 (2 inbound, 2 outbound) | $0,125 mỗi ENI-giờ | [P3] `APS1-ResolverNetworkInterface` | 0,500 |
| TGW VPN attachment | 1 | $0,07 mỗi attachment-giờ | [P1] `APS1-TransitGateway-Hours` | 0,070 |
| Site-to-Site VPN connection | 1 | $0,05 mỗi connection-giờ | [P1] `APS1-VPN-Usage-Hours:ipsec.1` | 0,050 |
| Network Load Balancer | 1 | $0,0252 mỗi giờ | [P8] `APS1-LoadBalancerUsage` | 0,025 |
| Interface endpoint | 1 (một AZ) | $0,013 mỗi endpoint-giờ | [P1] `APS1-VpcEndpoint-Hours` | 0,013 |
| EC2 `t4g.nano` Linux | 2 (router, host) | $0,0053 mỗi giờ | [P2] | 0,011 |
| IPv4 công khai | 2 (EIP của router, IP của host) | $0,005 mỗi IP-giờ | [P1] `APS1-PublicIPv4:InUseAddress` | 0,010 |
| EBS gp3 ổ gốc | ~16 GB (2 × ~8 GB, ước lượng) | $0,096 mỗi GB-tháng (730 giờ) | [P2] | 0,002 |
| Secret của VPN | 1 | $0,40 mỗi secret-tháng, chia theo giờ [N36] | [P9] `APS1-AWSSecretsManager-Secret` | 0,001 |
| **Mỗi giờ** | | | | **~0,68** |

| Theo lượng dùng | Lượng (ước lượng) | Đơn giá | Nguồn | USD/buổi |
| --- | --- | --- | --- | --- |
| Reachability Analyzer | 2 phân tích (`prd-to-stg-hybrid`, `prd-to-site` ở bước 8) | $0,10 mỗi phân tích | [P1] `APS1-Analysis-Runs` | 0,20 |
| NLB capacity unit | gần 0 (vài `curl`) | $0,006 mỗi NLCU-giờ | [P8] `APS1-LCUUsage` | ~0 |
| Truy vấn Resolver | dưới 10 000 | $0,40 mỗi triệu truy vấn | [P3] `APS1-DNS-Queries` | ~0 |
| Dữ liệu qua TGW, endpoint | ~0,01 GB | $0,02 và $0,01 mỗi GB | [P1] `APS1-TransitGateway-Bytes`, `APS1-VpcEndpoint-Bytes` | ~0 |
| Gọi API Secrets Manager | vài lần | $0,05 mỗi 10 000 lần | [P9] | ~0 |

Dữ liệu từ AWS ra on-prem qua VPN tính như data transfer ra Internet của EC2 [N37]; buổi chỉ vài MB. Bốn ENI của
Resolver chiếm ba phần tư phí mỗi giờ của phần hybrid; gắn rule vào Profile có sẵn không thêm phí Profile, vốn tính
theo association với VPC [N19], [P3].
**Một buổi lõi cộng hybrid 3 giờ: ~$6,4** (lõi ~$4,1 + 3 × 0,68 + 0,20).

**Lõi cộng hybrid mỗi giờ: ~$1,80** (1,12 + 0,68).

**Thời gian, ước tính, chưa đo:** dựng `core` và `hybrid` ~30 phút (mỗi root một lượt plan, đọc, apply; bước 6 chờ tunnel tới 10
phút), đo bước 3 tới 8 ~2 giờ (bước 9 tuỳ chọn không tính), gỡ và quét sót ~30 phút: cộng ~3 giờ, đúng số giờ các bảng trên tính;
trần giờ và mốc gỡ ở bảng tóm tắt đầu trang. Tạo account `svp-network` là việc riêng trước ngày buổi. Mục [Sau buổi](#sau-buổi)
thay số ước tính bằng số đo.

Phí của `svp-network` để không mỗi tháng (không buổi nào chạy), ước theo cách của [phụ lục
ADR-0060](https://github.com/anhnvcoder/svp-backend/blob/main/docs/adr/appendix/0060-org-detection-logging.md) §12:

| Khoản | Giả định (ước lượng) | Đơn giá | Nguồn | USD/tháng |
| --- | --- | --- | --- | --- |
| GuardDuty | ~50 000 event CloudTrail × 2 region | $0,0000046 mỗi event; `us-east-1` $0,000004 | [P5] | ~0,43 |
| Security Hub CSPM | ~1 800 check | $0,001 mỗi check (100 000 đầu mỗi account mỗi region) | [P6] | ~1,80 |
| Config | 0 item: không recorder ở account này | $0,003 mỗi item | [P7] | 0 |
| Inspector | Chỉ quét image ECR; account không có registry | | | 0 |
| **Tổng** | | | | **~2,2 (1–4)** |

Tháng đầu gần như $0: GuardDuty dùng thử 30 ngày cho account chưa từng bật [N20], check Security Hub miễn phí 30 ngày
dùng thử [P6].

## Điều kiện trước

Mỗi mục kiểm được trước khi mở buổi; khuôn chung và lý do ở [Kiểm buổi của lab SAP](../docs/session-checks.md). Mọi lệnh
chạy từ gốc repo `svp-labs`; bản clone `svp-infra` ở đây là `../infra` (clone ở chỗ khác thì đổi đường dẫn). Buổi chạm bốn
account: management (`anhnv-sso`), `svp-network`, `svp-stg`, `svp-prd`.

- [ ] **Trên máy:** AWS CLI v2, Terraform 1.15, `jq`, `script` (có sẵn trên macOS).
- [ ] **Mã nguồn:** gốc repo `svp-labs` trên `main`, sau khi PR của bài đã merge.
- [ ] **Profile** `anhnv-sso` (management), `anhnv-stg`, `anhnv-prd` đã ghi như trang
  [thiết lập account của `svp-infra`](https://github.com/anhnvcoder/svp-infra/blob/main/docs/runbooks/accounts-setup.md);
  `anhnv-network` thêm ở mục account `svp-network` dưới đây. Đăng nhập SSO một lần cho mọi profile cùng phiên:

  ```sh
  AWS_PROFILE=anhnv-sso aws sso login --no-cli-pager --region us-east-1
  ```

- [ ] **Biến account:** `SVP_AWS_MGMT_ACCOUNT_ID`, `SVP_AWS_STG_ACCOUNT_ID`, `SVP_AWS_PRD_ACCOUNT_ID` export theo
  [Mở terminal](https://github.com/anhnvcoder/svp-infra/blob/main/docs/runbooks/session-stg.md#mở-terminal) của runbook buổi stg;
  `SVP_AWS_NETWORK_ACCOUNT_ID` từ state của root `account` (sau lần tạo account dưới đây), không ghi vào file nào:

  ```sh
  export SVP_AWS_NETWORK_ACCOUNT_ID="$(terraform -chdir=multi-account-networking/account output -raw network_account_id)"
  ```

- [ ] **Account `svp-network`, lần đầu**, một ngày trước buổi: account mới cần nâng quota vCPU (mục Quota dưới), và AWS có
  thể xử lý yêu cầu trong vài giờ tới vài ngày. Tạo account là bước gần như không đảo ngược (account đóng còn trong tổ chức
  tới 90 ngày [N23]). Chép `account/account.auto.tfvars.example` thành `account.auto.tfvars` cùng thư mục (git bỏ qua),
  điền email chưa account AWS nào dùng, kể cả account đã đóng. Rồi đặt thư mục buổi riêng cho ngày tạo account (ngày đó không
  tính là buổi: account mới chưa có tài nguyên tính tiền) và plan:

  ```sh
  export SVP_LAB_SESSION_DIR="$PWD/.session/multi-account-networking-$(date -u +%Y%m%dT%H%M%SZ)" && mkdir -p "$SVP_LAB_SESSION_DIR"
  AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/account init -input=false

  AWS_PROFILE=anhnv-sso \
  TF_VAR_management_account_id="$SVP_AWS_MGMT_ACCOUNT_ID" \
    terraform -chdir=multi-account-networking/account plan -input=false -out=multi-account-networking-account.tfplan
  AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/account show -no-color \
    multi-account-networking-account.tfplan > "$SVP_LAB_SESSION_DIR/multi-account-networking-account-plan.txt"
  grep -E '^\s*# .* (will|must) be|^Plan:' "$SVP_LAB_SESSION_DIR/multi-account-networking-account-plan.txt"
  ```

  - **Mong đợi:** mỗi tài nguyên một dòng `will be created` (OU `Infrastructure`, account `svp-network`); dòng `Plan:` bằng dòng
    của mục [`account`](docs/inventory.md#multi-account-networkingaccount) ở trang inventory. Khác thì dừng, dán các dòng
    `grep` in ra.

  Kiểm account ngay trước lệnh ghi, rồi apply đúng file plan đã đọc:

  ```sh
  AWS_PROFILE=anhnv-sso aws sts get-caller-identity --no-cli-pager --query Account --output text --region ap-southeast-1
  ```

  ```sh
  AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/account apply -input=false \
    multi-account-networking-account.tfplan && rm multi-account-networking/account/multi-account-networking-account.tfplan
  export SVP_AWS_NETWORK_ACCOUNT_ID="$(terraform -chdir=multi-account-networking/account output -raw network_account_id)"
  echo "$SVP_AWS_NETWORK_ACCOUNT_ID"
  AWS_PROFILE=anhnv-sso \
  TF_VAR_management_account_id="$SVP_AWS_MGMT_ACCOUNT_ID" \
    terraform -chdir=multi-account-networking/account plan -input=false
  ```

  - **Mong đợi:** lệnh `sts` in đúng `$SVP_AWS_MGMT_ACCOUNT_ID` (khác thì dừng trước apply); `Apply complete!`, số `added`
    bằng `to add` của plan; `echo` in một id 12 số; plan cuối `No changes.`

- [ ] **Profile `anhnv-network`** (một lần, sau khi tạo account). Identity Center của `svp-infra` chỉ gán permission set cho
  các account mà `aws/org` biết, nên `svp-network` không có profile SSO như `anhnv-stg`: profile của nó assume
  `OrganizationAccountAccessRole` từ phiên của `anhnv-sso`, cùng đường mà root `core`, `hybrid` và các root qua role của
  `svp-infra` đi. Thêm khối dưới vào `~/.aws/config`, thay `<id>` bằng `$SVP_AWS_NETWORK_ACCOUNT_ID`; `aws sso login` của
  `anhnv-sso` cũng mở phiên cho nó. Kiểm:

  ```ini
  [profile anhnv-network]
  source_profile = anhnv-sso
  role_arn = arn:aws:iam::<id>:role/OrganizationAccountAccessRole
  region = ap-southeast-1
  output = json
  ```

  ```sh
  AWS_PROFILE=anhnv-network aws sts get-caller-identity --no-cli-pager --query Account --output text --region ap-southeast-1
  ```

  - **Mong đợi:** đúng `$SVP_AWS_NETWORK_ACCOUNT_ID`.

- [ ] **Không apply** [`aws/org`](https://github.com/anhnvcoder/svp-infra/tree/main/aws/org) trong ngày buổi (mục
  [Truy cập dịch vụ trong org](#truy-cập-dịch-vụ-trong-org)).
- [ ] **Trạng thái account** ([Trạng thái account trước buổi][sc-state]). Không buổi nào khác trong ngày UTC hôm nay, ở repo
  này và ở bản clone `svp-infra`: bài chạm `svp-stg`, `svp-prd`, nên buổi stg, prd hay lab khác cùng ngày làm số Cost Explorer
  của các account đó không tách được.

  ```sh
  find .session -maxdepth 1 -name "*-$(date -u +%Y%m%d)T*"
  (cd ../infra && find .session -maxdepth 1 -name "$(date -u +%Y%m%d)T*")
  ```

  - **Mong đợi:** không dòng nào (hay `No such file or directory`); dòng của ngày tạo account không tính khi đó là hôm
    trước. Có dòng: dời buổi sang ngày UTC khác.

  Các account sạch: sweep của đường chính cho stg, prd và management (tài nguyên lab cũng mang tag `Project=svp` mà nó đọc),
  rồi sweep của bài, đọc cả `svp-network` mà sweep của đường chính không biết:

  ```sh
  (cd ../infra && aws/scripts/sweep.sh stg && aws/scripts/sweep.sh prd && aws/scripts/sweep.sh mgmt)
  multi-account-networking/scripts/sweep.sh
  ```

  - **Mong đợi:** cả hai exit 0; dòng `kept` của lượt đầu là phần đường chính giữ giữa các buổi; lượt sau in
    `sweep: nothing left`. Còn tài nguyên khác: không mở buổi, dọn trước theo lệnh sweep in ra.
  - **Dán lại** dòng cuối của mỗi lượt.

- [ ] **Quota** ([Trạng thái account trước buổi][sc-state]). Bài chạy instance `t4g.nano` (2 vCPU mỗi cái): ba ở
  `svp-network` (probe-egress, router, host), hai ở stg (probe-stg, probe-shared), một ở prd; và tạo ba VPC ở `svp-network`
  (egress, shared, onprem), một ở mỗi account env. Quota vCPU `Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances`
  mặc định 5 [N43], nên account mới `svp-network` thiếu cho 6 vCPU: apply của `hybrid` sẽ đỏ ở instance thứ ba. VPC mỗi region
  mặc định 5 [N44], account mới có sẵn VPC mặc định. Các quota khác bài dùng xa mức mặc định: 1 Transit Gateway (5), 2 Elastic
  IP (5) [N44], [N45]; 1 VPN, 1 customer gateway (50) [N46]; 2 Resolver endpoint (4), 1 Profile (5) [N32]. Đọc mức đang áp, số
  VPC và instance đang chạy ở ba account:

  ```sh
  vcpu='Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances'
  for p in anhnv-network anhnv-stg anhnv-prd; do
    echo "== $p"
    for q in 'vpc|VPCs per Region' "ec2|$vcpu"; do
      code=$(AWS_PROFILE=$p aws --no-cli-pager service-quotas list-aws-default-service-quotas --region ap-southeast-1 \
        --service-code "${q%%|*}" --query "Quotas[?QuotaName=='${q#*|}'].QuotaCode | [0]" --output text)
      AWS_PROFILE=$p aws --no-cli-pager service-quotas get-service-quota --region ap-southeast-1 \
        --service-code "${q%%|*}" --quota-code "$code" --query 'Quota.[QuotaName,Value]' --output text 2>/dev/null \
        || AWS_PROFILE=$p aws --no-cli-pager service-quotas get-aws-default-service-quota --region ap-southeast-1 \
          --service-code "${q%%|*}" --quota-code "$code" --query 'Quota.[QuotaName,Value]' --output text
    done
    AWS_PROFILE=$p aws --no-cli-pager ec2 describe-vpcs --region ap-southeast-1 --query 'length(Vpcs)' --output text
    AWS_PROFILE=$p aws --no-cli-pager ec2 describe-instances --region ap-southeast-1 --output text \
      --filters Name=instance-state-name,Values=pending,running --query 'length(Reservations[].Instances[])'
  done
  ```

  - **Mong đợi:** mỗi account bốn dòng: `VPCs per Region` với một số, quota vCPU với một số, số VPC đang có, số instance đang
    chạy. Cần: quota VPC lớn hơn số VPC đang có ít nhất 3 ở `svp-network`, 1 ở stg, prd; quota vCPU ít nhất 6 ở
    `svp-network`, 4 ở stg, 2 ở prd, cộng 2 cho mỗi instance đang chạy (account sạch thì 0). Khi `get-service-quota` báo
    `NoSuchResourceException` (account chưa có mức áp riêng), vòng tự đọc mức mặc định.
  - **Thiếu** (chắc chắn với vCPU của `svp-network` mới): xin thêm, rồi đọc trạng thái tới khi `APPROVED`; chưa `APPROVED`
    thì không mở buổi.

    ```sh
    vcpu='Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances'
    code=$(AWS_PROFILE=anhnv-network aws --no-cli-pager service-quotas list-aws-default-service-quotas \
      --region ap-southeast-1 --service-code ec2 --query "Quotas[?QuotaName=='$vcpu'].QuotaCode | [0]" --output text)
    AWS_PROFILE=anhnv-network aws --no-cli-pager service-quotas request-service-quota-increase --region ap-southeast-1 \
      --service-code ec2 --quota-code "$code" --desired-value 8 --query 'RequestedQuota.[Status,DesiredValue]' --output text
    AWS_PROFILE=anhnv-network aws --no-cli-pager service-quotas list-requested-service-quota-change-history-by-quota \
      --region ap-southeast-1 --service-code ec2 --quota-code "$code" --query 'RequestedQuotas[].[Status,DesiredValue]' \
      --output text
    ```

    8 vCPU: 6 bài cần, dư một instance `t4g.nano`. Thiếu VPC: cùng khuôn với mã của `VPCs per Region`.
  - **Dán lại** output.

- [ ] **Loại instance** ([Kiểm loại instance và version][sc-types]). Mọi VPC đặt ở zone ID của biến `availability_zone_id`
  (mặc định `apse1-az1`; zone ID chỉ cùng một zone vật lý ở mọi account [N22]), mọi instance là `t4g.nano`. Mỗi account một
  dòng các zone ID có loại đó:

  ```sh
  for p in anhnv-network anhnv-stg anhnv-prd; do
    AWS_PROFILE=$p aws --no-cli-pager ec2 describe-instance-type-offerings --region ap-southeast-1 \
      --location-type availability-zone-id --filters Name=instance-type,Values=t4g.nano \
      --query 'sort(InstanceTypeOfferings[].Location)' --output text
  done
  ```

  - **Mong đợi:** ba dòng, dòng nào cũng có `apse1-az1`.
  - **Thiếu:** chọn một zone ID có ở cả ba dòng, rồi thêm dòng `TF_VAR_availability_zone_id="<zone ID đó>" \` dưới dòng
    `AWS_PROFILE=anhnv-sso \` của mọi lệnh `plan` của `core` và `hybrid` trong buổi (validation của biến nhận mọi `apse1-azN`);
    lệnh `apply` đọc giá trị từ file plan. Số tài nguyên không đổi theo zone.
  - **Dán lại** output.

- [ ] **Plugin Session Manager** ([Plugin Session Manager][sc-plugin]): bước 4, 6, 7, 8, 9 mở `ssm start-session` tới
  instance, nên plugin phải đủ mới:

  ```sh
  (cd ../infra && aws/scripts/preflight.sh plugin)
  ```

  - **Mong đợi:** dòng `ok    session-manager-plugin …`, exit 0. `FAIL`: cài bản hiện tại theo link trong dòng đó.

- [ ] **Thư mục buổi** ([`terraform-commands.md`](../docs/terraform-commands.md#thư-mục-buổi)) và hàm `mark` ghi mốc vào
  `timeline.tsv` ([Mốc thời gian của buổi][sc-mark]), cùng terminal với mọi lệnh sau. Terminal mới thì export lại đúng thư
  mục này và định nghĩa lại `mark`, không tạo thư mục mới giữa buổi.

  ```sh
  export SVP_LAB_SESSION_DIR="$PWD/.session/multi-account-networking-$(date -u +%Y%m%dT%H%M%SZ)" && mkdir -p "$SVP_LAB_SESSION_DIR"
  mark() { printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" "$1" >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"; }
  ```

- [ ] **Kiểm account** trước lệnh ghi đầu tiên; mốc `session-start` chỉ ghi khi lệnh đọc account exit 0. Dán lại output; nó
  phải bằng `$SVP_AWS_MGMT_ACCOUNT_ID`, khác thì dừng: profile đăng nhập account khác.

  ```sh
  AWS_PROFILE=anhnv-sso aws sts get-caller-identity --no-cli-pager --query Account --output text --region ap-southeast-1 \
    && mark session-start
  ```

- [ ] **Lab chạy trước:** không cần; bài không đọc tài nguyên của lab khác.

## Chạy buổi

Người học chạy mọi lệnh dưới đây; AI không chạy lệnh nào chạm AWS. Lệnh `terraform` theo khuôn của
[`docs/terraform-commands.md`](../docs/terraform-commands.md): `plan -out`, `show` ra thư mục buổi, đọc, rồi `apply` đúng file plan
đó; lý do từng phần và cách đọc plan ở trang đó. Thứ tự dựng là `core` rồi `hybrid`; [Dọn dẹp](#dọn-dẹp) gỡ ngược lại.

Mốc của buổi ghi bằng hàm `mark` của [Điều kiện trước](#điều-kiện-trước), chỉ khi lệnh của bước exit 0. Giữa các bước, xem
đã qua bao nhiêu phút từ `session-start` bằng lệnh của [Trần giờ và mốc gỡ][sc-cap]: tới **mốc gỡ** 240 phút thì sang
[Dọn dẹp](#dọn-dẹp) dù phép đo chưa xong, ghi số đo dở như vậy. Lệnh nào đỏ: tra [Lỗi apply đã biết](#lỗi-apply-đã-biết) trước
khi chạy lại. Số đo ghi vào thư mục buổi: dòng của `reachability.sh` vào `measure.txt`, mỗi phiên SSM nguyên văn vào
`ssm-<máy>.log` (lệnh `script` của macOS ghi cả phần gõ lẫn output).

**1. Bật trusted access của Reachability Analyzer** (chia sẻ RAM bật ở bước 2, cùng apply):

```sh
AWS_PROFILE=anhnv-sso aws ec2 enable-reachability-analyzer-organization-sharing --no-cli-pager --region ap-southeast-1
AWS_PROFILE=anhnv-sso aws organizations list-aws-service-access-for-organization --no-cli-pager --region us-east-1 \
  --query 'EnabledServicePrincipals[].ServicePrincipal' --output text
```

- **Mong đợi:** lệnh sau có `reachabilityanalyzer.networkinsights.amazonaws.com`; bật có thể mất vài phút [N5]. Dán lại output
  nếu thiếu.

**2. Dựng `core`:**

```sh
AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/core init -input=false

AWS_PROFILE=anhnv-sso \
TF_VAR_management_account_id="$SVP_AWS_MGMT_ACCOUNT_ID" \
TF_VAR_network_account_id="$SVP_AWS_NETWORK_ACCOUNT_ID" \
TF_VAR_stg_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
TF_VAR_prd_account_id="$SVP_AWS_PRD_ACCOUNT_ID" \
  terraform -chdir=multi-account-networking/core plan -input=false -out=multi-account-networking-core.tfplan
AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/core show -no-color multi-account-networking-core.tfplan \
  > "$SVP_LAB_SESSION_DIR/multi-account-networking-core-plan.txt"
grep -E '^\s*# .* (will|must) be|^Plan:' "$SVP_LAB_SESSION_DIR/multi-account-networking-core-plan.txt"
```

- **Mong đợi:** mọi dòng `will be created`; dòng `Plan:` bằng dòng của mục
  [`core`](docs/inventory.md#multi-account-networkingcore) ở trang inventory.
- **Bẫy:** dừng và dán các dòng đó khi có `change`, `destroy`, hay provider báo account không nằm trong `allowed_account_ids`.

Rồi apply đúng file plan đã đọc giữa hai mốc `apply-start`, `core-applied`, và plan lại để kiểm:

```sh
mark apply-start
AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/core apply -input=false multi-account-networking-core.tfplan \
  && rm multi-account-networking/core/multi-account-networking-core.tfplan && mark core-applied
AWS_PROFILE=anhnv-sso \
TF_VAR_management_account_id="$SVP_AWS_MGMT_ACCOUNT_ID" \
TF_VAR_network_account_id="$SVP_AWS_NETWORK_ACCOUNT_ID" \
TF_VAR_stg_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
TF_VAR_prd_account_id="$SVP_AWS_PRD_ACCOUNT_ID" \
  terraform -chdir=multi-account-networking/core plan -input=false
```

- **Mong đợi:** `Apply complete!`, số `added` bằng `to add` của plan; plan cuối `No changes.`
- **Bẫy:** chỉ `aws_instance.this` của một hay nhiều `module.probe_*` `must be replaced` vì `ami`: AMI Amazon Linux mới ra giữa
  hai plan (instance đọc AMI từ tham số SSM mỗi lần plan); không apply, đi tiếp. Mọi dòng đổi khác là lỗi code: không apply,
  dán plan, đo tiếp.

**3. Reachability Analyzer** (sáu phân tích, ~$0,60). Hàm `ra` chạy `reachability.sh` bằng `anhnv-sso` và chép dòng kết quả vào
`measure.txt`:

```sh
P="$(terraform -chdir=multi-account-networking/core output -json probes)"
IGW="$(terraform -chdir=multi-account-networking/core output -raw internet_gateway_arn)"
arn() { jq -r --arg k "$1" '.[$k].instance_arn' <<<"$P"; }
ra() { AWS_PROFILE=anhnv-sso multi-account-networking/scripts/reachability.sh "$@" 2>&1 \
  | tee -a "${SVP_LAB_SESSION_DIR:?}/measure.txt"; }
ra stg-to-prd "$(arn stg)" "$(arn prd)" 80 unreachable
ra prd-to-stg "$(arn prd)" "$(arn stg)" 80 unreachable
ra prd-to-shared "$(arn prd)" "$(arn shared)" 80 unreachable
ra stg-to-shared "$(arn stg)" "$(arn shared)" 80 reachable
ra stg-to-internet "$(arn stg)" "$IGW" 443 reachable
ra prd-to-internet "$(arn prd)" "$IGW" 443 reachable
```

- **Mong đợi:** sáu dòng `verdict=PASS`; ba dòng `unreachable` có mã giải thích (khác `-`). Dán lại sáu dòng để đối chiếu với
  bảng route ở mục Thiết kế.

**4. Đo trong phiên SSM.** Hàm `ssm` mở phiên Session Manager tới một instance và ghi nguyên văn phiên vào `ssm-<tên>.log` của
thư mục buổi (thoát bằng `exit`). In địa chỉ của các probe và IP của NAT, rồi mở phiên tới probe-stg:

```sh
ssm() { script -q -a "${SVP_LAB_SESSION_DIR:?}/ssm-$1.log" \
  aws --profile "$2" ssm start-session --no-cli-pager --target "$3" --region ap-southeast-1; }
echo "$P" | jq -r 'to_entries[] | "\(.key) \(.value.private_ip)"'
terraform -chdir=multi-account-networking/core output -raw nat_public_ip
ssm probe-stg anhnv-stg "$(jq -r .stg.instance_id <<<"$P")"
```

Trong phiên (thay `<ip shared>`, `<ip prd>` bằng địa chỉ in ở lệnh `echo`):

```sh
date -u
curl -sS -m 5 https://checkip.amazonaws.com
ping -c 3 -W 2 <ip shared>
ping -c 3 -W 2 <ip prd>
curl -sS -m 3 http://<ip shared>/
curl -sS -m 3 http://<ip prd>/
getent hosts shared-probe.net.svp.example
getent hosts shared-probe.nonprd.svp.example
```

- **Mong đợi:** `curl checkip` in đúng `nat_public_ip`; ping shared mất 0%, ping prd mất 100%; `curl` tới shared báo
  `Connection refused` (gói tới nơi, không gì nghe cổng 80), tới prd báo hết giờ; hai `getent` in địa chỉ của probe-shared.

Lặp ở probe-prd (`ssm probe-prd anhnv-prd "$(jq -r .prd.instance_id <<<"$P")"`): `curl checkip` in `nat_public_ip`, ping stg
và shared mất 100%, `getent hosts shared-probe.net.svp.example` in địa chỉ, `getent hosts shared-probe.nonprd.svp.example` không
in gì. Lặp `curl checkip` ở probe-shared (`ssm probe-shared anhnv-stg "$(jq -r .shared.instance_id <<<"$P")"`). Chủ của subnet
chứa probe-shared, đọc từ stg:

```sh
SUB=$(AWS_PROFILE=anhnv-stg aws ec2 describe-instances --no-cli-pager \
  --instance-ids "$(jq -r .shared.instance_id <<<"$P")" --region ap-southeast-1 \
  --query 'Reservations[0].Instances[0].SubnetId' --output text)
AWS_PROFILE=anhnv-stg aws ec2 describe-subnets --no-cli-pager --subnet-ids "$SUB" --region ap-southeast-1 \
  --query 'Subnets[0].OwnerId' --output text
```

- **Mong đợi:** số in ra bằng `$SVP_AWS_NETWORK_ACCOUNT_ID`. Dán lại mọi output.

**Khi mất phiên SSM:** SSM Agent ra Internet qua egress tập trung, nên route của TGW, VPC egress hay NAT hỏng thì phiên
cũng hỏng. Control plane (Terraform, console) không đi qua đường đó: chạy `ra stg-to-internet "$(arn stg)" "$IGW" 443 reachable`
để thấy chỗ đứt, sửa code rồi plan, apply lại `core` như bước 2. Cần vào instance khi egress còn hỏng thì thêm endpoint interface
`ssm`, `ssmmessages`, `ec2messages` vào VPC đó [N14] ($0,013 mỗi endpoint-giờ [P1] `APS1-VpcEndpoint-Hours`, ba endpoint ~$0,04
mỗi giờ), gỡ khi xong.

### Phần hybrid

Sau bước 4, cùng buổi, khi `core` còn sống. Cùng các biến terminal, thư mục buổi và hàm `mark`, `ra`, `ssm`; thêm dòng
`TF_VAR_availability_zone_id` vào lệnh `plan` như ở `core` nếu đã đổi zone.

**5. Dựng `hybrid`:**

```sh
AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/hybrid init -input=false

AWS_PROFILE=anhnv-sso \
TF_VAR_network_account_id="$SVP_AWS_NETWORK_ACCOUNT_ID" \
TF_VAR_stg_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
TF_VAR_prd_account_id="$SVP_AWS_PRD_ACCOUNT_ID" \
  terraform -chdir=multi-account-networking/hybrid plan -input=false -out=multi-account-networking-hybrid.tfplan
AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/hybrid show -no-color multi-account-networking-hybrid.tfplan \
  > "$SVP_LAB_SESSION_DIR/multi-account-networking-hybrid-plan.txt"
grep -E '^\s*# .* (will|must) be|^Plan:' "$SVP_LAB_SESSION_DIR/multi-account-networking-hybrid-plan.txt"
```

- **Mong đợi:** mọi dòng `will be created`; dòng `Plan:` bằng dòng của mục
  [`hybrid`](docs/inventory.md#multi-account-networkinghybrid) ở trang inventory.
- **Bẫy:** dừng và dán các dòng đó khi có `change`, `destroy`, hay data source báo không tìm thấy tài nguyên của `core` (chưa dựng
  `core`, hay tên lệch mục [Tham chiếu](#tham-chiếu)).

Apply đúng file plan đã đọc giữa hai mốc `hybrid-apply-start`, `apply-end`, và plan lại để kiểm:

```sh
mark hybrid-apply-start
AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/hybrid apply -input=false \
  multi-account-networking-hybrid.tfplan && rm multi-account-networking/hybrid/multi-account-networking-hybrid.tfplan \
  && mark apply-end
AWS_PROFILE=anhnv-sso \
TF_VAR_network_account_id="$SVP_AWS_NETWORK_ACCOUNT_ID" \
TF_VAR_stg_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
TF_VAR_prd_account_id="$SVP_AWS_PRD_ACCOUNT_ID" \
  terraform -chdir=multi-account-networking/hybrid plan -input=false
```

- **Mong đợi:** `Apply complete!`, số `added` bằng `to add` của plan; plan cuối `No changes.`
- **Bẫy:** `module.site.aws_instance.router` hay `.host` `must be replaced` vì `ami`: như bẫy của bước 2, không apply, đi tiếp.

**6. Tunnel UP** (vài phút sau apply, router cần cài gói và dựng tunnel):

```sh
S="$(terraform -chdir=multi-account-networking/hybrid output -json site)"
AWS_PROFILE=anhnv-network aws ec2 describe-vpn-connections --no-cli-pager --region ap-southeast-1 \
  --vpn-connection-ids "$(terraform -chdir=multi-account-networking/hybrid output -raw vpn_connection_id)" \
  --query 'VpnConnections[0].VgwTelemetry[].[OutsideIpAddress,Status,StatusMessage]' --output text \
  | awk -v t="$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{ print t "\ttunnel-status\t" $0 }' \
  | tee -a "${SVP_LAB_SESSION_DIR:?}/measure.txt"
```

- **Mong đợi:** hai dòng `UP`. Còn `DOWN` sau 10 phút thì mở phiên tới router:
  `ssm router anhnv-network "$(jq -r .router.instance_id <<<"$S")"`. Trong phiên, dán lại output của:

  ```sh
  sudo tail -n 30 /var/log/cloud-init-output.log
  sudo ipsec trafficstatus
  ip route show 10.64.0.0/16
  ```

Dòng `no key for tunnel …` nghĩa là secret có cấu trúc khác cái script nhận: dòng đó chỉ in tên khoá JSON, không in giá
trị. Sửa hàm `key_for` của script khởi động
([`router.sh.tftpl`](modules/onprem-site/templates/router.sh.tftpl)), rồi chạy lại plan, `show`, apply của bước 5: user data
đổi nên plan thay router (`module.site.aws_instance.router must be replaced`, `user_data_replace_on_change`), chỗ thay này là
mong đợi.

Thay router mà không đổi code (router đã khởi động lại, mất VTI và route): plan của bước 5 thêm `-replace`, rồi `show`, đọc, apply
như bước 5:

```sh
AWS_PROFILE=anhnv-sso \
TF_VAR_network_account_id="$SVP_AWS_NETWORK_ACCOUNT_ID" \
TF_VAR_stg_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
TF_VAR_prd_account_id="$SVP_AWS_PRD_ACCOUNT_ID" \
  terraform -chdir=multi-account-networking/hybrid plan -input=false -replace=module.site.aws_instance.router \
  -out=multi-account-networking-hybrid.tfplan
```

- **Mong đợi:** chỉ `module.site.aws_instance.router` `must be replaced`.

**7. Gói tin và DNS hai chiều.** In địa chỉ của probe-stg rồi mở phiên tới host:

```sh
jq -r '.stg.private_ip' <<<"$P"
ssm host anhnv-network "$(jq -r .host.instance_id <<<"$S")"
```

Trong phiên (thay `<ip stg>` bằng địa chỉ in ở lệnh đầu):

```sh
date -u
ping -c 3 -W 2 <ip stg>
curl -sS -m 3 http://<ip stg>/
dig @192.168.0.10 shared-probe.net.svp.example +short
dig @192.168.0.10 host.onprem.svp.example +short
```

- **Mong đợi:** ping mất 0%; `curl` báo `Connection refused`; `dig` đầu in địa chỉ của probe-shared, `dig` sau in
  `192.168.1.10`.

Rồi trong phiên của probe-stg (`ssm probe-stg …` như bước 4):

```sh
date -u
ping -c 3 -W 2 192.168.1.10
curl -sS -m 3 http://192.168.1.10/
getent hosts router.onprem.svp.example
```

- **Mong đợi:** ping mất 0%; `curl` báo `Connection refused`; `getent` in `192.168.0.10`. Lặp `getent` ở probe-prd: cũng in
  `192.168.0.10`. Dán lại mọi output.

**8. PrivateLink và cách ly của prd.** Dùng `P`, `arn`, `ra` của bước 3 và `S` của bước 6 (terminal mới thì chạy lại các dòng
đầu của hai bước đó):

```sh
terraform -chdir=multi-account-networking/hybrid output -raw service_dns_name
ra prd-to-stg-hybrid "$(arn prd)" "$(arn stg)" 80 unreachable
ra prd-to-site "$(arn prd)" "$(jq -r .host.instance_arn <<<"$S")" 443 unreachable
```

Trong phiên của probe-stg:

```sh
curl -sS -m 5 http://<service_dns_name>/
```

- **Mong đợi:** `curl` in `svp-lab-net-svc`; hai dòng `ra` có `verdict=PASS` và mã giải thích (khác `-`), dán lại để đối chiếu
  với route của `svp-lab-net-rt-prd`. `curl` hết giờ thì dán lại output của:

  ```sh
  AWS_PROFILE=anhnv-prd aws elbv2 describe-target-health --no-cli-pager --region ap-southeast-1 \
    --target-group-arn "$(AWS_PROFILE=anhnv-prd aws elbv2 describe-target-groups --no-cli-pager --names svp-lab-net-svc \
    --region ap-southeast-1 --query 'TargetGroups[0].TargetGroupArn' --output text)"
  AWS_PROFILE=anhnv-stg aws ec2 describe-vpc-endpoints --no-cli-pager --filters Name=tag:Name,Values=svp-lab-net-svc-stg \
    --region ap-southeast-1 --query 'VpcEndpoints[0].State' --output text
  ```

  Mong đợi target `healthy` (dịch vụ HTTP đã chạy) và endpoint `available` (đã được chấp nhận).

Phép đo bắt buộc xong khi tám đường của bước 3 và bước 8 đều `verdict=PASS` ở dòng mới nhất của đường đó trong `measure.txt`
(chạy lại một dòng `ra` thì dòng sau thay dòng trước). Lệnh dưới in đường nào chưa PASS và chỉ ghi mốc `measure-end` khi đủ tám:

```sh
routes="stg-to-prd prd-to-stg prd-to-shared stg-to-shared stg-to-internet prd-to-internet prd-to-stg-hybrid prd-to-site"
pass=$(awk -v routes="$routes" '$2 ~ /^path=/ { last[substr($2, 6)] = $5 }
  END { n = split(routes, r, " "); for (i = 1; i <= n; i++)
    if (last[r[i]] == "verdict=PASS") ok++; else print "chưa PASS: " r[i] > "/dev/stderr"
    print ok + 0 }' "${SVP_LAB_SESSION_DIR:?}/measure.txt")
[ "$pass" -eq 8 ] && mark measure-end
```

**9. Chuyển tunnel (tuỳ chọn).** Chỉ bắt đầu khi chưa qua phút 225 từ `session-start` (mốc gỡ trừ 15 phút). Phiên thứ nhất ở
host (`ssm host …`) chạy `ping -c 180 <ip stg>`; phiên thứ hai ở router (`ssm router …`):

```sh
sudo ipsec auto --down tunnel1
sudo ip route del 10.64.0.0/16 dev vti1
```

Đợi `ping` xong, dán lại dòng thống kê của nó và kết quả bước 6 lúc đó (tunnel 1 `DOWN`). Số gói mất nhân 1 giây là thời
gian gián đoạn; phía AWS chuyển sang tunnel 2 khi nó thấy tunnel 1 chết. Trả lại như cũ:

```sh
sudo ipsec auto --up tunnel1
sudo ip route add 10.64.0.0/16 dev vti1 src 192.168.0.10 metric 100
```

Kết thúc buổi bằng mục [Dọn dẹp](#dọn-dẹp), cả plan `-destroy` lẫn quét sót.

### Lỗi apply đã biết

Khuôn chung (apply đỏ giữa chừng, import trên state local) ở [Khi apply lỗi giữa
chừng](../docs/terraform-commands.md#khi-apply-lỗi-giữa-chừng). Phần đã tạo vẫn tính tiền theo giờ ở ba account, nên "sang gỡ"
là [Dọn dẹp](#dọn-dẹp) ngay, không chờ mốc gỡ.

| Lỗi | Nghĩa | Làm gì |
| --- | --- | --- |
| Plan: `Invalid value for variable` kèm `… must be the 12 digits of an AWS account id.` | Một biến `SVP_AWS_*_ACCOUNT_ID` chưa export trong terminal (Terraform nhận chuỗi rỗng) hay sai dạng | Export đúng biến như [Điều kiện trước](#điều-kiện-trước), plan lại |
| `AWS account ID not allowed` | Biến account trỏ account khác cái profile hay role vào được | Kiểm biến bằng lệnh `sts` của [Điều kiện trước](#điều-kiện-trước), plan lại |
| `ExpiredToken`, `Error when retrieving token from sso`, `The SSO session associated with this profile has expired` | Phiên SSO hết hạn; mọi provider và `anhnv-network` đi qua phiên của `anhnv-sso` | `aws sso login` như [Điều kiện trước](#điều-kiện-trước), chạy lại lệnh vừa đỏ |
| `AccessDenied` khi `sts:AssumeRole` vào `OrganizationAccountAccessRole` | `anhnv-sso` không phải phiên quản trị của management, hay account id sai | Dừng, dán dòng lỗi |
| Apply: `VcpuLimitExceeded` (`You have requested more vCPU capacity than your current vCPU limit`) | Quota vCPU của account đó chưa đủ (`svp-network` mới: 5 vCPU, bài cần 6) | Sang gỡ; xin quota như [Điều kiện trước](#điều-kiện-trước), mở buổi khác khi `APPROVED` |
| Apply: `Unsupported` kèm `t4g.nano` `is not supported in your requested Availability Zone` | Zone của biến thiếu `t4g.nano` ở account đó (lệnh kiểm loại instance chưa chạy, hay API đổi) | Plan lại với `TF_VAR_availability_zone_id` như [Điều kiện trước](#điều-kiện-trước): `must be replaced` chỉ ở subnet, attachment, instance của VPC đã dựng là đúng, apply; dòng khác thì sang gỡ |
| Apply `core`: `InvalidTransitGatewayID.NotFound`, `InvalidSubnetID.NotFound` hay Profile không thấy ở `module.stg_vpc`, `module.prd_vpc`, `module.probe_shared`, `module.dns_*` | Share RAM vừa tạo chưa tới account nhận | Chờ 1 phút, plan lại, apply phần còn lại |
| `explicit deny in a service control policy` hay `in a resource control policy` | Rào của tổ chức chặn một hành động (region, dịch vụ; mục [Account `svp-network` và đường chính](#account-svp-network-và-đường-chính)) | Sang gỡ, dán đủ dòng lỗi: sửa ở `svp-infra` hay code của bài, buổi sau |
| `already exists`, `already associated`, `ConflictException` ở tài nguyên `svp-lab-net*` | Lượt apply đỏ trước của chính buổi đã tạo nó mà state chưa ghi; hay sót từ buổi trước | Cùng buổi: import theo [Import tài nguyên đã có](../docs/terraform-commands.md#import-tài-nguyên-đã-có). Từ buổi trước: sang gỡ; sweep của bài liệt kê chỗ sót |
| Plan lại sau apply (bước 2, 5): dòng đổi khác `ami` của instance | Lỗi code: thuộc tính AWS lưu theo dạng khác code viết | Không apply; dán plan, sửa bằng PR sau buổi; đo tiếp |
| Plan `hybrid`: data source `no matching … found` | `core` chưa dựng xong, hay tên lệch mục [Tham chiếu](#tham-chiếu) | Dừng, dán dòng lỗi; không apply |
| Bước 3, 8: `UnauthorizedOperation` hay `AccessDenied` với ARN của account khác | Trusted access của Reachability Analyzer chưa bật xong (bước 1) | Chờ vài phút, kiểm lại lệnh sau của bước 1, chạy lại dòng `ra` đó |
| Bước 4, 7: `TargetNotConnected` | SSM Agent chưa đăng ký, hay egress hỏng | Chờ 5 phút; vẫn vậy thì theo **Khi mất phiên SSM** ở bước 4 |
| Bước 6: tunnel `DOWN` sau 10 phút | Router chưa dựng xong tunnel, hay khoá PSK không đọc được | Theo bước 6 (log khởi động, `key_for`, thay router); quá mốc gỡ thì sang gỡ |
| Dọn dẹp: `DependencyViolation` khi gỡ `core` | `hybrid` còn tài nguyên trong VPC của `core` (endpoint Resolver, interface endpoint, luật security group) | Gỡ `hybrid` (bước 1 của [Dọn dẹp](#dọn-dẹp)) rồi plan gỡ `core` lại |
| Tới mốc gỡ | Buổi chạm trần giờ | Sang gỡ, số đo dở ghi như vậy |

Import share RAM của Transit Gateway khi lỗi `already exists` ở `svp-lab-net-tgw` (id là ARN của share). Lệnh chỉ đọc in đúng
ARN; không in gì thì không import, plan lại:

```sh
addr=module.tgw_share.aws_ram_resource_share.this
id=$(AWS_PROFILE=anhnv-network aws ram get-resource-shares --no-cli-pager --region ap-southeast-1 \
  --resource-owner SELF --name svp-lab-net-tgw \
  --query 'resourceShares[?status==`ACTIVE`].resourceShareArn' --output text)
echo "$id"
```

Loại khác thì đổi `addr` và `id` theo id import của tài liệu provider: `aws_vpc`, `aws_subnet`, `aws_ec2_transit_gateway`
là id của chính nó (`vpc-…`, `subnet-…`, `tgw-…`, đọc bằng `aws ec2 describe-*` với tag `Name`); `ConflictException` ở
`aws_ram_resource_association` hay `already associated` dùng id ghép ở trang provider của loại đó.

Rồi ghi `import.tf`, plan, apply theo [Import tài nguyên đã có](../docs/terraform-commands.md#import-tài-nguyên-đã-có)
với root `multi-account-networking/core`, slug `multi-account-networking`.

## Dọn dẹp

Chạy đủ các bước trước khi kết thúc buổi, kể cả khi buổi dừng giữa chừng. Gỡ theo thứ tự ngược lúc dựng, cùng các biến terminal,
thư mục buổi và hàm `mark`, theo khuôn của [`docs/terraform-commands.md`](../docs/terraform-commands.md#gỡ): plan `-destroy` ra
file, đọc, rồi apply đúng file đó. Khuôn chung của quét sót ở [Quét sót cuối buổi][sc-sweep].

**1. Gỡ `hybrid`** (khi buổi có phần hybrid; trước `core`, vì `hybrid` gắn rule vào Profile và luật vào security
group của `core`), từ mốc `destroy-start`:

```sh
mark destroy-start
AWS_PROFILE=anhnv-sso \
TF_VAR_network_account_id="$SVP_AWS_NETWORK_ACCOUNT_ID" \
TF_VAR_stg_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
TF_VAR_prd_account_id="$SVP_AWS_PRD_ACCOUNT_ID" \
  terraform -chdir=multi-account-networking/hybrid plan -destroy -input=false -out=multi-account-networking-hybrid-destroy.tfplan
AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/hybrid show -no-color multi-account-networking-hybrid-destroy.tfplan \
  > "$SVP_LAB_SESSION_DIR/multi-account-networking-hybrid-destroy-plan.txt"
grep -E '^\s*# .* (will|must) be|^Plan:' "$SVP_LAB_SESSION_DIR/multi-account-networking-hybrid-destroy-plan.txt"
```

- **Mong đợi:** `Plan: 0 to add, 0 to change, N to destroy.`, N bằng số `to add` ở mục
  [`hybrid`](docs/inventory.md#multi-account-networkinghybrid) của trang inventory.
- **Bẫy:** plan còn `will be created` hay N khác thì dừng, dán các dòng `grep` in ra.

```sh
AWS_PROFILE=anhnv-sso \
  terraform -chdir=multi-account-networking/hybrid apply -input=false multi-account-networking-hybrid-destroy.tfplan \
  && rm multi-account-networking/hybrid/multi-account-networking-hybrid-destroy.tfplan
```

Mong đợi `Destroy complete!` với N tài nguyên. Service-linked role `AWSServiceRoleForVPCS2SVPN` (VPN tạo khi dùng Secrets Manager
[N29]) ở lại `svp-network`, không tính phí. `hybrid/terraform.tfstate.backup` giữ state trước khi gỡ, mọi thuộc tính dạng rõ (cấu
hình customer gateway, ARN secret, địa chỉ): bước 5 xoá nó.

**2. Gỡ `core`** (gỡ mọi share RAM, rồi tắt chia sẻ RAM trong org), tới mốc `destroy-end`:

```sh
AWS_PROFILE=anhnv-sso \
TF_VAR_management_account_id="$SVP_AWS_MGMT_ACCOUNT_ID" \
TF_VAR_network_account_id="$SVP_AWS_NETWORK_ACCOUNT_ID" \
TF_VAR_stg_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
TF_VAR_prd_account_id="$SVP_AWS_PRD_ACCOUNT_ID" \
  terraform -chdir=multi-account-networking/core plan -destroy -input=false -out=multi-account-networking-core-destroy.tfplan
AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/core show -no-color multi-account-networking-core-destroy.tfplan \
  > "$SVP_LAB_SESSION_DIR/multi-account-networking-core-destroy-plan.txt"
grep -E '^\s*# .* (will|must) be|^Plan:' "$SVP_LAB_SESSION_DIR/multi-account-networking-core-destroy-plan.txt"
```

- **Mong đợi:** `Plan: 0 to add, 0 to change, N to destroy.`, N bằng số `to add` ở mục
  [`core`](docs/inventory.md#multi-account-networkingcore) của trang inventory.
- **Bẫy:** N khác thì dừng, dán các dòng `grep` in ra.

```sh
AWS_PROFILE=anhnv-sso \
  terraform -chdir=multi-account-networking/core apply -input=false multi-account-networking-core-destroy.tfplan \
  && rm multi-account-networking/core/multi-account-networking-core-destroy.tfplan && mark destroy-end
```

Mong đợi `Destroy complete!` với N tài nguyên. Service-linked role `AWSServiceRoleForResourceAccessManager` ở
lại management; tài liệu RAM tả cách xoá nó khi muốn gỡ hẳn [N2].

**3. Tắt trusted access của Reachability Analyzer** [N5], rồi kiểm cả hai công tắc đã tắt:

```sh
AWS_PROFILE=anhnv-sso aws organizations disable-aws-service-access --no-cli-pager \
  --service-principal reachabilityanalyzer.networkinsights.amazonaws.com --region us-east-1
AWS_PROFILE=anhnv-sso aws organizations list-aws-service-access-for-organization --no-cli-pager --region us-east-1 \
  --query 'EnabledServicePrincipals[].ServicePrincipal' --output text
```

- **Mong đợi:** output của lệnh sau không có `ram.amazonaws.com` lẫn `reachabilityanalyzer.networkinsights.amazonaws.com`; danh
  sách còn lại đúng như `aws_service_access_principals` của
  [`aws/org/organization.tf`](https://github.com/anhnvcoder/svp-infra/blob/main/aws/org/organization.tf).

**4. Quét sót** ở bốn account, hai region được phép, chỉ đọc. Sweep của bài đọc theo tag `Lab=multi-account-networking` và theo
tiền tố `svp-lab-net`, mọi loại tính tiền theo giờ của `svp-network` (account chỉ phục vụ bài), đường dẫn của Reachability
Analyzer và hai công tắc của tổ chức; nó từ chối khi một profile đăng nhập account khác biến của nó. Rồi sweep của đường chính cho
stg, prd, management: nó đọc mọi tài nguyên tag `Project=svp`, cả của bài. Khối chỉ ghi mốc `sweep-ok` khi mọi lượt exit 0:

```sh
multi-account-networking/scripts/sweep.sh \
  && (cd ../infra && aws/scripts/sweep.sh stg && aws/scripts/sweep.sh prd && aws/scripts/sweep.sh mgmt) \
  && mark sweep-ok
```

- **Mong đợi, dán lại:** dòng cuối của mỗi lượt: `sweep: nothing left`, rồi dòng `ok` của đường chính ba lần.
- **Bẫy:** dòng `LEFT` thì xoá thứ đó bằng Terraform trước (chạy lại plan `-destroy` của root còn nó trong state), tay sau, rồi
  chạy lại cả khối. Dòng `ERROR` là danh sách không đọc được (thường do phiên SSO hết hạn): chưa biết sạch hay không, đăng nhập
  lại rồi chạy lại.

**5. Xoá state local** của `core`, `hybrid` khi bước 4 ghi được `sweep-ok`. State chỉ xoá khi nó rỗng: mất state mà tài nguyên
còn thì Terraform không còn biết nó, chỉ còn cách xoá tay ([lý do](../docs/terraform-commands.md#khi-apply-lỗi-giữa-chừng)).

```sh
terraform -chdir=multi-account-networking/hybrid state list
terraform -chdir=multi-account-networking/core state list
```

- **Mong đợi:** hai lệnh không in gì. Còn dòng nào thì đừng xoá: chạy lại bước 1 hay 2 của root đó.

```sh
rm -f multi-account-networking/hybrid/terraform.tfstate* multi-account-networking/core/terraform.tfstate*
```

State của `account` giữ tới khi đóng account (mục dưới). Thư mục buổi giữ tới bước cuối của [Sau buổi](#sau-buổi).

### Đóng account `svp-network`

Chỉ khi bài không còn buổi nào, sau Dọn dẹp ở trên. Đóng account không đảo ngược: account đóng hiện `CLOSED` trong tổ chức và
nằm trong OU `Infrastructure` tới 90 ngày, vẫn tính vào quota số account; trong 30 ngày liên tiếp chỉ đóng được 20% hay 250
account thành viên, tối đa 1 000 [N23]; cùng đường với Phần 2 của [runbook gỡ nền lâu dài][teardown-p2].
Lệnh dưới ghi plan vào thư mục buổi: ở ngày đóng account và ở ngày gỡ OU (90 ngày sau), đặt một thư mục buổi mới như
[Điều kiện trước](#điều-kiện-trước). Kiểm account ngay trước lệnh ghi:

```sh
AWS_PROFILE=anhnv-sso aws sts get-caller-identity --no-cli-pager --query Account --output text --region ap-southeast-1
```

Số in ra phải bằng `$SVP_AWS_MGMT_ACCOUNT_ID`; khác thì dừng. Rồi đóng account và, chỉ khi lệnh đóng thành công, bỏ nó khỏi state
(`prevent_destroy` chặn mọi plan gỡ nó):

```sh
AWS_PROFILE=anhnv-sso aws organizations close-account --no-cli-pager --account-id "$SVP_AWS_NETWORK_ACCOUNT_ID" \
  --region us-east-1 \
  && AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/account state rm aws_organizations_account.network
```

- **Bẫy:** `close-account` báo vượt hạn mức đóng trong 30 ngày: chạy lại ở đợt sau; state chưa đổi.

Sau khi AWS gỡ hẳn account khỏi OU (tới 90 ngày; lệnh dưới không in id nào), gỡ OU theo cùng khuôn:

```sh
AWS_PROFILE=anhnv-sso aws organizations list-accounts-for-parent --no-cli-pager --region us-east-1 \
  --query 'Accounts[].Id' --output text \
  --parent-id "$(terraform -chdir=multi-account-networking/account output -raw infrastructure_ou_id)"
AWS_PROFILE=anhnv-sso \
TF_VAR_management_account_id="$SVP_AWS_MGMT_ACCOUNT_ID" \
  terraform -chdir=multi-account-networking/account plan -destroy -input=false -out=multi-account-networking-account-destroy.tfplan
AWS_PROFILE=anhnv-sso terraform -chdir=multi-account-networking/account show -no-color multi-account-networking-account-destroy.tfplan \
  > "$SVP_LAB_SESSION_DIR/multi-account-networking-account-destroy-plan.txt"
grep -E '^\s*# .* (will|must) be|^Plan:' "$SVP_LAB_SESSION_DIR/multi-account-networking-account-destroy-plan.txt"
```

- **Mong đợi:** chỉ OU `Infrastructure` `will be destroyed`: `Plan: 0 to add, 0 to change, 1 to destroy.` (account đã ra khỏi state).

```sh
AWS_PROFILE=anhnv-sso \
  terraform -chdir=multi-account-networking/account apply -input=false multi-account-networking-account-destroy.tfplan \
  && rm multi-account-networking/account/multi-account-networking-account-destroy.tfplan
terraform -chdir=multi-account-networking/account state list
```

- **Mong đợi:** `Destroy complete! Resources: 1 destroyed.`, rồi `state list` không in gì; còn dòng nào thì đừng xoá state, chạy lại
  plan `-destroy`.

State và `account.auto.tfvars` giữ email root và mọi thuộc tính dạng rõ: xoá chúng, rồi xoá khối `[profile anhnv-network]` khỏi
`~/.aws/config`.

```sh
rm -f multi-account-networking/account/terraform.tfstate* multi-account-networking/account/account.auto.tfvars
```

## Sau buổi

Kết luận của bài chỉ viết sau buổi, bằng số đo thật; không viết trước. Sau buổi:

- **Số đo cần ghi**, từ thư mục buổi: dòng `reachability.sh` mới nhất của tám đường trong `measure.txt` (bước 3 và 8: kết quả,
  `verdict`, số giây, mã giải thích); ping, `curl`, `getent`, `dig` trong các file `ssm-*.log` (bước 4 và 7), so với mong đợi
  ở mục [Đo gì](#đo-gì); trạng thái hai tunnel (bước 6, trong `measure.txt`) và số giây ping mất khi chuyển tunnel (bước 9, nếu
  chạy).
- **Thời gian của buổi:** dán `timeline.tsv`; phút dựng `core` (`apply-start` → `core-applied`), `hybrid`
  (`hybrid-apply-start` → `apply-end`), đo (`apply-end` → `measure-end`), gỡ (`destroy-start` → `destroy-end`) thay số ước tính
  ở hàng `Thời gian` của bảng tóm tắt và tính lại trần giờ, mốc gỡ.
- **Phí thật**, 24–48 giờ sau buổi, theo [Đo phí thật][sc-cost], chạy lệnh của trang đó cho từng account bài chạm:
  `SVP_AWS_NETWORK_ACCOUNT_ID`, `SVP_AWS_STG_ACCOUNT_ID`, `SVP_AWS_PRD_ACCOUNT_ID` và `SVP_AWS_MGMT_ACCOUNT_ID` (phân tích
  Reachability Analyzer tính ở management), terminal đã export `SVP_LAB_SESSION_DIR` đúng thư mục của buổi (ngày của buổi lấy
  từ tên nó). Mỗi account trừ phí giữ mỗi ngày của nó: stg, prd, management theo dòng "Đo, tháng 11/2026" của chương 15 mà trang
  kiểm buổi trỏ tới; `svp-network` không có ở đó, nên đọc phí của nó ở ngày UTC ngay trước buổi bằng cùng lệnh. Cộng bốn phần,
  so với phí mỗi buổi của [Chi phí](#chi-phí); dòng GuardDuty tách riêng ([phí ẩn][sc-hidden]). Buổi trong 30 ngày đầu của
  `svp-network` thì GuardDuty của account đó bằng 0 (dùng thử [N20]), thấp hơn buổi sau. Đơn vị tính theo usage type, để so
  từng dòng của bảng [Chi phí](#chi-phí) và xem account nào trả phí attachment, dữ liệu (một request, 0,01 USD); `sed` đổi
  account ID ở cột đầu thành tên account, nên output không mang account ID:

  ```sh
  d=$(basename "${SVP_LAB_SESSION_DIR:?}" | sed -E 's/.*-([0-9]{4})([0-9]{2})([0-9]{2})T[0-9]{6}Z$/\1-\2-\3/')
  e=$(date -j -v+1d -f %Y-%m-%d "$d" +%Y-%m-%d)
  AWS_PROFILE=anhnv-sso aws ce get-cost-and-usage --no-cli-pager --time-period "Start=$d,End=$e" --granularity DAILY \
    --metrics UnblendedCost --group-by Type=DIMENSION,Key=LINKED_ACCOUNT Type=DIMENSION,Key=USAGE_TYPE \
    --region us-east-1 \
    --filter '{"Dimensions":{"Key":"USAGE_TYPE","Values":["APS1-TransitGateway-Hours","APS1-TransitGateway-Bytes",
    "APS1-NatGateway-Hours","APS1-NatGateway-Bytes","APS1-DNS-ProfileBasePackage","APS1-Analysis-Runs",
    "APS1-BoxUsage:t4g.nano","APS1-VPN-Usage-Hours:ipsec.1","APS1-ResolverNetworkInterface","APS1-LoadBalancerUsage",
    "APS1-VpcEndpoint-Hours","APS1-PublicIPv4:InUseAddress","APS1-AWSSecretsManager-Secret"]}}' \
    --query 'ResultsByTime[].Groups[].[Keys[0],Keys[1],Metrics.UnblendedCost.Amount]' --output text \
    | sed -e "s/^${SVP_AWS_NETWORK_ACCOUNT_ID:?}/network/" -e "s/^${SVP_AWS_STG_ACCOUNT_ID:?}/stg/" \
      -e "s/^${SVP_AWS_PRD_ACCOUNT_ID:?}/prd/" -e "s/^${SVP_AWS_MGMT_ACCOUNT_ID:?}/management/"
  ```

  - **Mong đợi:** mỗi dòng một account (`network`, `stg`, `prd`, `management`), một usage type và số USD của nó trong ngày;
    usage type có ở nhiều account thì mỗi account một dòng, nên `APS1-TransitGateway-Hours`, `-Bytes` cho thấy account nào trả
    attachment, dữ liệu. Dòng còn mở đầu bằng account ID là account ngoài bốn account của bài: không phải phí của bài, bỏ dòng
    đó khi dán lại.
- **ADR mới ở `svp-backend`** (`docs/adr/`) nhận kết luận: mô hình hub so với mỗi env một VPC độc lập của
  [ADR-0059](https://github.com/anhnvcoder/svp-backend/blob/main/docs/adr/0059-org-structure-guardrails.md) và
  [ADR-0064](https://github.com/anhnvcoder/svp-backend/blob/main/docs/adr/0064-interface-endpoints.md), với `measure.txt`,
  các `ssm-*.log`, `timeline.tsv` và phí thật ở phụ lục số đo; README này thêm mục kết luận trỏ ADR đó, cùng lúc. Số đo vào
  ADR không mang account ID, IP công khai (EIP của NAT, của router) hay id tài nguyên; thay bằng `000000000000`, `<ip>`.
- **Quyết account:** giữ `svp-network` cho buổi sau hay đóng nó, theo mục
  [Account `svp-network` và đường chính](#account-svp-network-và-đường-chính).
- **Xoá thư mục buổi**, bước cuối cùng: chỉ khi `measure.txt`, các `ssm-*.log`, `timeline.tsv` và phí thật đã chép vào phụ lục
  số đo của ADR (buổi trả tiền không đo lại được). Thư mục giữ bản văn bản của plan, có account ID và id tài nguyên.

  ```sh
  rm -rf "${SVP_LAB_SESSION_DIR:?}"
  ```

## Ôn SAP-C03

Theo exam guide SAP-C03 [N24], bài phục vụ các task:

- **1.3** Hybrid: Site-to-Site VPN trên Transit Gateway, tĩnh so với BGP, Resolver inbound, outbound; Direct Connect trên giấy.
- **1.4** Mạng: hub Transit Gateway nhiều account, route table và blackhole tách env, VPC sharing, PrivateLink, subnet `/28`.
- **2.3** Quản trị nhiều account: account mạng ở OU Infrastructure, chia sẻ RAM trong org, SCP, RCP, dịch vụ tự bật theo org.
- **3.2** Phí mạng: NAT dùng chung so với NAT mỗi VPC, phí xử lý của Transit Gateway, PrivateLink, ENI của Resolver.
- **3.3** Thấy phí: Cost Explorer theo account và usage type, tag `Lab` trên mọi tài nguyên.
- **4.3** Độ bền: một NAT trong một AZ, hai tunnel, chuyển tunnel không BGP, router là một điểm hỏng.

### 1. Tách prd khỏi non-prd khi dùng chung lối ra (task 1.4)

Một công ty nối VPC prd và VPC non-prd của nhiều account vào một Transit Gateway. Bảng route của prd và của non-prd mỗi bảng có
`0.0.0.0/0` tới attachment của VPC egress chung có NAT Gateway. Kiểm thử cho thấy instance prd vẫn mở được kết nối tới instance
non-prd. Yêu cầu: không gói nào đi giữa hai env, giữ lối ra chung, ít việc vận hành nhất.

- A. Thêm route blackhole CIDR của env kia vào bảng route của mỗi env.
- B. Tắt association và propagation vào bảng route mặc định của Transit Gateway.
- C. Thêm NACL ở các subnet của VPC egress, chặn dải của env kia theo cả hai chiều.
- D. Thay Transit Gateway bằng VPC peering giữa VPC egress và từng VPC env.

**Đáp án:** A. Route blackhole cụ thể hơn `0.0.0.0/0`, nên Transit Gateway bỏ gói ngay ở bảng của env gửi; whitepaper multi-VPC
dùng đúng cách này cho egress tập trung [N7].

**Vì sao không phải:**

- B: mỗi env đã có bảng riêng; gói vẫn theo `0.0.0.0/0` vào VPC egress, NAT Gateway đưa nó về Transit Gateway tới env kia.
- C: chặn được, nhưng NACL không giữ trạng thái: mỗi env mới thêm luật hai chiều ở VPC egress, xa chỗ định tuyến.
- D: peering không bắc cầu và không cho đi qua NAT Gateway của VPC bên kia [N10]: env mất lối ra chung.

**Trong lab:** bước 3, `stg-to-prd`, `prd-to-stg` ra `found=unreachable` với mã giải thích; bảng route ở mục
[Transit Gateway và route table](#transit-gateway-và-route-table).

### 2. Lối ra Internet chung có rẻ hơn không (task 3.2)

Mười VPC dev ở `ap-southeast-1` đã gắn Transit Gateway để nói chuyện với nhau, mỗi VPC một NAT Gateway, lưu lượng ra Internet
nhỏ. Bộ phận tài chính muốn giảm phí cố định mỗi giờ; team dev chấp nhận mất Internet khi một AZ hỏng.

- A. Giữ NAT Gateway ở mỗi VPC, thêm gateway endpoint cho S3.
- B. Một VPC egress có một NAT Gateway; route `0.0.0.0/0` của các VPC và của bảng route Transit Gateway trỏ về đó.
- C. Thay NAT Gateway bằng egress-only internet gateway ở mỗi VPC.
- D. Gắn Internet gateway và IP công khai cho mọi instance, bỏ NAT Gateway.

**Đáp án:** B. Mười VPC đã có attachment, nên phí giờ còn một NAT Gateway ($0,059) và attachment của VPC egress ($0,07) thay cho
mười NAT Gateway (10 × $0,059): bớt ~$0,46 mỗi giờ [P1], [P2]. Cái giá: mỗi GB ra Internet trả thêm phí xử lý của Transit Gateway
$0,02 [P1], và một AZ hỏng thì mọi VPC mất Internet; whitepaper khuyên mỗi AZ một NAT khi cần sẵn sàng cao [N7].

**Vì sao không phải:**

- A: endpoint chỉ bớt phí dữ liệu tới S3, không bớt phí giờ của NAT Gateway.
- C: egress-only internet gateway chỉ cho IPv6 đi ra; VPC chỉ có IPv4 không dùng được.
- D: mỗi IPv4 công khai $0,005 mỗi giờ [P1], và mọi instance lộ ra Internet.

**Trong lab:** bước 4, `curl checkip` ở probe-stg, probe-shared, probe-prd in cùng `nat_public_ip`; phí ở mục
[Chi phí](#chi-phí).

### 3. DNS hai chiều với on-prem cho nhiều account (task 1.3)

Data center của một công ty nối AWS qua Site-to-Site VPN gắn Transit Gateway ở account mạng. Server on-prem cần phân giải private
hosted zone của AWS; workload ở mọi account cần phân giải zone on-prem `corp.example`. Yêu cầu: quản ở một chỗ, ít ENI nhất.

- A. DNS on-prem forward thẳng tới địa chỉ `.2` của VPC (Resolver của VPC) qua VPN.
- B. Resolver inbound và outbound endpoint ở mỗi VPC của mỗi account.
- C. Resolver inbound và outbound endpoint ở một VPC trung tâm của account mạng; DNS on-prem forward có điều kiện tới địa chỉ
  inbound; rule FORWARD cho `corp.example` chia sẻ tới VPC của các account.
- D. Đổi các private hosted zone thành public hosted zone.

**Đáp án:** C. Whitepaper multi-VPC khuyên gom endpoint vào một VPC trung tâm, gắn mọi private hosted zone vào VPC đó và chia sẻ rule
qua RAM [N39]; Route 53 Profile cũng mang rule tới các VPC [N11].

**Vì sao không phải:**

- A: Resolver `.2` không tới được từ on-prem [N39].
- B: mỗi endpoint tối thiểu hai địa chỉ [N31], mỗi ENI $0,125 mỗi giờ [P3]: phí nhân theo số VPC, rule rải khắp nơi.
- D: lộ tên nội bộ ra DNS công khai, và AWS vẫn không phân giải được zone on-prem.

**Trong lab:** bước 7, `dig` từ host in địa chỉ của probe-shared; `getent hosts router.onprem.svp.example` ở probe-stg, probe-prd
in `192.168.0.10`.

### 4. Gọi một dịch vụ giữa hai env đã tách (task 1.4)

Một ứng dụng ở account stg cần gọi một API HTTP chạy sau NLB ở account prd. Bảo mật cấm mọi route IP giữa VPC prd và VPC stg, và
hai VPC có thể trùng dải địa chỉ sau này. Chỉ đúng endpoint mà stg tạo được nối.

- A. Route tĩnh giữa hai subnet qua Transit Gateway, security group chỉ mở cổng của API.
- B. VPC peering giữa hai VPC, route chỉ tới subnet của NLB.
- C. Đổi NLB thành internet-facing, security group chỉ nhận EIP của NAT Gateway của stg.
- D. Endpoint service trên NLB của prd, cho phép principal là account stg, chấp nhận kết nối bằng tay; interface endpoint ở VPC
  stg.

**Đáp án:** D. PrivateLink cho truy cập một chiều từ consumer tới một dịch vụ, kể cả khi hai VPC trùng dải [N40]; danh sách principal
được phép và bước chấp nhận ghim đúng endpoint [N33].

**Vì sao không phải:**

- A: tạo route IP giữa hai env, trái yêu cầu, và không chạy khi hai dải trùng.
- B: peering cũng là route IP và không nhận hai VPC trùng dải [N10].
- C: gói đi qua Internet, dịch vụ lộ ra ngoài.

**Trong lab:** bước 8, `curl` tới `service_dns_name` in `svp-lab-net-svc` trong khi `prd-to-stg-hybrid` vẫn
`found=unreachable`.

### 5. Chia sẻ hub mạng cho các account của tổ chức (task 2.3)

Account mạng mới ở OU Infrastructure giữ Transit Gateway và một subnet dùng chung. Mọi account workload của tổ chức phải dùng được
chúng mà không ai phải chấp nhận lời mời; tài nguyên không được chia sẻ ra ngoài tổ chức.

- A. Share RAM tới từng account ID; quản trị viên mỗi account chấp nhận lời mời.
- B. Bật chia sẻ RAM với Organizations ở account management; share RAM của account mạng không cho principal ngoài tổ chức.
- C. Mỗi account workload một Transit Gateway, peering với Transit Gateway của account mạng.
- D. Dựng VPC của mọi workload ngay trong account mạng.

**Đáp án:** B. Bật chia sẻ trong tổ chức thì principal cùng tổ chức dùng được tài nguyên chia sẻ mà không qua lời mời [N2]; share
không cho principal ngoài tổ chức (`allow_external_principals = false` ở module `ram-share`), và subnet vốn chỉ chia sẻ được trong
tổ chức [N4].

**Vì sao không phải:**

- A: không bật chia sẻ trong tổ chức thì mỗi account nhận lời mời và phải chấp nhận [N2]: mỗi account mới thêm một việc tay.
- C: mỗi account thêm một Transit Gateway, một peering và route ở hai đầu: thêm phí giờ, trái mô hình hub.
- D: bỏ ranh giới account giữa các env, trái mô hình mỗi env một account.

**Trong lab:** bước 2 tạo share `svp-lab-net-tgw`, `svp-lab-net-subnet`, `svp-lab-net-dns`; bước 4, `describe-subnets` từ stg
in `OwnerId` là id của `svp-network`.

## Kiểm offline

Từ gốc repo, không chạm AWS:

```sh
make tf-check DIRS=multi-account-networking
make shellcheck DIRS=multi-account-networking
make script-test DIRS=multi-account-networking
make aws-cmd-check DIRS=multi-account-networking
make docs-check DOCS='multi-account-networking/**/*.md'
make diagrams-check NAMES=multi-account-networking
```

`make script-test` chạy `reachability-test.sh` và `sweep-test.sh` với `aws` giả. `make tf-check` gồm cả root `hybrid/`
và module của nó; script khởi động của router là template (`modules/onprem-site/templates/router.sh.tftpl`), `make shellcheck`
không quét, test của module `onprem-site` kiểm các dòng chính của bản render.

## Tham chiếu

- [`account/`](account/): root, OU `Infrastructure` và account `svp-network` (management).
- [`core/`](core/): root, chia sẻ RAM trong org, Transit Gateway, bốn VPC, share RAM, instance thử, DNS.
- [`modules/tgw-hub/`](modules/tgw-hub/): Transit Gateway, ba route table, gắn attachment, route.
- [`modules/egress-vpc/`](modules/egress-vpc/): VPC egress, NAT Gateway, Internet gateway, attachment.
- [`modules/spoke-vpc/`](modules/spoke-vpc/): VPC spoke (cả VPC dùng chung), subnet workload và tgw, attachment.
- [`modules/ram-share/`](modules/ram-share/): một share RAM chỉ trong org.
- [`modules/probe/`](modules/probe/): instance thử, security group, role SSM.
- [`modules/dns-hub/`](modules/dns-hub/): hai private hosted zone, bản ghi, authorization, Route 53 Profile.
- [`modules/dns-spoke/`](modules/dns-spoke/): association của Profile và zone ở account spoke.
- [`scripts/reachability.sh`](scripts/reachability.sh): một đường Reachability Analyzer, kèm `reachability-test.sh`.
- [`scripts/sweep.sh`](scripts/sweep.sh): quét sót chỉ đọc ở bốn account cuối buổi, kèm `sweep-test.sh`.
- [`docs/inventory.md`](docs/inventory.md): số tài nguyên mỗi root tạo trên account trống, sinh bằng `make inventory`.
- [`../docs/diagrams/multi-account-networking/`](../docs/diagrams/multi-account-networking/): nguồn D2 của ba sơ đồ ở mục
  Thiết kế, sinh SVG bằng `make diagrams`.
- [`hybrid/`](hybrid/): root, on-prem mô phỏng, VPN, Resolver endpoint, PrivateLink; tra tài nguyên của `core/` theo tên
  ở dưới.
- [`modules/site-vpn/`](modules/site-vpn/): EIP và customer gateway, VPN connection, gắn attachment VPN, route tới
  on-prem.
- [`modules/onprem-site/`](modules/onprem-site/): VPC on-prem, router (Libreswan, BIND), host, security group, role.
- [`modules/dns-resolver/`](modules/dns-resolver/): subnet riêng, Resolver inbound và outbound, rule forward, gắn rule vào
  Profile.
- [`modules/privatelink-provider/`](modules/privatelink-provider/): dịch vụ HTTP qua SSM, NLB internal, endpoint service,
  chấp nhận endpoint.
- [`modules/privatelink-consumer/`](modules/privatelink-consumer/): interface endpoint và security group của nó.

Tên và tag cho root khác tra cứu bằng data source (region `ap-southeast-1`):

- Tag của mọi tài nguyên: `Project=svp`, `ManagedBy=terraform`, `Lab=multi-account-networking`.
- `svp-network`: Transit Gateway tag `Name=svp-lab-net`; route table của nó `svp-lab-net-rt-prd`,
  `svp-lab-net-rt-nonprd`, `svp-lab-net-rt-egress`; VPC `svp-lab-net-egress` (subnet và route table `-public`, `-tgw`,
  `-probe`) và `svp-lab-net-shared` (`-workload`, `-tgw`); share RAM `svp-lab-net-tgw`, `svp-lab-net-subnet`,
  `svp-lab-net-dns`; zone `net.svp.example`, `nonprd.svp.example`; Profile `svp-lab-net`.
- `svp-stg`, `svp-prd`: VPC `svp-lab-net-stg`, `svp-lab-net-prd` (subnet và route table `-workload`, `-tgw`);
  association của Profile cùng tên VPC.
- Attachment TGW mang tag `Name` bằng tên VPC; instance, security group, role IAM
  `svp-lab-net-probe-<egress|shared|stg|prd>`.
- Dải địa chỉ: cả bài `10.64.0.0/16`; egress `10.64.0.0/20`, shared `10.64.16.0/20`, stg `10.64.32.0/20`, prd
  `10.64.48.0/20`; phần còn lại của `10.64.0.0/16` chưa dùng.
- Root `hybrid/` tra: Transit Gateway `svp-lab-net` và hai bảng `svp-lab-net-rt-prd`, `svp-lab-net-rt-nonprd`; VPC
  `svp-lab-net-shared` và Profile `svp-lab-net` (ở `svp-network`); VPC `svp-lab-net-stg`, subnet
  `svp-lab-net-stg-workload`, security group `svp-lab-net-probe-stg` (ở stg); VPC `svp-lab-net-prd`, subnet
  `svp-lab-net-prd-workload`, instance `svp-lab-net-probe-prd` đang chạy (ở prd).
- Tên của `hybrid/`: VPC `svp-lab-net-onprem` (`192.168.0.0/20`, subnet `-edge` `192.168.0.0/24`, `-lan`
  `192.168.1.0/24`), instance `svp-lab-net-onprem-router` (`192.168.0.10`) và `svp-lab-net-onprem-host`
  (`192.168.1.10`), zone on-prem `onprem.svp.example`; VPN `svp-lab-net-vpn` và customer gateway cùng tên; subnet
  `svp-lab-net-resolver` (`10.64.18.0/28` trong VPC shared), endpoint `svp-lab-net-resolver-inbound`, `-outbound`, rule
  `svp-lab-net-resolver-site`; NLB, target group, endpoint service `svp-lab-net-svc` (prd), interface endpoint
  `svp-lab-net-svc-stg` (stg).

## Nguồn

Đọc 2026-11-17; [N24], [N10] và trang thuật ngữ của [N2] đọc 2026-11-22; [N23] (trang Account Management), [N43]–[N47] đọc
2026-12-02.

- [N1] AWS SRA, Infrastructure OU – Network account:
  <https://docs.aws.amazon.com/prescriptive-guidance/latest/security-reference-architecture/network.html>
- [N2] AWS RAM, chia sẻ trong AWS Organizations:
  <https://docs.aws.amazon.com/ram/latest/userguide/getting-started-sharing.html>,
  <https://docs.aws.amazon.com/ram/latest/userguide/getting-started-terms-and-concepts.html>,
  <https://docs.aws.amazon.com/ram/latest/userguide/security-disable-sharing-with-orgs.html>
- [N3] Mã nguồn provider `hashicorp/aws`, xoá `aws_ram_sharing_with_organization` tắt service principal
  `ram.amazonaws.com`:
  <https://github.com/hashicorp/terraform-provider-aws/blob/main/internal/service/ram/sharing_with_organization.go>
- [N4] VPC sharing và giới hạn của account tham gia:
  <https://docs.aws.amazon.com/vpc/latest/userguide/vpc-sharing.html>,
  <https://docs.aws.amazon.com/vpc/latest/userguide/vpc-share-limitations.html>
- [N5] Reachability Analyzer nhiều account, bật và tắt trusted access, service principal:
  <https://docs.aws.amazon.com/vpc/latest/reachability/multi-account.html>,
  <https://docs.aws.amazon.com/vpc/latest/reachability/enable-trusted-access.html>,
  <https://docs.aws.amazon.com/vpc/latest/reachability/disable-trusted-access.html>,
  <https://docs.aws.amazon.com/organizations/latest/userguide/services-that-can-integrate-ra.html>
- [N6] Tuỳ chọn của Transit Gateway: <https://docs.aws.amazon.com/vpc/latest/tgw/create-tgw.html>
- [N7] Whitepaper "Building a Scalable and Secure Multi-VPC AWS Network Infrastructure", mục Centralized egress to
  internet, trang "Using the NAT gateway for centralized IPv4 egress":
  <https://docs.aws.amazon.com/whitepapers/latest/building-scalable-secure-multi-vpc-network-infrastructure/welcome.html>
- [N8] Transit Gateway VPC attachment: <https://docs.aws.amazon.com/vpc/latest/tgw/tgw-vpc-attachments.html>
- [N9] Thiết kế Transit Gateway: <https://docs.aws.amazon.com/vpc/latest/tgw/tgw-best-design-practices.html>
- [N10] VPC peering, giới hạn (không bắc cầu, không đi qua gateway của VPC bên kia, không trùng dải):
  <https://docs.aws.amazon.com/vpc/latest/peering/vpc-peering-basics.html>
- [N11] Route 53 Profiles: <https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/profiles.html>
- [N12] Gắn private hosted zone với VPC của account khác:
  <https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/hosted-zone-private-associate-vpcs-different-accounts.html>
- [N13] SSM Agent cài sẵn trên AMI:
  <https://docs.aws.amazon.com/systems-manager/latest/userguide/ami-preinstalled-agent.html>
- [N14] Điều kiện của Session Manager (HTTPS ra endpoint, hay endpoint interface):
  <https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-prerequisites.html>
- [N15] SCP gắn root áp lên mọi OU và account bên dưới:
  <https://docs.aws.amazon.com/organizations/latest/userguide/orgs_manage_policies_scps_evaluation.html>
- [N16] GuardDuty, tự bật cho account của org (`ALL` gồm account mới):
  <https://docs.aws.amazon.com/guardduty/latest/ug/set-guardduty-auto-enable-preferences.html>
- [N17] Security Hub CSPM, configuration policy gắn root được account mới thừa hưởng:
  <https://docs.aws.amazon.com/securityhub/latest/userguide/configuration-policies-overview.html>
- [N18] `CreateNetworkInsightsPath` (giao thức `tcp | udp`, tài nguyên account khác ghi bằng ARN):
  <https://docs.aws.amazon.com/AWSEC2/latest/APIReference/API_CreateNetworkInsightsPath.html>
- [N19] Trang giá Route 53 (Profiles tính theo account cho tới 100 association, ví dụ tính cho account chủ Profile; zone
  xoá trong 12 giờ không tính): <https://aws.amazon.com/route53/pricing/>
- [N20] Trang giá GuardDuty (dùng thử 30 ngày): <https://aws.amazon.com/guardduty/pricing/>
- [N21] Session Manager plugin cho AWS CLI:
  <https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html>
- [N22] `describe-instance-type-offerings`:
  <https://docs.aws.amazon.com/cli/latest/reference/ec2/describe-instance-type-offerings.html>
- [N23] Đóng account thành viên:
  <https://docs.aws.amazon.com/organizations/latest/userguide/orgs_manage_accounts_close.html>,
  <https://docs.aws.amazon.com/accounts/latest/reference/manage-acct-closing.html>
- [N24] Exam guide AWS Certified Solutions Architect – Professional (SAP-C03):
  <https://docs.aws.amazon.com/aws-certification/latest/solutions-architect-professional-03/solutions-architect-professional-03.html>
- [N25] AWS Cloud WAN: <https://docs.aws.amazon.com/network-manager/latest/cloudwan/what-is-cloudwan.html>
- [N26] Định tuyến tĩnh và động của Site-to-Site VPN (khuyên BGP để chuyển tunnel):
  <https://docs.aws.amazon.com/vpn/latest/s2svpn/vpn-static-dynamic.html>
- [N27] Attachment VPN của Transit Gateway (VPN tĩnh cần route tĩnh trong route table):
  <https://docs.aws.amazon.com/vpc/latest/tgw/tgw-vpn-attachments.html>
- [N28] Customer gateway sau NAT (UDP 500, 4500 khi NAT traversal) và luật tường lửa:
  <https://docs.aws.amazon.com/vpn/latest/s2svpn/cgw-options.html>,
  <https://docs.aws.amazon.com/vpn/latest/s2svpn/FirewallRules.html>
- [N29] PSK của Site-to-Site VPN trong Secrets Manager; service-linked role `AWSServiceRoleForVPCS2SVPN` quản secret
  tên `s2svpn!…`: <https://docs.aws.amazon.com/vpn/latest/s2svpn/enhanced-security.html>,
  <https://docs.aws.amazon.com/vpn/latest/s2svpn/enhanced-security-storage.html>,
  <https://docs.aws.amazon.com/vpn/latest/s2svpn/using-service-linked-roles.html>,
  <https://docs.aws.amazon.com/aws-managed-policy/latest/reference/AWSVPCS2SVpnServiceRolePolicy.html>
- [N30] Tuỳ chọn tunnel (mặc định IKEv1 và IKEv2, vòng đời phase 1 900–28 800 giây, phase 2 900–3 600 giây):
  <https://docs.aws.amazon.com/vpn/latest/s2svpn/tunnel-configure.html>
- [N31] Giá trị của Resolver endpoint (tối thiểu hai địa chỉ, khuyên hai AZ):
  <https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/resolver-forwarding-inbound-queries-values.html>
- [N32] Quota của Route 53 (Resolver endpoint, rule, Profiles):
  <https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/DNSLimitations.html>
- [N33] Endpoint service: cho phép principal và chấp nhận kết nối, AZ ID, xác minh private DNS name:
  <https://docs.aws.amazon.com/vpc/latest/privatelink/configure-endpoint-service.html>,
  <https://docs.aws.amazon.com/vpc/latest/privatelink/create-endpoint-service.html>,
  <https://docs.aws.amazon.com/vpc/latest/privatelink/manage-dns-names.html>
- [N34] Gói RPM của Amazon Linux 2023 (`libreswan` 4.12, `bind` 9.18, `aarch64`):
  <https://docs.aws.amazon.com/linux/al2023/release-notes/all-packages-AL2023.12.html>
- [N35] NAT instance tắt source/destination check:
  <https://docs.aws.amazon.com/vpc/latest/userguide/work-with-nat-instances.html>
- [N36] Trang giá Secrets Manager (secret lưu dưới một tháng tính theo giờ):
  <https://aws.amazon.com/secrets-manager/pricing/>
- [N37] Trang giá Site-to-Site VPN (dữ liệu ra tính theo giá data transfer của EC2): <https://aws.amazon.com/vpn/pricing/>
- [N38] Whitepaper multi-VPC, mục VPN (khuyên gom VPN về Transit Gateway):
  <https://docs.aws.amazon.com/whitepapers/latest/building-scalable-secure-multi-vpc-network-infrastructure/vpn.html>
- [N39] Whitepaper multi-VPC, mục DNS (Resolver endpoint tập trung, share rule qua RAM, Resolver `.2` không tới được từ
  on-prem):
  <https://docs.aws.amazon.com/whitepapers/latest/building-scalable-secure-multi-vpc-network-infrastructure/dns.html>
- [N40] Whitepaper multi-VPC, mục AWS PrivateLink:
  <https://docs.aws.amazon.com/whitepapers/latest/building-scalable-secure-multi-vpc-network-infrastructure/aws-privatelink.html>
- [N41] Whitepaper multi-VPC, mục Amazon VPC Lattice:
  <https://docs.aws.amazon.com/whitepapers/latest/building-scalable-secure-multi-vpc-network-infrastructure/vpc-lattice.html>
- [N42] Quota của PrivateLink: <https://docs.aws.amazon.com/vpc/latest/privatelink/vpc-limits-endpoints.html>
- [N43] Quota instance của EC2 (`Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances` mặc định 5 vCPU):
  <https://docs.aws.amazon.com/ec2/latest/instancetypes/ec2-instance-quotas.html>
- [N44] Quota của Amazon VPC (`VPCs per Region` 5, `Elastic IP addresses per Region` 5):
  <https://docs.aws.amazon.com/vpc/latest/userguide/amazon-vpc-limits.html>
- [N45] Quota của Transit Gateway (`Transit gateways per account` 5):
  <https://docs.aws.amazon.com/vpc/latest/tgw/transit-gateway-quotas.html>
- [N46] Quota của Site-to-Site VPN (customer gateway, VPN connection mỗi region 50):
  <https://docs.aws.amazon.com/vpn/latest/s2svpn/vpn-limits.html>
- [N47] Root access tập trung ("New accounts you create in AWS Organizations have no root user credentials by default"):
  <https://docs.aws.amazon.com/IAM/latest/UserGuide/id_root-enable-root-access.html>
- [P1] AWS Price List `AmazonVPC`, `ap-southeast-1` (phát hành 2026-11-05):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonVPC/current/ap-southeast-1/index.json>
- [P2] AWS Price List `AmazonEC2`, `ap-southeast-1` (phát hành 2026-11-14; NAT Gateway, `t4g.nano`, gp3):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonEC2/current/ap-southeast-1/index.csv>
- [P3] AWS Price List `AmazonRoute53`, `ap-southeast-1` (phát hành 2026-11-14; `APS1-DNS-ProfileBasePackage`,
  `APS1-ResolverNetworkInterface`, `APS1-DNS-Queries`):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonRoute53/current/ap-southeast-1/index.json>
- [P4] AWS Price List `AmazonRoute53`, toàn cầu (phát hành 2026-11-14; `HostedZone`):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonRoute53/current/index.json>
- [P5] AWS Price List `AmazonGuardDuty` (phát hành 2026-10-30):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonGuardDuty/current/ap-southeast-1/index.json>,
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonGuardDuty/current/us-east-1/index.json>
- [P6] AWS Price List `AWSSecurityHub`, `ap-southeast-1` (phát hành 2026-11-08; `APS1-PaidComplianceCheck`,
  `APS1-FreeComplianceCheck`):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSSecurityHub/current/ap-southeast-1/index.json>
- [P7] AWS Price List `AWSConfig`, `ap-southeast-1` (phát hành 2026-11-08):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSConfig/current/ap-southeast-1/index.json>
- [P8] AWS Price List `AWSELB`, `ap-southeast-1` (phát hành 2026-11-11; `APS1-LoadBalancerUsage`, `APS1-LCUUsage`):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSELB/current/ap-southeast-1/index.json>
- [P9] AWS Price List `AWSSecretsManager`, `ap-southeast-1` (phát hành 2026-11-11; `APS1-AWSSecretsManager-Secret`):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSSecretsManager/current/ap-southeast-1/index.json>

[sc-state]: ../docs/session-checks.md#trạng-thái-account-trước-buổi
[sc-types]: ../docs/session-checks.md#kiểm-loại-instance-và-version
[sc-plugin]: ../docs/session-checks.md#plugin-session-manager
[sc-mark]: ../docs/session-checks.md#mốc-thời-gian-của-buổi
[sc-cap]: ../docs/session-checks.md#trần-giờ-và-mốc-gỡ
[sc-sweep]: ../docs/session-checks.md#quét-sót-cuối-buổi
[sc-cost]: ../docs/session-checks.md#đo-phí-thật
[sc-hidden]: ../docs/session-checks.md#phí-ẩn-của-nền-tổ-chức
[teardown-p2]: https://github.com/anhnvcoder/svp-infra/blob/main/docs/runbooks/lab-teardown.md#phần-2-đóng-năm-account-thành-viên
