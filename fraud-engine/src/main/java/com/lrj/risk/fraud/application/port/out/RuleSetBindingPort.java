package com.lrj.risk.fraud.application.port.out;

import java.util.List;
import java.util.Optional;

public interface RuleSetBindingPort {

    RuleBinding resolve(String sourceId, String transactionId);

    Optional<RuleBinding> shadow(String sourceId);

    record RuleBinding(List<String> ruleSets, String version) {
        public RuleBinding {
            ruleSets = List.copyOf(ruleSets);
        }
    }
}
