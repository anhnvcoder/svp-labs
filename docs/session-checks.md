# Kiểm buổi của lab SAP

Trang tra cứu khuôn chung trước và sau mỗi buổi lab trên account AWS: kiểm gì, vì sao, lệnh chỉ đọc mẫu, mong đợi và dán lại gì.
Mỗi mục đến từ một bài học của buổi stg đầu tiên và đường chính `svp-infra` sau buổi đó. README của từng bài viết lệnh cụ thể (loại
instance, quota, thứ tự gỡ của bài) và trỏ về đây; trang này không chép lại lệnh của bài. Trang không dựng gì: lệnh ở đây chỉ đọc,
chỉ lệnh Cost Explorer tính phí, 0,01 USD mỗi request ([mục Đo phí thật](#đo-phí-thật)). Mọi lệnh chạm account, người học chạy.

Thứ tự trong một buổi:

```mermaid
flowchart LR
  A["Trạng thái account"] --> B["Loại instance, version"] --> C["Plugin SSM"] --> D["mốc session-start"]
  D --> E["dựng, đo"] --> F["mốc gỡ: gỡ"] --> G["quét sót"] --> H["sau 24–48 giờ: đo phí thật"]
```

1. [Trạng thái account trước buổi](#trạng-thái-account-trước-buổi): account sạch, không buổi khác cùng ngày, đủ quota.
2. [Kiểm loại instance và version](#kiểm-loại-instance-và-version): API của region nhận đúng giá trị bài dùng.
3. [Plugin Session Manager](#plugin-session-manager): chỉ khi bài mở `ssm start-session`.
4. [Mốc thời gian của buổi](#mốc-thời-gian-của-buổi) và [Trần giờ và mốc gỡ](#trần-giờ-và-mốc-gỡ): giờ của từng pha, lúc phải gỡ.
5. [Quét sót cuối buổi](#quét-sót-cuối-buổi): sweep của bài rồi sweep của đường chính.
6. [Đo phí thật](#đo-phí-thật) và [Phí ẩn của nền tổ chức](#phí-ẩn-của-nền-tổ-chức): số thật để so với bảng `## Chi phí` của bài.

Khuôn chung của mọi lệnh `aws` ở trang này và ở README bài ([`terraform-commands.md`](terraform-commands.md#lệnh-aws-trong-readme)):
profile trong chính lệnh (`AWS_PROFILE=<profile> aws …` hay `--profile`), `--region` ghi rõ, `--no-cli-pager`, `--query` chỉ lấy
cột cần đọc. `make aws-cmd-check DIRS=<bài>` kiểm ba điều đầu trên mọi `.md` và script của bài. Ví dụ dưới dùng account `svp-stg`,
profile `anhnv-stg`, region `ap-southeast-1`; bài chạy ở account hay region khác đổi profile, region và biến account của lệnh.
Lệnh Cost Explorer ở [Đo phí thật](#đo-phí-thật) giữ profile `anhnv-sso` và `us-east-1` (dữ liệu chi phí của cả tổ chức nằm ở
đó), chỉ đổi biến account.

## Trạng thái account trước buổi

Vì sao: `sweep.sh` của đường chính đọc mọi tài nguyên tag `Project=svp` ở region nhà, còn ở `us-east-1` chỉ đọc loại toàn cục, CloudFront
và loại baseline giữ ở đó; tài nguyên lab cũng mang tag `Project`. Account còn sót
từ buổi trước hay đang có buổi stg, prd dựng thì sweep cuối buổi lab không phân biệt được của ai. Cost Explorer chỉ tách phí theo account
và ngày UTC, nên hai buổi trên cùng account trong cùng ngày UTC cho một số gộp không tách được. Luật: **một buổi một account-ngày**. Hai
buổi lab không chạy trên cùng account trong cùng ngày UTC, cũng không trùng ngày UTC với buổi stg, prd; gộp hai phần vào một buổi chỉ khi
README bài nói cách tách số (theo dịch vụ khác nhau) hay chấp nhận số gộp.

Checklist, trước mốc `session-start`:

1. **Không buổi nào khác trong ngày UTC hôm nay.** Hai lệnh dưới báo buổi hôm nay ở bất kỳ account nào, không lọc theo
   account: dòng của buổi trên account khác không vi phạm luật, nhưng thư mục không ghi account, nên không chắc thì dời buổi sang
   ngày UTC khác. Từ gốc repo `svp-labs`, rồi từ gốc bản clone `svp-infra`:

   ```sh
   find .session -maxdepth 1 -name "*-$(date -u +%Y%m%d)T*"
   ```

   ```sh
   find .session -maxdepth 1 -name "$(date -u +%Y%m%d)T*"
   ```

   - **Mong đợi:** cả hai không in dòng nào (hay `No such file or directory` khi repo chưa có buổi nào). Có dòng: đã có buổi trên
     account đó hôm nay, dời buổi lab sang ngày UTC khác.

2. **Account sạch.** Từ gốc bản clone `svp-infra`, với biến account đã export theo mục [Mở terminal][infra-terminal] của runbook buổi
   stg, cho mỗi account env bài chạm (`stg`, và `prd` khi bài chạm prd):

   ```sh
   aws/scripts/sweep.sh stg
   ```

   - **Mong đợi:** exit 0; dòng `kept` là phần đường chính giữ giữa các buổi, không tính. Có tài nguyên sót: không mở buổi lab, dọn
     theo lệnh sweep in ra trước.
   - **Dán lại** dòng cuối của output.

3. **Quota đủ.** README bài liệt kê quota mà bài tiêu thụ đáng kể (VPC mỗi region, EIP, NAT, TGW, VPN, instance RDS, cluster ElastiCache,
   vCPU on-demand…) cùng mức cần. Khuôn: tìm mã quota theo tên, rồi đọc mức đang áp cho account. Ví dụ VPC mỗi region:

   ```sh
   code=$(AWS_PROFILE=anhnv-stg aws --no-cli-pager service-quotas list-aws-default-service-quotas --region ap-southeast-1 \
     --service-code vpc --query "Quotas[?QuotaName=='VPCs per Region'].QuotaCode | [0]" --output text)
   AWS_PROFILE=anhnv-stg aws --no-cli-pager service-quotas get-service-quota --region ap-southeast-1 \
     --service-code vpc --quota-code "$code" --query 'Quota.[QuotaName,Value]' --output text
   ```

   - **Mong đợi:** `VPCs per Region` và một số không nhỏ hơn mức README bài cần cộng số đang dùng. `get-service-quota` báo
     `NoSuchResourceException` thì account chưa có mức áp riêng (account mới như `svp-network`): đọc mức mặc định bằng cùng lệnh với
     `get-aws-default-service-quota` thay `get-service-quota`.
   - **Thiếu:** xin thêm ở console Service Quotas (**Request increase at account level**) hay
     `service-quotas request-service-quota-increase`, chờ `APPROVED` rồi mới mở buổi; không mở buổi với quota thiếu.
   - Account thành viên của tổ chức luôn ở gói trả tiền (`plan_state` của [`preflight.sh`][infra-preflight]): không cần kiểm gói Free.

Nguồn: [GetServiceQuota](https://docs.aws.amazon.com/servicequotas/2019-06-24/apireference/API_GetServiceQuota.html) ("If the applied
quota value is not available for a quota, the quota is not retrieved"), [Amazon VPC
quotas](https://docs.aws.amazon.com/vpc/latest/userguide/amazon-vpc-limits.html) (tên `VPCs per Region`, mặc định 5), đọc 2026-12-01.

## Kiểm loại instance và version

Vì sao: ở buổi stg, `kafka.t3.small` còn trong trang tài liệu cỡ broker MSK nhưng API của region từ chối (`Unsupported InstanceType`)
lúc apply, khi các tài nguyên khác đã dựng và tính tiền ([Lỗi khác của buổi][infra-stg-errors]). Câu trả lời của API ở đúng region,
AZ của bài là nguồn đúng; tài liệu thì không. Mỗi README bài có một lệnh chỉ đọc cho mỗi loại instance, node, class và version engine bài
dùng, theo khuôn dưới; không thấy giá trị thì đổi biến của bài sang giá trị thay thế mà validation của biến cũng nhận (README bài nêu).

| Dịch vụ | Lệnh chỉ đọc | Trả lời |
| --- | --- | --- |
| EC2 | `ec2 describe-instance-type-offerings --location-type availability-zone` | AZ có loại instance đó |
| RDS, Aurora | `rds describe-orderable-db-instance-options --engine <engine>` | version engine, AZ cho mỗi class |
| DMS | `dms describe-orderable-replication-instances` | version engine, AZ cho mỗi class replication instance |
| ElastiCache | `elasticache describe-cache-engine-versions` | version engine và họ parameter group |

Ví dụ với giá trị thật của các bài (`t4g.micro` của bastion `multi-region-dr`, `db.t4g.micro` PostgreSQL 17 và `dms.t3.micro` của
`dms-migration`, Valkey của `data-scaling`):

```sh
AWS_PROFILE=anhnv-stg aws --no-cli-pager ec2 describe-instance-type-offerings --region ap-southeast-1 \
  --location-type availability-zone --filters Name=instance-type,Values=t4g.micro \
  --query 'InstanceTypeOfferings[].Location' --output text
AWS_PROFILE=anhnv-stg aws --no-cli-pager rds describe-orderable-db-instance-options --region ap-southeast-1 \
  --engine postgres --db-instance-class db.t4g.micro \
  --query "OrderableDBInstanceOptions[?starts_with(EngineVersion, '17.')].EngineVersion" --output text
AWS_PROFILE=anhnv-stg aws --no-cli-pager dms describe-orderable-replication-instances --region ap-southeast-1 \
  --query "OrderableReplicationInstances[?ReplicationInstanceClass=='dms.t3.micro'].[EngineVersion,join(',', AvailabilityZones)]" \
  --output text
AWS_PROFILE=anhnv-stg aws --no-cli-pager elasticache describe-cache-engine-versions --region ap-southeast-1 \
  --query "CacheEngineVersions[?Engine=='valkey'].[EngineVersion,CacheParameterGroupFamily]" --output text
```

- **Mong đợi:** mỗi lệnh in ít nhất một dòng; dòng đó có AZ bài đặt subnet, version bài ghim (hay họ version khi bài để AWS chọn minor),
  họ parameter group bài dùng.
- **Không in gì, hay thiếu AZ, version của bài:** không mở buổi; đổi biến theo README bài rồi kiểm lại.
- **Dán lại** output của các lệnh.
- **Không có API:** ElastiCache không có lệnh liệt kê loại node (`cache.t4g.micro`…) theo region; AWS ghi loại node có thể khác giữa
  các region và trỏ tới trang giá. README bài ghi rủi ro này vào bảng "Lỗi apply đã biết" của bài. Lambda, Step Functions, DynamoDB,
  SQS không có loại instance để kiểm.

Nguồn: [DescribeInstanceTypeOfferings](https://docs.aws.amazon.com/AWSEC2/latest/APIReference/API_DescribeInstanceTypeOfferings.html),
[DescribeOrderableDBInstanceOptions](https://docs.aws.amazon.com/AmazonRDS/latest/APIReference/API_DescribeOrderableDBInstanceOptions.html),
[DescribeOrderableReplicationInstances](https://docs.aws.amazon.com/dms/latest/APIReference/API_DescribeOrderableReplicationInstances.html),
[DescribeCacheEngineVersions](https://docs.aws.amazon.com/AmazonElastiCache/latest/APIReference/API_DescribeCacheEngineVersions.html),
[ElastiCache: Supported node types by AWS
Region](https://docs.aws.amazon.com/AmazonElastiCache/latest/dg/CacheNodes.SupportedTypes.html), đọc 2026-12-01.

## Plugin Session Manager

Vì sao: ở buổi stg, tunnel `ssm start-session` tới bastion rớt nhiều lần với plugin cũ trên máy người học; bản mới giữ tunnel cả buổi
([Tunnel SSM rớt][infra-stg-tunnel]). Đường chính đặt ngưỡng ở biến `ssm_plugin_min` của [`preflight.sh`][infra-preflight], cao hơn mức
tối thiểu AWS ghi ở trang cài plugin.

Áp dụng khi bài dùng `aws ssm start-session` (shell hay port forwarding). Run Command (`ssm send-command`) chạy lệnh qua agent trên
instance, không cần plugin trên máy.

Từ gốc bản clone `svp-infra`:

```sh
aws/scripts/preflight.sh plugin
```

- **Mong đợi:** `ok    session-manager-plugin <bản cài> (at least <ngưỡng>)`, exit 0.
- **`FAIL`:** cài bản hiện tại theo link trong dòng `FAIL` (trang cài plugin của AWS), rồi chạy lại.
- **Dán lại** dòng `ok` hay `FAIL`.

Nguồn: [Install the Session Manager plugin for the AWS
CLI](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) (plugin cần cho
phiên Session Manager từ AWS CLI; mức tối thiểu AWS yêu cầu), đọc 2026-12-01.

## Mốc thời gian của buổi

Vì sao: giờ của từng pha là số đo cho ADR kết luận (dựng mất bao lâu, gỡ mất bao lâu) và là căn cứ của [trần giờ](#trần-giờ-và-mốc-gỡ).
Đường chính ghi mốc vào `timeline.tsv` của thư mục buổi (hàm `mark` của [`lib.sh`][infra-lib]; số phút của phụ lục ADR lấy từ đó); lab
ghi cùng định dạng: giờ UTC, giây epoch, tên mốc, cách nhau bằng tab.

Ghi một mốc (đổi `session-start` thành tên mốc), từ terminal đã export `SVP_LAB_SESSION_DIR` theo
[Thư mục buổi](terraform-commands.md#thư-mục-buổi):

```sh
printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" session-start >> "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
```

Mốc tối thiểu, theo thứ tự: `session-start` (xong [Trạng thái account](#trạng-thái-account-trước-buổi)), `apply-start`, `apply-end`,
`measure-end`, `destroy-start`, `destroy-end`, `sweep-ok`. README bài thêm mốc riêng (mỗi root, mỗi phép đo) khi cần số của pha đó.

In thời gian giữa hai mốc (ví dụ `apply-start` tới `apply-end`):

```sh
awk -F '\t' -v a=apply-start -v b=apply-end '$3 == a { s = $2 } $3 == b { e = $2 }
  END { if (s && e) printf "%s -> %s: %d phút %d giây\n", a, b, (e - s) / 60, (e - s) % 60; else print "thiếu mốc" }' \
  "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
```

- **Mong đợi:** một dòng `apply-start -> apply-end: N phút N giây`; `thiếu mốc` khi một trong hai mốc chưa ghi.
- **Dán lại** `timeline.tsv` cuối buổi (`cat "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"`): nó không có account ID hay tên tài nguyên.

## Trần giờ và mốc gỡ

Vì sao: tài nguyên tính tiền theo giờ tới khi gỡ xong, và apply đỏ giữa chừng vẫn tính tiền phần đã dựng ([Chi phí của buổi
stg][infra-stg-cost]). Trần giờ chặn một buổi kéo dài vì một phép đo không ra.

- **Thời gian ước** của bài là tổng dựng + đo + gỡ ở hàng `Thời gian` của bảng tóm tắt đầu README bài, không tính phần tuỳ chọn; hàng ghi
  khoảng thì lấy cận trên.
- **Trần giờ** = thời gian ước × 1,5, làm tròn lên bội số của 15 phút, tính từ mốc `session-start`. Bài có nhiều root chạy ở buổi riêng
  (`data-scaling`) có một trần cho mỗi root; gộp hai root vào một buổi thì trần là tổng hai trần.
- **Mốc gỡ** = trần giờ − thời gian gỡ ước. Tới mốc gỡ thì sang bước gỡ của bài dù phép đo chưa xong; số đo dở ghi lại như vậy.
- **Dừng sớm hơn mốc gỡ:** lỗi mà bảng "Lỗi apply đã biết" của bài ghi là "sang gỡ".

Ví dụ `serverless-variant`: dựng ~10 + đo ~50 + gỡ và quét ~10 = 70 phút; × 1,5 = 105 phút, đã là bội của 15: trần 1 giờ 45; mốc gỡ
105 − 10 = 95 phút sau `session-start`.

Xem đã qua bao nhiêu phút từ `session-start`:

```sh
awk -F '\t' -v now="$(date +%s)" '$3 == "session-start" { s = $2 }
  END { if (s) printf "%d phút từ session-start\n", (now - s) / 60; else print "thiếu mốc session-start" }' \
  "${SVP_LAB_SESSION_DIR:?}/timeline.tsv"
```

- **Mong đợi:** `N phút từ session-start`; N tới mốc gỡ của bài thì gỡ.

## Quét sót cuối buổi

Vì sao: buổi chỉ xong khi không còn gì tính tiền. Tài nguyên quên gỡ tính tiền suốt ngày, còn budget và Cost Anomaly Detection báo trễ
khoảng một ngày ([Chi phí của buổi stg][infra-stg-cost]). Sweep chỉ đọc API của AWS, nên chạy được cả khi apply hay destroy dở,
hay khi state mất.

Thứ tự, sau khi gỡ mọi root của bài theo [Gỡ](terraform-commands.md#gỡ) (root phụ thuộc gỡ ngược thứ tự dựng):

1. Mốc `destroy-end`.
2. **Sweep của bài** (`<bài>/scripts/sweep.sh`, lệnh và mong đợi ở mục `## Dọn dẹp` của README bài): đọc theo tag `Lab` hay tiền tố tên
   của bài, kể cả account mà đường chính không quét (`svp-network` của `multi-account-networking`). Ví dụ, từ gốc repo `svp-labs`:

   ```sh
   serverless-variant/scripts/sweep.sh
   ```

3. **Sweep của đường chính** cho mỗi account env bài chạm, từ gốc bản clone `svp-infra` (lệnh theo [Quét sót][infra-sweep] của runbook
   gỡ stg):

   ```sh
   aws/scripts/sweep.sh stg
   ```

4. Hai lượt đều exit 0 thì ghi mốc `sweep-ok`. Một lượt còn liệt kê tài nguyên: xoá bằng lệnh script in ra (hay plan `-destroy` lại
   root còn tài nguyên trong state), rồi chạy lại cả hai lượt.

- **Mong đợi:** sweep của bài in dòng sạch theo README bài; [`sweep.sh`][infra-sweep-sh] của đường chính exit 0.
- **Dán lại** dòng cuối của mỗi lượt.

## Đo phí thật

Vì sao: buổi stg đo được khoảng một nửa số ước, vì buổi ngắn hơn giả định, tải nhẹ và một số khoản nằm trong hạn mức miễn phí (đoạn "Đo
và ước" ở [chương 15. Chi phí][infra-cost]). Số ở bảng `## Chi phí` của bài chỉ là ước; ADR kết luận cần số đo.

Cách tính: **phí của buổi = tổng Cost Explorer của account đó trong ngày UTC của buổi, theo dịch vụ, trừ phí giữ mỗi ngày của account
đó**. Phí giữ mỗi ngày theo account nằm ở dòng "Đo, tháng 11/2026" của bảng phí giữ trong [chương 15. Chi phí][infra-cost] (nguồn
duy nhất của số đó). Phép trừ đúng khi luật [một buổi một account-ngày](#trạng-thái-account-trước-buổi) được giữ; tổng còn thuế nên
chỉ xấp xỉ.

Chạy sau buổi 24–48 giờ: Cost Explorer cần khoảng 24 giờ để có số của ngày, và số của tháng hiện tại có thể cập nhật muộn hơn. Lệnh chạy
ở account management (profile `anhnv-sso`, Cost Explorer ở `us-east-1`), lọc theo account của buổi (`LINKED_ACCOUNT`), nhóm theo dịch vụ.
Output chỉ có tên dịch vụ và số tiền, không có account ID. Từ terminal đã export `SVP_LAB_SESSION_DIR` của buổi và biến account (macOS
`date`):

```sh
d=$(basename "${SVP_LAB_SESSION_DIR:?}" | sed -E 's/.*-([0-9]{4})([0-9]{2})([0-9]{2})T[0-9]{6}Z$/\1-\2-\3/')
e=$(date -j -v+1d -f %Y-%m-%d "$d" +%Y-%m-%d)
AWS_PROFILE=anhnv-sso aws --no-cli-pager ce get-cost-and-usage --region us-east-1 \
  --time-period "Start=$d,End=$e" --granularity DAILY --metrics UnblendedCost \
  --filter "{\"Dimensions\":{\"Key\":\"LINKED_ACCOUNT\",\"Values\":[\"$SVP_AWS_STG_ACCOUNT_ID\"]}}" \
  --group-by Type=DIMENSION,Key=SERVICE \
  --query 'ResultsByTime[].Groups[].[Keys[0],Metrics.UnblendedCost.Amount]' --output text
```

- **Mong đợi:** mỗi dòng một dịch vụ và số USD của ngày đó; có dòng của mọi dịch vụ bài dựng, cùng dòng nền (KMS, GuardDuty,
  CloudWatch…) có cả ngày không buổi. Một request, 0,01 USD.
- **Tính:** cộng các dòng, trừ phí giữ mỗi ngày của account; so với phí mỗi buổi ở bảng `## Chi phí` của bài. Dòng dịch vụ bài không dựng
  mà cao hơn ngày thường là [phí ẩn](#phí-ẩn-của-nền-tổ-chức) hay tài nguyên sót.
- **Dán lại** output và ngày `d`; số vào mục `## Sau buổi` của README bài.

Nguồn: [Use Cost Explorer](https://docs.aws.amazon.com/cost-management/latest/userguide/bcm-lite-cost-explorer.html) ("Each paginated
API request results in a charge of $0.01", "It takes AWS about 24 hours to prepare your current month's data", "some data might be
updated later than 24 hours"), [AWS Cost Explorer pricing](https://aws.amazon.com/aws-cost-management/aws-cost-explorer/pricing/),
đọc 2026-12-01.

## Phí ẩn của nền tổ chức

Vì sao: account của buổi lab không trống. Tổ chức bật sẵn dịch vụ bảo mật cho mọi account thành viên, và các dịch vụ đó tính tiền theo
lượng tài nguyên, lưu lượng mà bài tạo ra, ngoài state của bài. Bảng `## Chi phí` của bài có dòng cho phần GuardDuty mà tài nguyên của
bài kéo theo (theo luật nguồn giá của bảng đó), hay một câu có nguồn vì sao phần đó bằng 0.

- **GuardDuty:** bật cho mọi account thành viên, cả account vào sau, mọi gói bảo vệ (`auto_enable = "ALL"` ở
  [`guardduty.tf`][infra-guardduty]): S3 data events, EKS audit logs, quét malware EBS, RDS login events, Lambda network logs, Runtime
  Monitoring. GuardDuty không tự cài agent Runtime Monitoring (`EC2_AGENT_MANAGEMENT` và hai cấu hình agent khác là `NONE`). Bài có bucket
  S3, RDS hay Aurora, Lambda, EC2 và lưu lượng VPC thì GuardDuty tính phí theo tài nguyên, sự kiện, log của chúng; đơn vị tính của từng
  gói ở trang giá GuardDuty.
- **Dùng thử 30 ngày:** mỗi account được dùng thử GuardDuty 30 ngày ở mỗi region khi GuardDuty bật lần đầu ở đó, kể cả account mới vào
  tổ chức như `svp-network`. Trong dùng thử GuardDuty không tính phí, nên buổi chạy trong dùng thử đo thấp hơn buổi sau dùng thử; trang
  Usage của console GuardDuty hiện phí ước.
- **Inspector** chỉ quét ECR; **Security Hub**, **Config** tắt theo [`paid-features.json`][infra-paid]: bài không tạo phí của chúng.

Nguồn: [Pricing in GuardDuty](https://docs.aws.amazon.com/guardduty/latest/ug/guardduty-pricing.html) ("each account gets its own 30-day
free trial", bảng gói bảo vệ), [Amazon GuardDuty pricing](https://aws.amazon.com/guardduty/pricing/), đọc 2026-12-01.

[infra-terminal]: https://github.com/anhnvcoder/svp-infra/blob/main/docs/runbooks/session-stg.md#mở-terminal
[infra-preflight]: https://github.com/anhnvcoder/svp-infra/blob/main/aws/scripts/preflight.sh
[infra-lib]: https://github.com/anhnvcoder/svp-infra/blob/main/aws/scripts/lib.sh
[infra-sweep]: https://github.com/anhnvcoder/svp-infra/blob/main/docs/runbooks/session-stg-teardown.md#3031-quét-sót
[infra-sweep-sh]: https://github.com/anhnvcoder/svp-infra/blob/main/aws/scripts/sweep.sh
[infra-stg-errors]: https://github.com/anhnvcoder/svp-infra/blob/main/docs/handbook/16-stg-session.md#lỗi-khác-của-buổi
[infra-stg-tunnel]: https://github.com/anhnvcoder/svp-infra/blob/main/docs/handbook/16-stg-session.md#tunnel-ssm-rớt
[infra-stg-cost]: https://github.com/anhnvcoder/svp-infra/blob/main/docs/handbook/16-stg-session.md#chi-phí
[infra-cost]: https://github.com/anhnvcoder/svp-infra/blob/main/docs/handbook/15-cost.md#chi-phí
[infra-guardduty]: https://github.com/anhnvcoder/svp-infra/blob/main/aws/security/guardduty.tf
[infra-paid]: https://github.com/anhnvcoder/svp-infra/blob/main/aws/paid-features.json
