# Hadoop 生态集群一键部署工具

依据 `blog/` 目录下的部署文档（Ubuntu 三节点集群：hadoop01 / hadoop02 / hadoop03）实现。
部署顺序与文档一致：**基础环境 → ZooKeeper → Hadoop → Spark → HBase → Hive → Kafka → Flume（故障转移） → Mahout → Flink**。

## 目录结构

```text
deploy/
├── README.md               # 本说明
├── main.sh                 # 主入口：分级菜单 / 一键命令
├── config/
│   └── cluster.conf        # 集群参数配置（节点、IP、用户、密码、版本）
├── lib/
│   └── common.sh           # 公共函数库（日志/执行/分发/安装包/模板渲染）
├── components/             # 每个组件一个脚本（可独立调用）
│   ├── 00_packages.sh      # 安装包检查与下载补全
│   ├── 01_base.sh          # 基础环境（用户/主机名/目录/SSH免密/防火墙）
│   ├── 02_jdk.sh           # JDK 8
│   ├── 03_mysql.sh         # MySQL 8（Hive 元数据库）
│   ├── 10_zookeeper.sh     # ZooKeeper
│   ├── 20_hadoop.sh        # Hadoop HA
│   ├── 30_spark.sh         # Spark
│   ├── 40_hbase.sh         # HBase
│   ├── 50_hive.sh          # Hive（MySQL 元数据 + Spark 引擎）
│   ├── 60_kafka.sh         # Kafka
│   ├── 70_flume.sh         # Flume（故障转移模式）
│   ├── 80_mahout.sh        # Mahout
│   └── 90_flink.sh         # Flink（YARN Session）
├── conf/                   # 各组件配置模板（@占位符@ 由脚本渲染）
├── log/                    # 运行日志（每个组件一个 .log，自动生成）
└── upload.ps1              # （可选）Windows 下上传 deploy+installer 到集群
```

## 使用前提

1. 三台 Linux 服务器（文档为 Ubuntu 24.04），已配置静态 IP（`config/cluster.conf` 中修改）；
2. 安装包放在仓库 `installer/` 目录（当前已齐全）；脚本运行时会自动检查，缺失则按 `cluster.conf` 中的 URL 下载到集群的 `/export/software`；
3. 仅需 hadoop01 能通过 **IP** SSH 到 hadoop02 / hadoop03；`01_base.sh` 会在部署时写入 `/etc/hosts`、
   修改主机名、创建 `hadooper` 用户、配置 NOPASSWD sudo 与三节点 SSH 免密（需要交互输入远程 sudo 账号名、密码与 `hadooper` 密码）。
   部署阶段（install）SSH/scp 走 IP，Hadoop 运行期配置走主机名。

## 快速开始

将整个仓库（或至少 `deploy/` 与 `installer/`）上传到主节点 hadoop01，例如：

```bash
scp -r deploy hadoop01:/export/
scp -r installer hadoop01:/export/
```

在 hadoop01 上执行：

```bash
cd /export/deploy
vi config/cluster.conf      # 按实际环境修改 IP/密码
bash main.sh                # 进入分级菜单
```

或直接一条命令一键部署：

```bash
bash main.sh install        # 一键部署全部（先补安装包，再按顺序部署）
bash main.sh start          # 一键启动全部
bash main.sh stop           # 一键停止全部
bash main.sh test           # 一键测试全部
bash main.sh status         # 集群状态总览
```

每个组件脚本也可以单独调用：

```bash
bash components/20_hadoop.sh menu             # 进入 Hadoop 组件菜单
bash components/20_hadoop.sh install          # 仅安装 Hadoop
bash components/20_hadoop.sh start            # 启动
bash components/20_hadoop.sh stop             # 停止
bash components/20_hadoop.sh test             # 测试
bash components/20_hadoop.sh status           # 状态
bash components/20_hadoop.sh log              # 查看组件日志
```

## 分级菜单

- **一级菜单**（main.sh）：一键部署 / 一键启动 / 一键停止 / 一键测试 / 安装包补全 / 按组件操作 / 状态总览 / 查看日志；
- **二级菜单**（每个组件）：1 安装、2 启动、3 停止、4 测试、5 状态、6 查看日志、0 返回。

## 日志

所有操作既输出到终端，也写入 `deploy/log/<组件>.log`，例如 `log/hadoop.log`、`log/flume.log`。
主入口的操作记录在 `log/main.log`。

## 与博客文档的差异说明

1. **Hive Metastore 端口统一为 9083**：博客中启动命令用 `-p 9084`，但 Spark 集成配置写的是
   `thrift://hadoop01:9083`，两者矛盾；本工具统一按标准端口 9083 部署，保证 Hive/Spark 能正常互通。
2. **Hadoop 首次格式化做了防重复保护**：`hdfs namenode -format` 只在首次执行（标记文件
   `$HADOOP_HOME/.cluster-formatted`），如需强制重新初始化请删除该标记或加 `-f` 参数。
3. **Mahout 安装目录**：文档解压后 `MAHOUT_HOME` 指向了包含多一层的父目录，本工具将
   `MAHOUT_HOME` 指向实际解压出的 `apache-mahout-distribution-14.1`，保证 `mahout` 命令可用。

## 常见问题

- 首次部署前请确认三台机器主机名/IP 与 `cluster.conf` 一致；
- `01_base.sh` 修改主机名后建议重启一次再继续部署；
- `01_base.sh` 引导阶段会从终端交互读取远程节点的 sudo/管理员账号名与密码（Ubuntu 默认禁止 root SSH 登录，需使用可登录的 sudo 账号），并通过 sshpass 完成建用户/免密；
  也可在 `cluster.conf` 中预填 `REMOTE_ROOT_USER` / `REMOTE_ROOT_PASSWORD` 跳过交互；
- MySQL 密码与 Hive 用户密码可在 `cluster.conf` 中修改（`MYSQL_ROOT_PASSWORD`、`HIVE_DB_PASSWORD`）；
- Flume 故障转移测试会先验证主 Collector（hadoop02），再模拟停止主 Collector 验证自动切换。
