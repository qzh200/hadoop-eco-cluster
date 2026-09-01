# Flume 故障转移模式 - agent 节点（@MASTER_NODE@）
agent1.sources = r1
agent1.channels = c1
agent1.sinks = k1 k2
agent1.sinkgroups = g1

# Source：监控日志文件
agent1.sources.r1.type = exec
agent1.sources.r1.command = tail -F @WEBLOG@
agent1.sources.r1.channels = c1

# Channel：内存通道
agent1.channels.c1.type = memory
agent1.channels.c1.capacity = 10000
agent1.channels.c1.transactionCapacity = 10000

# Sink1：主 Collector（hadoop02）
agent1.sinks.k1.type = avro
agent1.sinks.k1.hostname = @NODE2@
agent1.sinks.k1.port = @FLUME_COLLECTOR1_PORT@
agent1.sinks.k1.channel = c1

# Sink2：备 Collector（hadoop03）
agent1.sinks.k2.type = avro
agent1.sinks.k2.hostname = @NODE3@
agent1.sinks.k2.port = @FLUME_COLLECTOR2_PORT@
agent1.sinks.k2.channel = c1

# Sink Group：故障转移策略（k1 优先，失败后切换到 k2）
agent1.sinkgroups.g1.sinks = k1 k2
agent1.sinkgroups.g1.processor.type = failover
agent1.sinkgroups.g1.processor.priority.k1 = 10
agent1.sinkgroups.g1.processor.priority.k2 = 5
agent1.sinkgroups.g1.processor.maxpenalty = 10000
