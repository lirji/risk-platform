package com.lrj.risk.fraud.application.port.out;

import java.util.List;

import com.lrj.risk.feature.domain.FeatureSnapshot;
import com.lrj.risk.fraud.domain.model.RiskAssessment;
import com.lrj.risk.fraud.domain.model.TransactionEvent;

public interface RuleEvaluationPort {

    RiskAssessment evaluate(TransactionEvent transaction, FeatureSnapshot features,
                            double fraudScore, List<String> ruleSets, String ruleVersion);
}
