package com.lrj.risk.profiling.flink;

import com.lrj.risk.feature.domain.FeatureUpdate;
import org.apache.flink.api.common.functions.OpenContext;
import org.apache.flink.streaming.api.functions.sink.legacy.RichSinkFunction;
import redis.clients.jedis.DefaultJedisClientConfig;
import redis.clients.jedis.HostAndPort;
import redis.clients.jedis.JedisPool;

/** Absolute HSET projection is idempotent when Flink replays after a checkpoint. */
public class RedisFeatureSink extends RichSinkFunction<FeatureUpdate> {

    private transient JedisPool jedisPool;
    private transient String keyPrefix;

    @Override
    public void open(OpenContext openContext) {
        String host = System.getenv().getOrDefault("REDIS_HOST", "localhost");
        int port = Integer.parseInt(System.getenv().getOrDefault("REDIS_PORT", "6379"));
        String password = System.getenv().getOrDefault("REDIS_PASSWORD", "");
        keyPrefix = System.getenv().getOrDefault("REDIS_KEY_PREFIX", "");
        var clientConfig = DefaultJedisClientConfig.builder();
        if (!password.isBlank()) {
            clientConfig.password(password);
        }
        jedisPool = new JedisPool(new HostAndPort(host, port), clientConfig.build());
    }

    @Override
    public void invoke(FeatureUpdate update, Context context) {
        try (var jedis = jedisPool.getResource()) {
            jedis.hset(keyPrefix + "feature:{" + update.accountNo() + "}", update.values());
        }
    }

    @Override
    public void close() {
        if (jedisPool != null) {
            jedisPool.close();
        }
    }
}
