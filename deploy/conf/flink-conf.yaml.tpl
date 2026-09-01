# Flink 配置（由部署脚本渲染，基于博客文档）
high-availability: zookeeper
high-availability.zookeeper.quorum: @ZK_QUORUM@
high-availability.storageDir: hdfs://@NAMESERVICE@/flink/ha/
jobmanager.memory.process.size: @FLINK_JM_MEMORY@m
taskmanager.memory.process.size: @FLINK_TM_MEMORY@m
taskmanager.numberOfTaskSlots: @FLINK_TASK_SLOTS@
env.java.opts: "-Dhadoop.user.group.static.mapping.overrides=@RUN_USER@:@RUN_USER@"
