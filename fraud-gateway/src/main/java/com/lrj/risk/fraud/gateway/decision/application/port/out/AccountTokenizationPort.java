package com.lrj.risk.fraud.gateway.decision.application.port.out;

public interface AccountTokenizationPort {

    String tokenize(String accountNo);
}
