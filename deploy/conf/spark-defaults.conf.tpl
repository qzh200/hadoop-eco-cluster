# Spark 集成 Hive 配置（由 Hive 部署脚本渲染）
spark.sql.hive.metastore.version @HIVE_VERSION@
spark.sql.hive.metastore.jars @HIVE_HOME@/lib/*
spark.sql.hive.metastore.uris thrift://@MASTER_NODE@:@HIVE_METASTORE_PORT@
spark.sql.warehouse.dir hdfs://@NAMESERVICE@/user/hive/warehouse
spark.driver.extraJavaOptions=-Dfile.encoding=UTF-8
spark.executor.extraJavaOptions=-Dfile.encoding=UTF-8
