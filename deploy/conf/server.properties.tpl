broker.id=@BROKER_ID@
listeners=PLAINTEXT://@BROKER_HOST@:@KAFKA_PORT@
advertised.listeners=PLAINTEXT://@BROKER_HOST@:@KAFKA_PORT@
log.dirs=@LOG_DIRS@
num.partitions=3
zookeeper.connect=@ZK_QUORUM@
default.replication.factor=@REPLICATION@
offsets.topic.replication.factor=@REPLICATION@
