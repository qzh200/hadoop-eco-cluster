# Hadoop 生态集群一键部署脚本

一套把 ZooKeeper / Hadoop HA / Spark / HBase / Hive / Kafka / Flume / Mahout / Flink 全链路装进 3 台（或更多）Linux 服务器的自动化部署工具：改一个配置文件，上传到主节点，执行一条命令即可完成安装并启动，日常运维也通过统一菜单或命令完成。

## 特性

- **一条命令部署**：`install` 自动按依赖顺序完成全部组件的安装、初始化与启动（ZooKeeper → Hadoop HA → Spark → HBase → Hive → Kafka → Flume → Mahout → Flink）。
- **单一配置源**：所有节点、版本、端口、内存、密码集中在 `deploy/config/cluster.conf`，其余配置由 `conf/*.tpl` 模板按节点自动渲染。
- **高可用开箱即用**：Hadoop 3 个 NameNode + 3 个 ResourceManager + QJM + ZKFC 自动故障转移；ZooKeeper 全节点集群；HBase 多 HMaster；Flume 主备 Collector 故障转移；Flink 以 YARN Session + ZooKeeper HA 方式运行。
- **安装包三级兜底**：优先使用集群已有安装包 → 其次复制仓库 `installer/` 本地包 → 都没有时自动从华为云镜像 / Apache 官网 `wget` 下载。
- **幂等可重跑**：重复执行 `install` 不会重复格式化 HDFS、不会重复初始化 Hive 元数据库；需要强制重建时可用 `FORCE=1`。
- **日志完整**：每个组件一个日志文件，全部写入 `deploy/log/`，菜单可直接查看。
- **Windows 便捷上传**：附带 `upload.ps1`，本地把 `deploy/` 与 `installer/` 一键 scp 到主节点。

## 组件与版本

| 序号 | 组件 | 版本 | 部署方式 |
| --- | --- | --- | --- |
| 00 | 安装包检查/补全 | - | 主节点 |
| 01 | 基础环境（hosts/用户/免密/防火墙/limits） | - | 全部节点 |
| 02 | JDK | 8u181 | 全部节点 |
| 03 | MySQL（Hive 元数据库） | 8.x（系统包） | 主节点 |
| 10 | ZooKeeper | 3.8.5 | 全部节点 |
| 20 | Hadoop HA | 3.4.0 | 全部节点（3 NN / 3 RM / QJM / ZKFC） |
| 30 | Spark | 3.4.3（Hadoop 3，Scala 2.12） | Standalone：主节点 Master，全部节点 Worker |
| 40 | HBase | 2.6.0 | 分布式：多 HMaster，RegionServer 部署在非主节点 |
| 50 | Hive | 4.0.1（Spark 执行引擎） | 主节点（Metastore + HiveServer2） |
| 60 | Kafka | 3.4.0（Scala 2.12） | 每节点一个 broker |
| 70 | Flume | 1.9.0 | 故障转移：agent1 + collector1/2（要求节点数 ≥ 3） |
| 80 | Mahout | 14.1 | 主节点（客户端工具，无守护进程） |
| 90 | Flink | 1.18.0 | YARN Session 模式（ZK HA，元数据存 HDFS） |

## 三节点典型角色分布

以下以配置示例 `hadoop01 / hadoop02 / hadoop03` 为例：

| 节点 | 角色 |
| --- | --- |
| hadoop01（主节点） | MySQL、Hive（Metastore/HiveServer2）、NameNode nn1（默认 Active）、ResourceManager rm1（默认 Active）、JournalNode、DataNode、NodeManager、ZooKeeper、Spark Master/Worker、HBase 主 HMaster、Kafka broker.id=1、Flume agent1、Mahout、Flink 客户端 |
| hadoop02 | ZooKeeper、NameNode nn2（Standby）、ResourceManager rm2、JournalNode、DataNode、NodeManager、Spark Worker、HBase 备用 HMaster + RegionServer、Kafka broker.id=2、Flume collector1 |
| hadoop03 | ZooKeeper、NameNode nn3（Standby）、ResourceManager rm3、JournalNode、DataNode、NodeManager、Spark Worker、HBase 备用 HMaster + RegionServer、Kafka broker.id=3、Flume collector2 |

角色与节点数联动生成：节点数量可改，但 Flume 故障转移模式要求 `NODES` 至少 3 台。

## 环境要求

- 集群：3 台或以上 Linux 服务器，建议全新安装的 Ubuntu（脚本对 apt/yum 均有兼容，Ubuntu/Debian 系体验最佳），三台之间内网互通。
- 权限：主节点上能以 root（或 sudo）执行部署；远程节点需要一个可 SSH 登录且具备 sudo 权限的账号（Ubuntu 默认禁止 root SSH，请使用如 `ubuntu` 的管理员账号）。
- 资源建议：每节点内存 ≥ 16 GB（默认给 YARN NodeManager 8 GB、Flink TaskManager 4 GB 等）、CPU ≥ 4 核、磁盘充足（离线安装包约 3 GB，另需 HDFS 数据盘）。
- 网络：所有节点能访问 apt/yum 源；若本地没有 `installer/`，主节点还需要能访问华为云镜像等下载站。
- 本地上传端（可选）：Windows 需 PowerShell + OpenSSH 客户端（`scp`），或直接用任意 scp 工具。

## 目录结构

```text
.
├── deploy/                  # 部署脚本主体（上传到主节点 /export）
│   ├── main.sh              # 主入口：交互菜单 / 一键命令
│   ├── components/          # 00_packages ~ 90_flink 各组件脚本
│   ├── conf/                # 各组件配置模板（*.tpl）
│   ├── config/
│   │   └── cluster.conf     # 集群参数唯一配置源
│   ├── lib/
│   │   └── common.sh        # 公共函数库（远程执行/分发/日志/模板渲染）
│   ├── log/                 # 运行日志（已 gitignore）
│   └── tmp/                 # 模板渲染临时文件（已 gitignore）
├── installer/               # 离线安装包（可选，已 gitignore，缺失时自动下载）
├── upload.ps1               # Windows 一键上传脚本
├── README.md
└── blog.md                  # 博客使用指南
```

## 快速开始

### 1. 修改集群配置

编辑 [deploy/config/cluster.conf](deploy/config/cluster.conf)，必改项：

- `NODES`：三台机器主机名（顺序即节点编号）；
- `NODE_IPS`：与 `NODES` 一一对应的 IP；
- `MASTER_NODE`：主节点主机名；
- `REMOTE_ROOT_USER` / `REMOTE_ROOT_PASSWORD`：远程节点上可 SSH + sudo 的管理员账号（留空则部署时交互输入）；
- `HADOOPER_PASSWORD`：脚本创建的业务用户 `hadooper` 的密码（留空则交互输入）；
- `MYSQL_ROOT_PASSWORD`、`HIVE_DB_*`：MySQL root 密码与 Hive 元数据库账号。

组件版本变量（`JDK_TAR`、`HADOOP_TAR` 等）与 `installer/` 内文件名必须一致；端口、内存参数可按机器配置调整。

> ⚠️ `cluster.conf` 自带演示用账号密码（`qzh/123456`、`hadooper/123456` 等），公开使用前务必改成自己的。

### 2.（可选）准备离线安装包

把下载好的压缩包按 `cluster.conf` 中的变量名放进 `installer/`（仓库已 gitignore 该目录，不会上传到 GitHub）。不放也没关系，脚本会在主节点上自动下载。

### 3. 上传到主节点

先在主节点创建目录：

```bash
sudo mkdir -p /export && sudo chown -R $(whoami) /export
```

Windows 下在仓库根目录执行（使用能 SSH 登录主机的账号，默认 `hadooper@hadoop01`）：

```powershell
./upload.ps1 -HostName 192.168.52.131 -User root
```

或者手动 scp：

```bash
scp -r deploy installer user@<主节点IP>:/export/
```

### 4. 一键部署

SSH 登录主节点后执行：

```bash
cd /export/deploy
sudo bash main.sh install
```

`install` 会先安装全部组件，再按依赖顺序启动后台服务。部署顺序：

安装包检查 → 基础环境 → JDK → MySQL → ZooKeeper → Hadoop HA → Spark → HBase → Hive → Kafka → Flume → Mahout → Flink。

> 基础环境阶段会修改主机名，若主机名有变化，脚本会提示先重启三台机器再继续后续部署。

### 5. 验证

```bash
# 全部组件启动状态总览
sudo bash main.sh status

# 跑一遍各组件的自检（写 HDFS、SparkPi、HBase 建表读写、Hive beeline、Kafka 收发、Flume 故障转移、Flink WordCount 等）
sudo bash main.sh test
```

也可直接访问 Web 界面确认（以默认配置为例）：

| 服务 | 地址 |
| --- | --- |
| HDFS NameNode | `http://hadoop01:9870` |
| YARN ResourceManager | `http://hadoop01:8088` |
| Spark Master | `http://hadoop01:8082` |
| HBase Master | `http://hadoop01:16010` |
| HiveServer2 | `jdbc:hive2://hadoop01:10000/default` |
| Kafka | `PLAINTEXT://hadoop01:9092` |

## 日常使用

### 主菜单

```bash
cd /export/deploy && sudo bash main.sh
```

菜单提供：一键部署、一键启动/停止/测试/状态、安装包检查补齐、按组件操作、查看日志。

### 命令方式

```bash
sudo bash main.sh {install|start|stop|test|status|menu}
```

### 单组件操作

每个组件脚本支持统一动作，例如：

```bash
cd /export/deploy
sudo bash components/20_hadoop.sh install    # 安装/初始化 Hadoop
sudo bash components/20_hadoop.sh start      # 启动 Hadoop
sudo bash components/20_hadoop.sh status     # Hadoop 状态
sudo bash components/20_hadoop.sh menu       # 进入该组件菜单
```

Hadoop 已初始化后如需强制重建集群（重新格式化 NameNode）：

```bash
FORCE=1 sudo bash components/20_hadoop.sh install
```

### 日志

- 全部日志：`/export/deploy/log/*.log`（每个组件一个，另有 `main.log`）；
- 交互查看：主菜单选「查看日志」，或 `bash components/<组件>.sh log`；
- 组件服务自身日志：`/export/servers/<组件>/logs/` 等位置。

## 集群目录约定（默认值，可在 cluster.conf 修改）

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `INSTALL_DIR` | `/export/servers` | 各组件安装目录 |
| `SOFTWARE_DIR` | `/export/software` | 安装包存放目录（主节点） |
| `DATA_DIR` | `/export/data` | 数据目录（HDFS 元数据/数据等） |
| `NAMESERVICE` | `mycluster` | HDFS/YARN 逻辑命名空间 |
| `RUN_USER` | `hadooper` | 集群业务用户 |

部署完成后环境变量写入各节点 `/etc/profile`（JDK/Hadoop/Spark/HBase/Hive/Kafka/Flume/Flink/Mahout）。

## 常见问题

1. **scp 上传失败**：`/export` 目录不存在或没有写权限，先按上文在主节点创建并授权。
2. **基础环境（01）失败**：检查 `REMOTE_ROOT_USER/PASSWORD`、`HADOOPER_PASSWORD` 是否正确且三台一致；Ubuntu 需使用可 SSH 登录的 sudo 账号而非 root；可重跑 `components/01_base.sh install`。
3. **提示主机名变更后重启**：重启三台服务器再继续部署。
4. **卡在安装包下载**：先执行 `bash components/00_packages.sh install`（或主菜单第 6 项）补齐；离线环境请把安装包放入 `installer/` 后重新上传。
5. **某组件安装/启动失败**：查看 `/export/deploy/log/<组件名>.log`，修复后单独重跑该组件脚本，不影响已完成的组件。
6. **想彻底重建 Hadoop**：`FORCE=1 bash components/20_hadoop.sh install`（会重新格式化，谨慎使用）。
7. **资源不足**：调低 `cluster.conf` 中 `YARN_NM_MEMORY_MB`、`FLINK_TM_MEMORY`、`HADOOP_NN_MEMORY` 等内存参数后重跑受影响组件。
8. **密码安全**：仓库内 `cluster.conf` 为演示值，GitHub 公开仓库请移除真实凭据；部署到生产前务必修改所有密码。

## License

本项目使用 [MITNC-1.0 License](LICENSE)，欢迎自由使用、修改与分发。
