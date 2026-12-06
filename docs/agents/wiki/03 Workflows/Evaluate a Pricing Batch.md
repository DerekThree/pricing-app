---
status: current
verified: 2026-12-06
tags:
  - workflow
  - pricing-engine
---

# Evaluate a Pricing Batch

## Startup and worker scheduling

`EngineService` checks for pending Recommendation Outbox rows at startup and starts a downstream
wake-up if any exist. It then starts Account Store workers up to `ENGINE_MAX_WORKERS` (default `3`
per instance). `EngineController` handles bodyless `POST /api/v1/wake` with an empty HTTP `202`.
A wake-up starts at most one worker if a slot is available. Wake-ups at capacity are ignored.

Each worker loops over batches and occupies one slot through evaluation, retries, and recovery.
`AccountRepository.claimNextBatchId` claims one row with `processed = false AND error IS NULL`
using `FOR UPDATE SKIP LOCKED`. This lets workers across Engine instances claim different batches.
Each worker holds its Account Store claim transaction while it is valid. After finishing a batch,
it attempts another claim. An empty claim commits before the worker releases its slot. Worker
admission and empty-claim slot release use the same lock. Batches can complete in any order.

```mermaid
sequenceDiagram
    participant S as EngineService
    participant W as Worker
    participant A as Account Store
    participant C as Pricing Store
    participant R as Recommendation Store
    S->>W: start worker within instance cap
    Note over S,W: Admitted workers run this loop concurrently
    loop While a batch can be claimed
        W->>A: claim one eligible row with SKIP LOCKED
        W->>R: check for committed recommendations
        opt Batch needs evaluation
            W->>A: load accounts, attributes, and Fee Requests under claim
            W->>C: load immutable pricing snapshot
            W->>W: evaluate the batch in Java
            W->>R: commit recommendations and outbox together
        end
        W->>A: commit processed flag and release claim
    end
    W-->>S: release slot after empty claim commits
```

## 1. Read accepted account records

The Mock Account Processor validates and atomically accepts submissions into the Account Store.
For a claimed batch that needs evaluation, `AccountRepository` loads accounts, per-account Pricing
Dates, scalar Account Attributes, and Fee Requests in the worker's existing claim transaction.
`AccountMapper` produces the engine-owned input.

## 2. Load one pricing data snapshot

The Pricing Engine collects distinct Pricing Dates and asks `PricingRepository` for one pricing data snapshot. The JPA adapter loads all Branches and Regions but only Pricing Plans active on at least one submitted Pricing Date, plus their complete Fee and Eligibility Reason graph.

If pricing data access fails, evaluation throws `PricingAccessException`. Temporary database
failures retry the failed operation with bounded attempts and delay. Pricing data access retries
finish before calculation begins; storage retries keep the completed result unchanged and do not
reload pricing data. The affected worker retains its slot during delays. Startup recovery runs on
a virtual thread after singleton initialization, checking recommendations before account draining.
HTTP readiness at `/openapi.yaml` requires successful initialization of all three databases;
pending processing and unavailable downstream services do not block it.
Expected account and Fee Request validation outcomes do not trigger infrastructure retries.

Recommendation writes and their outbox row remain one local transaction on every attempt. After
successful persistence, downstream notification starts before source completion. Retry exhaustion
pauses the affected worker with unfinished input unprocessed and no durable failed state. By
default it checks the unavailable store's connectivity every five seconds, without scanning
outboxes. The worker retains its calculated result, slot, and Account claim transaction while
that transaction remains usable. Once access returns, it stores the retained result unchanged,
finishes source completion, and attempts another claim. Other workers continue within the instance
cap while the Account Store supports discovery and claiming.
After recommendations commit, retain only the pending Account completion and worker slot. Retry
the completion update in an Account Store transaction, using a new transaction if the original
claim was lost. This requires no reclaim, recalculation, or resubmission of recommendations.
Connectivity checks stop after recovery. Healthy idle processing does not poll.

Unexpected non-temporary evaluation exceptions are logged and stored as JSON with `type`,
nullable `message`, and `stackTrace` in Account Outbox `error`. The worker commits its held
Account claim transaction with `processed = false`, then attempts another claim. The error excludes
the batch across restarts. Manually clearing it to SQL `NULL` restores eligibility on the next scan.
If the Account Store prevents saving an error, retain the exception and worker slot through bounded
retries and connectivity recovery. Save through the original claim while valid; after transaction
loss, reclaim only the same eligible batch. Discard the error if the batch is owned elsewhere or
no longer eligible. If recommendations already committed, recover source completion. The worker
continues discovering batches after handling the error.

## 3. Resolve each account

Accounts are evaluated independently against the same immutable pricing data.

### Resolve the Branch

Branch code lookup is exact. A miss returns `BRANCH_NOT_FOUND` for that account.

### Resolve the Region

The engine checks Region tiers in priority order:

1. exact Branch membership;
2. ZIP code membership;
3. state membership.

It stops at the first tier containing a match. No match returns `REGION_NOT_FOUND`; multiple matches in the winning tier return `ERROR`.

### Select the Pricing Plan

A match requires exact Product code, exact resolved Region code, and an inclusive active period:

```text
activeFrom <= Pricing Date <= activeThrough
```

No match returns `PLAN_NOT_FOUND`; multiple matches return `ERROR`.

### Validate required Account Attributes

The engine derives requirements only from Eligibility Reason conditions attached to requested Pricing Plan Fees. An Account Attribute used only by an unrequested Fee is not required.

For required codes:

- a repeated value returns `DUPLICATE_ATTRIBUTE`;
- a value whose runtime representation does not match its configured type returns `INVALID_ATTRIBUTE_TYPE`;
- an absent value returns `MISSING_ATTRIBUTE`.

An account-level failure omits its Pricing Plan code and Fee results. Other accounts continue.

## 4. Evaluate each Fee Request

For each Fee Request:

1. Find the Pricing Plan Fee by exact Fee code. A miss returns `FEE_NOT_FOUND`.
2. For a percentage Fee, require a transaction amount. Absence returns `MISSING_TRANSACTION`; at the engine boundary, a negative value or more than two decimal places returns `INVALID_TRANSACTION_AMOUNT`.
3. Validate persisted Eligibility Reason operator/type combinations and values. Invalid pricing data returns `INVALID_ELIGIBILITY_CONDITION` for that Fee Request.
4. Evaluate every attached Eligibility Reason. Conditions inside one reason use AND; reasons attached to the Pricing Plan Fee use OR.
5. If any reason is satisfied, return a **waived** Pricing Decision with every satisfied Eligibility Reason code.
6. Otherwise return a **charged** Pricing Decision.

Fee failures are isolated to that Fee Request. Other Fee Requests and accounts continue.

The Mock Account Processor rejects a supplied transaction amount that is not an increment of `0.01` before evaluation, so an HTTP caller normally receives `400` for excess decimal precision. The engine's `INVALID_TRANSACTION_AMOUNT` status remains defense at the engine boundary and is relevant to direct or future persisted-batch callers.

## 5. Calculate the charged amount

| Fee type | Calculation |
|---|---|
| Flat | Fee Amount |
| Percentage | `transactionAmount * Fee Amount / 100` |

The charged amount is rounded to two decimal places with `HALF_UP`. A conditionless Eligibility Reason is satisfied, so attaching one makes the Pricing Plan Fee unconditionally waived after transaction validation.

## 6. Correlate the result

The recommendation batch retains the input `batchId`. Accounts are correlated by Account Number; Fee results are correlated by Fee Request ID. Result order is not a contract.

Successful Fee Requests have one status:

- `CHARGED` with `amount` and no Eligibility Reasons;
- `WAIVED` with satisfied Eligibility Reason codes and no amount.

Failures use a status such as `FEE_NOT_FOUND` without a pricing amount or decision. The Recommendation Store has no separate `decision` column.

The statuses are defined in [RuleEngineReocmmendationBatch.java](../../../../pricing-engine/src/main/java/com/pricing/engine/ruleEngine/RuleEngineReocmmendationBatch.java), with examples in [RuleEngineTests.java](../../../../pricing-engine/src/test/java/com/pricing/engine/RuleEngineTests.java) and [Phase4PersistencePostgresTests.java](../../../../pricing-engine/src/test/java/com/pricing/engine/engineService/Phase4PersistencePostgresTests.java).

## 7. Persist recommendations and complete the source

`RecommendationMapper` maps account and Fee Request outcomes into relational JPA entities.
`RecommendationRepository.save` uses one local transaction to persist `recommendation_outbox`,
`account_recommendations`, `fee_request_recommendations`, and satisfied Eligibility Reason codes in
`recommendation_eligibility_reasons`. The outbox batch identifier is its primary key, and account outcomes reference it. Recommendation records do not use JSONB.

After that transaction commits, `AccountRepository.markProcessed` updates the Account Outbox in
its own transaction. No transaction spans the stores. An output write failure rolls back the
entire output; a source-completion failure leaves the committed recommendations intact.

Before loading or evaluating an unprocessed batch, the engine checks for its Recommendation Outbox
row, including rows already marked processed. If it exists, the engine preserves the recommendations
and Recommendation Outbox state and sets the Account Outbox processed flag in its own transaction.

If a commit acknowledgement is lost, the engine retries storage of the retained result. A unique
violation on `recommendation_outbox_pkey` identifies committed output and allows the Account Outbox
update to finish, without another outbox lookup during storage.
Other integrity failures still propagate. No pricing data is reloaded for retained results.
A restart reevaluates durable account input when its output never committed; no separate durable
calculation cache is stored.
