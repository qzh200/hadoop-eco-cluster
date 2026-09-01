# ZooKeeper 配置（由部署脚本自动渲染）
tickTime=2000
initLimit=10
syncLimit=5
dataDir=@INSTALL_DIR@/zookeeper/data
clientPort=@ZOOKEEPER_PORT@
@ZK_SERVERS@
maxClientCnxns=60
autopurge.purgeInterval=1
