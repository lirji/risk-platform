package com.lrj.risk.admin.decisions.adapter;

import java.sql.Timestamp;
import java.time.Instant;
import java.util.Optional;

import com.lrj.risk.admin.decisions.application.DecisionReplayPort;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

@Repository
public class JdbcDecisionReplayAdapter implements DecisionReplayPort {
    private final JdbcTemplate jdbc;
    private final String decisionTopic;

    /** 重放必须沿用当前部署的 Topic，避免共享 Kafka 中落入旧的非隔离主题。 */
    public JdbcDecisionReplayAdapter(JdbcTemplate jdbc,
            @Value("${RISK_KAFKA_DECISION_TOPIC:decision.v1}") String decisionTopic) {
        this.jdbc = jdbc;
        this.decisionTopic = decisionTopic;
    }

    @Override
    public Optional<ReplaySource> findSource(String decisionId) {
        return jdbc.query("""
                SELECT message_key, payload FROM outbox_event
                 WHERE aggregate_id = ? AND topic = ?
                 ORDER BY id DESC LIMIT 1
                """, (rs, row) -> new ReplaySource(rs.getString("message_key"), rs.getString("payload")),
                decisionId, decisionTopic).stream().findFirst();
    }

    @Override
    public void enqueue(String eventId, String decisionId, String messageKey, String payload, Instant createdAt) {
        Timestamp now = Timestamp.from(createdAt);
        jdbc.update("""
                INSERT INTO outbox_event(event_id, aggregate_type, aggregate_id, topic, message_key,
                    payload, status, attempts, next_attempt_at, created_at)
                VALUES (?, 'DecisionReplay', ?, ?, ?, ?, 'PENDING', 0, ?, ?)
                """, eventId, decisionId, decisionTopic, messageKey, payload, now, now);
    }
}
