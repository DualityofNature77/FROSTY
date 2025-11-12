-- Frosty Build API Database Schema
-- PostgreSQL 12+
-- Run with: psql -U postgres -d frosty -f database_schema.sql

-- Enable extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pg_trgm";  -- For text search optimization

-- ============================================================================
-- TABLES
-- ============================================================================

-- Wallets table: Core wallet information and scores
CREATE TABLE IF NOT EXISTS wallets (
    id SERIAL PRIMARY KEY,
    wallet_address VARCHAR(44) UNIQUE NOT NULL,
    frost_score INTEGER CHECK (frost_score >= 0 AND frost_score <= 100),
    status VARCHAR(20) CHECK (status IN ('CLEAR', 'WATCH', 'BLOCK')),
    last_updated TIMESTAMP DEFAULT NOW(),
    total_transactions INTEGER DEFAULT 0,
    realized_pnl_usd DECIMAL(15, 2) DEFAULT 0,
    account_age_days INTEGER,
    first_seen_at TIMESTAMP,
    created_at TIMESTAMP DEFAULT NOW(),

    -- Metadata
    is_flagged BOOLEAN DEFAULT FALSE,
    is_whitelisted BOOLEAN DEFAULT FALSE,
    whitelist_reason TEXT,
    notes TEXT
);

-- Frost scores history: Track score changes over time
CREATE TABLE IF NOT EXISTS frost_scores (
    id SERIAL PRIMARY KEY,
    wallet_id INTEGER NOT NULL REFERENCES wallets(id) ON DELETE CASCADE,
    score INTEGER NOT NULL CHECK (score >= 0 AND score <= 100),
    reasons JSONB,  -- Array of reason objects
    calculated_at TIMESTAMP DEFAULT NOW(),
    rule_score INTEGER,
    ml_score INTEGER,
    ml_probability DECIMAL(5, 4),  -- 0.0000 to 1.0000

    -- Performance tracking
    analysis_time_ms INTEGER,  -- How long the analysis took
    transaction_count INTEGER,  -- Number of transactions analyzed

    CONSTRAINT fk_wallet FOREIGN KEY (wallet_id) REFERENCES wallets(id)
);

-- Wallet clusters: Groups of related wallets
CREATE TABLE IF NOT EXISTS wallet_clusters (
    id SERIAL PRIMARY KEY,
    cluster_id UUID NOT NULL DEFAULT uuid_generate_v4(),
    wallet_id INTEGER NOT NULL REFERENCES wallets(id) ON DELETE CASCADE,
    confidence DECIMAL(3, 2) CHECK (confidence >= 0 AND confidence <= 1),  -- 0.00 to 1.00
    relationship_type VARCHAR(50),  -- 'DIRECT_TRANSFER', 'COMMON_POOL', 'TEMPORAL_PATTERN', etc.
    created_at TIMESTAMP DEFAULT NOW(),

    UNIQUE(cluster_id, wallet_id)
);

-- Appeals: Wallet owner appeals against blocks
CREATE TABLE IF NOT EXISTS appeals (
    id SERIAL PRIMARY KEY,
    wallet_id INTEGER NOT NULL REFERENCES wallets(id) ON DELETE CASCADE,
    status VARCHAR(20) DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'needs_info')),
    submitted_at TIMESTAMP DEFAULT NOW(),
    reason TEXT NOT NULL,
    contact VARCHAR(255),  -- Email or other contact

    -- Review information
    reviewed_at TIMESTAMP,
    reviewed_by VARCHAR(100),
    reviewer_notes TEXT,

    -- Supporting evidence
    evidence_urls TEXT[],  -- Array of URLs to screenshots, documents, etc.

    CONSTRAINT fk_wallet_appeal FOREIGN KEY (wallet_id) REFERENCES wallets(id)
);

-- Transactions: Detailed transaction records (optional, for deep analysis)
CREATE TABLE IF NOT EXISTS transactions (
    id BIGSERIAL PRIMARY KEY,
    signature VARCHAR(88) UNIQUE NOT NULL,
    wallet_id INTEGER NOT NULL REFERENCES wallets(id) ON DELETE CASCADE,
    block_time TIMESTAMP,
    transaction_type VARCHAR(50),  -- 'SWAP', 'TRANSFER', 'LP_ADD', 'LP_REMOVE', etc.

    -- Financial details
    amount_sol DECIMAL(20, 9),
    amount_usd DECIMAL(15, 2),
    token_mint VARCHAR(44),
    counterparty_address VARCHAR(44),

    -- Program information
    program_id VARCHAR(44),
    program_name VARCHAR(100),  -- 'Raydium', 'Orca', etc.

    -- Status
    success BOOLEAN DEFAULT TRUE,
    error_message TEXT,

    created_at TIMESTAMP DEFAULT NOW(),

    CONSTRAINT fk_wallet_tx FOREIGN KEY (wallet_id) REFERENCES wallets(id)
);

-- API keys: For authentication
CREATE TABLE IF NOT EXISTS api_keys (
    id SERIAL PRIMARY KEY,
    key_hash VARCHAR(64) UNIQUE NOT NULL,  -- SHA-256 hash of the key
    key_prefix VARCHAR(8) NOT NULL,  -- First 8 chars for identification
    name VARCHAR(100),

    -- Permissions
    scopes TEXT[],  -- ['read', 'write', 'admin']
    rate_limit_per_minute INTEGER DEFAULT 60,

    -- Status
    is_active BOOLEAN DEFAULT TRUE,
    created_by VARCHAR(100),
    created_at TIMESTAMP DEFAULT NOW(),
    last_used_at TIMESTAMP,
    expires_at TIMESTAMP,

    -- Usage stats
    total_requests INTEGER DEFAULT 0
);

-- Webhook logs: Track webhook deliveries
CREATE TABLE IF NOT EXISTS webhook_logs (
    id BIGSERIAL PRIMARY KEY,
    wallet_id INTEGER REFERENCES wallets(id) ON DELETE SET NULL,
    event_type VARCHAR(50) NOT NULL,  -- 'WALLET_BLOCKED', 'SCORE_UPDATED', etc.
    payload JSONB NOT NULL,

    -- Delivery information
    url TEXT NOT NULL,
    status_code INTEGER,
    response_body TEXT,
    delivered_at TIMESTAMP DEFAULT NOW(),

    -- Retry information
    retry_count INTEGER DEFAULT 0,
    next_retry_at TIMESTAMP,

    success BOOLEAN DEFAULT FALSE
);

-- Audit log: Track all important actions
CREATE TABLE IF NOT EXISTS audit_log (
    id BIGSERIAL PRIMARY KEY,
    event_type VARCHAR(50) NOT NULL,
    entity_type VARCHAR(50),  -- 'wallet', 'appeal', 'api_key', etc.
    entity_id INTEGER,

    -- Action details
    action VARCHAR(50) NOT NULL,  -- 'CREATE', 'UPDATE', 'DELETE', 'BLOCK', 'UNBLOCK'
    actor VARCHAR(100),  -- User or system that performed the action

    -- Change tracking
    old_values JSONB,
    new_values JSONB,

    -- Metadata
    ip_address INET,
    user_agent TEXT,
    created_at TIMESTAMP DEFAULT NOW()
);

-- ============================================================================
-- INDEXES
-- ============================================================================

-- Wallets indexes
CREATE INDEX IF NOT EXISTS idx_wallets_address ON wallets(wallet_address);
CREATE INDEX IF NOT EXISTS idx_wallets_score ON wallets(frost_score DESC);
CREATE INDEX IF NOT EXISTS idx_wallets_status ON wallets(status);
CREATE INDEX IF NOT EXISTS idx_wallets_updated ON wallets(last_updated DESC);
CREATE INDEX IF NOT EXISTS idx_wallets_flagged ON wallets(is_flagged) WHERE is_flagged = TRUE;
CREATE INDEX IF NOT EXISTS idx_wallets_whitelisted ON wallets(is_whitelisted) WHERE is_whitelisted = TRUE;

-- Frost scores indexes
CREATE INDEX IF NOT EXISTS idx_scores_wallet ON frost_scores(wallet_id);
CREATE INDEX IF NOT EXISTS idx_scores_calculated ON frost_scores(calculated_at DESC);
CREATE INDEX IF NOT EXISTS idx_scores_score ON frost_scores(score DESC);
CREATE INDEX IF NOT EXISTS idx_scores_reasons_gin ON frost_scores USING GIN(reasons);  -- For JSONB queries

-- Wallet clusters indexes
CREATE INDEX IF NOT EXISTS idx_clusters_cluster_id ON wallet_clusters(cluster_id);
CREATE INDEX IF NOT EXISTS idx_clusters_wallet_id ON wallet_clusters(wallet_id);
CREATE INDEX IF NOT EXISTS idx_clusters_created ON wallet_clusters(created_at DESC);

-- Appeals indexes
CREATE INDEX IF NOT EXISTS idx_appeals_wallet ON appeals(wallet_id);
CREATE INDEX IF NOT EXISTS idx_appeals_status ON appeals(status);
CREATE INDEX IF NOT EXISTS idx_appeals_submitted ON appeals(submitted_at DESC);

-- Transactions indexes
CREATE INDEX IF NOT EXISTS idx_transactions_wallet ON transactions(wallet_id);
CREATE INDEX IF NOT EXISTS idx_transactions_signature ON transactions(signature);
CREATE INDEX IF NOT EXISTS idx_transactions_time ON transactions(block_time DESC);
CREATE INDEX IF NOT EXISTS idx_transactions_type ON transactions(transaction_type);
CREATE INDEX IF NOT EXISTS idx_transactions_token ON transactions(token_mint);

-- API keys indexes
CREATE INDEX IF NOT EXISTS idx_apikeys_hash ON api_keys(key_hash);
CREATE INDEX IF NOT EXISTS idx_apikeys_active ON api_keys(is_active) WHERE is_active = TRUE;

-- Webhook logs indexes
CREATE INDEX IF NOT EXISTS idx_webhooks_delivered ON webhook_logs(delivered_at DESC);
CREATE INDEX IF NOT EXISTS idx_webhooks_retry ON webhook_logs(next_retry_at) WHERE success = FALSE;

-- Audit log indexes
CREATE INDEX IF NOT EXISTS idx_audit_created ON audit_log(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_entity ON audit_log(entity_type, entity_id);
CREATE INDEX IF NOT EXISTS idx_audit_actor ON audit_log(actor);

-- ============================================================================
-- VIEWS
-- ============================================================================

-- High-risk wallets view
CREATE OR REPLACE VIEW high_risk_wallets AS
SELECT
    w.wallet_address,
    w.frost_score,
    w.status,
    w.total_transactions,
    w.realized_pnl_usd,
    w.last_updated,
    fs.reasons,
    COUNT(DISTINCT wc.cluster_id) as cluster_count
FROM wallets w
LEFT JOIN frost_scores fs ON w.id = fs.wallet_id
LEFT JOIN wallet_clusters wc ON w.id = wc.wallet_id
WHERE w.frost_score >= 70
GROUP BY w.id, w.wallet_address, w.frost_score, w.status,
         w.total_transactions, w.realized_pnl_usd, w.last_updated, fs.reasons
ORDER BY w.frost_score DESC;

-- Cluster summary view
CREATE OR REPLACE VIEW cluster_summary AS
SELECT
    wc.cluster_id,
    COUNT(DISTINCT wc.wallet_id) as wallet_count,
    AVG(w.frost_score) as avg_score,
    MAX(w.frost_score) as max_score,
    SUM(w.realized_pnl_usd) as total_pnl_usd,
    CASE
        WHEN AVG(w.frost_score) >= 70 THEN 'CRITICAL'
        WHEN AVG(w.frost_score) >= 45 THEN 'HIGH'
        WHEN AVG(w.frost_score) >= 30 THEN 'MEDIUM'
        ELSE 'LOW'
    END as risk_level,
    MAX(w.last_updated) as last_activity
FROM wallet_clusters wc
JOIN wallets w ON wc.wallet_id = w.id
GROUP BY wc.cluster_id;

-- Recent activity view
CREATE OR REPLACE VIEW recent_activity AS
SELECT
    w.wallet_address,
    w.frost_score,
    w.status,
    fs.score as latest_score,
    fs.calculated_at,
    fs.reasons,
    CASE
        WHEN fs.score > w.frost_score THEN 'INCREASED'
        WHEN fs.score < w.frost_score THEN 'DECREASED'
        ELSE 'STABLE'
    END as score_trend
FROM wallets w
JOIN frost_scores fs ON w.id = fs.wallet_id
WHERE fs.calculated_at > NOW() - INTERVAL '24 hours'
ORDER BY fs.calculated_at DESC;

-- ============================================================================
-- FUNCTIONS
-- ============================================================================

-- Function to update wallet status based on score
CREATE OR REPLACE FUNCTION update_wallet_status()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.frost_score >= 70 THEN
        NEW.status := 'BLOCK';
    ELSIF NEW.frost_score >= 30 THEN
        NEW.status := 'WATCH';
    ELSE
        NEW.status := 'CLEAR';
    END IF;

    NEW.last_updated := NOW();

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Function to log audit events
CREATE OR REPLACE FUNCTION log_audit_event()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO audit_log (event_type, entity_type, entity_id, action, new_values)
        VALUES (TG_TABLE_NAME || '_changed', TG_TABLE_NAME, NEW.id, 'CREATE', row_to_json(NEW));
    ELSIF TG_OP = 'UPDATE' THEN
        INSERT INTO audit_log (event_type, entity_type, entity_id, action, old_values, new_values)
        VALUES (TG_TABLE_NAME || '_changed', TG_TABLE_NAME, NEW.id, 'UPDATE',
                row_to_json(OLD), row_to_json(NEW));
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO audit_log (event_type, entity_type, entity_id, action, old_values)
        VALUES (TG_TABLE_NAME || '_changed', TG_TABLE_NAME, OLD.id, 'DELETE', row_to_json(OLD));
    END IF;

    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- TRIGGERS
-- ============================================================================

-- Trigger to automatically update wallet status when score changes
CREATE TRIGGER trg_update_wallet_status
    BEFORE UPDATE OF frost_score ON wallets
    FOR EACH ROW
    EXECUTE FUNCTION update_wallet_status();

-- Triggers for audit logging
CREATE TRIGGER trg_audit_wallets
    AFTER INSERT OR UPDATE OR DELETE ON wallets
    FOR EACH ROW
    EXECUTE FUNCTION log_audit_event();

CREATE TRIGGER trg_audit_appeals
    AFTER INSERT OR UPDATE OR DELETE ON appeals
    FOR EACH ROW
    EXECUTE FUNCTION log_audit_event();

-- ============================================================================
-- INITIAL DATA
-- ============================================================================

-- Insert default scoring rules (stored as reference data)
CREATE TABLE IF NOT EXISTS scoring_rules (
    id SERIAL PRIMARY KEY,
    rule_code VARCHAR(50) UNIQUE NOT NULL,
    rule_name VARCHAR(100) NOT NULL,
    description TEXT,
    points INTEGER NOT NULL,
    threshold_value DECIMAL(10, 4),
    threshold_unit VARCHAR(20),
    severity VARCHAR(20) CHECK (severity IN ('low', 'medium', 'high', 'critical')),
    is_active BOOLEAN DEFAULT TRUE,
    created_at TIMESTAMP DEFAULT NOW(),
    updated_at TIMESTAMP DEFAULT NOW()
);

INSERT INTO scoring_rules (rule_code, rule_name, description, points, threshold_value, threshold_unit, severity) VALUES
    ('FAST_LP_PULL', 'Fast LP Pull', 'Removed liquidity within 15 minutes of adding', 35, 900, 'seconds', 'high'),
    ('DEV_DOMINANCE', 'Developer Dominance', 'Developer/linked wallets hold >35% of supply', 20, 0.35, 'percentage', 'medium'),
    ('WASH_TRADING', 'Wash Trading', 'Cyclic self-routing detected', 25, 3, 'cycles', 'high'),
    ('BURST_SELLING', 'Burst Selling', 'Sell burst after price spike', 20, 4, 'ratio', 'medium'),
    ('SERIAL_LAUNCHER', 'Serial Token Launcher', 'Launched ≥5 tokens in 30 days', 15, 5, 'count', 'medium'),
    ('HIGH_PNL_RUG', 'High P&L Rug Pull', 'High profit with rapid LP removal', 30, 50000, 'usd', 'critical')
ON CONFLICT (rule_code) DO NOTHING;

-- ============================================================================
-- MAINTENANCE
-- ============================================================================

-- Function to clean up old records (run periodically)
CREATE OR REPLACE FUNCTION cleanup_old_records(days_to_keep INTEGER DEFAULT 90)
RETURNS TABLE (
    table_name TEXT,
    records_deleted BIGINT
) AS $$
DECLARE
    deleted_count BIGINT;
BEGIN
    -- Clean up old frost_scores (keep only latest per wallet + last 90 days)
    WITH to_keep AS (
        SELECT DISTINCT ON (wallet_id) id
        FROM frost_scores
        ORDER BY wallet_id, calculated_at DESC
        UNION
        SELECT id FROM frost_scores
        WHERE calculated_at > NOW() - (days_to_keep || ' days')::INTERVAL
    )
    DELETE FROM frost_scores
    WHERE id NOT IN (SELECT id FROM to_keep);

    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    table_name := 'frost_scores';
    records_deleted := deleted_count;
    RETURN NEXT;

    -- Clean up old webhook logs
    DELETE FROM webhook_logs
    WHERE delivered_at < NOW() - (days_to_keep || ' days')::INTERVAL;

    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    table_name := 'webhook_logs';
    records_deleted := deleted_count;
    RETURN NEXT;

    -- Clean up old audit logs
    DELETE FROM audit_log
    WHERE created_at < NOW() - (days_to_keep || ' days')::INTERVAL;

    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    table_name := 'audit_log';
    records_deleted := deleted_count;
    RETURN NEXT;

    RETURN;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- GRANTS (adjust usernames as needed)
-- ============================================================================

-- Example: Grant permissions to application user
-- CREATE USER frosty_app WITH PASSWORD 'secure_password';
-- GRANT CONNECT ON DATABASE frosty TO frosty_app;
-- GRANT SELECT, INSERT, UPDATE ON ALL TABLES IN SCHEMA public TO frosty_app;
-- GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO frosty_app;

-- ============================================================================
-- VACUUM AND ANALYZE
-- ============================================================================

VACUUM ANALYZE;

-- ============================================================================
-- VERIFICATION
-- ============================================================================

-- Verify tables were created
SELECT
    schemaname,
    tablename,
    pg_size_pretty(pg_total_relation_size(schemaname||'.'||tablename)) AS size
FROM pg_tables
WHERE schemaname = 'public'
ORDER BY pg_total_relation_size(schemaname||'.'||tablename) DESC;

-- Verify indexes
SELECT
    tablename,
    indexname,
    indexdef
FROM pg_indexes
WHERE schemaname = 'public'
ORDER BY tablename, indexname;

COMMIT;
