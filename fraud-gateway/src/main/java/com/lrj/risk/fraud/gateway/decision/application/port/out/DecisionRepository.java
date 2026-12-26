package com.lrj.risk.fraud.gateway.decision.application.port.out;

import java.util.List;
import java.util.Optional;

import com.lrj.risk.contracts.kernel.TransactionKey;
import com.lrj.risk.fraud.gateway.decision.domain.DecisionRecord;
import com.lrj.risk.fraud.gateway.decision.domain.OutboxMessage;

public interface DecisionRepository {

    Optional<DecisionRecord> findByTransactionKey(TransactionKey key);

    void save(DecisionRecord decision, List<OutboxMessage> events);

    void updateCost(String decisionId, long costMs);
}
