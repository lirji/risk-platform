package com.lrj.risk.fraud.gateway.decision.application.port.out;

public interface DecisionTelemetry {
    void stageDuration(String stage, long nanoseconds);
    void decision(String riskLevel, String action, double score, int ruleHitCount, boolean degraded);
}
