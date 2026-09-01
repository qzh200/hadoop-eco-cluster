# Hadoop 生态集群一键部署工具 — 详细使用指南

> 本仓库提供了一套面向 **Ubuntu 三节点集群**（`hadoop01` / `hadoop02` / `hadoop03`）的 Hadoop 生态组件 **一键部署 / 启停 / 测试 / 状态查询** 工具。
> 涵盖组件：基础环境 → ZooKeeper → Hadoop(HA) → Spark → HBase → Hive → Kafka → Flume(故障转移) → Mahout → Flink(YARN Session)。

---

## 目录

1. [项目定位与特性](#1-项目定位与特性)
2. [集群拓扑与前置条件](#2-集群拓扑与前置条件)
3. [目录结构详解](#3-目录结构详解)
4. [快速上手（5 分钟）](#4-快速上手5-分钟)
5. [配置文件 `config/cluster.conf`](#5-配置文件-configclusterconf)
6. [将工具上传到集群](#6-将工具上传到集群)
7. [主菜单 `main.sh`](#7-主菜单-mainsh)
8. [每个组件可独立操作](#8-每个组件可独立操作)
9. [部署顺序与生命周期](#9-部署顺序与生命周期)
10. [日志查看](#10-日志查看)
11. [与 `blog/` 部署文档的差异说明](#11-与-blog-部署文档的差异说明)
12. [常见问题 FAQ](#12-常见问题-faq)
13. [附录 A：组件版本与端口](#13-附录-a组件版本与端口)
14. [附录 B：关键脚本片段速查](#14-附录-b关键脚本片段速查)

---

## 1. 项目定位与特性

`deploy/` 是一套 **无状态、可重入、带日志** 的 Shell 部署框架，所有组件脚本均：

* 读取 **同一份集群配置** `config/cluster.conf`；
* 写入 **同一份日志目录** `log/<component>.log`；
* 通过 `lib/common.sh` 复用 **远程执行 / 模板渲染 / 安装包补齐 / 端口探测 / 用户切换** 等公共能力；
* 严格按 `blog/` 文档中验证过的步骤执行，但修复了文档中的若干不一致点（详见 §11）。

主要特性：

| 特性 | 说明 |
|------|------|
| 层级菜单 | `main.sh` 提供一级菜单；每个组件脚本提供二级菜单 |
| 一键全流程 | `bash main.sh install` 按顺序部署全部组件 |
| 幂等重入 | 已部署步骤可重复执行（首次格式化有防重复保护） |
| 三节点并行 | 通过 SSH 免密以 `hadooper` 身份统一分发 |
| 安装包兜底 | 本地 `installer/` 有则用，否则按 `cluster.conf` 中的 URL 自动下载 |
| 彩色日志 | `[INFO]/[ OK ]/[WARN]/[ERROR]` 四级分类输出到终端与文件 |
| 状态总览 | `bash main.sh status` 一次性查看全部组件进程与端口 |

---

## 2. 集群拓扑与前置条件

### 2.1 节点规划

| 主机名 | 角色 | 默认 IP（在 `cluster.conf` 中） |
|--------|------|---------------------------------|
| `hadoop01` | **主节点**：NameNode(active) / ResourceManager / HiveServer2 / MySQL / Spark Master / Flink JobManager | `10.1.100.20` |
| `hadoop02` | NameNode(standby) / HBase Master / Kafka / Flume Collector(故障转移对端) | `10.1.100.21` |
| `hadoop03` | 工作节点 / DataNode / NodeManager / RegionServer / ZooKeeper / Kafka / Flume | `10.1.100.22` |

> 仅要求 hadoop01 能通过 **IP** SSH 登录 hadoop02 / hadoop03（root 或 `hadooper`，免密或密码均可）；
> `/etc/hosts`、主机名、`hadooper` 用户、NOPASSWD sudo 与三节点 SSH 免密均由 `01_base.sh` 在部署时写入，无需提前手工配置。

### 2.2 操作系统与软件

* **OS**：Ubuntu 24.04（其它 Debian 系理论上兼容，但未测试）
* **预装软件**：`sudo`、SSH 服务、`wget`（缺失时脚本会提示）
* **JDK**：由本工具安装（**不要** 提前 `apt install openjdk-*`，避免与自带的 JDK 1.8 冲突）

### 2.3 网络要求

* 三节点互相可达（端口 22/2181/8082/9000/8088/16010/9083/10000/9092/6123 等）；
* 如在内网且 `cluster.conf` 注释里的下载 URL 无法访问，请提前把对应压缩包放入 `installer/` 目录；
* 强烈建议关闭或放通防火墙：`01_base.sh` 会自动配置 `ufw`（如已启用）；
* **部署阶段（install）** 所有 SSH / scp 连接一律走 IP（`lib/common.sh` 的 `node_address` 会把主机名映射为 IP），不依赖 hosts 解析；
* **运行阶段** Hadoop 各组件内部连接（`core-site.xml` / `hdfs-site.xml` / `yarn-site.xml` 等）统一使用主机名（域名），与部署 IP 相互独立。

### 2.4 用户与目录约定

* 运行用户：`hadooper`（由 `01_base.sh` 自动创建、加入 `sudo` 并配置 NOPASSWD 免密 sudo）
* 标准目录：

  | 路径 | 用途 |
  |------|------|
  | `/export/servers` | 各组件安装根目录（`INSTALL_DIR`） |
  | `/export/software` | 安装包存放目录（`SOFTWARE_DIR`） |
  | `/export/data`     | 数据目录（`DATA_DIR`，HDFS/HBase/Kafka 等使用） |

---

## 3. 目录结构详解

```
hadoop-eco-cluster/
├── README.md                 # 仓库简介（已损坏，仅作占位）
├── USAGE.md                  # 📘 本文件：详细使用指南
├── upload.ps1                # Windows 端辅助：将 deploy/ + installer/ 上传到主节点
├── blog/                     # 配套部署文档（每组件一篇 markdown）
│   ├── hadoopbu-shu-ji-chu-huan-jing.md   # 基础环境
│   ├── zookeeperbu-shu.md                  # ZooKeeper
│   ├── hadoopbu-shu.md                     # Hadoop HA
│   ├── sparkbu-shu.md                      # Spark
│   ├── hbasebu-shu.md                      # HBase
│   ├── hivebu-shu.md                       # Hive
│   ├── kafkabu-shu.md                      # Kafka
│   ├── flumebu-shu.md                      # Flume（故障转移）
│   ├── mahoutbu-shu.md                     # Mahout
│   ├── flinkbu-shu.md                      # Flink
│   └── hadoop-ban-ben.md                   # 版本与组件一览
├── installer/                # 安装包（首次部署时脚本会自动检查 / 补齐）
│   ├── jdk-8u181-linux-x64.tar.gz
│   ├── hadoop-3.4.0.tar.gz
│   ├── apache-zookeeper-3.8.5-bin.tar.gz
│   ├── spark-3.4.3-bin-hadoop3.tgz
│   ├── hbase-2.6.0-bin.tar.gz
│   ├── apache-hive-4.0.1-bin.tar.gz
│   ├── kafka_2.12-3.4.0.tgz
│   ├── apache-flume-1.9.0-bin.tar.gz
│   ├── apache-mahout-distribution-14.1.tar.gz
│   ├── flink-1.18.0-bin-scala_2.12.tgz
│   └── mysql-connector-j-8.0.33.jar
└── deploy/                   # ⭐ 主工具目录，全部操作在此执行
    ├── main.sh               # 一级入口（菜单 / install / start / stop / test / status）
    ├── config/
    │   └── cluster.conf      # 集群参数（IP/用户/密码/版本/端口）
    ├── lib/
    │   └── common.sh         # 公共函数库（被所有组件脚本 source）
    ├── components/           # 每个组件一个脚本
    │   ├── 00_packages.sh    # 安装包检查与补齐
    │   ├── 01_base.sh        # 基础环境（用户/主机名/SSH 免密/防火墙）
    │   ├── 02_jdk.sh         # JDK 8
    │   ├── 03_mysql.sh       # MySQL 8（Hive 元数据库）
    │   ├── 10_zookeeper.sh   # ZooKeeper
    │   ├── 20_hadoop.sh      # Hadoop HA
    │   ├── 30_spark.sh       # Spark
    │   ├── 40_hbase.sh       # HBase
    │   ├── 50_hive.sh        # Hive（MySQL 元数据 + Spark 引擎）
    │   ├── 60_kafka.sh       # Kafka
    │   ├── 70_flume.sh       # Flume（故障转移模式）
    │   ├── 80_mahout.sh      # Mahout
    │   └── 90_flink.sh       # Flink（YARN Session）
    ├── conf/                 # 各组件配置模板（@KEY@ 占位符由脚本渲染）
    │   ├── yarn-site.xml.tpl
    │   ├── spark-env.sh.tpl
    │   ├── spark-defaults.conf.tpl
    │   ├── zoo.cfg.tpl
    │   └── agent-failover.conf.properties.tpl
    └── log/                  # 运行日志（每个组件一个 .log，自动生成）
        ├── main.log
        ├── hadoop.log
        ├── hive.log
        └── …（其它组件各一个）
```

---

## 4. 快速上手（5 分钟）

### 4.1 在主控机（Windows）操作

```powershell
# 在仓库根目录 E:\hadoop-eco-cluster 下执行
.\upload.ps1                                    # 默认上传到 hadooper@hadoop01:/export/
# 等价于：
.\upload.ps1 -HostName hadoop01 -User hadooper  # 可改主机名 / 用户 / 远程根目录
```

### 4.2 在主控机（Linux/macOS）操作

```bash
scp -r deploy   hadooper@hadoop01:/export/
scp -r installer hadooper@hadoop01:/export/     # 可选，缺失脚本会自动下载
```

### 4.3 在集群主节点操作

```bash
ssh hadooper@hadoop01
cd /export/deploy

# ① 按实际环境修改配置（IP、用户、密码、URL 等）
vi config/cluster.conf

# ② 进入交互式菜单
bash main.sh

# ③ 或者直接一行命令全自动部署
bash main.sh install
```

### 4.4 验证

```bash
bash main.sh status    # 查看全部组件的进程与端口
bash main.sh test      # 对每个组件跑一轮连通性测试
```

---

## 5. 配置文件 `config/cluster.conf`

**所有脚本都会 source 本文件**——这是唯一的"真相来源"。修改后重新执行任意脚本即生效（无需重启 daemon）。

### 5.1 节点与 IP

```bash
NODES=(hadoop01 hadoop02 hadoop03)        # 顺序即节点编号 1..N
NODE_IPS=(10.1.100.20 10.1.100.21 10.1.100.22)
MASTER_NODE=hadoop01                      # 部署入口；NameNode/RM/Hive/MySQL 所在
NAMESERVICE=mycluster                     # HDFS/YARN Federation 逻辑命名空间
```

### 5.2 用户与目录

```bash
RUN_USER=hadooper
RUN_GROUP=hadooper
INSTALL_DIR=/export/servers
SOFTWARE_DIR=/export/software
DATA_DIR=/export/data
```

### 5.3 密码

```bash
# 留空则部署时改为交互式输入（推荐首次部署使用）
HADOOPER_PASSWORD=""
MYSQL_ROOT_PASSWORD=root123456
HIVE_DB_NAME=hive
HIVE_DB_USER=hive
HIVE_DB_PASSWORD=hive123456
```

### 5.4 组件版本（文件名必须与 `installer/` 中一致）

```bash
JDK_TAR=jdk-8u181-linux-x64.tar.gz
ZOOKEEPER_TAR=apache-zookeeper-3.8.5-bin.tar.gz
HADOOP_TAR=hadoop-3.4.0.tar.gz
SPARK_TGZ=spark-3.4.3-bin-hadoop3.tgz
HBASE_TAR=hbase-2.6.0-bin.tar.gz
HIVE_TAR=apache-hive-4.0.1-bin.tar.gz
KAFKA_TGZ=kafka_2.12-3.4.0.tgz
FLUME_TAR=apache-flume-1.9.0-bin.tar.gz
MAHOUT_TAR=apache-mahout-distribution-14.1.tar.gz
FLINK_TGZ=flink-1.18.0-bin-scala_2.12.tgz
MYSQL_CONNECTOR=mysql-connector-j-8.0.33.jar
```

### 5.5 端口（按需修改）

```bash
ZOOKEEPER_PORT=2181
SPARK_MASTER_PORT=7077
SPARK_MASTER_WEBUI_PORT=8082
HBASE_MASTER_PORT=16000
HBASE_MASTER_WEBUI_PORT=16010
HIVE_METASTORE_PORT=9083         # ⚠ 与 blog 文档中 9084 不同，详见 §11
HIVE_SERVER2_PORT=10000
KAFKA_PORT=9092
FLUME_COLLECTOR1_PORT=52020
FLUME_COLLECTOR2_PORT=52021
```

### 5.6 内存与资源（按机器规格调整）

```bash
HADOOP_NN_MEMORY=1024            # NameNode 堆（MB）
HADOOP_DN_MEMORY=1024            # DataNode 堆（MB）
YARN_NM_MEMORY_MB=8192           # NodeManager 可分配内存
YARN_NM_VCORES=4                 # NodeManager 虚拟核数
FLINK_JM_MEMORY=1024             # Flink JobManager 堆
FLINK_TM_MEMORY=4096             # Flink TaskManager 堆
FLINK_TASK_SLOTS=4               # 每个 TM 的 slot 数
```

### 5.7 组件 HOME（可覆盖）

```bash
# 留空则使用默认 $INSTALL_DIR/<name>；Mahout 默认为解压根目录 apache-mahout-distribution-14.1
# ZOOKEEPER_HOME=
# HADOOP_HOME=
# …
```

---

## 6. 将工具上传到集群

### 6.1 Windows：使用 `upload.ps1`

仓库根目录提供 `upload.ps1`，依赖 PowerShell + `scp`（OpenSSH）：

```powershell
# 默认值：主机=hadoop01，用户=hadooper，远程根目录=/export
.\upload.ps1

# 自定义参数
.\upload.ps1 -HostName hadoop02 -User hadooper -RemoteBase /opt
```

行为：

1. 上传 `deploy/` → `${User}@${HostName}:${RemoteBase}/deploy/`；
2. 如 `installer/` 存在，上传 → `${User}@${HostName}:${RemoteBase}/installer/`；
3. 上传完成后提示后续步骤。

要求：

* `hadooper` 用户已存在（首次部署前请手动创建，见 §2.4 与 §12 FAQ）；
* 上传机与目标机之间 SSH 端口可达；
* 建议提前把本机公钥写入目标机的 `~/.ssh/authorized_keys`，避免反复输入密码；
* `-HostName` 也可直接填 IP（如 `10.1.100.20`），用于主机名尚未解析时的首次上传。

### 6.2 Linux / macOS：`scp` 手动上传

```bash
repo_root=$(pwd)
scp -r "$repo_root/deploy"   hadooper@hadoop01:/export/
scp -r "$repo_root/installer" hadooper@hadoop01:/export/   # 可选
```

### 6.3 安装包补齐策略

`00_packages.sh` 会按以下优先级检查每个组件所需的压缩包：

1. 集群 `SOFTWARE_DIR`（即各节点 `/export/software/`）已存在 → 直接使用；
2. 本地 `installer/` 目录已存在 → 复制过去；
3. 都没有 → 用 `wget` 从 `cluster.conf` 注释中的 URL 下载到 `SOFTWARE_DIR`。

> 因此只要 `installer/` 完整，**离线环境**也能部署。

---

## 7. 主菜单 `main.sh`

进入交互式菜单：

```bash
cd /export/deploy
bash main.sh
```

菜单内容：

```
==== 主菜单 ====
  1) 一键部署全部（install）
  2) 一键启动全部（start）
  3) 一键停止全部（stop）
  4) 一键测试全部（test）
  5) 集群状态总览（status）
  6) 安装包检查 / 补全
  7) 按组件操作（组件二级菜单）
  8) 查看日志
  0) 退出
```

### 7.1 命令行快捷方式

| 命令 | 作用 |
|------|------|
| `bash main.sh install` | 按顺序部署全部组件（install 包 → 基础环境 → JDK → MySQL → ZooKeeper → Hadoop → Spark → HBase → Hive → Kafka → Flume → Mahout → Flink） |
| `bash main.sh start`   | 一键启动全部 |
| `bash main.sh stop`    | 一键停止全部（**注意：会先停 Flink/Hive/HBase，再停 Hadoop**） |
| `bash main.sh test`    | 对每个组件执行其 `test_<name>` 自检 |
| `bash main.sh status`  | 一行式打印每个组件的进程 / 端口摘要 |
| `bash main.sh`         | 进入交互菜单 |
| `bash main.sh menu`    | 同上 |

### 7.2 一键部署的执行流

```
[1] install: 00_packages  → 01_base  → 02_jdk  → 03_mysql
        → 10_zookeeper   → 20_hadoop → 30_spark
        → 40_hbase       → 50_hive   → 60_kafka
        → 70_flume       → 80_mahout → 90_flink
[2] start:   同样按顺序，仅执行 start_<name>
[3] stop:    反向顺序（先停 Flink/Mahout/Flume，再 Hadoop/ZooKeeper）
[4] test:    同样按顺序
[5] status:  同样按顺序
```

> 任何一步失败 → 整个流程立即终止并打印错误日志。修复后再次执行 `bash main.sh install` 即可 **断点续跑**（脚本默认幂等）。

---

## 8. 每个组件可独立操作

每个 `components/NN_xxx.sh` 脚本都支持相同的子命令：

```bash
bash components/20_hadoop.sh install   # 安装 Hadoop
bash components/20_hadoop.sh start     # 启动
bash components/20_hadoop.sh stop      # 停止
bash components/20_hadoop.sh test      # 自检（如 dfsadmin -report、jps、端口探测）
bash components/20_hadoop.sh status    # 进程 / 端口摘要
bash components/20_hadoop.sh log       # tail 最近 100 行日志
bash components/20_hadoop.sh menu      # 进入该组件的二级菜单
```

二级菜单（示例：Hadoop）：

```
==== Hadoop HA ====
  1) install
  2) start
  3) stop
  4) test
  5) status
  6) log
  0) 返回
```

### 8.1 各组件 test 自检要点

| 组件 | 自检内容 |
|------|----------|
| `02_jdk`     | 三节点 `java -version` 版本与路径 |
| `03_mysql`   | 本地登录、创建 Hive 用户、验证 `hive` 库可写 |
| `10_zookeeper` | `zkServer.sh status` 三节点、`ruok` 四字命令 |
| `20_hadoop`  | `hdfs dfsadmin -report`、`yarn nodeManager -list`、HA WebUI |
| `30_spark`   | Master/Worker 进程、`spark-shell --version`、Standalone WebUI |
| `40_hbase`   | Master/RegionServer 进程、`hbase status`、`list_namespace` |
| `50_hive`    | HiveServer2 端口、`beeline` 连接、`show databases` |
| `60_kafka`   | 节点进程、`kafka-topics.sh --list`、`--describe` |
| `70_flume`   | 故障转移演练：停掉主 Collector → 验证备 Collector 自动接管 |
| `80_mahout`  | `mahout --help` 验证 `MAHOUT_HOME` 正确 |
| `90_flink`   | YARN Session 进程、WebUI、`flink run` 示例 |

---

## 9. 部署顺序与生命周期

### 9.1 推荐顺序（与 `main.sh` 一致）

1. **00_packages** — 准备所有安装包；
2. **01_base** — 创建 `hadooper` 用户、三节点主机名、`/etc/hosts`、SSH 免密、`ufw`；
3. **02_jdk** — 安装 JDK 8 并分发到三节点；
4. **03_mysql** — 在 `hadoop01` 安装 MySQL 8，创建 Hive 元数据库；
5. **10_zookeeper** — 三节点部署 ZK 集群（`hadoop01`/`02`/`03`）；
6. **20_hadoop** — Hadoop HA：两 NameNode + 三 JournalNode + 三 NodeManager；
7. **30_spark** — Spark Standalone（Master on `hadoop01`，Worker on 三节点）；
8. **40_hbase** — HBase on HDFS（Master on `hadoop01` 备份在 `hadoop02`）；
9. **50_hive** — HiveServer2 on `hadoop01`，元数据存于 MySQL，引擎用 Spark；
10. **60_kafka** — 三节点 Kafka 集群；
11. **70_flume** — Flume 故障转移（`hadoop02`/`hadoop03` 双 Collector）；
12. **80_mahout** — 仅 `hadoop01` 安装；
13. **90_flink** — YARN Session 模式，JM on `hadoop01`。

### 9.2 生命周期速查

| 场景 | 命令 |
|------|------|
| 全新部署 | `bash main.sh install` |
| 仅重启 | `bash main.sh stop && bash main.sh start` |
| 单组件重启 | `bash components/30_spark.sh restart`（先 stop 再 start） |
| 验证 | `bash main.sh test` |
| 状态查看 | `bash main.sh status` 或进入菜单选 `8` 查看日志 |
| 卸载 | 删除 `/export/servers`、`/export/data`、`/export/software` 三目录及 ZooKeeper 服务目录（如 `/export/data/zookeeper`），并清理各组件 systemd 单元（若已添加） |

---

## 10. 日志查看

### 10.1 文件位置

```
deploy/log/
├── main.log          # 主入口（main.sh）的所有操作记录
├── packages.log      # 安装包补齐过程
├── base.log          # 基础环境
├── jdk.log
├── mysql.log
├── zookeeper.log
├── hadoop.log
├── spark.log
├── hbase.log
├── hive.log
├── kafka.log
├── flume.log         # 包含故障转移演练记录
├── mahout.log
└── flink.log
```

### 10.2 三种查看方式

1. **交互菜单**：`bash main.sh` → 选 `8) 查看日志` → 选择日志文件 → 自动 tail 最近 120 行；
2. **单组件**：`bash components/40_hbase.sh log`（直接 tail 100 行）；
3. **直接看文件**：`tail -f /export/deploy/log/hadoop.log`。

### 10.3 日志格式

```
2026-09-01 18:54:01 [INFO ] [hadoop] >>> 分发 core-site.xml
2026-09-01 18:54:02 [ OK  ] [hadoop] 分发 core-site.xml：成功
2026-09-01 18:54:03 [WARN ] [hadoop] 端口 9000 等待超时
2026-09-01 18:54:04 [ERROR] [hive] beeline 连接失败（退出码 1）
```

---

## 11. 与 `blog/` 部署文档的差异说明

本工具以 `blog/*.md` 为蓝本，但出于一致性考虑修正了若干不一致点，请知悉：

| # | 差异 | 文档做法 | 本工具做法 | 原因 |
|---|------|----------|------------|------|
| 1 | **Hive Metastore 端口** | `hive --service metastore -p 9084` | 统一使用 **9083**（Spark 集成配置写的就是 `thrift://hadoop01:9083`） | 避免端口错位导致 Spark 读 Hive 失败 |
| 2 | **Hadoop 首次格式化保护** | 每次都执行 `hdfs namenode -format` | 仅当 `$HADOOP_HOME/.cluster-formatted` 不存在时才执行 | 防止误操作导致 HDFS 数据被清空 |
| 3 | **Mahout 安装目录** | `MAHOUT_HOME` 指向含多一层目录的父目录 | `MAHOUT_HOME` 指向实际解压根 `apache-mahout-distribution-14.1` | 保证 `mahout` 命令可执行 |
| 4 | **环境变量来源** | 依赖 `/etc/profile` 中 export | 脚本运行前显式 `export`，不依赖登录 shell source | cron / 非交互会话下也可用 |
| 5 | **Flume 故障转移演练** | 文档未提供自动测试 | `70_flume.sh test` 会停掉主 Collector（默认 `hadoop02`）并验证备 Collector（`hadoop03`）自动接管 | 一键回归 |

> 其余步骤（如 JDK 分发、HDFS HA 配置、HiveServer2 启动、ZooKeeper myid 等）与 `blog/` 完全一致，可放心对照阅读。

---

## 12. 常见问题 FAQ

**Q1：三台机器的主机名 / IP 必须与 `cluster.conf` 一致吗？**
A：必须。`01_base.sh` 会写入 `/etc/hosts` 并修改 `hostnamectl`，如不一致请先对齐再部署。
部署前只需 hadoop01 能通过 IP SSH 访问 hadoop02 / hadoop03；hosts、主机名由 `01_base.sh` 统一写入，
部署完成前工具不会依赖主机名 SSH。

**Q2：`01_base.sh` 修改主机名后需要重启吗？**
A：建议重启一次（`sudo reboot`），让 systemd / NetworkManager 重新加载，再继续后续组件。

**Q3：远端服务器禁用了 root SSH 登录，但 `hadooper` 用户又还不存在，怎么办？**
A：请先用任意账号在每台机器上手动 `sudo adduser hadooper` 并设置密码，再让该用户加入 `sudo` 组；或者临时允许 root SSH 登录，部署完成后立即收回。
`01_base.sh` 创建用户后会自动写入 `/etc/sudoers.d/hadooper`（NOPASSWD: ALL）并用 `visudo -c` 校验。

**Q4：MySQL / Hive 密码怎么改？**
A：编辑 `config/cluster.conf` 中的 `MYSQL_ROOT_PASSWORD` 与 `HIVE_DB_PASSWORD`，重新执行 `bash components/03_mysql.sh install` 与 `bash components/50_hive.sh install` 即可（脚本会处理元数据重建）。

**Q5：Flume 故障转移测试失败怎么排查？**
A：脚本会先 ping `hadoop02`（Collector1）再 `kill` 主进程，再 ping `hadoop03`（Collector2）；如果接管不生效，先看 `log/flume.log` 中 sink 的 channel 选择日志，再确认 `conf/agent-failover.conf.properties.tpl` 渲染后的 `a1.sinks.k1.channel = c1` / `c2` 是否正确。

**Q6：Flink 跑在 YARN Session 上，重启 Hadoop 后 Flink 怎么办？**
A：`bash components/90_flink.sh stop && bash components/90_flink.sh start` 即可。Session 模式下重启 Hadoop **会同时终止** Flink JobManager / TaskManager。

**Q7：能不能跳过某些组件只装一部分？**
A：可以。直接执行 `bash components/NN_xxx.sh install`，或菜单选 `7) 按组件操作`。例如只想装 ZooKeeper+Hadoop：`bash components/10_zookeeper.sh install && bash components/20_hadoop.sh install`。

**Q8：想用其它下载源（如清华源）替换 `cluster.conf` 中的 URL，怎么做？**
A：编辑 `config/cluster.conf` 中对应的 `*_TAR`/`*_TGZ` 行，并在 `00_packages.sh` 的 URL 表里同步修改，或直接把压缩包放入 `installer/` 目录。

**Q9：`bash main.sh install` 中途失败，重跑会重做已完成步骤吗？**
A：脚本默认幂等。例如已安装的 JDK 不会再解压、已格式化的 NameNode 不会再次 format；但 **会再次分发配置**（覆盖式更新），保证最终态与 `cluster.conf` 一致。

**Q10：日志被截断 / 想清空日志？**
A：`> /export/deploy/log/<component>.log`（保留文件、清空内容），或直接 `rm -rf deploy/log/*.log` 重新生成。

---

## 13. 附录 A：组件版本与端口

| 组件 | 版本 | 主要端口 | WebUI |
|------|------|----------|-------|
| JDK | 1.8.0_181 | — | — |
| MySQL | 8.x | 3306 | — |
| ZooKeeper | 3.8.5 | 2181 | — |
| Hadoop (HDFS) | 3.4.0 | 9000 / 9820 | NameNode: `http://hadoop01:9870` |
| Hadoop (YARN) | 3.4.0 | 8088 / 8031 | RM: `http://hadoop01:8088` |
| Spark | 3.4.3 (Standalone) | 7077 | Master: `http://hadoop01:8082` |
| HBase | 2.6.0 | 16000 / 16010 | Master: `http://hadoop01:16010` |
| Hive | 4.0.1 (Spark engine) | 9083 / 10000 | — |
| Kafka | 3.4.0 | 9092 | — |
| Flume | 1.9.0 | 52020 / 52021 | — |
| Mahout | 14.1 | — | — |
| Flink | 1.18.0 (YARN Session) | 8081 (UI 随机) | `http://hadoop01:8081` |

---

## 14. 附录 B：关键脚本片段速查

### 14.1 公共函数（`lib/common.sh`）

| 函数 | 作用 |
|------|------|
| `load_config` | 加载 `config/cluster.conf`，补齐默认值，export 关键变量 |
| `init_log <component>` | 初始化 `log/<component>.log` |
| `log / log_ok / log_warn / log_err` | 彩色日志（同时输出到终端与文件） |
| `run_step "<desc>" cmd...` | 步骤封装：打印描述、执行、记录退出码 |
| `run_as_user <user> "<cmd>"` | 以指定用户执行 |
| `remote <node> "<cmd>"` | SSH 到目标节点执行（已配置好 `-o StrictHostKey=…`） |
| `distribute <src> <nodes...>` | scp 分发文件到多个节点 |
| `dispatch_env <key=val ...>` | 把 KEY=VAL 写入远端 `/etc/profile` |
| `ensure_package <file> <url>` | 三段式补齐：集群 SOFT_DIR → 本地 installer → wget |
| `render_file <tpl> <dst> KEY=VAL ...` | 渲染 `@KEY@` 占位符 |
| `insert_into_file <placeholder> <content> <dst>` | 把多行 XML 片段插入文件 |
| `read_choice "<prompt>"` | 菜单输入（仅接受数字，EOF 时返回 0） |
| `wait_port <node> <port> [timeout]` | 探测远端端口（默认 60 秒） |
| `check_jps <node> <pattern>` | 远端 `jps` 过滤 |
| `test_ssh <node>` | 仅验证 SSH 通道（不依赖 ICMP） |

### 14.2 模板渲染示例（`conf/yarn-site.xml.tpl`）

```xml
<property>
  <name>yarn.nodemanager.resource.memory-mb</name>
  <value>@YARN_NM_MEMORY_MB@</value>
</property>
<property>
  <name>yarn.nodemanager.resource.cpu-vcores</name>
  <value>@YARN_NM_VCORES@</value>
</property>
```

被 `20_hadoop.sh` 中的 `render_file` 渲染：

```bash
render_file "$CONF_DIR/yarn-site.xml.tpl" "$HADOOP_HOME/etc/hadoop/yarn-site.xml" \
  YARN_NM_MEMORY_MB="$YARN_NM_MEMORY_MB" \
  YARN_NM_VCORES="$YARN_NM_VCORES" \
  NAMESERVICE="$NAMESERVICE"
```

---

## 写在最后

本工具的目标是 **让任何一份 `blog/` 文档都只需"读一遍 + 改一份 `cluster.conf` + 跑两条命令"** 即可在真实三节点集群上跑通。

如果你在部署中遇到 `blog/` 与本指南都没覆盖到的问题，欢迎在仓库提 Issue 并附上：

* `config/cluster.conf`（**请打码密码**）；
* 失败步骤的 `log/<component>.log` 最后 100 行；
* `bash main.sh status` 的输出。

祝部署顺利 🚀
