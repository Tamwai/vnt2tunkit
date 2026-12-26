# VNT2 TunKit（内核 TUN 自适应版）

让安卓手机以**内核 TUN**方式运行 VNT2 v2.0，按网络状态自动启停、自动切换方案，并提供 Web 管理面板（另有 VNT2 原生面板可查看节点状态）。

## 一、适用前提

- Root 设备，已装 Magisk（minMagisk 24000）、KernelSU 或 SukiSU
- arm64-v8a 架构（模块内置的是 aarch64 musl 静态二进制）
- 一个可用的 VNT 服务端（可用公共服务端 `vnt2.rustvnt.com:29872` 体验，正式使用建议自建）

不满足以上条件就不要刷入。

## 二、这个模块解决什么问题

- VNT2 以 **Root 内核 TUN** 方式运行，不占用 Android 系统 VpnService，状态栏不出 VPN 图标。
- **按网络状态自动运行/停止、自动切换方案**：Wi-Fi / 移动数据 / 离线，以及指定 SSID，各自走不同配置。
- **Web 面板**：
  - 模块面板（`127.0.0.1:8900`）：唯一管理入口，状态/策略/方案/高级四标签，启停、选方案、编辑方案、配网络条件、配分流规则、看在线设备
  - VNT2 原生面板（默认 `127.0.0.1:18999`，启动前自动避让被占用端口）：由 vnt2_web 提供，只能查看连接状态、虚拟 IP、在线节点等原生信息，配置不要在那边改
  - 两个面板共用同一个访问令牌

## 三、VNT2 版本与二进制

模块内置 VNT2 **v2.0.13** 的 arm64 二进制，来自官方 release：
https://github.com/vnt-dev/vnt/releases/tag/v2.0.13

| 文件 | 实际程序 | 用途 |
|---|---|---|
| `files/vnt2` | vnt2_web | 模块实际调用：加载 TOML 配置、拉起隧道、提供原生面板 |
| `files/vnt2_cli` | vnt2_cli | 纯命令行，手动调试用 |
| `files/vnt2_ctrl` | vnt2_ctrl | 控制已运行的 cli，手动调试用 |

v2.0 与 1.x 配置格式不兼容：v2.0 用 TOML（`network_code` / `server` / `password`），1.x 用 YAML（`token` / `server_address`）。本模块全部按 v2.0 写，不要拿 1.x 的配置往里填。

启动命令（由 `profile.sh` 自动执行，不用手敲）：

```sh
vnt2_web --addr 127.0.0.1:18999 --conf state/active.run.conf --token <令牌>
```

`--addr` 取自 `web.conf` 的 `native_addr`（端口被占用时自动 +100 避让并写回），令牌复用模块面板的 `web_token`。运行配置是 `state/active.run.conf`：启动时由 active.conf 复制生成，服务器域名经 DoH 解析成 IP 写进副本（root 进程 DNS 可能被透明代理拦截），原始方案仍填域名。

## 四、分层原理

1. **自建网卡在哪一层**：Linux 内核 L3 层 TUN 虚拟网卡。由 VNT2 进程自己打开 `/dev/tun` 创建，不经过安卓 VpnService 授权框架，因此不占用系统那个唯一的 VPN 通道。
2. **Web 界面与网卡是否对应**：一一对应。网卡、隧道、原生面板都由同一个 vnt2_web 进程创建/持有；面板读到的网卡名、IP、连接状态就是内核真实状态。路由表是独立于进程的，由 `route.sh` / `split.sh` 按配置注入。

## 五、目录结构

```
vnt2tunkit/
├── module.prop              # 模块信息
├── service.sh               # 开机自启：拉起 monitor 守护 + 模块 Web 服务
├── uninstall.sh             # 卸载清理（含分流规则清理）
├── META-INF/                # 刷入入口（Magisk / KSU 兼容）
├── README.md
└── files/
    ├── vnt2                 # vnt2_web（隧道 + 原生面板，模块调用）
    ├── vnt2_cli             # vnt2_cli（手动调试）
    ├── vnt2_ctrl            # vnt2_ctrl（手动调试）
    ├── REPLACE_BINARY.txt   # 二进制来源与换版本说明
    ├── bin/
    │   ├── netdetect.sh      # 网络状态检测（wifi/mobile/offline + SSID）
    │   ├── profile.sh        # 策略解析、决策、启停/切方案核心
    │   ├── monitor.sh        # 常驻守护：轮询 + 防抖 + 应用策略
    │   ├── precheck.sh       # 启动前冲突检测
    │   ├── route.sh          # 注入内网网段路由（不动默认路由）
    │   ├── split.sh          # 按应用/目的地址分流（ip rule + 独立路由表）
    │   ├── webd.sh           # 模块 Web 服务启停（busybox httpd + token）
    │   └── ctl.sh            # 终端控制面板
    ├── conf/
    │   ├── policy.conf       # 策略规则：状态/SSID → 启停 + 方案
    │   ├── split.conf        # 分流规则（应用 uid / 目的 CIDR / 排除地址）
    │   ├── web.conf          # 两个面板的端口（模块 8900 / 原生 18999）
    │   ├── web_token         # 访问令牌（脚本生成，勿手改）
    │   ├── active.conf       # 当前生效的 TOML 配置（脚本生成，勿手改）
    │   ├── active.route      # 当前生效路由（脚本生成，勿手改）
    │   └── profiles/         # 各套方案（TOML + route）
    │       ├── wifi.conf / wifi.route
    │       ├── mobile.conf / mobile.route
    │       └── offline.conf / offline.route
    ├── web/
    │   ├── index.html         # 模块管理界面（单文件，无外部依赖）
    │   └── cgi-bin/api.sh     # 后端接口（JSON）
    ├── state/                # 运行时状态（进程号、当前方案、手动锁定）
    └── log/                  # monitor.log / webd.log
```

`state/`、`log/`、`web_token`、`active.conf`、`active.route` 都是运行时生成，刷入后不用手动创建。

## 六、安装与卸载

**安装**
1. 在 Magisk / KernelSU / SukiSU 里刷入 zip，重启。
2. 打开模块面板（KernelSU / SukiSU 可点模块 WebUI 入口，自动带令牌；Magisk 见下方说明；或浏览器打开 `http://127.0.0.1:8900` 填令牌）。

> **Magisk 用户注意**：Magisk 官方管理器没有 WebUI 功能，模块卡片上不会有面板入口，需要另外装一个 WebUI 宿主 App 才能点开。推荐 [WebUI X](https://github.com/MMRLApp/WebUI-X-Portable/releases)（包名 `com.dergoogler.mmrl.wx`），装好后在里面打开本模块即可，令牌自动带上。
>
> 不要用旧的 KSUWebUI（`io.github.a13e300.ksuwebui`）：它的 WebView 不放行 http 明文页面，点开会报 `ERR_CLEARTEXT_NOT_PERMITTED`，页面加载不出来。这不是模块被 Magisk 限制，模块和面板本身运行正常，只是宿主 App 拦了 `http://127.0.0.1:8900`。遇到这个报错时，换 WebUI X，或直接用手机浏览器打开 `http://127.0.0.1:8900` 并填入令牌（令牌在模块目录 `files/conf/web_token`）。
3. 首次使用引导会提示去方案页填配置：`network_code`、`server`、`password`、虚拟 IP；也可以切「粘贴配置」整段粘贴桌面版/客户端复制的配置，或「从客户端导入」读取本机 VNT 客户端已有配置。
4. 保存后重启隧道，状态页确认运行正常。

**卸载**

在 Magisk / KernelSU 里移除模块即可。`uninstall.sh` 会自动清理 vnt2 进程、分流规则和运行时状态。如需手动卸载：

```sh
su
sh /data/adb/modules/vnt2tunkit/uninstall.sh
```

升级时 KernelSU 分支会保留 `conf/` 下的自定义方案和策略，不会清空。

## 七、刷入前必做

1. 确认二进制架构匹配：内置的是 arm64（aarch64 musl），arm32 / x86 设备不能用。换版本见 `REPLACE_BINARY.txt`。
2. 填 `files/conf/profiles/wifi.conf` 的 `network_code`、`server`、`password`：
   - `network_code`：VNT 网络编号，同一编号的设备才互通
   - `server`：服务端地址数组，支持 `quic://`、`tcp://`、`wss://`，例如 `["quic://1.2.3.4:29872"]`
   - `password`：组网密码，同一网络的设备必须一致；留空则不加密
3. 按实际服务端网段改 `wifi.route` 的 `VNT_LAN`（默认 `10.14.0.0/24` 仅作示例），`TUN_DEV` 要和 TOML 里的 `tun_name` 一致。
4. 不需要改启动参数：模块已按 v2.0.13 的 `--conf` / `--addr` / `--token` 配置好。若换过 vnt2 版本，用 `<新二进制> --help` 确认这三个参数仍在。

## 八、Web 管理界面怎么用

**模块面板（8900）**

```sh
su
sh /data/adb/modules/vnt2tunkit/files/bin/webd.sh status
# 输出会给出 http://127.0.0.1:8900 与访问令牌
```

浏览器打开 `http://127.0.0.1:8900`，首次进入输入令牌（存 localStorage，只需一次）。

界面能力（四标签，主题自动/浅色/深色）：
- **状态**：当前网络/接口/SSID、监控进程、隧道是否在跑、本机虚拟 IP、当前方案与策略（自动/锁定）、启停/重启、在线设备（节点延迟/流量）、运行日志、关于（模块与内核版本）
- **策略**：点方案名即锁定；「恢复自动策略」回到按网络自动切换；网络条件（轮询间隔、防抖、回写开关、Wi-Fi/移动数据/离线三段启用+方案、SSID 通配规则）；设备码（防固定 IP 冲突，可一键读取本机客户端设备码）
- **方案**：方案列表（编辑/复制/删除）、新建方案、从客户端导入；编辑页支持按字段填与粘贴配置互转，字段覆盖官方配置全集，保存有防呆（占位符/缺 server/缺 ip 拒绝，tun_name/device_mode 自动修正）
- **高级**：分流（开关、模式仅内网可达/全隧道、应用多选、目的 CIDR、排除 CIDR）、冲突检测、面板令牌、原生面板入口

**VNT2 原生面板（18999）**

由 vnt2_web 提供，查看虚拟 IP、在线节点、连接模式等原生信息。地址由 `web.conf` 的 `native_addr` 决定，从模块面板点「打开 VNT 管理界面」可直接进入。隧道未运行时打不开。

**安全说明**：两个面板都只绑 `127.0.0.1`，API 校验 token，避免同机其他 App 直接调用。不要把 `web.conf` 的 `port` 或 `native_addr` 换成对外地址。

## 九、配置到底在哪编辑（避免互相踩）

| 改什么 | 在哪改 | 为什么 |
|---|---|---|
| 隧道参数（network_code / server / password / tun_name 等 TOML 字段） | **模块 Web 的方案编辑器**，或直接改 `files/conf/profiles/<名>.conf` | `profiles/*.conf` 是方案母版，切方案时覆盖到 active.conf，是持久正确的源头 |
| 看真实运行状态 | **VNT2 原生面板** | 它读的就是当前 active.conf 对应的进程，反映内核真实状态 |
| 启停 / 切方案 / 网络条件 / 分流规则 | **只能模块侧**（Web 或 ctl.sh） | VNT 原生面板不管这些 |

机制说明：
- 模块以 `--conf files/state/active.run.conf`（active.conf 的运行副本）启动 vnt2_web，原生面板操作的就是这份配置对应的进程。
- **切换方案前会回写**：若 active.conf 与当前方案文件不一致，先把它存回 `profiles/<当前方案>.conf`，再覆盖成目标方案。所以两边都改也不会丢。
- 想关掉回写：在 `policy.conf` 加 `sync_back = false`。
- **同一项参数不要两边同时改**，否则以最后一次为准，容易看不出谁覆盖了谁。

验证原生面板写哪份文件的办法：

```sh
# 1. 面板里改个明显值（如固定 IP 改成 10.99.0.9）
# 2. 然后看这份文件是否跟着变
grep '^ip' /data/adb/modules/vnt2tunkit/files/conf/active.conf
```

变了 → 写的是模块这份 active.conf，回写机制有效；没变 → 它自己另有存储，此时把 `sync_back` 设为 false，并在模块侧统一改参数。

## 十、网络自适应是怎么跑起来的

### 1. 检测（netdetect.sh）
- 读默认路由出口接口名：`ip route show default`。
- `wlan*` → Wi-Fi；`rmnet*/ccmni*/usb*/wwan*` 等 → 移动数据；无默认路由 → 离线。
- Wi-Fi 下额外解析 SSID（`dumpsys wifi`），取不到不影响主流程。

### 2. 决策（profile.sh，优先级从高到低）
1. **手动锁定**：`state/override` 非 `auto` 时，直接用锁定的方案并启用。
2. **SSID 规则**：`policy.conf` 里的 `ssid_rule`，支持 `*` 通配，命中即用该方案。
3. **网络状态段**：未命中 SSID 时，按 `[wifi] / [mobile] / [offline]` 段取值。

每条规则可独立控制：
- `vnt_enabled`：是否启用 VNT2（true/false）
- `profile`：使用哪套方案（对应 `profiles/<名>.conf`）

### 3. 防抖（monitor.sh）
- 每 `poll_interval` 秒检测一次；网络状态变化后，需稳定 `stable_seconds` 秒才真正切换，避免 Wi-Fi/信号抖动导致隧道反复重启。
- 首次启动立即应用一次策略。
- 策略文件改动后会自动重载，不用重启 monitor。
- `apply_profile` 内部会对比“当前是否在跑、当前方案”，相同则不重复动作。

## 十一、怎么加一套新方案

1. 在 `files/conf/profiles/` 新建：
   - `<方案名>.conf`：VNT2 v2.0 TOML 配置（`network_code` / `server` / `password` / `tun_name` 等）
   - `<方案名>.route`：`TUN_DEV=网卡名` 和 `VNT_LAN=内网网段/掩码`
2. 在 `policy.conf` 对应状态段改 `profile = <方案名>`，或加一条 `ssid_rule = SSID模式:方案名:true`。
3. 终端执行 `ctl.sh restart`，或在模块面板点「恢复自动策略」，也可等下一个轮询周期自动生效。

## 十二、手动控制（终端，su）

```sh
MOD=/data/adb/modules/vnt2tunkit

# 查看状态（网络、进程、网卡、路由、面板地址）
sh $MOD/files/bin/ctl.sh status

# 启停 / 重启守护
sh $MOD/files/bin/ctl.sh start
sh $MOD/files/bin/ctl.sh stop
sh $MOD/files/bin/ctl.sh restart

# 手动锁定到某套方案（覆盖自动策略）
sh $MOD/files/bin/ctl.sh profile wifi

# 恢复自动策略
sh $MOD/files/bin/ctl.sh auto

# 看日志
sh $MOD/files/bin/ctl.sh logs

# 模块 Web 服务
sh $MOD/files/bin/ctl.sh web status
sh $MOD/files/bin/ctl.sh web restart

# 分流规则：应用 / 查看 / 清理
sh $MOD/files/bin/ctl.sh split apply
sh $MOD/files/bin/ctl.sh split show
sh $MOD/files/bin/ctl.sh split clean

# 直接调 vnt2 命令行（调试）
$MOD/files/vnt2_cli --help
$MOD/files/vnt2_ctrl info
```

## 十三、与系统 VPN / 其它 tun 隧道的关系

- 本模块走内核 TUN，不注册 VpnService，所以**不会抢占 App 里那个 VPN 通道**。
- 如果同时跑另一个 root 模块型隧道（例如 tailscale 类模块），两者是**两套独立 tun + 各管各的路由表**，可以并行。但需要显式告诉模块“对方是谁”，否则它没法判断冲突。
- 配置方法（模块 Web「分流规则」卡片底部，或直接改 `split.conf`）：
  ```
  peer_tun = tailscale0        # 对端网卡名
  peer_lan = 100.64.0.0/10     # 对端内网段
  table_id = 1001              # 我方独立路由表，与对端错开
  rule_base = 10000            # 我方规则起始优先级，与对端错开
  exc_base = 9000
  ```
- 启动前 `precheck.sh` 会检查并给出三类结论：`[冲突]`（E 级，直接拒绝启动）、`[警告]`（W 级，继续但可能异常）、`[共存]`（I 级，正常并行）。检查项：
  1. 我方网卡名是否已被占用
  2. 我方私网网段是否已被其它接口占用
  3. 我方优先级区间（exc_base~exc_max / rule_base~rule_max）是否被别的规则插队
  4. 路由表是否被写入非本模块路由
  5. 是否已有重复 vnt2 实例
  6. `/dev/tun` 是否可用
  7. 对端 `peer_tun` 是否在线、是否与我方网卡同名
  8. 对端是否已接管 `default` 路由（会压过定向分流）
  9. `peer_lan` 与本模块 `VNT_LAN` 是否完全相同（撞网段必然不通）
- 典型调整动作：名字撞了改 `tun_name` + 对应 `TUN_DEV`；规则区间撞了改 `rule_base`/`exc_base`；网段撞了改 `VNT_LAN`。

## 十四、调试命令（adb 或终端）

```sh
MOD=/data/adb/modules/vnt2tunkit

ps -A | grep vnt2          # 进程
ip link                    # 网卡
ip route                   # 路由表
dumpsys wifi | grep SSID   # 当前 SSID
cat $MOD/files/state/current_profile
cat $MOD/files/state/current_vnt
tail -30 $MOD/files/log/monitor.log
```

## 十五、子网接受与多网段

想在移动数据下访问家里局域网（如经家里电脑转发），方案里三处配合：

1. `auto_sync_subnet = true`：接收出口节点广播的子网信息；
2. `input = ["192.168.1.0/24,10.26.0.10"]`：声明该网段经出口节点（示例为家里电脑虚拟 IP）转发；
3. 方案 route 文件 `VNT_LAN` 支持逗号分隔多网段，如 `VNT_LAN=10.26.0.0/24,192.168.1.0/24`，模块据此注入系统路由（内核 TUN 不经 VpnService，vnt2 自己加不了安卓策略路由）。

出口节点一侧配置 `output = ["192.168.1.0/24"]` 并开启 `allow_mapping`。

守护进程带自愈：隧道进程或 tun 接口消失时自动重新启动；服务器域名解析失败时用 DoH 兜底（见第三节）。

## 十六、风险与限制

- 不同机型内核、SELinux、ROM 可能限制自建 TUN 或修改路由；个别新版安卓会拦截策略路由。
- `dumpsys` 取 SSID 在部分 ROM 格式不同，取不到时会回退到按接口类型判断。
- 二进制架构必须匹配（arm64 设备只能用 aarch64 musl 版本）。
- 两个 Web 面板都只监听 `127.0.0.1`，且接口带 token；不要改成对外地址。
- 分流依赖 `ip rule` 的 `uidrange`（一般内核 4.x+ 才有），部分 ROM 的 toybox `ip` 不支持该参数时会静默失败——用 `ctl.sh split show` 确认规则是否真的加上去了。
- **全隧道模式**需要有服务端转发/出口能力，否则会出现命中应用完全断网；先用「仅内网可达」验证再切换。
- 分流规则会在 VNT2 停止时自动清理，避免残留 `ip rule` 造成全局断网。
- `busybox httpd` 的 CGI 以 root 运行，仅限本机回环访问；手机上任何 App 仍可通过 127.0.0.1 访问面板，token 是唯一防线，务必不要泄露。
- VNT2 原生面板会随隧道进程停止而消失；隧道未运行时模块面板里的跳转按钮会提示失败。

## 十七、许可证

本项目（模块脚本、Web 面板与文档）采用 Apache License 2.0，版权归 Tamwai 所有，详见 [LICENSE](LICENSE)。

模块打包的 `files/vnt2`、`files/vnt2_cli`、`files/vnt2_ctrl` 二进制来自上游 [vnt-dev/vnt](https://github.com/vnt-dev/vnt) 项目，未作修改，同为 Apache License 2.0，版权与声明见 [NOTICE](NOTICE)。
