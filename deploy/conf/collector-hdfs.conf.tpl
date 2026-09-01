# Flume Collector 配置（@NODE@，端口 @FLUME_PORT@）
@COLLECTOR@.sources = r1
@COLLECTOR@.channels = c1
@COLLECTOR@.sinks = k1

# Source：监听 Avro 端口
@COLLECTOR@.sources.r1.type = avro
@COLLECTOR@.sources.r1.bind = 0.0.0.0
@COLLECTOR@.sources.r1.port = @FLUME_PORT@
@COLLECTOR@.sources.r1.channels = c1

# Channel
@COLLECTOR@.channels.c1.type = memory
@COLLECTOR@.channels.c1.capacity = 10000
@COLLECTOR@.channels.c1.transactionCapacity = 10000

# Sink：写入 HDFS
@COLLECTOR@.sinks.k1.type = hdfs
@COLLECTOR@.sinks.k1.channel = c1
@COLLECTOR@.sinks.k1.hdfs.path = hdfs://@NAMESERVICE@/flume/events/%Y-%m-%d/
@COLLECTOR@.sinks.k1.hdfs.filePrefix = events-
@COLLECTOR@.sinks.k1.hdfs.fileType = DataStream
@COLLECTOR@.sinks.k1.hdfs.writeFormat = Text
@COLLECTOR@.sinks.k1.hdfs.rollInterval = 3600
@COLLECTOR@.sinks.k1.hdfs.rollSize = 0
@COLLECTOR@.sinks.k1.hdfs.rollCount = 0
@COLLECTOR@.sinks.k1.hdfs.useLocalTimeStamp = true
