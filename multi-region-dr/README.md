# Lab `multi-region-dr`: pilot light tầng dữ liệu của svp ở region thứ hai

Bài dựng tầng dữ liệu của svp (PostgreSQL trên RDS, bucket media) ở `ap-southeast-1` cùng bản chờ ở `us-east-1`, mô
phỏng mất region chính rồi đo RTO, RPO của hai đường khôi phục: read replica chéo region (pilot light) và automated
backup sao sang region khác (backup và restore). Số đo trả lời svp tốn bao nhiêu và chờ bao lâu nếu phải sống sót mất
region. Bảng bốn chiến lược DR ở quy mô svp nằm ở [`docs/dr-strategies.md`](docs/dr-strategies.md).

| | |
| --- | --- |
| Dựng | RDS PostgreSQL chính, read replica và backup đã sao ở region kia, CRR media, secret nhiều region, tên `db` failover |
| Trả lời | Mất `ap-southeast-1`: RTO, RPO của pilot light so với backup và restore; CRR mất bao lâu |
| Phí | ~0,080 USD mỗi giờ khi đang dựng; ~1,0 USD mỗi buổi 3 giờ, gồm chuyển dữ liệu chéo region và phần GuardDuty ([Chi phí](#chi-phí)) |
| Thời gian | Ước tính, chưa đo: dựng 30–45 phút, đo ~1,5 giờ, gỡ và quét ~30 phút; failback tuỳ chọn ~1 giờ ([Chạy buổi](#chạy-buổi)) |
| Trần giờ | 4 giờ 15 phút từ mốc `session-start` (45 + 90 + 30 = 165 phút × 1,5 = 247,5, làm tròn lên 255); **mốc gỡ** 225 phút: tới đó thì sang [Dọn dẹp](#dọn-dẹp) dù phép đo chưa xong; failback chỉ bắt đầu khi chưa qua phút 165 ([Trần giờ và mốc gỡ][sc-cap]) |

## Câu hỏi

- Mất cả `ap-southeast-1`, tầng dữ liệu của svp phục vụ lại ở `us-east-1` sau bao lâu (RTO) và mất bao nhiêu dữ liệu
  (RPO), khi khôi phục bằng read replica chéo region so với restore từ automated backup đã sao sang region kia? Media
  sang region kia mất bao lâu?
- svp đang quyết: [ADR-0067](https://github.com/anhnvcoder/svp-backend/blob/main/docs/adr/0067-backup-dr.md) §2, §12 để
  mất region ngoài phạm vi. Backup chỉ ở `ap-southeast-1` (bản copy chéo account cùng region); mất region là mất dữ liệu
  từ lần backup cuối, env dựng lại trống từ IaC.
  [Phụ lục §12](https://github.com/anhnvcoder/svp-backend/blob/main/docs/adr/appendix/0067-backup-dr.md#12-dr-đa-region-và-chi-phí)
  ước pilot light "hàng chục tới hàng trăm" USD mỗi tháng, chưa đo.
- Số đo của bài là đầu vào để quyết lại §12 khi svp cần sống sót mất region; kết luận ghi vào ADR mới của `svp-backend`
  sau buổi chạy.

## Thiết kế

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../docs/diagrams/multi-region-dr/overview-dark.svg">
  <img src="../docs/diagrams/multi-region-dr/overview.svg"
    alt="Mất ap-southeast-1, tầng dữ liệu nào chờ sẵn ở us-east-1 và tên db chuyển sang nó bằng gì?">
</picture>

Mũi tên liền là dữ liệu đi, mũi tên đứt là điều khiển (phân giải tên, công tắc). Mỗi bastion chạy `scripts/heartbeat.sh`:
mỗi giây phân giải CNAME `db.svp-lab-dr.internal`, nối TLS `verify-full` tới host RDS mà CNAME trỏ (chứng chỉ RDS mang
tên endpoint instance [N11]) và ghi một dòng `heartbeat` mang giờ của chính máy đó. Bastion ở `ap-southeast-1` ghi
`side = primary`, bastion ở `us-east-1` ghi `side = dr`. `scripts/drill.sh` trên máy người học điều khiển cả hai qua SSM
Run Command; `svp-lab-dr-pitr` (restore của đường (b)) và `svp-lab-dr-fb` (failback) do drill và người học tạo ngoài
Terraform.

Chọn gì, phương án khác, trạng thái ngành:

- **Đường (a), pilot light:** read replica chéo region của RDS, promote khi mất region. Phương án khác: Aurora Global
  Database (đổi engine, xem [`docs/dr-strategies.md`](docs/dr-strategies.md)); AWS Backup copy sang region thứ hai.
  Hiện hành [N1], [N22].
- **Đường (b), backup và restore:** sao chép automated backup chéo region của RDS, restore PITR ở `us-east-1`. Phương án
  khác: AWS Backup copy (phương án của ADR-0067 phụ lục §12). Hiện hành; `ap-southeast-1` → `us-east-1` là cặp được hỗ
  trợ [N5], [N6].
- **Media:** S3 Cross-Region Replication, Replication Time Control tắt. Phương án khác: RTC bật; S3 Batch Replication cho
  object có trước rule [N18]. Hiện hành [N18], [N19].
- **Tên database, failover:** zone private Route 53, cặp bản ghi failover, health check theo CloudWatch alarm làm công
  tắc. Phương án khác: ARC routing control; ARC Region switch; sửa bản ghi bằng tay. Hiện hành [N13], [N24]; readiness
  check của ARC ngừng nhận khách mới từ 2026-04-30 [P12].
- **Mật khẩu:** secret Secrets Manager nhiều region (replica ở `us-east-1`), ghi bằng thuộc tính write-only. Phương án
  khác: hai secret riêng, mỗi region một. Hiện hành [N21].
- **Đường SSM của bastion:** subnet public, IP công khai, không luật vào. Phương án khác: NAT Gateway; interface endpoint
  `ssm`, `ssmmessages`, `ec2messages` [N27] và `secretsmanager`. Rẻ nhất theo bảng ở mục [Chi phí](#chi-phí).

Lý do các lựa chọn:

- **Công tắc failover là quyết định có chủ đích.** Replica chưa promote chỉ đọc, nên đổi DNS trước khi promote xong chỉ
  đưa client tới lỗi ghi. Whitepaper DR của AWS khuyên tự động hoá các bước nhưng dè dặt với failover tự kích hoạt theo
  health check hay alarm [N22]. `drill.sh` promote replica, chờ instance độc lập, rồi ghi `FailoverRequested = 1`; giá
  trị đó vượt ngưỡng của alarm `svp-lab-dr-failover`, health check của bản ghi PRIMARY thành không khoẻ và Route 53 trả
  bản ghi SECONDARY. Alarm nằm ở `us-east-1`, region còn sống.
- **Health check theo alarm, không gọi endpoint.** Health checker của Route 53 ở ngoài VPC; với zone private, AWS hướng
  dẫn dùng metric, alarm và health check theo alarm [N13]. Route 53 chỉ nhận alarm độ phân giải chuẩn, statistic thường,
  không "M out of N", không metric math, cùng account [N14]: alarm của bài dùng `Maximum`, chu kỳ 60 s, một datapoint.
  Route 53 không đợi alarm sang `ALARM`: health check xét chính luồng dữ liệu mà alarm theo dõi, theo tiêu chí của
  alarm [N14], nên có thể không khoẻ trước khi alarm đổi trạng thái. Drill ngừng ghi metric thì luồng thiếu dữ liệu;
  công tắc giữ nguyên nhờ `LastKnownStatus`: health check lấy trạng thái của lần cuối CloudWatch đủ dữ liệu (health
  check mới chưa có trạng thái thì coi là khoẻ) [N15]. `treat_missing_data = ignore` [N17] giữ trạng thái của chính
  alarm trên CloudWatch, cho khớp với health check.
- **Mô phỏng mất region.** RDS không dừng được instance có replica hay là replica [N4], nên `drill.sh failover` thu hồi
  luật vào 5432 của security group `svp-lab-dr-primary-db` (bastion chính không nối mới được) tại T0. Khác mất region
  thật: luồng sao chép vẫn chạy tới lúc promote, CloudWatch, S3, Secrets Manager của `ap-southeast-1` vẫn sống. Vì thế
  RPO đo được của đường (a) là cận dưới; script in thêm `ReplicaLag` lớn nhất trong 5 phút trước T0, phần dữ liệu mà mất
  region thật có thể mất. Đường (b) restore tới thời điểm khôi phục muộn nhất (`--use-latest-restorable-time`) đọc ngay
  sau T0, đúng thứ một sự cố thật để lại. Promote là một chiều: replica thành instance độc lập, không làm replica lại
  được [N3].
- **Khoá KMS do AWS quản lý.** Storage RDS dùng `aws/rds` của mỗi region; RDS bắt buộc chỉ định khoá của region đích cho
  replica mã hoá chéo region [N2]; backup sao sang dùng cùng khoá đó (`KmsKeyId` là khoá của region đích [N5]). Root đọc
  `alias/aws/rds` ở `us-east-1` bằng `DescribeKey`, KMS gắn alias định sẵn với khoá AWS managed [N12]. Bucket dùng
  SSE-S3, secret dùng `aws/secretsmanager` của mỗi region [N21]. Không dịch vụ nào bắt buộc CMK.
- **TLS.** PostgreSQL 15 trở lên trên RDS mặc định `rds.force_ssl = 1` [N10], nên bài dùng parameter group mặc định;
  bastion kiểm chứng chỉ server bằng bundle toàn cầu của RDS [N11].
- **Mạng.** Mỗi VPC một subnet public cho bastion và hai subnet database ở hai AZ, vì subnet group của RDS cần ít nhất
  hai AZ [N26]; subnet database có route table riêng không route nào ra ngoài VPC. Zone private gắn VPC của cả hai
  region cùng account [N16].
- **Sao chép media.** CRR cần versioning ở cả hai bucket, role cho S3 với quyền theo hướng dẫn của S3 [N18], [N20]; bài
  sao chép cả delete marker (hai bucket giữ mọi version nên object bị xoá vẫn lấy lại được). RTC tắt: phép đo tự đo thời
  gian CRR bằng cách hỏi bucket đích mỗi giây, nên không cần metric của RTC; RTC cam kết 99,9 % object trong 15 phút
  [N19] và tính thêm $0,015 mỗi GB [P5].
- **Qua rào của tổ chức.** RCP `data-perimeter` của tổ chức ([`org-policies`][infra-org]) chặn S3, KMS, Secrets Manager,
  STS của account thành viên khi principal ngoài tổ chức, khi dịch vụ gọi thay một account ngoài tổ chức, hay khi không
  TLS. CRR qua được: S3 nhận role `svp-lab-dr-media-replication` với tư cách principal dịch vụ, mà `EnforceOrgIdentities`
  bỏ qua; `EnforceConfusedDeputyProtection` chỉ chặn khi request có `aws:SourceAccount` mà `aws:SourceOrgID` khác tổ
  chức, và AWS điền `aws:SourceOrgID` cho account thành viên [N33]; rồi S3 đọc nguồn, ghi đích bằng phiên của role đó,
  một principal trong tổ chức. Bastion đọc secret bằng role của nó qua HTTPS. Replica, backup sao chéo region dùng khoá
  `aws/rds`, mà RCP không áp lên khoá AWS managed; RDS không thuộc RCP [N32]. Test `crr` ghim trust và ba statement của
  role, test `bastion` ghim quyền đọc đúng một secret. Rủi ro còn lại chỉ lộ khi chạy: S3 báo `FAILED` cho object
  probe (bảng [Lỗi apply đã biết](#lỗi-apply-đã-biết)).
- **Plan lần hai không đổi gì.** Code viết thuộc tính theo dạng AWS lưu: `engine_version = "17"` là tiền tố mà provider
  so với bản AWS chọn [N34]; policy viết bằng `jsonencode`, provider so theo nghĩa JSON. Drift đã biết: AMI mới của
  Amazon Linux 2023 ra giữa hai plan làm `aws_instance` của bastion `must be replaced`, vì AMI đọc từ tham số SSM
  `al2023-ami-kernel-default-arm64` mỗi lần plan. Mọi drift khác là lỗi code (bước 4 của [Chạy buổi](#chạy-buổi)).

Đổi mật khẩu master: tăng `password_version` rồi plan, apply theo bước 2, 3 của [Chạy buổi](#chạy-buổi). Terraform ghi
giá trị mới vào instance chính và secret (replica của secret tự đồng bộ, read replica theo instance nguồn); `heartbeat.sh`
đọc secret ở mỗi lần chạy nên lần `drill.sh start` sau dùng giá trị mới, writer đang chạy phải `start` lại.

## Đo gì

T0 là mốc `drill.sh` in khi bắt đầu mô phỏng mất region. Mỗi số đo: định nghĩa, cách đo, mong đợi. Nơi ghi: bước 7–9
của [Chạy buổi](#chạy-buổi) chép output của `drill.sh` vào `measure.txt` của thư mục buổi (`tee -a`); mỗi dòng số có
nhãn, đơn vị giây và giờ UTC trên chính dòng đó hay ở dòng `T0` cùng lượt. Giờ của các pha (dựng, đo, gỡ, failback)
nằm ở `timeline.tsv` ([Mốc thời gian của buổi][sc-mark]). Hai file đó là phụ lục số đo của ADR kết luận.

- **RTO pilot light:** từ T0 tới dòng `side = dr` đầu tiên ghi thành công vào `svp-lab-dr-replica` đã promote, qua CNAME
  `db.svp-lab-dr.internal` với `connect_timeout=2` (độ phân giải của RTO); gồm cả TTL của bản ghi.
  - Cách đo: dòng `RTO pilot-light` của `drill.sh failover`.
  - Mong đợi: promote "có thể mất vài phút hay lâu hơn" [N3], cộng chu kỳ alarm 60 s và TTL 10 s; pilot light điển hình:
    RTO hàng chục phút [N23].
- **RPO pilot light:** T0 trừ giờ client của dòng `side = primary` mới nhất có trong `svp-lab-dr-replica` sau khi promote.
  - Cách đo: dòng `RPO pilot-light`.
  - Mong đợi: vài giây trong mô phỏng (cận dưới); mất region thật: tới `ReplicaLag` lúc T0; pilot light điển hình: RPO
    phút [N23].
- **`ReplicaLag`:** metric `AWS/RDS` `ReplicaLag` của `svp-lab-dr-replica`.
  - Cách đo: `drill.sh lag` (15 phút), dòng `ReplicaLag` của `drill.sh failover` (5 phút trước T0).
  - Mong đợi: replica khác region trễ hơn replica cùng region [N1]; AWS không công bố số: đo.
- **RTO backup và restore:** từ T0 tới dòng `side = dr` đầu tiên trong `svp-lab-dr-pitr` (restore PITR từ backup đã sao),
  sau khi `drill.sh` trỏ bản ghi SECONDARY sang nó.
  - Cách đo: dòng `RTO backup-restore`.
  - Mong đợi: dài hơn pilot light (dựng instance mới); backup và restore điển hình: RTO tới 24 giờ [N23].
- **RPO backup và restore:** T0 trừ giờ client của dòng `side = primary` mới nhất trong `svp-lab-dr-pitr`.
  - Cách đo: dòng `RPO backup-restore`.
  - Mong đợi: phút: RDS đẩy log giao dịch lên S3 mỗi năm phút [N9], cộng độ trễ sao chéo region (AWS không công bố).
- **Thời gian CRR:** từ lúc `put-object` một object 1 MiB vào bucket nguồn tới lúc `head-object` ở bucket đích thành
  công, hỏi mỗi giây.
  - Cách đo: `drill.sh crr 5`.
  - Mong đợi: không RTC thì AWS không cam kết; tham chiếu RTC: 99,9 % trong 15 phút [N19].
- **Failback (tuỳ chọn):** phút dựng replica chiều ngược và phút promote nó.
  - Cách đo: mốc `fb-create`, `fb-available`, `fb-promoted` của [Failback](#failback-tuỳ-chọn) trong `timeline.tsv`.
  - Mong đợi: cùng cỡ với lúc dựng replica ở bước 3 của [Chạy buổi](#chạy-buổi); AWS không công bố số.

Sai số: T0 lấy đồng hồ máy người học, dòng heartbeat lấy đồng hồ của hai bastion, độ phân giải 1 giây; RTO, RPO lệch
thêm bằng độ lệch giữa các đồng hồ đó. Độ lệch của máy kiểm ở [Điều kiện trước](#điều-kiện-trước) bằng
`sntp time.aws.com` (máy chủ NTP công khai của Amazon Time Sync [N28]).

## Tài nguyên

| Root | Việc | Tạo gì trên account trống |
| --- | --- | --- |
| `multi-region-dr/terraform` | Cả bài, hai region: mạng, bastion, RDS, backup sao, secret, bucket, CRR, DNS | [Inventory][inv-root] |

Plan đầu trên account trống hứa đúng dòng `Plan:` ở mục root đó; trang inventory chia số theo phần và theo loại tài
nguyên, kèm sơ đồ.

[inv-root]: docs/inventory.md#multi-region-drterraform

## Chi phí

Đơn giá on-demand, USD, đúng region của tài nguyên, đọc 2026-11-17 từ file Price List bulk công khai (cột URL) và trang
giá; dòng GuardDuty đọc 2026-12-02. Free Tier không tính (50 health check đầu cho endpoint AWS miễn phí [P9]; bảng vẫn
tính giá). Buổi tính 3 giờ, ước tính chưa đo: dựng 30–45 phút (RDS chính rồi replica chéo region, tuần tự), đo ~1,5 giờ
(chờ 15 phút sau bước 6 của [Chạy buổi](#chạy-buổi), `drill.sh failover` chờ tối đa 1 giờ), gỡ ~30 phút; failback tuỳ
chọn thêm ~1 giờ. Buổi kéo tới trần giờ thì phần chạy cả buổi tính theo số giờ thật.

| Tài nguyên | Đơn vị | Đơn giá | URL | Ngày đọc |
| --- | --- | --- | --- | --- |
| RDS PostgreSQL `db.t4g.micro` Single-AZ, `ap-southeast-1` | giờ | 0,025 | [P1] | 2026-11-17 |
| RDS PostgreSQL `db.t4g.micro` Single-AZ, `us-east-1` | giờ | 0,016 | [P2] | 2026-11-17 |
| RDS gp3, `ap-southeast-1` / `us-east-1` | GB-tháng | 0,138 / 0,115 | [P1], [P2] | 2026-11-17 |
| Backup RDS vượt phần miễn phí (gồm backup đã sao), hai region | GB-tháng | 0,095 | [P1], [P2] | 2026-11-17 |
| EC2 `t4g.micro`, `ap-southeast-1` / `us-east-1` | giờ | 0,0106 / 0,0084 | [P3], [P4] | 2026-11-17 |
| EBS gp3, `ap-southeast-1` / `us-east-1` | GB-tháng | 0,096 / 0,08 | [P3], [P4] | 2026-11-17 |
| IPv4 công khai đang dùng, mỗi region | giờ | 0,005 | [P6] | 2026-11-17 |
| Chuyển dữ liệu `ap-southeast-1` → `us-east-1` (replica, backup sao, CRR) | GB | 0,09 | [P7] | 2026-11-17 |
| S3 Standard, `ap-southeast-1` / `us-east-1` | GB-tháng | 0,025 / 0,023 | [P5] | 2026-11-17 |
| S3 PUT, mỗi region | 1.000 request | 0,005 | [P5] | 2026-11-17 |
| S3 RTC (không bật, để so) | GB | 0,015 | [P5] | 2026-11-17 |
| Secret Secrets Manager (replica tính như một secret: trang giá không nói riêng) | secret-tháng, theo giờ | 0,40 | [P8] | 2026-11-17 |
| Hosted zone Route 53 (xoá trong 12 giờ thì không tính) | zone-tháng | 0,50 | [P9] | 2026-11-17 |
| Health check Route 53 cho endpoint AWS (gồm loại theo alarm), tính theo phần tháng | health check-tháng | 0,50 | [P9] | 2026-11-17 |
| CloudWatch alarm độ phân giải chuẩn, `us-east-1` | alarm-tháng | 0,10 | [P10] | 2026-11-17 |
| CloudWatch metric tuỳ chỉnh `FailoverRequested` | metric-tháng | 0,30 | [P10] | 2026-11-17 |
| CloudWatch API (`PutMetricData`, `GetMetricStatistics`) | 1.000 request | 0,01 | [P10] | 2026-11-17 |
| GuardDuty RDS Protection, sự kiện đăng nhập, `ap-southeast-1` / `us-east-1` | vCPU-tháng | 1,22 / 1,00 | [P13] | 2026-12-02 |
| GuardDuty, sự kiện CloudTrail phân tích, `ap-southeast-1` / `us-east-1` | 1 triệu event | 4,60 / 4,00 | [P13] | 2026-12-02 |
| GuardDuty, VPC Flow Logs và DNS log phân tích (500 GB đầu mỗi tháng), `ap-southeast-1` / `us-east-1` | GB | 1,15 / 1,00 | [P13] | 2026-12-02 |
| GuardDuty S3 Protection, sự kiện dữ liệu S3 (500 triệu đầu mỗi tháng), `ap-southeast-1` / `us-east-1` | 1 triệu event | 1,16 / 0,80 | [P13] | 2026-12-02 |
| NAT Gateway, `ap-southeast-1` / `us-east-1` (không dựng, để so) | giờ | 0,059 / 0,045 | [P3], [P11] | 2026-11-17 |
| Interface endpoint mỗi AZ, `ap-southeast-1` / `us-east-1` (không dựng, để so) | giờ | 0,013 / 0,01 | [P6] | 2026-11-17 |

Mỗi giờ khi mọi thứ chạy:

| Khoản | Cách tính | USD mỗi giờ |
| --- | --- | --- |
| RDS chính và replica | 0,025 + 0,016 | 0,041 |
| gp3 20 GB của hai instance | 20 × (0,138 + 0,115) / 730 | 0,0069 |
| Hai bastion | 0,0106 + 0,0084 | 0,019 |
| EBS gp3 8 GB của hai bastion | 8 × (0,096 + 0,08) / 730 | 0,0019 |
| Hai IPv4 công khai | 2 × 0,005 | 0,01 |
| Secret và replica | 2 × 0,40 / 730 | 0,0011 |
| **Cộng mỗi giờ** | | **~0,080** |

Mỗi buổi 3 giờ:

| Khoản | Cách tính | USD |
| --- | --- | --- |
| Tài nguyên chạy cả buổi | 3 × 0,080 | 0,24 |
| `svp-lab-dr-pitr` khoảng 1 giờ (RDS và gp3) | 0,016 + 20 × 0,115 / 730 | 0,019 |
| `svp-lab-dr-fb` của failback khoảng 1 giờ (tuỳ chọn) | 0,025 + 20 × 0,138 / 730 | 0,029 |
| Chuyển dữ liệu chéo region, ước tới 2 GB (snapshot đầu của replica và của backup sao, WAL, probe CRR) | 2 × 0,09 | 0,18 |
| Alarm, metric tuỳ chỉnh (trần: cả tháng, không giả định chia theo giờ) | 0,10 + 0,30 | ≤ 0,40 |
| Health check 3 giờ | 0,50 × 3 / 730 | 0,002 |
| Hosted zone xoá trong 12 giờ | 0 | 0 |
| API CloudWatch, PUT S3, backup lưu vài giờ | dưới 1.000 request mỗi loại; dưới 1 GB × 3 giờ | < 0,01 |
| GuardDuty | RDS (2 vCPU × 3 giờ × 1,22 cho chính, × 1,00 cho replica; 2 vCPU × 1 giờ cho `pitr` và `fb`) / 730 ≈ 0,024; giả định tới 10.000 sự kiện CloudTrail (apply, gỡ, vòng hỏi của `drill.sh`) × 4,60 / 10⁶ ≈ 0,05; dưới 50 MB DNS log và flow log × 1,15 / GB ≈ 0,06; dưới 1.000 sự kiện S3 | < 0,15 |
| **Cộng mỗi buổi** | | **~1,0** |

So đường SSM, cộng hai region: hai IPv4 công khai 0,01 USD mỗi giờ; một NAT Gateway mỗi region 0,104; bốn interface
endpoint mỗi region (một AZ) 0,092. Khoản lớn nhất của buổi là chuyển dữ liệu chéo region và trần của metric, alarm.

Dòng GuardDuty là phí ẩn của nền tổ chức ([Phí ẩn của nền tổ chức][sc-hidden]): GuardDuty bật mọi gói bảo vệ cho account
thành viên, ở cả hai region. RDS Protection tính theo vCPU của mọi instance RDS for PostgreSQL mà nó theo dõi sự kiện
đăng nhập [N35], gồm `svp-lab-dr-pitr`, `svp-lab-dr-fb`; S3 Protection tính theo sự kiện dữ liệu của hai bucket; DNS log
và flow log tăng theo heartbeat, vì mỗi bastion phân giải tên và mở một kết nối mỗi giây. Bastion không tính theo vCPU:
tổ chức không để GuardDuty tự cài agent Runtime Monitoring lên EC2. Mỗi region có 30 ngày dùng thử từ lần GuardDuty bật
đầu tiên ở đó [N36]: buổi trong thời gian đó không có dòng này trên Cost Explorer.

## Điều kiện trước

Mỗi mục kiểm được trước khi mở buổi; khuôn chung và lý do ở [Kiểm buổi của lab SAP](../docs/session-checks.md). Lệnh
chỉ đọc; mọi lệnh chạy từ gốc repo `svp-labs`.

- [ ] **Trên máy:** AWS CLI v2, `jq`, Terraform 1.15, `sntp` (có sẵn trên macOS).
- [ ] **Mã nguồn:** gốc repo `svp-labs` trên `main`, sau khi PR của bài đã merge.
- [ ] **Profile** `anhnv-stg` (account `svp-stg`) đã ghi như trang
  [thiết lập account của `svp-infra`](https://github.com/anhnvcoder/svp-infra/blob/main/docs/runbooks/accounts-setup.md); đăng nhập SSO một
  lần cho mọi profile cùng phiên:

  ```sh
  AWS_PROFILE=anhnv-sso aws sso login --no-cli-pager --region us-east-1
  ```

- [ ] **Biến account:** `SVP_AWS_STG_ACCOUNT_ID` (12 số của account `svp-stg`) export trong terminal, không ghi vào file
  nào. Script của bài (`drill.sh`, `sweep.sh`) đọc nó để kiểm account. Tổ chức chỉ cho account thành viên dùng hai region
  của bài, `ap-southeast-1` và `us-east-1`.
- [ ] **Trạng thái account** ([Trạng thái account trước buổi][sc-state]), trước khi tạo thư mục buổi. Không buổi nào
  khác trong ngày UTC hôm nay, ở repo này và ở bản clone `svp-infra` (ở đây là `../infra`; clone ở chỗ khác thì đổi
  đường dẫn):

  ```sh
  find .session -maxdepth 1 -name "*-$(date -u +%Y%m%d)T*"
  (cd ../infra && find .session -maxdepth 1 -name "$(date -u +%Y%m%d)T*")
  ```

  - **Mong đợi:** không dòng nào (hay `No such file or directory`). Có dòng: account đã có buổi hôm nay, dời buổi sang
    ngày UTC khác (Cost Explorer không tách được phí của hai buổi).

  Account `svp-stg` sạch ở cả hai region: sweep của đường chính, với biến account đã export theo
  [Mở terminal](https://github.com/anhnvcoder/svp-infra/blob/main/docs/runbooks/session-stg.md#mở-terminal), rồi sweep
  của bài. Sweep của đường chính đọc trọn region nhà `ap-southeast-1`, còn ở `us-east-1` chỉ đọc vài loại (IAM,
  alarm, log group, khoá KMS, chứng chỉ ACM); RDS, VPC, EC2, secret, zone private và health check ở `us-east-1` chỉ
  sweep của bài đọc.

  ```sh
  (cd ../infra && aws/scripts/sweep.sh stg)
  SVP_AWS_STG_ACCOUNT_ID=$SVP_AWS_STG_ACCOUNT_ID multi-region-dr/scripts/sweep.sh
  ```

  - **Mong đợi:** cả hai exit 0; dòng `kept` của lượt đầu là phần đường chính giữ giữa các buổi; lượt sau in
    `sweep: nothing left`. Còn tài nguyên khác: không mở buổi, dọn trước theo lệnh sweep in ra.
  - **Dán lại** dòng cuối của mỗi lượt.

- [ ] **Quota.** Bài tạo một VPC và chạy một bastion `t4g.micro` (2 vCPU) ở mỗi region. Lệnh đọc, cho mỗi region, quota
  `VPCs per Region` (mặc định 5 [N37]) cùng số VPC đang có, rồi quota vCPU
  `Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances` mà `t4g` thuộc về (mặc định 5 [N38]). Khuôn tìm
  mã quota theo tên rồi đọc mức đang áp, như [Trạng thái account trước buổi][sc-state]. Instance RDS (bài dùng tới hai
  mỗi region), health check, zone private: bài dùng vài đơn vị, xa mức mặc định.

  ```sh
  for r in ap-southeast-1 us-east-1; do
    for q in 'vpc|VPCs per Region' 'ec2|Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances'; do
      code=$(AWS_PROFILE=anhnv-stg aws --no-cli-pager service-quotas list-aws-default-service-quotas --region "$r" \
        --service-code "${q%%|*}" --query "Quotas[?QuotaName=='${q#*|}'].QuotaCode | [0]" --output text)
      AWS_PROFILE=anhnv-stg aws --no-cli-pager service-quotas get-service-quota --region "$r" \
        --service-code "${q%%|*}" --quota-code "$code" --query 'Quota.[QuotaName,Value]' --output text
    done
    AWS_PROFILE=anhnv-stg aws --no-cli-pager ec2 describe-vpcs --region "$r" --query 'length(Vpcs)' --output text
  done
  ```

  - **Mong đợi:** mỗi region ba dòng: `VPCs per Region` với một số, quota vCPU với số ít nhất 2 (account sạch không còn
    instance chạy), rồi số VPC đang có, nhỏ hơn quota VPC ít nhất 1. `NoSuchResourceException`: account chưa có mức áp
    riêng, đọc mức mặc định bằng `get-aws-default-service-quota` thay `get-service-quota`.
  - **Thiếu:** xin thêm ở console Service Quotas, chờ `APPROVED` rồi mới mở buổi.
  - **Dán lại** output.

- [ ] **Loại instance và version** ([Kiểm loại instance và version][sc-types]), ở cả hai region. Module `network` đặt
  subnet của bastion ở AZ đầu tiên (theo tên) mà account thấy, hai subnet database ở hai AZ đầu; RDS chọn một trong hai
  AZ đó cho instance chính, replica, bản restore và bản failback, cùng một class. Mỗi vòng in hai AZ đầu, các AZ có
  `t4g.micro`, rồi các version 17 của RDS for PostgreSQL `db.t4g.micro` gp3 kèm AZ của chúng.

  ```sh
  for r in ap-southeast-1 us-east-1; do
    AWS_PROFILE=anhnv-stg aws --no-cli-pager ec2 describe-availability-zones --region "$r" \
      --filters Name=state,Values=available Name=zone-type,Values=availability-zone \
      --query 'sort(AvailabilityZones[].ZoneName)[0:2]' --output text
    AWS_PROFILE=anhnv-stg aws --no-cli-pager ec2 describe-instance-type-offerings --region "$r" \
      --location-type availability-zone --filters Name=instance-type,Values=t4g.micro \
      --query 'sort(InstanceTypeOfferings[].Location)' --output text
    AWS_PROFILE=anhnv-stg aws --no-cli-pager rds describe-orderable-db-instance-options --region "$r" \
      --engine postgres --db-instance-class db.t4g.micro \
      --query "OrderableDBInstanceOptions[?starts_with(EngineVersion, '17.') && StorageType=='gp3'].[EngineVersion,join(',', AvailabilityZones[].Name)]" \
      --output text
  done
  ```

  - **Mong đợi:** mỗi region, dòng đầu là hai AZ (ví dụ `us-east-1a us-east-1b`); dòng sau có AZ đầu trong hai AZ đó;
    lệnh RDS có ít nhất một dòng `17.x` kèm một trong hai AZ đó.
  - **Thiếu:** ghi giá trị thay thế vào `multi-region-dr/terraform/dr.auto.tfvars` (tạo file nếu chưa có; git bỏ qua
    `*.auto.tfvars`; mẫu `dr.auto.tfvars.example`), mỗi biến một dòng, rồi chạy lại vòng với giá trị đó. AZ đầu thiếu
    `t4g.micro`: `primary_bastion_zone` hay `dr_bastion_zone` bằng một AZ mà dòng thứ hai in, ví dụ
    `dr_bastion_zone = "us-east-1b"` (plan từ chối AZ không có trong region). Thiếu `db.t4g.micro` với 17:
    `db_instance_class = "db.t4g.small"`; thiếu version 17 ở mọi class: `db_engine_major_version = "16"`. Giá trị
    phải có ở cả hai region, vì replica cùng class và cùng version với instance chính. Class đổi thì phí mỗi giờ đổi
    theo trang giá ở [Chi phí](#chi-phí).
  - **Dán lại** output.

- [ ] **Plugin Session Manager:** không cần. `drill.sh` và failback điều khiển bastion bằng Run Command
  (`ssm send-command`), không lệnh nào của trang này mở `ssm start-session` ([Plugin Session Manager][sc-plugin]).
- [ ] **Đồng hồ của máy** lệch dưới 1 giây (sai số của RTO, RPO ở [Đo gì](#đo-gì)):

  ```sh
  sntp time.aws.com
  ```

  - **Mong đợi:** số đầu của dòng output (độ lệch, giây) nằm giữa `-1` và `+1`. Lệch hơn: bật đồng bộ giờ tự động của
    macOS (System Settings, General, Date & Time) rồi đo lại.

- [ ] **Thư mục buổi** ([`terraform-commands.md`](../docs/terraform-commands.md#thư-mục-buổi)), cùng terminal với mọi
  lệnh sau:

  ```sh
  export SVP_LAB_SESSION_DIR="$PWD/.session/multi-region-dr-$(date -u +%Y%m%dT%H%M%SZ)" && mkdir -p "$SVP_LAB_SESSION_DIR"
  ```

- [ ] **Kiểm account** trước lệnh ghi đầu tiên; mốc `session-start` của [Mốc thời gian của buổi][sc-mark] chỉ ghi khi
  lệnh đọc account exit 0. Dán lại output của lệnh đầu; nó phải bằng `$SVP_AWS_STG_ACCOUNT_ID`, khác thì dừng: profile
  đăng nhập account khác.

  ```sh
  AWS_PROFILE=anhnv-stg aws sts get-caller-identity --no-cli-pager --query Account --output text --region ap-southeast-1 \
    && printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" session-start \
      >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
  ```

- [ ] **Lab chạy trước:** không cần; bài không đọc tài nguyên của lab khác.

## Chạy buổi

Mọi lệnh `terraform` theo khuôn của [`docs/terraform-commands.md`](../docs/terraform-commands.md) (lý do từng phần ở đó).
Buổi chạy trong account `svp-stg` bằng profile `anhnv-stg`. Lệnh `terraform` đọc thêm `dr.auto.tfvars` khi file có.

Mốc của buổi ghi vào `timeline.tsv` của thư mục buổi ([Mốc thời gian của buổi][sc-mark]). Giữa các bước, xem đã qua bao
nhiêu phút từ `session-start` bằng lệnh của [Trần giờ và mốc gỡ][sc-cap]: tới **mốc gỡ** 225 phút thì sang
[Dọn dẹp](#dọn-dẹp) dù phép đo chưa xong, ghi số đo dở như vậy. Lệnh nào đỏ: tra [Lỗi apply đã biết](#lỗi-apply-đã-biết)
trước khi chạy lại.

1. **Init.** Root không có backend: state là file local, `init` chỉ tải provider theo lock file đã commit.

   ```sh
   AWS_PROFILE=anhnv-stg terraform -chdir=multi-region-dr/terraform init -input=false
   ```

   - Mong đợi: `Terraform has been successfully initialized!`.

2. **Plan** ra file, bản văn bản vào thư mục buổi, rồi đọc.

   ```sh
   AWS_PROFILE=anhnv-stg \
   TF_VAR_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
     terraform -chdir=multi-region-dr/terraform plan -input=false -out=multi-region-dr.tfplan
   AWS_PROFILE=anhnv-stg terraform -chdir=multi-region-dr/terraform show -no-color multi-region-dr.tfplan \
     > "$SVP_LAB_SESSION_DIR/multi-region-dr-plan.txt"
   grep -E '^\s*# .* (will|must) be|^Plan:' "$SVP_LAB_SESSION_DIR/multi-region-dr-plan.txt"
   ```

   - Mong đợi, dán lại: dòng `Plan:` bằng dòng `Plan:` của root ở [trang inventory][inv-root]; mọi dòng `will be created`.
   - Bẫy: `Invalid value for variable` kèm `account_id must be the 12 digits of an AWS account id.` là
     `SVP_AWS_STG_ACCOUNT_ID` chưa export trong terminal (Terraform nhận chuỗi rỗng) hay sai dạng. Có `destroyed` hay
     `must be replaced`, hay số khác mong đợi: không apply, dán các dòng đó
     ([Đọc plan](../docs/terraform-commands.md#đọc-plan)).

3. **Apply** đúng file plan đã đọc, giữa hai mốc `apply-start`, `apply-end`. Replica chéo region dựng sau instance
   chính, nên đây là bước lâu nhất của buổi; module cho replica tới 90 phút để sẵn sàng.

   ```sh
   printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" apply-start \
     >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
   AWS_PROFILE=anhnv-stg terraform -chdir=multi-region-dr/terraform apply -input=false multi-region-dr.tfplan \
     && rm multi-region-dr/terraform/multi-region-dr.tfplan \
     && printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" apply-end \
         >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
   ```

   - Mong đợi, dán lại: `Apply complete!` cùng output `replicated_backups_arn` (phải là ARN
     `arn:aws:rds:us-east-1:...:auto-backup:...`).
   - Bẫy: lỗi giữa chừng thì đọc lỗi, đừng apply lại ngay: [Lỗi apply đã biết](#lỗi-apply-đã-biết).

4. **Plan lại**, không `-out`: code và account phải khớp.

   ```sh
   AWS_PROFILE=anhnv-stg \
   TF_VAR_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
     terraform -chdir=multi-region-dr/terraform plan -input=false
   ```

   - Mong đợi: `No changes. Your infrastructure matches the configuration.`
   - Bẫy: chỉ `module.<x>_bastion.aws_instance.this` `must be replaced` vì `ami`: AMI mới ra giữa hai plan (ý "Plan lần
     hai không đổi gì" ở [Thiết kế](#thiết-kế)); không apply, đi tiếp. Mọi dòng đổi khác là lỗi code: dán plan, không
     apply, đo tiếp.

5. **Chờ SSM agent** của hai bastion.

   ```sh
   AWS_PROFILE=anhnv-stg aws ssm describe-instance-information --no-cli-pager --region ap-southeast-1 --output text \
     --query 'InstanceInformationList[].[InstanceId,PingStatus]'
   AWS_PROFILE=anhnv-stg aws ssm describe-instance-information --no-cli-pager --region us-east-1 --output text \
     --query 'InstanceInformationList[].[InstanceId,PingStatus]'
   ```

   - Mong đợi: mỗi lệnh in một dòng `<instance id> Online`.
   - Bẫy: in rỗng thì agent chưa đăng ký (user data còn cài gói); chờ vài phút rồi chạy lại.

6. **Tạo bảng `heartbeat` và chạy hai writer.**

   ```sh
   SVP_AWS_STG_ACCOUNT_ID=$SVP_AWS_STG_ACCOUNT_ID multi-region-dr/scripts/drill.sh start
   ```

   - Mong đợi, dán lại: `table heartbeat ready`, hai dòng `writer ... started`.
   - Bẫy: chờ ít nhất 15 phút trước bước 9: backup đã sao cần có log chứa các dòng heartbeat (log lên S3 mỗi năm phút
     [N9]).

7. **Đọc `ReplicaLag`** 15 phút gần nhất, vào `measure.txt`.

   ```sh
   multi-region-dr/scripts/drill.sh lag 2>&1 | tee -a "${SVP_LAB_SESSION_DIR:?}/measure.txt"
   ```

   - Mong đợi, dán lại: dòng `ReplicaLag of svp-lab-dr-replica ...`.

8. **Đo thời gian CRR** với năm object 1 MiB, mỗi object chờ tới 15 phút (mức cam kết của RTC), vào `measure.txt`.

   ```sh
   SVP_DR_LIMIT=900 SVP_AWS_STG_ACCOUNT_ID=$SVP_AWS_STG_ACCOUNT_ID multi-region-dr/scripts/drill.sh crr 5 \
     2>&1 | tee -a "${SVP_LAB_SESSION_DIR:?}/measure.txt"
   ```

   - Mong đợi, dán lại: năm dòng `CRR ...: <n> s`.
   - Bẫy: `CRR: <key> not in ... after 900 s`: [Lỗi apply đã biết](#lỗi-apply-đã-biết).

9. **Mô phỏng mất region và đo cả hai đường.** Lệnh chạy tới khi `svp-lab-dr-pitr` có dòng `side = dr` (tới một giờ);
   output vừa hiện vừa chép vào `measure.txt`, và mốc `measure-end` chỉ ghi khi lệnh exit 0.

   ```sh
   SVP_AWS_STG_ACCOUNT_ID=$SVP_AWS_STG_ACCOUNT_ID multi-region-dr/scripts/drill.sh failover \
     > >(tee -a "${SVP_LAB_SESSION_DIR:?}/measure.txt") 2>&1 \
     && printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" measure-end \
         >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
   ```

   - Mong đợi, dán lại toàn bộ output; tìm các dòng `T0`, `ReplicaLag over the 5 min before T0`, `RTO pilot-light`,
     `RPO pilot-light`, `RTO backup-restore`, `RPO backup-restore`.
   - Bẫy: mã thoát 1 kèm `RPO ...: unknown` nghĩa là database khôi phục không có dòng `side = primary` nào (thường do
     bước 6 chạy chưa đủ lâu trước bước này).
   - Bẫy: lệnh tra replica và backup đã sao trước T0; thiếu replica, thiếu backup hay backup chưa có thời điểm khôi phục
     thì lệnh dừng trước dòng `T0`, chưa đổi gì: chờ rồi chạy lại.
   - Bẫy: lệnh dừng lỗi sau dòng `primary cut off` thì database chính vẫn bị chặn và chạy lại báo `already cut off?`.
     Chưa có dòng `pilot light: svp-lab-dr-replica promoting`: mở lại bằng bước 1 của
     [failback](#failback-tuỳ-chọn), chạy `drill.sh cleanup` (xoá `svp-lab-dr-pitr` nếu đã tạo, dừng writer), rồi chạy
     lại từ bước 6. Đã có dòng đó: promote là một chiều, đi tiếp failback hay dọn dẹp.

Bước 9 theo thời gian:

```mermaid
sequenceDiagram
    participant L as drill.sh (máy người học)
    participant PS as svp-lab-dr-primary-db (security group)
    participant R as svp-lab-dr-replica
    participant B as svp-lab-dr-pitr
    participant CW as alarm svp-lab-dr-failover
    participant DNS as Route 53 db.svp-lab-dr.internal
    participant BD as svp-lab-dr-bastion-dr
    L->>L: in T0
    L->>PS: thu hồi luật vào 5432 (bastion chính hết nối được)
    L->>B: restore PITR từ backup đã sao, thời điểm muộn nhất
    L->>R: promote-read-replica, giữ backup 1 ngày
    R-->>L: available, không còn nguồn sao chép
    L->>CW: FailoverRequested = 1 (mỗi lần hỏi)
    CW-->>DNS: luồng dữ liệu của alarm vượt ngưỡng: health check PRIMARY không khoẻ
    DNS-->>BD: db trả CNAME tới svp-lab-dr-replica sau TTL
    BD->>R: ghi heartbeat side dr
    L->>BD: heartbeat.sh report (qua SSM): RTO, RPO pilot light
    B-->>L: available
    L->>DNS: UPSERT bản ghi SECONDARY sang svp-lab-dr-pitr
    BD->>B: ghi heartbeat side dr
    L->>BD: heartbeat.sh report: RTO, RPO backup và restore
```

### Failback (tuỳ chọn)

Khoảng một giờ: dựng replica chiều ngược `svp-lab-dr-fb` ở `ap-southeast-1` từ `svp-lab-dr-replica` đã promote, promote
nó rồi đưa DNS về. Bản ghi SECONDARY lúc này trỏ `svp-lab-dr-pitr`; failback chỉ đổi bản ghi PRIMARY và công tắc.
Failback không tính vào thời gian ước của trần giờ, nên chỉ bắt đầu khi lệnh của [Trần giờ và mốc gỡ][sc-cap] in không
quá 165 phút từ `session-start` (mốc gỡ 225 trừ một giờ); quá thì sang [Dọn dẹp](#dọn-dẹp). Tới mốc gỡ giữa chừng thì
dừng failback và sang dọn dẹp: `drill.sh cleanup` xoá cả `svp-lab-dr-fb`.

1. **Mở lại đường bastion chính** tới security group của database chính (bản failback dùng chung group này).

   ```sh
   SG=$(AWS_PROFILE=anhnv-stg aws ec2 describe-security-groups --no-cli-pager --region ap-southeast-1 \
     --filters Name=group-name,Values=svp-lab-dr-primary-db --query 'SecurityGroups[0].GroupId' --output text)
   BASTION_SG=$(AWS_PROFILE=anhnv-stg aws ec2 describe-security-groups --no-cli-pager --region ap-southeast-1 \
     --filters Name=group-name,Values=svp-lab-dr-bastion-primary --query 'SecurityGroups[0].GroupId' --output text)
   AWS_PROFILE=anhnv-stg aws ec2 authorize-security-group-ingress --no-cli-pager --region ap-southeast-1 \
     --group-id "$SG" \
     --ip-permissions "IpProtocol=tcp,FromPort=5432,ToPort=5432,UserIdGroupPairs=[{GroupId=$BASTION_SG}]"
   ```

   - Mong đợi, dán lại: `"Return": true`.

2. **Tạo replica chiều ngược** với khoá `aws/rds` của `ap-southeast-1` (instance nguồn đã có backup từ lúc promote) và
   class của `svp-lab-dr-replica`; mốc `fb-create` ghi khi lệnh tạo exit 0.

   ```sh
   SRC=$(AWS_PROFILE=anhnv-stg aws rds describe-db-instances --no-cli-pager --region us-east-1 \
     --db-instance-identifier svp-lab-dr-replica --query 'DBInstances[0].DBInstanceArn' --output text)
   CLASS=$(AWS_PROFILE=anhnv-stg aws rds describe-db-instances --no-cli-pager --region us-east-1 \
     --db-instance-identifier svp-lab-dr-replica --query 'DBInstances[0].DBInstanceClass' --output text)
   KEY=$(AWS_PROFILE=anhnv-stg aws kms describe-key --no-cli-pager --region ap-southeast-1 --key-id alias/aws/rds \
     --query KeyMetadata.Arn --output text)
   AWS_PROFILE=anhnv-stg aws rds create-db-instance-read-replica --no-cli-pager --region ap-southeast-1 \
     --source-region us-east-1 \
     --db-instance-identifier svp-lab-dr-fb --source-db-instance-identifier "$SRC" --kms-key-id "$KEY" \
     --db-instance-class "$CLASS" --db-subnet-group-name svp-lab-dr-primary --vpc-security-group-ids "$SG" \
     --no-publicly-accessible --tags Key=Project,Value=svp Key=Lab,Value=multi-region-dr \
     --query 'DBInstance.DBInstanceStatus' --output text \
     && printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" fb-create \
       >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
   ```

   - Mong đợi, dán lại: `DBInstanceStatus` `creating`.

3. **Chờ replica sẵn sàng**; mốc `fb-available` cho thời gian dựng replica ngược.

   ```sh
   AWS_PROFILE=anhnv-stg aws rds wait db-instance-available --no-cli-pager --region ap-southeast-1 \
     --db-instance-identifier svp-lab-dr-fb \
     && printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" fb-available \
       >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
   ```

   - Mong đợi: lệnh thoát 0. `Waiter DBInstanceAvailable failed: Max attempts exceeded` là quá 30 phút: chạy lại lệnh.

4. **Dừng ghi ở phía DR** (cửa sổ cắt của failback).

   ```sh
   DR_BASTION=$(AWS_PROFILE=anhnv-stg aws ec2 describe-instances --no-cli-pager --region us-east-1 \
     --filters Name=tag:Name,Values=svp-lab-dr-bastion-dr Name=instance-state-name,Values=running \
     --query 'Reservations[].Instances[].InstanceId' --output text)
   AWS_PROFILE=anhnv-stg aws ssm send-command --no-cli-pager --region us-east-1 --instance-ids "$DR_BASTION" \
     --document-name AWS-RunShellScript --parameters 'commands=["/opt/svp-lab-dr/heartbeat.sh stop"]' \
     --query Command.CommandId --output text
   ```

   - Mong đợi, dán lại: `CommandId`.

5. **Promote `svp-lab-dr-fb`** khi `ReplicaLag` về 0, chờ nó độc lập.

   ```sh
   AWS_PROFILE=anhnv-stg aws cloudwatch get-metric-statistics --no-cli-pager --region ap-southeast-1 \
     --namespace AWS/RDS \
     --metric-name ReplicaLag --dimensions Name=DBInstanceIdentifier,Value=svp-lab-dr-fb \
     --period 60 --statistics Maximum \
     --start-time "$(date -u -v-5M +%Y-%m-%dT%H:%M:%SZ)" --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
     --query 'Datapoints[].Maximum' --output text
   AWS_PROFILE=anhnv-stg aws rds promote-read-replica --no-cli-pager --region ap-southeast-1 \
     --db-instance-identifier svp-lab-dr-fb \
     --backup-retention-period 1 --query 'DBInstance.DBInstanceStatus' --output text
   AWS_PROFILE=anhnv-stg aws rds wait db-instance-available --no-cli-pager --region ap-southeast-1 \
     --db-instance-identifier svp-lab-dr-fb \
     && printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" fb-promoted \
       >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
   ```

   - Mong đợi, dán lại: output của `get-metric-statistics` (toàn 0) và `DBInstanceStatus` của lệnh promote.
   - Bẫy: `date -v-5M` là cú pháp `date` của macOS (5 phút trước).

6. **Trỏ bản ghi PRIMARY sang `svp-lab-dr-fb`** rồi đóng công tắc.

   ```sh
   ZONE=$(AWS_PROFILE=anhnv-stg aws route53 list-hosted-zones-by-name --no-cli-pager --region us-east-1 \
     --dns-name svp-lab-dr.internal --query "HostedZones[?Name=='svp-lab-dr.internal.'] | [0].Id" --output text)
   FB=$(AWS_PROFILE=anhnv-stg aws rds describe-db-instances --no-cli-pager --region ap-southeast-1 \
     --db-instance-identifier svp-lab-dr-fb --query 'DBInstances[0].Endpoint.Address' --output text)
   HC=$(AWS_PROFILE=anhnv-stg aws route53 list-health-checks --no-cli-pager --region us-east-1 --output text \
     --query "HealthChecks[?HealthCheckConfig.AlarmIdentifier.Name=='svp-lab-dr-failover'] | [0].Id")
   AWS_PROFILE=anhnv-stg aws route53 change-resource-record-sets --no-cli-pager --region us-east-1 \
     --hosted-zone-id "$ZONE" \
     --change-batch "$(jq -cn --arg h "$FB" --arg hc "$HC" '{Changes: [{Action: "UPSERT", ResourceRecordSet: {
       Name: "db.svp-lab-dr.internal", Type: "CNAME", SetIdentifier: "primary", Failover: "PRIMARY", TTL: 10,
       HealthCheckId: $hc, ResourceRecords: [{Value: $h}]}}]}')" --query ChangeInfo.Status --output text
   AWS_PROFILE=anhnv-stg aws cloudwatch put-metric-data --no-cli-pager --region us-east-1 --namespace svp-lab-dr \
     --metric-name FailoverRequested --value 0
   ```

   - Mong đợi, dán lại: `Status` của thay đổi (`PENDING` rồi `INSYNC`).

7. **Kiểm** writer chính (chạy từ bước 6 của buổi) ghi lại được vào `svp-lab-dr-fb`, và dữ liệu ghi ở phía DR đã về.

   ```sh
   PRIMARY_BASTION=$(AWS_PROFILE=anhnv-stg aws ec2 describe-instances --no-cli-pager --region ap-southeast-1 \
     --filters Name=tag:Name,Values=svp-lab-dr-bastion-primary Name=instance-state-name,Values=running \
     --query 'Reservations[].Instances[].InstanceId' --output text)
   CMD=$(AWS_PROFILE=anhnv-stg aws ssm send-command --no-cli-pager --region ap-southeast-1 \
     --instance-ids "$PRIMARY_BASTION" \
     --document-name AWS-RunShellScript --parameters "commands=[\"/opt/svp-lab-dr/heartbeat.sh report $FB\"]" \
     --query Command.CommandId --output text)
   sleep 5
   AWS_PROFILE=anhnv-stg aws ssm get-command-invocation --no-cli-pager --region ap-southeast-1 --command-id "$CMD" \
     --instance-id "$PRIMARY_BASTION" --query StandardOutputContent --output text
   ```

   - Mong đợi, dán lại: output của `report`; sau vài phút, `primary_last` mới hơn giờ của bước 6 và `dr_first` có giá trị.
   - Bẫy: lệnh cuối in rỗng khi lệnh trên bastion chưa xong: chạy lại nó.

```mermaid
sequenceDiagram
    participant L as Người học
    participant PS as svp-lab-dr-primary-db (security group)
    participant R as svp-lab-dr-replica (đã promote)
    participant F as svp-lab-dr-fb
    participant BD as svp-lab-dr-bastion-dr
    participant DNS as Route 53 db.svp-lab-dr.internal
    participant BP as svp-lab-dr-bastion-primary
    L->>PS: mở lại 5432 từ bastion chính
    L->>F: create-db-instance-read-replica từ svp-lab-dr-replica
    R-->>F: sao chép bất đồng bộ về ap-southeast-1
    L->>BD: heartbeat.sh stop (cắt ghi phía DR)
    L->>F: promote khi ReplicaLag bằng 0
    L->>DNS: UPSERT PRIMARY sang svp-lab-dr-fb, FailoverRequested = 0
    DNS-->>BP: db trả CNAME tới svp-lab-dr-fb
    BP->>F: ghi heartbeat side primary
    L->>BP: heartbeat.sh report svp-lab-dr-fb
```

### Lỗi apply đã biết

Khuôn chung (apply đỏ giữa chừng, import trên state local) ở [Khi apply lỗi giữa
chừng](../docs/terraform-commands.md#khi-apply-lỗi-giữa-chừng). Phần đã tạo vẫn tính tiền theo giờ ở cả hai region, nên
"sang gỡ" là [Dọn dẹp](#dọn-dẹp) ngay, không chờ mốc gỡ.

| Lỗi | Nghĩa | Làm gì |
| --- | --- | --- |
| Plan: `Invalid value for variable` kèm `account_id must be the 12 digits of an AWS account id.`, hay `AWS account ID not allowed` | `SVP_AWS_STG_ACCOUNT_ID` chưa export (Terraform nhận chuỗi rỗng) hay sai dạng, hay profile đăng nhập account khác | Export đúng biến, kiểm account như [Điều kiện trước](#điều-kiện-trước), plan lại |
| `ExpiredToken`, `Error when retrieving token from sso` | Phiên SSO hết hạn | `aws sso login` như [Điều kiện trước](#điều-kiện-trước), chạy lại lệnh vừa đỏ |
| Plan: `Resource precondition failed` kèm `public_zone must be an available zone of the Region` | `primary_bastion_zone` hay `dr_bastion_zone` ghi AZ không có ở region đó | Sửa dòng đó trong `dr.auto.tfvars` theo output kiểm loại instance, plan lại |
| Apply: `Unsupported` kèm `t4g.micro` `is not supported in your requested Availability Zone` ở `module.primary_bastion` hay `module.dr_bastion` | AZ đầu của region thiếu `t4g.micro` (lệnh kiểm loại instance chưa chạy, hay API đổi) | Ghi `primary_bastion_zone` hay `dr_bastion_zone` như [Điều kiện trước](#điều-kiện-trước), plan lại: `aws_subnet.public` của region đó `must be replaced` (đổi AZ) là đúng, apply |
| Apply: `RDS does not support creating a DB instance with the following combination` ở `module.primary_db` | Region không nhận class hay version của bài | Ghi `db_instance_class` hay `db_engine_major_version` như [Điều kiện trước](#điều-kiện-trước), plan lại, apply |
| Cùng lỗi ở `module.dr_db`, khi instance chính đã dựng | `us-east-1` không nhận class hay version mà `ap-southeast-1` nhận | Class: ghi `db_instance_class`, plan lại (instance chính `will be updated in-place`), apply. Version: instance chính không hạ major được, sang gỡ |
| Apply: `timeout while waiting for state to become 'available'` ở `module.dr_db.aws_db_instance.this`, sau 90 phút | Replica chưa sẵn sàng; Terraform đánh dấu nó tainted, plan sau sẽ thay nó | Còn trước mốc gỡ: chờ bằng `AWS_PROFILE=anhnv-stg aws rds wait db-instance-available --no-cli-pager --region us-east-1 --db-instance-identifier svp-lab-dr-replica`, rồi `terraform -chdir=multi-region-dr/terraform untaint module.dr_db.aws_db_instance.this`, plan lại (không còn `must be replaced`), apply phần còn lại. Quá mốc gỡ: sang gỡ |
| `explicit deny in a service control policy` hay `in a resource control policy`, lúc apply hay lúc đo | Rào của tổ chức chặn một luồng (region, dịch vụ, principal; ý "Qua rào của tổ chức" ở [Thiết kế](#thiết-kế)) | Sang gỡ, dán đủ dòng lỗi: sửa ở `svp-infra` hay code của bài, buổi sau |
| `already exists`: `DBInstanceAlreadyExists`, `EntityAlreadyExists`, `BucketAlreadyOwnedByYou`, `ResourceExistsException` ở tài nguyên `svp-lab-dr*` | Lượt apply đỏ trước của chính buổi đã tạo nó mà state chưa ghi; hay sót từ buổi trước | Cùng buổi: import theo [Import tài nguyên đã có](../docs/terraform-commands.md#import-tài-nguyên-đã-có). Từ buổi trước: sang gỡ; sweep của bài liệt kê chỗ sót |
| Bước 4: dòng đổi khác `ami` của bastion | Lỗi code: thuộc tính AWS lưu theo dạng khác code viết | Không apply; dán plan, sửa bằng PR sau buổi; đo tiếp |
| Bước 5: vẫn rỗng sau 10 phút | Bastion không ra được Internet (route, IPv4 công khai) hay role thiếu `AmazonSSMManagedInstanceCore` | Dán output; sang gỡ |
| Bước 6: `'... heartbeat.sh setup' on i-... ended Failed`, stderr `cannot read secret` hay `no CNAME` | Secret replica hay zone private chưa sẵn ở region đó | Chờ 5 phút rồi chạy lại bước 6; đỏ lần nữa thì dán stderr, sang gỡ |
| Bước 8: `CRR: <key> not in ... after 900 s` | S3 chưa sao object: rule, quyền của role hay rào của tổ chức | Đọc `AWS_PROFILE=anhnv-stg aws s3api head-object --no-cli-pager --region ap-southeast-1 --bucket "svp-lab-dr-media-${SVP_AWS_STG_ACCOUNT_ID}-ap-southeast-1" --key <key> --query ReplicationStatus --output text`; `FAILED`: dán, sửa bằng PR sau buổi, đi tiếp bước 9 (nó không cần CRR); `PENDING`: chạy lại bước 8 một lần |
| Bước 9: các bẫy của bước đó | Xem bước 9 | Theo bẫy; quá mốc gỡ thì ghi số đo dở và sang gỡ |
| Dọn dẹp bước 2: `DependencyViolation` ở security group `svp-lab-dr-*-db`, hay `InvalidDBSubnetGroupStateFault` | `svp-lab-dr-pitr` hay `svp-lab-dr-fb` còn dùng subnet group, security group của root | Chạy bước 1 của [Dọn dẹp](#dọn-dẹp), rồi plan gỡ lại |
| Tới mốc gỡ | Buổi chạm trần giờ | Sang gỡ, số đo dở ghi như vậy |

Import instance chính khi dòng `already exists` là `DBInstanceAlreadyExists` (id là `identifier` của instance). Lệnh chỉ đọc in
đúng id; không in gì thì không import, plan lại:

```sh
addr=module.primary_db.aws_db_instance.this
id=svp-lab-dr-primary
AWS_PROFILE=anhnv-stg aws rds describe-db-instances --no-cli-pager --region ap-southeast-1 \
  --db-instance-identifier "$id" --query 'DBInstances[].DBInstanceIdentifier' --output text
```

Loại khác thì đổi `addr` và `id` theo id import của tài liệu provider: `aws_s3_bucket` (`BucketAlreadyOwnedByYou`) là tên bucket,
`aws_iam_role` (`EntityAlreadyExists`) là tên role, `aws_secretsmanager_secret` (`ResourceExistsException`) là ARN của secret
(`aws secretsmanager describe-secret`).

Rồi ghi `import.tf`, plan, apply theo [Import tài nguyên đã có](../docs/terraform-commands.md#import-tài-nguyên-đã-có)
với root `multi-region-dr/terraform`, slug `multi-region-dr`.

## Dọn dẹp

Chạy đủ sáu bước trước khi kết thúc buổi, kể cả khi buổi dừng giữa chừng (apply lỗi giữa chừng: mục
[Khi apply lỗi giữa chừng](../docs/terraform-commands.md#khi-apply-lỗi-giữa-chừng)). Bài có một root, nên không có thứ
tự gỡ giữa các root; khuôn chung ở [Quét sót cuối buổi][sc-sweep].

1. **Dừng writer, xoá instance mà drill và failback tạo ngoài Terraform** (`svp-lab-dr-pitr`, `svp-lab-dr-fb`): chúng
   dùng subnet group, security group của root, nên phải đi trước lượt gỡ.

   ```sh
   SVP_AWS_STG_ACCOUNT_ID=$SVP_AWS_STG_ACCOUNT_ID multi-region-dr/scripts/drill.sh cleanup
   ```

   - Mong đợi, dán lại: các dòng `deleted` (không dòng nào khi drill chưa tạo instance).

2. **Gỡ root** bằng plan `-destroy`, đọc rồi apply đúng file đó, giữa hai mốc `destroy-start`, `destroy-end`, cùng biến
   như lúc dựng. Instance chính, replica (đã promote hay chưa) xoá không snapshot cuối, kèm automated backup; bucket xoá cả
   version; secret xoá ngay, replica trước; zone xoá cả bản ghi drill đã đổi.

   ```sh
   printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" destroy-start \
     >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
   AWS_PROFILE=anhnv-stg \
   TF_VAR_account_id="$SVP_AWS_STG_ACCOUNT_ID" \
     terraform -chdir=multi-region-dr/terraform plan -destroy -input=false -out=multi-region-dr-destroy.tfplan
   AWS_PROFILE=anhnv-stg terraform -chdir=multi-region-dr/terraform show -no-color multi-region-dr-destroy.tfplan \
     > "$SVP_LAB_SESSION_DIR/multi-region-dr-destroy-plan.txt"
   grep -E '^\s*# .* (will|must) be|^Plan:' "$SVP_LAB_SESSION_DIR/multi-region-dr-destroy-plan.txt"
   ```

   Đọc `multi-region-dr-destroy-plan.txt` trong thư mục buổi; đúng như mong đợi (dưới) thì sang khối sau, apply đúng file plan đã đọc:

   ```sh
   AWS_PROFILE=anhnv-stg terraform -chdir=multi-region-dr/terraform apply -input=false multi-region-dr-destroy.tfplan \
     && rm multi-region-dr/terraform/multi-region-dr-destroy.tfplan \
     && printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" destroy-end \
         >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
   ```

   - Mong đợi, dán lại: `Plan: 0 to add, 0 to change, N to destroy.` với N bằng số `to add` của bước 2 của
     [Chạy buổi](#chạy-buổi), rồi `Destroy complete!`. Plan có thể báo `Objects have changed outside of Terraform` (drill
     đã promote replica, thu hồi luật vào 5432, đổi bản ghi): đúng như mong đợi.
   - Bẫy: N nhỏ hơn thì một phần chưa từng tạo (apply lỗi giữa chừng) hay đã bị xoá tay (luật vào 5432 mà drill thu hồi);
     đọc danh sách trước khi apply.

3. **Xoá backup đã sao còn giữ ở `us-east-1`:** gỡ root dừng sao chép nhưng RDS giữ backup đã sao tới hết retention [N7].

   ```sh
   SVP_AWS_STG_ACCOUNT_ID=$SVP_AWS_STG_ACCOUNT_ID multi-region-dr/scripts/drill.sh purge
   ```

   - Mong đợi, dán lại: các dòng `deleted automated backup` (có thể không có dòng nào).

4. **Quét sót của bài** ở cả hai region và dịch vụ toàn cầu (bucket, zone private, health check, IAM), chỉ đọc; script
   từ chối khi profile đăng nhập account khác `SVP_AWS_STG_ACCOUNT_ID`.

   ```sh
   SVP_AWS_STG_ACCOUNT_ID=$SVP_AWS_STG_ACCOUNT_ID multi-region-dr/scripts/sweep.sh
   ```

   - Mong đợi, dán lại: mọi dòng `none` và `sweep: nothing left`.
   - Bẫy: có dòng `LEFT` thì xoá thứ đó rồi quét lại; chưa sang bước 5. Dòng `ERROR` là danh sách không đọc được (thường do
     phiên đăng nhập của profile hết hạn): chưa biết sạch hay không, đăng nhập lại rồi quét lại.

5. **Quét sót của đường chính** cho account `svp-stg`: nó đọc mọi tài nguyên tag `Project=svp` ở `ap-southeast-1` và
   các loại toàn cầu ở `us-east-1`, cả của bài. Khối chạy lại sweep của bài rồi sweep của đường chính, và chỉ ghi mốc
   `sweep-ok` khi cả hai exit 0; một lượt còn liệt kê tài nguyên thì xoá theo lệnh nó in rồi chạy lại khối.

   ```sh
   SVP_AWS_STG_ACCOUNT_ID=$SVP_AWS_STG_ACCOUNT_ID multi-region-dr/scripts/sweep.sh \
     && (cd ../infra && aws/scripts/sweep.sh stg) \
     && printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" sweep-ok \
         >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
   ```

   - Mong đợi, dán lại: dòng cuối của mỗi lượt, `sweep: nothing left` rồi dòng `ok` của đường chính.

6. **Xoá file Terraform của buổi** khi bước 5 ghi được `sweep-ok`: state local và file plan còn sót. Mất state khi còn
   tài nguyên thì Terraform không còn biết chúng, chỉ còn cách xoá tay. State không giữ mật khẩu (write-only) nhưng giữ
   account ID, ARN, endpoint. Thư mục buổi giữ tới bước cuối của [Sau buổi](#sau-buổi); `dr.auto.tfvars` không giữ bí
   mật: để lại.

   ```sh
   rm -f multi-region-dr/terraform/terraform.tfstate multi-region-dr/terraform/terraform.tfstate.backup \
     multi-region-dr/terraform/*.tfplan
   ```

## Sau buổi

Không viết kết luận vào trang này trước buổi. Sau buổi:

- **Số đo cần ghi**, từ `measure.txt` của thư mục buổi, kèm giờ UTC mà script in: RTO, RPO của hai đường và
  `ReplicaLag` 5 phút trước T0 (bước 9 của [Chạy buổi](#chạy-buổi)); `ReplicaLag` 15 phút (bước 7); năm thời gian CRR
  (bước 8).
- **Thời gian của buổi:** dán `timeline.tsv` của thư mục buổi; phút dựng (`apply-start` → `apply-end`), đo (`apply-end`
  → `measure-end`), gỡ (`destroy-start` → `destroy-end`) thay số ước tính ở hàng `Thời gian` của bảng tóm tắt và tính lại
  trần giờ, mốc gỡ; phút dựng và promote replica ngược (`fb-create` → `fb-available` → `fb-promoted`) nếu chạy
  [failback](#failback-tuỳ-chọn).
- **Phí thật**, 24–48 giờ sau buổi, theo [Đo phí thật][sc-cost] với `SVP_AWS_STG_ACCOUNT_ID` (terminal mới thì export lại
  `SVP_LAB_SESSION_DIR` đúng thư mục của buổi: ngày của buổi lấy từ tên nó). Lệnh lọc theo account, không theo region,
  nên tổng gồm cả `ap-southeast-1`, `us-east-1`, Route 53 và phí chuyển dữ liệu chéo region. Cộng các dòng, trừ phí giữ
  mỗi ngày của `svp-stg`, so với ~1,0 USD mỗi buổi của [Chi phí](#chi-phí); dòng GuardDuty tách riêng (phí ẩn).
- **Trang so sánh:** thêm số đo vào dòng pilot light, backup và restore của
  [`docs/dr-strategies.md`](docs/dr-strategies.md) khi số đổi cách chọn ở đó.
- **ADR mới ở `svp-backend`** nhận kết luận, đầu vào để quyết lại
  [ADR-0067](https://github.com/anhnvcoder/svp-backend/blob/main/docs/adr/0067-backup-dr.md) §12 (mất region ngoài phạm
  vi hay pilot light), với `measure.txt`, `timeline.tsv` và phí thật ở phụ lục số đo; README này thêm mục kết luận trỏ
  tới ADR đó.
- **Xoá thư mục buổi**, bước cuối cùng: chỉ khi `measure.txt`, `timeline.tsv` và phí thật đã chép vào phụ lục số đo của
  ADR (buổi trả tiền không đo lại được).

  ```sh
  rm -rf "${SVP_LAB_SESSION_DIR:?}"
  ```

## Ôn SAP-C03

Task statement của exam guide SAP-C03 [N25] mà bài phục vụ:

- 1.4 Design network architectures (skill 1.4.5): failover routing của Route 53 giữa hai region, zone private gắn VPC của
  hai region, CIDR không chồng.
- 1.5 Design data, storage, and database architectures (skill 1.5.4): read replica chéo region, so với Aurora Global
  Database ở [`docs/dr-strategies.md`](docs/dr-strategies.md).
- 2.2 Design solutions to implement encryption and key management strategies: khoá `aws/rds` của mỗi region cho bản sao
  mã hoá, TLS `verify-full`.
- 3.2 Optimize data transfer and network costs (skill 3.2.2, 3.2.3): CRR không RTC, phí chuyển dữ liệu chéo region; so
  NAT Gateway, interface endpoint, IPv4 công khai.
- 3.4 Optimize storage and database costs (skill 3.4.4): retention 1 ngày của backup đã sao, xoá backup sau buổi.
- 4.2 Design disaster recovery architectures (skill 4.2.1, 4.2.4): RTO, RPO, chi phí của pilot light so với backup và
  restore; failover bằng health check của Route 53.
- 4.3 Design solutions to meet business continuity and resiliency requirements (skill 4.3.2): diễn tập failover, đo thời
  gian khôi phục.
- 5.4 Design operational automation and resilient systems (skill 5.4.1): CloudWatch alarm làm công tắc failover.

### 1. Chọn chiến lược DR theo RTO, RPO và chi phí (task 4.2)

Một công ty chạy RDS for PostgreSQL ở `ap-southeast-1`; tầng ứng dụng dựng lại từ IaC trong 20 phút. Khi mất cả region,
yêu cầu RPO dưới 5 phút, RTO dưới 30 phút, và chi phí thường ngày thấp nhất có thể. Chọn cách nào?

- A. Sao automated backup sang `us-east-1`, restore PITR khi sự cố.
- B. Read replica chéo region ở `us-east-1`, promote khi sự cố; tầng ứng dụng dựng khi cần.
- C. Một bản thu nhỏ đủ chức năng ở `us-east-1`, nhận traffic ngay ở công suất thấp.
- D. Bật Multi-AZ cho instance chính.

**Đáp án:** B. Pilot light giữ database luôn bật ở region DR, server ứng dụng tắt [N22]; AWS xếp pilot light ở RPO phút,
RTO hàng chục phút [N23], và đây là mức rẻ nhất đạt cả hai yêu cầu.

**Vì sao không phải:**

- A: log giao dịch lên S3 mỗi năm phút [N9] cộng độ trễ sao chéo region, nên RPO có thể vượt 5 phút; RTO gồm dựng
  instance mới.
- C: warm standby đạt yêu cầu nhưng chạy compute thường ngày, đắt hơn pilot light ([`docs/dr-strategies.md`](docs/dr-strategies.md)).
- D: standby của Multi-AZ ở AZ khác trong cùng region [N30], mất region là mất cả hai.

**Trong lab:** bước 9 của [Chạy buổi](#chạy-buổi) đo RTO, RPO của cả A và B trên cùng sự cố ([Đo gì](#đo-gì)).

### 2. Failover DNS cho database chỉ có IP private (task 4.2)

Client trong VPC của hai region gọi database qua một tên trong zone private Route 53. Endpoint RDS chỉ có IP private.
Khi đội vận hành quyết định failover, tên đó phải trả endpoint ở region DR mà không ai sửa bản ghi bằng tay. Cấu hình nào?

- A. Bản ghi failover, health check TCP 5432 tới IP private của instance chính.
- B. Bản ghi failover, health check theo một CloudWatch alarm; script failover ghi metric làm alarm vượt ngưỡng.
- C. Bản ghi weighted 100/0, đổi trọng số khi sự cố.
- D. Bản ghi failover, calculated health check gộp health check HTTP của hai endpoint.

**Đáp án:** B. Health checker của Route 53 ở ngoài VPC; với endpoint chỉ có IP private, AWS hướng dẫn tạo metric, alarm,
rồi health check theo luồng dữ liệu của alarm [N13].

**Vì sao không phải:**

- A: health checker không tới được IP private trong VPC [N13].
- C: đổi trọng số là sửa bản ghi bằng tay lúc sự cố, trái yêu cầu.
- D: calculated health check chỉ gộp trạng thái của health check con [N14]; health check con vẫn không tới được endpoint.

**Trong lab:** module `dns-failover`, lý do "Health check theo alarm" ở [Thiết kế](#thiết-kế).

### 3. Thứ tự promote và đổi DNS (task 4.3)

Đội diễn tập failover sang read replica chéo region. Họ muốn RTO ngắn nhưng không để client nhận lỗi ghi. Thứ tự nào?

- A. Đổi DNS sang replica, rồi promote.
- B. Promote replica, chờ nó thành instance độc lập, rồi bật công tắc DNS.
- C. Health check gọi endpoint chính tự đổi DNS khi chính lỗi; promote sau.
- D. Restore snapshot mới nhất ở region DR thành instance mới, rồi trỏ DNS.

**Đáp án:** B. Replica chưa promote chỉ đọc; promote "có thể mất vài phút hay lâu hơn" [N3]. Whitepaper DR khuyên tự
động hoá các bước nhưng dè dặt với failover tự kích hoạt theo health check [N22].

**Vì sao không phải:**

- A: client tới instance chỉ đọc, lỗi ghi tới khi promote xong.
- C: failover tự kích hoạt mà whitepaper dè dặt [N22], và DNS vẫn trỏ replica chưa promote.
- D: dựng instance mới làm RTO dài hơn và mất phần dữ liệu sau snapshot.

**Trong lab:** sơ đồ tuần tự của bước 9 ([Chạy buổi](#chạy-buổi)): `drill.sh` promote rồi mới ghi `FailoverRequested`.

### 4. Sao media chéo region đúng chi phí (task 3.2)

Bucket media đã có 50 TB. Region DR cần bản sao của cả object cũ lẫn object mới; không có cam kết thời gian sao chép, chi
phí và công vận hành thấp nhất. Chọn gì?

- A. CRR bật Replication Time Control.
- B. CRR không RTC cho object mới, một job S3 Batch Replication cho object có trước rule.
- C. Lambda theo sự kiện `ObjectCreated` chép sang bucket kia.
- D. CRR không RTC, chờ CRR tự sao object cũ.

**Đáp án:** B. Live replication chỉ sao object ghi sau khi có rule; object có trước sao bằng Batch Replication [N18].

**Vì sao không phải:**

- A: RTC cam kết 99,9 % object trong 15 phút [N19] và tính thêm $0,015 mỗi GB [P5]: trả cho cam kết không ai cần.
- C: tự viết, tự vận hành phần chép, thử lại và theo dõi lỗi, trong khi S3 có sẵn tính năng.
- D: CRR không sao object có trước rule [N18].

**Trong lab:** bước 8 của [Chạy buổi](#chạy-buổi) đo thời gian CRR không RTC; dòng RTC ở [Chi phí](#chi-phí).

### 5. Replica mã hoá chéo region (task 2.2)

Instance RDS for PostgreSQL ở `ap-southeast-1` mã hoá bằng khoá AWS managed `aws/rds`. Cần read replica ở `us-east-1`,
vẫn mã hoá. Chỉ định khoá KMS nào khi tạo replica?

- A. ARN của khoá `aws/rds` ở `ap-southeast-1`.
- B. Một khoá KMS ở `us-east-1`, ví dụ `aws/rds` của `us-east-1`.
- C. Không khoá nào: tạo replica không mã hoá, bật mã hoá sau khi promote.
- D. Bắt buộc một multi-Region key của KMS.

**Đáp án:** B. Replica mã hoá ở region khác cần khoá KMS của region đích [N2]; khoá KMS gắn với region tạo ra nó [N31].

**Vì sao không phải:**

- A: khoá của region nguồn không dùng được ở region đích [N2], [N31].
- C: RDS không cho replica không mã hoá của instance mã hoá, và không bật mã hoá cho instance đã tạo [N31].
- D: RDS nhận khoá bất kỳ của region đích [N2]; bài dùng `aws/rds` của `us-east-1`, không multi-Region key.

**Trong lab:** lý do "Khoá KMS do AWS quản lý" ở [Thiết kế](#thiết-kế), data source `aws_kms_key.dr_rds` của root.

## Kiểm offline

Chạy từ gốc repo, không chạm AWS:

```sh
make tf-check DIRS=multi-region-dr
make shellcheck DIRS=multi-region-dr
make script-test DIRS=multi-region-dr
make docs-check DOCS='multi-region-dr/**/*.md'
make aws-cmd-check DIRS=multi-region-dr
make diagrams-check NAMES=multi-region-dr
make inventory-check
make lock DIRS=multi-region-dr  # only when a root changes its providers
```

## Tham chiếu

- `terraform/`: root, provider `aws.primary` (`ap-southeast-1`) và `aws.dr` (`us-east-1`), `allowed_account_ids`, tag
  mặc định, user data của bastion (`user-data.sh.tftpl`); `dr.auto.tfvars.example`: mẫu dòng giá trị thay thế khi API
  của một region từ chối class, version hay AZ mặc định.
- `modules/network/`: VPC, subnet public của bastion (AZ đầu, hay `public_zone`), hai subnet database không route ra
  ngoài.
- `modules/bastion/`: EC2 SSM, IMDSv2, role đọc đúng secret của region nó.
- `modules/postgres/`: instance chính hay replica chéo region, sao chép automated backup vào region của nó.
- `modules/db-secret/`: secret nhiều region của mật khẩu master, ghi write-only.
- `modules/bucket/`: bucket media có versioning, chặn public, chỉ TLS.
- `modules/crr/`: role và cấu hình Cross-Region Replication.
- `modules/dns-failover/`: zone private, alarm công tắc, health check, cặp bản ghi failover.
- `scripts/heartbeat.sh`: writer và `report` trên bastion; `scripts/heartbeat-test.sh`.
- `scripts/drill.sh`: `start`, `lag`, `crr`, `failover`, `cleanup`, `purge` trên máy người học; `scripts/drill-test.sh`.
- `scripts/sweep.sh`: quét sót, chỉ đọc; `scripts/sweep-test.sh`.
- `docs/inventory.md`: tài nguyên root tạo trên account trống, sinh bằng `make inventory`.
- `../docs/diagrams/multi-region-dr/overview.d2`: nguồn sơ đồ ở [Thiết kế](#thiết-kế), sinh SVG bằng `make diagrams`.
- Tên và tag mà script tra cứu: tag `Lab = multi-region-dr`, tiền tố `svp-lab-dr-`; instance RDS `svp-lab-dr-primary`,
  `svp-lab-dr-replica`, `svp-lab-dr-pitr`, `svp-lab-dr-fb`; security group `svp-lab-dr-primary-db`,
  `svp-lab-dr-replica-db`; tag `Name` của bastion `svp-lab-dr-bastion-primary`, `svp-lab-dr-bastion-dr`; secret
  `svp-lab-dr-db-master`; bản ghi `db.svp-lab-dr.internal`; metric `svp-lab-dr` / `FailoverRequested`; alarm
  `svp-lab-dr-failover`; bucket `svp-lab-dr-media-<account>-<region>`.

## Nguồn

Tài liệu AWS đọc 2026-11-17; [N25], [N30], [N31] đọc 2026-11-22; [N32]–[N39] đọc 2026-12-02.

- [N1] Amazon RDS, Creating a read replica in a different AWS Region:
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_ReadRepl.XRgn.html>
- [N2] Amazon RDS API, CreateDBInstanceReadReplica (`KmsKeyId`):
  <https://docs.aws.amazon.com/AmazonRDS/latest/APIReference/API_CreateDBInstanceReadReplica.html>
- [N3] Amazon RDS, Promoting a read replica:
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_ReadRepl.Promote.html>; API PromoteReadReplica
  (`BackupRetentionPeriod`): <https://docs.aws.amazon.com/AmazonRDS/latest/APIReference/API_PromoteReadReplica.html>
- [N4] Amazon RDS, Stopping an Amazon RDS DB instance temporarily:
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_StopInstance.html>
- [N5] Amazon RDS, Replicating automated backups to another AWS Region:
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_ReplicateBackups.html>; API
  StartDBInstanceAutomatedBackupsReplication:
  <https://docs.aws.amazon.com/AmazonRDS/latest/APIReference/API_StartDBInstanceAutomatedBackupsReplication.html>
- [N6] Amazon RDS, Supported Regions and DB engines for cross-Region automated backups:
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Concepts.RDS_Fea_Regions_DB-eng.Feature.CrossRegionAutomatedBackups.html>
- [N7] Amazon RDS, Stopping automated backup replication và Deleting replicated backups:
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/AutomatedBackups.StopReplicating.html>,
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/AutomatedBackups.Delete.html>; terraform-provider-aws v6.73.0,
  xoá `aws_db_instance_automated_backups_replication` gọi `StopDBInstanceAutomatedBackupsReplication`:
  <https://github.com/hashicorp/terraform-provider-aws/blob/v6.73.0/internal/service/rds/instance_automated_backups_replication.go>
- [N8] Amazon RDS, Restoring to a specified time from a replicated backup:
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/AutomatedBackups.PiTR.html>; API
  RestoreDBInstanceToPointInTime:
  <https://docs.aws.amazon.com/AmazonRDS/latest/APIReference/API_RestoreDBInstanceToPointInTime.html>
- [N9] Amazon RDS, Restoring a DB instance to a specified time (log giao dịch mỗi năm phút):
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_PIT.html>
- [N10] Amazon RDS, Using SSL with a PostgreSQL DB instance (`rds.force_ssl`):
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/PostgreSQL.Concepts.General.SSL.html>
- [N11] Amazon RDS, Using SSL/TLS to encrypt a connection to a DB instance (bundle toàn cầu):
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.SSL.html>
- [N12] AWS KMS API, DescribeKey (alias AWS định sẵn):
  <https://docs.aws.amazon.com/kms/latest/APIReference/API_DescribeKey.html>
- [N13] Route 53, Configuring failover in a private hosted zone:
  <https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/dns-failover-private-hosted-zones.html>
- [N14] Route 53, Types of Amazon Route 53 health checks (theo dõi CloudWatch alarm, calculated health check):
  <https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/health-checks-types.html>
- [N15] Route 53 API, HealthCheckConfig (`InsufficientDataHealthStatus`):
  <https://docs.aws.amazon.com/Route53/latest/APIReference/API_HealthCheckConfig.html>
- [N16] Route 53, Considerations when working with a private hosted zone và Associating more VPCs with a private hosted
  zone: <https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/hosted-zone-private-considerations.html>,
  <https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/hosted-zone-private-associate-vpcs.html>
- [N17] Amazon CloudWatch, Configuring how CloudWatch alarms treat missing data:
  <https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/alarms-and-missing-data.html>
- [N18] Amazon S3, Replicating objects, Requirements, What does Amazon S3 replicate:
  <https://docs.aws.amazon.com/AmazonS3/latest/userguide/replication.html>,
  <https://docs.aws.amazon.com/AmazonS3/latest/userguide/replication-requirements.html>,
  <https://docs.aws.amazon.com/AmazonS3/latest/userguide/replication-what-is-isnot-replicated.html>
- [N19] Amazon S3, Meeting compliance requirements with S3 Replication Time Control:
  <https://docs.aws.amazon.com/AmazonS3/latest/userguide/replication-time-control.html>
- [N20] Amazon S3, Setting up permissions for live replication:
  <https://docs.aws.amazon.com/AmazonS3/latest/userguide/setting-repl-config-perm-overview.html>
- [N21] Secrets Manager, Replicate secrets across Regions và Delete a secret:
  <https://docs.aws.amazon.com/secretsmanager/latest/userguide/create-manage-multi-region-secrets.html>,
  <https://docs.aws.amazon.com/secretsmanager/latest/userguide/manage_delete-secret.html>
- [N22] AWS Whitepaper, Disaster recovery options in the cloud:
  <https://docs.aws.amazon.com/whitepapers/latest/disaster-recovery-workloads-on-aws/disaster-recovery-options-in-the-cloud.html>
- [N23] AWS Well-Architected, REL13-BP02 Use defined recovery strategies to meet the recovery objectives:
  <https://docs.aws.amazon.com/wellarchitected/latest/reliability-pillar/rel_planning_for_recovery_disaster_recovery.html>
- [N24] Amazon Application Recovery Controller, Routing control và Region switch:
  <https://docs.aws.amazon.com/r53recovery/latest/dg/routing-control.html>,
  <https://docs.aws.amazon.com/r53recovery/latest/dg/region-switch.html>
- [N25] AWS Certified Solutions Architect - Professional (SAP-C03) exam guide:
  <https://docs.aws.amazon.com/aws-certification/latest/solutions-architect-professional-03/solutions-architect-professional-03.html>
- [N26] Amazon RDS, Working with a DB instance in a VPC (subnet group ở ít nhất hai AZ):
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_VPC.WorkingWithRDSInstanceinaVPC.html>
- [N27] AWS Systems Manager, endpoint SSM Agent cần (`ssm`, `ssmmessages`, `ec2messages`):
  <https://docs.aws.amazon.com/systems-manager/latest/userguide/setup-create-vpc.html>
- [N28] Amazon EC2, Set the time reference on your EC2 instance (`time.aws.com`):
  <https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/set-time.html>
- [N29] Amazon Linux 2023, danh sách gói (`postgresql17`, `bind-utils` của user data):
  <https://docs.aws.amazon.com/linux/al2023/release-notes/all-packages-AL2023.12.html>
- [N30] Amazon RDS, Multi-AZ DB instance deployments (standby đồng bộ ở AZ khác):
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Concepts.MultiAZSingleStandby.html>
- [N31] Amazon RDS, Encrypting Amazon RDS resources, mục Limitations (replica mã hoá, khoá KMS theo region):
  <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Overview.Encryption.html>
- [N32] AWS Organizations, Resource control policies ("RCPs do not apply to AWS managed keys for AWS Key Management
  Service"; dịch vụ RCP áp lên):
  <https://docs.aws.amazon.com/organizations/latest/userguide/orgs_manage_policies_rcps.html>
- [N33] IAM, AWS global condition context keys, `aws:SourceOrgID` (có trong request khi service principal gọi thay một
  account thành viên của tổ chức):
  <https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_condition-keys.html>
- [N34] Provider `hashicorp/aws`, `aws_db_instance`, `engine_version` (tiền tố version khi bật tự nâng minor,
  `engine_version_actual`): <https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_instance>
- [N35] GuardDuty RDS Protection (sự kiện đăng nhập của RDS for PostgreSQL):
  <https://docs.aws.amazon.com/guardduty/latest/ug/rds-protection.html>
- [N36] GuardDuty, Pricing in GuardDuty ("each account gets its own 30-day free trial", theo region):
  <https://docs.aws.amazon.com/guardduty/latest/ug/guardduty-pricing.html>
- [N37] Amazon VPC quotas (`VPCs per Region`, mặc định 5):
  <https://docs.aws.amazon.com/vpc/latest/userguide/amazon-vpc-limits.html>
- [N38] Amazon EC2 instance type quotas (`Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances`, mặc định 5
  vCPU): <https://docs.aws.amazon.com/ec2/latest/instancetypes/ec2-instance-quotas.html>
- [N39] Provider `hashicorp/aws`, `aws_db_instance`, mục Timeouts (`create` mặc định 40 phút):
  <https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_instance#timeouts>

Giá đọc 2026-11-17 (file Price List bulk công khai, trang giá):

- [P1] AmazonRDS `ap-southeast-1`:
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonRDS/current/ap-southeast-1/index.json>
- [P2] AmazonRDS `us-east-1`:
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonRDS/current/us-east-1/index.json>
- [P3] AmazonEC2 `ap-southeast-1` (instance, EBS, NAT Gateway):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonEC2/current/ap-southeast-1/index.csv>
- [P4] AmazonEC2 `us-east-1` (instance, EBS):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonEC2/current/us-east-1/index.csv>
- [P5] AmazonS3 `ap-southeast-1` (lưu, request, RTC sang `us-east-1`) và `us-east-1`:
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonS3/current/ap-southeast-1/index.json>,
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonS3/current/us-east-1/index.json>
- [P6] AmazonVPC (IPv4 công khai, interface endpoint) `ap-southeast-1`, `us-east-1`:
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonVPC/current/ap-southeast-1/index.json>,
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonVPC/current/us-east-1/index.json>
- [P7] AWSDataTransfer `ap-southeast-1` (`APS1-USE1-AWS-Out-Bytes`):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSDataTransfer/current/ap-southeast-1/index.json>
- [P8] AWS Secrets Manager pricing: <https://aws.amazon.com/secrets-manager/pricing/>
- [P9] Amazon Route 53 pricing: <https://aws.amazon.com/route53/pricing/>; Price List AmazonRoute53 (toàn cầu):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonRoute53/current/aws-other/index.json>
- [P10] AmazonCloudWatch `us-east-1` (alarm, metric, API):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonCloudWatch/current/us-east-1/index.json>
- [P11] AmazonEC2 `us-east-1` (NAT Gateway):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonEC2/current/us-east-1/index.csv>
- [P12] Amazon Application Recovery Controller pricing:
  <https://aws.amazon.com/application-recovery-controller/pricing/>
- [P13] AmazonGuardDuty `ap-southeast-1`, `us-east-1`, đọc 2026-12-02 (usage type `<APS1|USE1>-PaidRDSvCPUMonitored`,
  `-PaidEventsAnalyzed`, `-PaidEventsAnalyzed-Bytes`, `-PaidS3DataEventsAnalyzed`):
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonGuardDuty/current/ap-southeast-1/index.json>,
  <https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonGuardDuty/current/us-east-1/index.json>; GuardDuty
  pricing: <https://aws.amazon.com/guardduty/pricing/>

[sc-state]: ../docs/session-checks.md#trạng-thái-account-trước-buổi
[sc-types]: ../docs/session-checks.md#kiểm-loại-instance-và-version
[sc-plugin]: ../docs/session-checks.md#plugin-session-manager
[sc-mark]: ../docs/session-checks.md#mốc-thời-gian-của-buổi
[sc-cap]: ../docs/session-checks.md#trần-giờ-và-mốc-gỡ
[sc-sweep]: ../docs/session-checks.md#quét-sót-cuối-buổi
[sc-cost]: ../docs/session-checks.md#đo-phí-thật
[sc-hidden]: ../docs/session-checks.md#phí-ẩn-của-nền-tổ-chức
[infra-org]: https://github.com/anhnvcoder/svp-infra/blob/main/aws/modules/org-policies/main.tf
