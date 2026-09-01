<?xml version="1.0"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<configuration>
  <!-- ========== 基本HDFS配置 ========== -->
  <property>
    <name>dfs.replication</name>
    <value>@REPLICATION@</value>
  </property>
  <!-- ========== 存储目录配置 ========== -->
  <property>
    <name>dfs.namenode.name.dir</name>
    <value>file://@DATA_DIR@/hadoop/hdfs/name</value>
  </property>
  <property>
    <name>dfs.datanode.data.dir</name>
    <value>file://@DATA_DIR@/hadoop/hdfs/data</value>
  </property>
  <!-- ========== HA 高可用配置 ========== -->
  <property>
    <name>dfs.nameservices</name>
    <value>@NAMESERVICE@</value>
  </property>
  <property>
    <name>dfs.ha.namenodes.@NAMESERVICE@</name>
    <value>@NN_IDS@</value>
  </property>
@NN_RPC_BLOCKS@
@NN_HTTP_BLOCKS@
  <!-- JournalNode集群配置 -->
  <property>
    <name>dfs.namenode.shared.edits.dir</name>
    <value>qjournal://@JN_QUORUM@/@NAMESERVICE@</value>
  </property>
  <property>
    <name>dfs.journalnode.edits.dir</name>
    <value>@INSTALL_DIR@/hadoop/journalnode</value>
  </property>
  <!-- 故障转移配置 -->
  <property>
    <name>dfs.client.failover.proxy.provider.@NAMESERVICE@</name>
    <value>org.apache.hadoop.hdfs.server.namenode.ha.ConfiguredFailoverProxyProvider</value>
  </property>
  <property>
    <name>dfs.ha.automatic-failover.enabled</name>
    <value>true</value>
  </property>
  <property>
    <name>dfs.ha.fencing.methods</name>
    <value>sshfence</value>
  </property>
  <property>
    <name>dfs.ha.fencing.ssh.private-key-files</name>
    <value>/home/@RUN_USER@/.ssh/id_rsa</value>
  </property>
  <!-- ========== 性能优化配置 ========== -->
  <property>
    <name>dfs.blocksize</name>
    <value>134217728</value>
  </property>
  <property>
    <name>dfs.namenode.handler.count</name>
    <value>100</value>
  </property>
  <property>
    <name>dfs.webhdfs.enabled</name>
    <value>true</value>
  </property>
</configuration>
