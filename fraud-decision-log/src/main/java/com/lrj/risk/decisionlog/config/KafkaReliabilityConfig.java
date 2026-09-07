package com.lrj.risk.decisionlog.config;

import org.apache.kafka.clients.admin.NewTopic;
import org.apache.kafka.common.TopicPartition;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.kafka.config.TopicBuilder;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.kafka.listener.DeadLetterPublishingRecoverer;
import org.springframework.kafka.listener.DefaultErrorHandler;
import org.springframework.util.backoff.FixedBackOff;

@Configuration
public class KafkaReliabilityConfig {

    @Bean
    NewTopic decisionTopic(@Value("${RISK_KAFKA_DECISION_TOPIC:decision.v1}") String topic) {
        return TopicBuilder.name(topic).partitions(3).replicas(1).build();
    }

    @Bean
    NewTopic decisionDltTopic(@Value("${RISK_KAFKA_DECISION_DLT_TOPIC:decision.v1.DLT}") String topic) {
        return TopicBuilder.name(topic).partitions(3).replicas(1).build();
    }

    @Bean
    DefaultErrorHandler decisionErrorHandler(KafkaTemplate<String, String> template,
            @Value("${RISK_KAFKA_DECISION_DLT_TOPIC:decision.v1.DLT}") String dltTopic) {
        var recoverer = new DeadLetterPublishingRecoverer(template,
                (record, failure) -> new TopicPartition(dltTopic, record.partition()));
        return new DefaultErrorHandler(recoverer, new FixedBackOff(500, 3));
    }
}
