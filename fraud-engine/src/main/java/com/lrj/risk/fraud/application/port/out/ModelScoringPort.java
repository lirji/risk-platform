package com.lrj.risk.fraud.application.port.out;

import com.lrj.risk.feature.domain.FeatureSnapshot;
import com.lrj.risk.fraud.domain.model.TransactionEvent;

public interface ModelScoringPort {

    double score(TransactionEvent transaction, FeatureSnapshot features);

    default String activeVersion(TransactionEvent transaction) {
        return "unavailable";
    }
}
