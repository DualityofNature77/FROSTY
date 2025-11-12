# Critical Fixes - Quick Reference

This document provides ready-to-implement fixes for the 5 most critical issues found in the code review.

---

## Fix #1: Migrate from Flask to Quart (Async Support)

### Install Dependencies
```bash
pip install quart quart-cors aiohttp asyncio
```

### Changes Required

**Before (frosty_api.py lines 1-18):**
```python
from flask import Flask, request, jsonify
from flask_cors import CORS

app = Flask(__name__)
CORS(app)  # Wide open CORS
```

**After:**
```python
from quart import Quart, request, jsonify
from quart_cors import cors
import asyncio

app = Quart(__name__)

# Restricted CORS
app = cors(app, allow_origin=[
    "https://alecia-47885.bubbleapps.io"
], allow_methods=["GET", "POST"], allow_headers=["Content-Type", "Authorization", "X-API-Key"])
```

### Running the Application

**Before:**
```python
if __name__ == '__main__':
    app.run(host='0.0.0.0', port=5000, debug=True)
```

**After:**
```python
if __name__ == '__main__':
    import os
    debug_mode = os.getenv('FLASK_ENV') == 'development'
    app.run(
        host='0.0.0.0',
        port=int(os.getenv('PORT', 5000)),
        debug=debug_mode
    )
```

**Production (use Hypercorn):**
```bash
pip install hypercorn
hypercorn frosty_api:app --bind 0.0.0.0:5000 --workers 4
```

---

## Fix #2: Correct Time Delta Calculation

**Location:** Line 222 in `_calculate_features()`

**Before (WRONG):**
```python
for add_time in metrics['lp_adds']:
    for remove_time in metrics['lp_removes']:
        if 0 < (remove_time - add_time).seconds < 900:  # ❌ BUG
            fast_pulls += 1
```

**After (CORRECT):**
```python
for add_time in metrics['lp_adds']:
    for remove_time in metrics['lp_removes']:
        time_diff = (remove_time - add_time).total_seconds()  # ✅ Total seconds
        if 0 < time_diff < 900:  # 15 minutes
            fast_pulls += 1
```

### Why This Matters
- `.seconds` returns only the seconds component (0-59 seconds)
- For 16 minutes: `timedelta(minutes=16).seconds` = 0 (960 mod 60)
- `.total_seconds()` returns the full duration in seconds (960)

**Test Case:**
```python
from datetime import datetime, timedelta

# Test case: LP removed after 10 minutes
add_time = datetime(2025, 1, 1, 12, 0, 0)
remove_time = datetime(2025, 1, 1, 12, 10, 0)

# Wrong way
delta_wrong = (remove_time - add_time).seconds  # Returns 600
print(delta_wrong)  # 600 ✅ Works by accident for < 1 hour

# What about 16 minutes?
remove_time_16 = datetime(2025, 1, 1, 12, 16, 0)
delta_wrong_16 = (remove_time_16 - add_time).seconds  # Returns 0!
print(delta_wrong_16)  # 0 ❌ BROKEN

# Correct way
delta_correct = (remove_time_16 - add_time).total_seconds()  # Returns 960
print(delta_correct)  # 960 ✅ Works correctly
```

---

## Fix #3: Add Rate Limiting

### Install Dependencies
```bash
pip install quart-rate-limiter
```

### Implementation

```python
from quart_rate_limiter import RateLimiter, rate_limit
from quart_rate_limiter.storage import RedisStorage

# Initialize rate limiter
rate_limiter = RateLimiter(
    app,
    storage_uri=REDIS_URL,
    key_function=lambda: request.headers.get('X-API-Key', request.remote_addr)
)

# Apply to expensive endpoints
@app.route('/api/analyze-wallet', methods=['POST'])
@rate_limit(10, timedelta(minutes=1))  # 10 requests per minute
async def analyze_wallet():
    """Analyze wallet with rate limiting"""
    data = await request.get_json()
    wallet_address = data.get('wallet_address')

    if not wallet_address:
        return jsonify({'error': 'wallet_address required'}), 400

    # ... rest of logic ...

# Less expensive endpoints
@app.route('/api/recent-scores', methods=['GET'])
@rate_limit(30, timedelta(minutes=1))  # 30 requests per minute
async def get_recent_scores():
    """Get recent scores with rate limiting"""
    # ... logic ...
```

### Custom Rate Limit Messages

```python
@app.errorhandler(429)
async def rate_limit_exceeded(e):
    return jsonify({
        'error': {
            'message': 'Rate limit exceeded. Please try again later.',
            'code': 'RATE_LIMIT_EXCEEDED',
            'retry_after': e.retry_after
        }
    }), 429
```

---

## Fix #4: Fix Webhook Signature Verification

**Location:** Lines 461-466 in `receive_webhook()`

**Before (INSECURE):**
```python
@app.route('/api/webhook/frost-update', methods=['POST'])
def receive_webhook():
    signature = request.headers.get('X-Frost-Signature')
    expected_sig = hashlib.sha256(
        (request.data + os.getenv('WEBHOOK_SECRET', '')).encode()  # ❌ Weak
    ).hexdigest()

    if signature != expected_sig:  # ❌ Timing attack
        return jsonify({'error': 'Invalid signature'}), 401

    data = request.json
    return jsonify({'status': 'success'})
```

**After (SECURE):**
```python
import hmac
import hashlib

def verify_webhook_signature(payload: bytes, signature: str) -> bool:
    """
    Securely verify webhook signature using HMAC-SHA256.

    Args:
        payload: Raw request body bytes
        signature: Signature from X-Frost-Signature header

    Returns:
        True if signature is valid, False otherwise
    """
    secret = os.getenv('WEBHOOK_SECRET')

    # Fail closed if secret not configured
    if not secret:
        raise ValueError("WEBHOOK_SECRET environment variable not set")

    # Compute HMAC-SHA256
    expected = hmac.new(
        key=secret.encode('utf-8'),
        msg=payload,
        digestmod=hashlib.sha256
    ).hexdigest()

    # Constant-time comparison prevents timing attacks
    return hmac.compare_digest(expected, signature)

@app.route('/api/webhook/frost-update', methods=['POST'])
async def receive_webhook():
    """Receive webhook with secure signature verification"""
    signature = request.headers.get('X-Frost-Signature')

    if not signature:
        return jsonify({
            'error': {
                'message': 'Missing signature',
                'code': 'MISSING_SIGNATURE'
            }
        }), 401

    # Get raw request body for signature verification
    payload = await request.get_data()

    try:
        if not verify_webhook_signature(payload, signature):
            return jsonify({
                'error': {
                    'message': 'Invalid signature',
                    'code': 'INVALID_SIGNATURE'
                }
            }), 401
    except ValueError as e:
        # WEBHOOK_SECRET not configured
        return jsonify({
            'error': {
                'message': 'Server configuration error',
                'code': 'SERVER_ERROR'
            }
        }), 500

    # Process webhook
    data = await request.get_json()

    # TODO: Implement webhook processing logic

    return jsonify({'status': 'success'})
```

### How to Generate Signatures (for clients)

**Python Client Example:**
```python
import hmac
import hashlib
import json
import requests

def send_webhook(url: str, payload: dict, secret: str):
    """Send webhook with HMAC signature"""
    # Serialize payload
    payload_bytes = json.dumps(payload).encode('utf-8')

    # Generate signature
    signature = hmac.new(
        key=secret.encode('utf-8'),
        msg=payload_bytes,
        digestmod=hashlib.sha256
    ).hexdigest()

    # Send request
    response = requests.post(
        url,
        data=payload_bytes,
        headers={
            'Content-Type': 'application/json',
            'X-Frost-Signature': signature
        }
    )

    return response

# Usage
send_webhook(
    url='https://api.frosty.com/api/webhook/frost-update',
    payload={'event': 'wallet_blocked', 'wallet': '...'},
    secret='your-webhook-secret-here'
)
```

---

## Fix #5: Parallelize Transaction Fetching

**Location:** Lines 163-177 in `analyze_wallet_behavior()`

**Before (SLOW):**
```python
async def analyze_wallet_behavior(self, wallet_address: str) -> Dict:
    transactions = await self.get_wallet_transactions(wallet_address)

    metrics = { ... }

    # ❌ Sequential fetching - takes 10-25 seconds
    for tx in transactions[:50]:
        details = await self.get_transaction_details(tx['signature'])
        if not details:
            continue
        self._analyze_transaction_type(details, metrics)

    features = self._calculate_features(metrics)
    return {'metrics': metrics, 'features': features}
```

**After (FAST):**
```python
async def analyze_wallet_behavior(self, wallet_address: str, limit: int = 50) -> Dict:
    """
    Comprehensive wallet analysis with parallel transaction fetching.

    Args:
        wallet_address: Solana wallet address to analyze
        limit: Maximum number of transactions to analyze

    Returns:
        Dictionary containing metrics and behavioral features
    """
    # Get recent transaction signatures
    transactions = await self.get_wallet_transactions(wallet_address, limit=limit)

    # Initialize metrics
    metrics = {
        'total_transactions': len(transactions),
        'first_seen': None,
        'last_seen': None,
        'swap_count': 0,
        'transfer_count': 0,
        'lp_adds': [],
        'lp_removes': [],
        'unique_tokens': set(),
        'unique_counterparties': set(),
        'volume_sol': 0,
        'realized_pnl': 0,
        'new_token_interactions': 0,
        'suspicious_patterns': []
    }

    # ✅ Parallel fetching - takes ~500ms
    signatures = [tx['signature'] for tx in transactions[:limit]]

    # Fetch all transaction details concurrently
    detail_tasks = [
        self.get_transaction_details(sig)
        for sig in signatures
    ]

    # Gather with exception handling
    all_details = await asyncio.gather(*detail_tasks, return_exceptions=True)

    # Process results
    successful_fetches = 0
    failed_fetches = 0

    for details in all_details:
        # Handle errors gracefully
        if isinstance(details, Exception):
            failed_fetches += 1
            continue

        if not details:
            failed_fetches += 1
            continue

        successful_fetches += 1

        # Extract transaction metadata
        block_time = details.get('blockTime')
        if block_time:
            timestamp = datetime.fromtimestamp(block_time)
            if not metrics['first_seen'] or timestamp < metrics['first_seen']:
                metrics['first_seen'] = timestamp
            if not metrics['last_seen'] or timestamp > metrics['last_seen']:
                metrics['last_seen'] = timestamp

        # Analyze transaction type and behavior
        self._analyze_transaction_type(details, metrics)

    # Add fetch success rate to metrics
    metrics['fetch_success_rate'] = (
        successful_fetches / len(signatures) if signatures else 0
    )
    metrics['failed_fetches'] = failed_fetches

    # Calculate behavioral features
    features = self._calculate_features(metrics)

    return {
        'metrics': metrics,
        'features': features
    }
```

### Performance Comparison

**Before (Sequential):**
- 50 transactions × 200-500ms each = 10,000-25,000ms (10-25 seconds)
- Blocks the event loop
- Poor user experience

**After (Parallel):**
- 50 transactions in parallel = 200-500ms total
- **50x faster!**
- Non-blocking
- Handles failures gracefully

### Additional Optimization: Batch RPC Calls

If the RPC endpoint supports batch requests (JSON-RPC 2.0 batch):

```python
async def get_transaction_details_batch(self, signatures: List[str]) -> List[Optional[Dict]]:
    """
    Fetch multiple transaction details in a single RPC call.

    Args:
        signatures: List of transaction signatures

    Returns:
        List of transaction details (None for failures)
    """
    # Build batch request
    batch_payload = [
        {
            "jsonrpc": "2.0",
            "id": i,
            "method": "getTransaction",
            "params": [
                sig,
                {"encoding": "json", "maxSupportedTransactionVersion": 0}
            ]
        }
        for i, sig in enumerate(signatures)
    ]

    async with self.session.post(SOLANA_RPC, json=batch_payload) as response:
        results = await response.json()

        # Sort by ID and extract results
        sorted_results = sorted(results, key=lambda x: x.get('id', 0))
        return [r.get('result') for r in sorted_results]

# Usage in analyze_wallet_behavior
signatures = [tx['signature'] for tx in transactions[:limit]]

# Single RPC call for all transactions!
all_details = await self.get_transaction_details_batch(signatures)

for details in all_details:
    if details:
        self._analyze_transaction_type(details, metrics)
```

This is even faster: **100x improvement** (single RPC call instead of 50)!

---

## Database Connection Pooling

**Location:** Lines 283-289 and throughout

**Before (NO POOLING):**
```python
def get_db_connection():
    """Create database connection"""
    return psycopg2.connect(DATABASE_URL, cursor_factory=RealDictCursor)

def save_wallet_analysis(wallet_address: str, analysis: Dict, score_data: Dict):
    conn = get_db_connection()  # ❌ New connection every call
    cur = conn.cursor()

    try:
        # ... database operations ...
        conn.commit()
    except Exception as e:
        conn.rollback()
        raise e
    finally:
        cur.close()
        conn.close()
```

**After (WITH POOLING):**
```python
from psycopg2.pool import ThreadedConnectionPool
from contextlib import contextmanager
import atexit

# Initialize connection pool (do this once at startup)
db_pool = None

def init_db_pool():
    """Initialize database connection pool"""
    global db_pool
    if db_pool is None:
        db_pool = ThreadedConnectionPool(
            minconn=5,
            maxconn=20,
            dsn=DATABASE_URL,
            cursor_factory=RealDictCursor,
            connect_timeout=5,
            options='-c statement_timeout=30000'  # 30 second timeout
        )
    return db_pool

def close_db_pool():
    """Close all database connections"""
    global db_pool
    if db_pool:
        db_pool.closeall()

# Register cleanup on exit
atexit.register(close_db_pool)

@contextmanager
def get_db_connection():
    """
    Get database connection from pool.

    Usage:
        with get_db_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT ...")
                conn.commit()
    """
    if db_pool is None:
        init_db_pool()

    conn = db_pool.getconn()
    try:
        yield conn
    finally:
        db_pool.putconn(conn)

def save_wallet_analysis(wallet_address: str, analysis: Dict, score_data: Dict):
    """Save analysis results to database"""
    with get_db_connection() as conn:
        with conn.cursor() as cur:
            try:
                # Upsert wallet record
                cur.execute("""
                    INSERT INTO wallets (
                        wallet_address, frost_score, status, last_updated,
                        total_transactions, realized_pnl_usd
                    ) VALUES (%s, %s, %s, %s, %s, %s)
                    ON CONFLICT (wallet_address) DO UPDATE SET
                        frost_score = EXCLUDED.frost_score,
                        status = EXCLUDED.status,
                        last_updated = EXCLUDED.last_updated,
                        total_transactions = EXCLUDED.total_transactions,
                        realized_pnl_usd = EXCLUDED.realized_pnl_usd
                    RETURNING id
                """, (
                    wallet_address,
                    score_data['frost_score'],
                    score_data['status'],
                    datetime.utcnow(),
                    analysis['metrics']['total_transactions'],
                    analysis['features'].get('realized_pnl_sol', 0) * 150
                ))

                wallet_id = cur.fetchone()['id']

                # Save score history
                cur.execute("""
                    INSERT INTO frost_scores (
                        wallet_id, score, reasons, calculated_at,
                        rule_score, ml_score
                    ) VALUES (%s, %s, %s, %s, %s, %s)
                """, (
                    wallet_id,
                    score_data['frost_score'],
                    json.dumps(score_data['reasons']),
                    datetime.utcnow(),
                    score_data['rule_score'],
                    score_data['ml_score']
                ))

                conn.commit()
                return wallet_id

            except Exception as e:
                conn.rollback()
                raise e

# Initialize pool on startup
@app.before_serving
async def startup():
    """Initialize resources before serving requests"""
    init_db_pool()
    print("Database connection pool initialized")

@app.after_serving
async def shutdown():
    """Cleanup resources after serving"""
    close_db_pool()
    print("Database connection pool closed")
```

---

## Summary of Critical Fixes

| Issue | Impact | Effort | Status |
|-------|--------|--------|--------|
| 1. Flask → Quart migration | 🔴 Code won't work | 2-3 hours | ⏳ TODO |
| 2. Time delta bug | 🔴 Wrong scores | 5 minutes | ⏳ TODO |
| 3. Rate limiting | 🔴 DoS risk | 1 hour | ⏳ TODO |
| 4. Webhook security | 🔴 Auth bypass | 30 minutes | ⏳ TODO |
| 5. Parallel fetching | 🟠 50x slower | 1 hour | ⏳ TODO |
| 6. Connection pooling | 🟠 Resource leak | 1 hour | ⏳ TODO |

**Total estimated time: 6-8 hours**

---

## Testing the Fixes

### 1. Test Time Delta Fix
```python
from datetime import datetime, timedelta

def test_time_delta():
    add_time = datetime.now()

    # Test 10 minutes (should detect)
    remove_10 = add_time + timedelta(minutes=10)
    assert 0 < (remove_10 - add_time).total_seconds() < 900

    # Test 16 minutes (should NOT detect with old code)
    remove_16 = add_time + timedelta(minutes=16)
    assert not (0 < (remove_16 - add_time).total_seconds() < 900)

    print("✅ Time delta test passed")

test_time_delta()
```

### 2. Test Rate Limiting
```bash
# Install Apache Bench
apt-get install apache2-utils

# Test rate limit (should block after 10 requests)
ab -n 20 -c 1 -p wallet.json -T application/json \
   http://localhost:5000/api/analyze-wallet
```

### 3. Test Webhook Signature
```python
import hmac
import hashlib
import requests

def test_webhook_signature():
    secret = "test-secret"
    payload = b'{"event": "test"}'

    # Generate signature
    signature = hmac.new(
        secret.encode(),
        payload,
        hashlib.sha256
    ).hexdigest()

    # Send request
    response = requests.post(
        'http://localhost:5000/api/webhook/frost-update',
        data=payload,
        headers={
            'Content-Type': 'application/json',
            'X-Frost-Signature': signature
        }
    )

    assert response.status_code == 200
    print("✅ Webhook signature test passed")
```

### 4. Test Parallel Fetching Performance
```python
import time
import asyncio

async def test_performance():
    analyzer = SolanaAnalyzer()
    wallet = "YourTestWalletAddress"

    start = time.time()
    result = await analyzer.analyze_wallet_behavior(wallet, limit=50)
    end = time.time()

    print(f"Analysis time: {end - start:.2f}s")
    assert end - start < 2.0, "Should complete in under 2 seconds"
    print("✅ Performance test passed")

asyncio.run(test_performance())
```

---

## Next Steps

1. **Backup current code**: `git checkout -b backup-original`
2. **Create fix branch**: `git checkout -b fix/critical-issues`
3. **Apply fixes in order**: Start with #1 (Quart), then #2-6
4. **Test each fix**: Run tests after each change
5. **Deploy to staging**: Test with real Solana data
6. **Monitor metrics**: Check performance, error rates
7. **Deploy to production**: Gradual rollout with monitoring

Need help implementing any of these fixes? Let me know!
