# System Architecture

**Table of contents**

- [1. Project purpose](#1-project-purpose)
- [2. High-level system](#2-high-level-system)
- [3. Dashboard / pricing data](#3-dashboard--pricing-data)
- [4. Simulator](#4-simulator)
- [5. Pricing Engine](#5-pricing-engine)
- [6. Recommendation vs transaction processing](#6-recommendation-vs-transaction-processing)
- [7. Recommendation store: POSTGRESQL](#7-recommendation-store-postgresql)
- [8. Batch-ready notifications](#8-batch-ready-notifications)
- [9. Transactional outbox](#9-transactional-outbox)
- [10. Outbox wake-up ownership and recovery](#10-outbox-wake-up-ownership-and-recovery)
- [11. Duplicate delivery / idempotency](#11-duplicate-delivery--idempotency)
- [12. Documentation](#12-documentation)
- [13. To Be Implemented](#13-to-be-implemented)

## 1. Project purpose

This is a portfolio project intended to demonstrate engineering skills
beyond ordinary CRUD/full-stack feature development: system design,
domain modeling, distributed processing, failure handling, deployment,
observability, and architectural decision-making.

A substantial **Dashboard + Spring Boot backend + PostgreSQL
Pricing Store** already exists. It manages pricing data such as Pricing Plans and Pricing Plan Fees,
Eligibility Reasons and Conditions, Account Attributes, Products, and Regions.

<a name="2-high-level-planned-system"></a>

## 2. High-level system

```mermaid
flowchart TD
    DashboardUI[Pricing Dashboard<br/>React] --> DashboardAPI[Dashboard API<br/>Spring Boot]
    DashboardAPI --> PricingStore[(Pricing Store<br/>PostgreSQL)]
    PricingStore --> PricingEngine

    Simulator[Simulator<br/>React] --> AccountProcessor[Mock Account Processor<br/>Spring Boot]
    AccountProcessor --> AccountStore[(Account Store<br/>PostgreSQL)]
    AccountStore --> PricingEngine[Pricing Engine<br/>Spring Boot]
    AccountProcessor --> |Batch ready<br/>HTTP | PricingEngine

    PricingEngine --> RecommendationStore[(Transaction<br/>Recommendation<br/>Store<br/>PostgreSQL)]
    PricingEngine ~~~ Spacer[" "]
    Spacer ~~~ TransactionProcessor
    RecommendationStore --> TransactionProcessor[Mock Transaction Processor<br/>Spring Boot]
    PricingEngine --> |Batch ready<br/>HTTP | TransactionProcessor
    TransactionProcessor -->|Recommendations over WebSocket| Simulator

    classDef interface fill:#0000FF,stroke:#000099,color:#FFFFFF
    classDef mockProcessor fill:#00FF00,stroke:#008000,color:#003300
    classDef database fill:#FFFF00,stroke:#B8860B,color:#4A3800
    classDef dashboardApi fill:#FF6600,stroke:#993300,color:#FFFFFF
    classDef pricingEngine fill:#8000BF,stroke:#4B0082,color:#FFFFFF
    classDef invisible fill:transparent,stroke:transparent,color:transparent

    class DashboardUI,Simulator interface
    class AccountProcessor,TransactionProcessor mockProcessor
    class PricingStore,AccountStore,RecommendationStore database
    class DashboardAPI dashboardApi
    class PricingEngine pricingEngine
    class Spacer invisible
```

The Pricing Engine reads pricing data from PostgreSQL while
processing persisted account batches.

The Account Processor and Transaction Processor are external to the pricing system.
The Simulator uses the Mock Server's implementations of both boundaries.

The Pricing Store, Account Store, and Recommendation Store are separate PostgreSQL databases.
In AWS they run on one RDS instance. The deployment configures health checks and sends container
logs to CloudWatch.

### Browser access and API contracts

The Backend stores invitation token hashes. When a visitor enters through an invitation link,
the Backend sets an HttpOnly cookie and records the latest access time. The Backend and Mock Server
use the shared invitation library to validate the cookie against the Pricing Store. The Mock Server
uses a read-only invitation login for account submissions and the results WebSocket handshake.
Wake-ups use private service endpoints in AWS. [AWS HTTPS setup](aws-https-setup.md)

The Backend and Mock Server own their HTTP contracts. The Dashboard uses separate generated clients
for pricing data and account submission. The Mock Server also owns the versioned WebSocket message
schema. [Simulator contracts](simulator-architecture.md#contracts-and-generated-clients)

## 3. Dashboard / pricing data

The dashboard manages pricing data used by the Pricing Engine:

-   Products
-   Pricing Plans
-   Fees
-   Eligibility Reasons
-   Conditions
-   Account Attributes
-   Regions/geographic applicability
-   Effective date ranges

PostgreSQL is appropriate here because the pricing data has
substantial relational structure.

Fees and Account Attributes store their applicable Product Types. An Eligibility Reason applies to
the Product Types shared by all Account Attributes used in its conditions. A reason with no
conditions applies to every Product Type. The Dashboard uses these rules to filter choices.
[ADR 0003](ADR/0003-use-product-type-applicability-for-shared-pricing-data.md)

The Backend checks relationships and lifecycle rules, and PostgreSQL enforces database constraints.
The Engine records expected evaluation failures as per-account or per-Fee Request outcomes.
[Validation matrix](Validations.md)

### Pricing Plan lifecycle

Pricing Plans follow a date-based lifecycle.

**Scheduled → Active → Past**

The Backend's Application Date determines the stage and which dates the Dashboard allows in the
Pricing Plan form. Each account's Pricing Date determines which plan the Engine uses for evaluation.

The lifecycle governs which fields can change.

- **Scheduled:** All fields and Fees can change, and the plan can be deleted.
- **Active:** Only Plan Name and Active Through can change. The plan cannot be deleted.
- **Past:** Only Plan Name can change. The plan can be deleted.

The objective is **historical pricing integrity**: pricing data changes
today must not silently alter what an effective/historical pricing plan
meant previously.

The Backend protects shared Fee, Eligibility Reason, and Account Attribute definitions once they
are referenced. Their names remain editable. [Pricing Plan lifecycle ADR](ADR/0001-use-a-date-based-pricing-plan-lifecycle.md) · [Shared pricing data ADR](ADR/0002-restrict-updates-to-shared-pricing-data.md)

## 4. Simulator

The Dashboard Simulator submits account batches to `POST /api/v1/mock/acc/batch` on the Mock
Account Processor. The processor persists each batch in PostgreSQL and wakes the standalone
Pricing Engine. The Engine processes the batch, saves its recommendations, and wakes the Mock
Transaction Processor at the private `POST /api/v1/txn/wake` endpoint. The processor reads
pending recommendations from PostgreSQL and sends the batch to the connected Dashboard over
WebSocket at `/api/v1/mock/txn/batches`. Both mock processors run in the Spring Boot Mock Server.

In AWS, the public ALB terminates TLS at `https://www.flasearell.com` and routes
`/api/v1/mock/*` traffic to the Mock Server ahead of the general `/api/*` Backend rule. Services
reach the wake-up endpoints through private Cloud Map DNS. The Dashboard sends its invitation
cookie on the shared origin for both batch submissions and WebSocket connections.
[AWS HTTPS setup](aws-https-setup.md)

## 5. Pricing Engine

The standalone Spring Boot Engine processes persisted account batches asynchronously. It reads
pricing definitions from the Pricing Store and batch input from the Account Store, then writes
transaction recommendations to the Recommendation Store. The Backend owns pricing data changes.

### Startup and worker scheduling

In AWS, Terraform provisions infrastructure and runtime database secrets. RDS manages the master
password. On startup, the Engine initializes the three stores, creates PostgreSQL roles as needed,
runs Flyway migrations, and applies database grants.

AWS Start waits for the Engine to become healthy before deploying the other services. The
`/openapi.yaml` health check indicates successful database initialization. Pending batches and
downstream service availability are independent of readiness.
[ADR 0009](ADR/0009-automate-aws-and-postgresql-initialization.md)

Before the initial Account Store drain, the Engine checks for pending Recommendation Outbox rows
and starts an asynchronous Transaction Processor wake-up if any exist. It then starts workers up
to `ENGINE_MAX_WORKERS` (default `3` per instance). A bodyless `POST /api/v1/wake` returns an empty
HTTP `202` and starts at most one worker when capacity is available. Wake-ups at capacity are
ignored. [Engine API contract](../pricing-engine/openapi.yaml)

Each worker claims one Account Outbox row with `processed = false AND error IS NULL` using
`FOR UPDATE SKIP LOCKED`. The worker holds the Account Store claim transaction while it remains
valid. Different workers and Engine instances can process separate batches concurrently, and
batches can finish out of order. A worker keeps its slot through evaluation and recovery, then
claims another batch. When no row can be claimed, it commits the empty claim and releases its
slot under the same lock used for admission. A healthy idle Engine waits for a wake-up.

### Batch evaluation

The Engine loads accounts, attributes, and Fee Requests under the claim. Each account retains its
own Pricing Date. The Engine reads one immutable pricing data snapshot per evaluation using a
read-only `REPEATABLE_READ` transaction. PostgreSQL filters candidate Pricing Plans to those active
on at least one date in the batch. Java resolves the remaining rules against that snapshot.
[ADR 0004](ADR/0004-choose-pricing-engine-evaluation-location.md)

For each account, the Engine matches the Branch code, resolves the Region by Branch membership,
then ZIP code, then state, and selects a Pricing Plan by Product, Region, and Pricing Date. It
validates the attributes required by the requested Fees. An Eligibility Reason is satisfied when
all its conditions match. Any satisfied reason waives the fee. Otherwise the Engine calculates the
flat or percentage charge and rounds to two decimal places using `HALF_UP`. Expected account and
Fee Request errors become outcome statuses. Account failures are isolated to their account, and
Fee Request failures to their request. [Validation matrix](Validations.md#pricing-engine--recommendation-store)

### Result persistence and notification

Before loading a claimed batch, the Engine checks for its Recommendation Outbox row, regardless
of that row's `processed` flag. If the row exists, the Engine preserves the result and completes
only the Account Outbox update. Otherwise it evaluates the batch and commits the recommendations
and their outbox row together in the Recommendation Store. Its unique `batchId` prevents a second
result from committing, even if the original Account Store claim is lost and another worker claims
the same batch. A conflict on the Recommendation Outbox primary key during a storage retry identifies
output already committed, including when a commit acknowledgement was lost.
[Recommendation Store schema](DB%20Schemas/recommendation-store-schema.md)

After storing or recognizing the result on a storage retry, the Engine starts an asynchronous
HTTP wake-up to the Transaction Processor. It then sets `processed = true` in the Account Outbox
and commits the Account Store transaction. Wake-up delivery uses bounded in-memory retries.
Delivery failure leaves the recommendations available for downstream discovery.

### Failure recovery

After bounded retries for a temporary database failure, the affected worker checks the unavailable
store's connectivity every five seconds by default, then resumes the pending operation. While
the recommendation commit is unconfirmed, it retains the calculated result and holds the Account
claim transaction while it remains usable. Once recommendations have committed, it retries only
the Account Outbox update by `batchId`, using a new transaction if needed. Other workers can start
and claim batches within the instance cap while the Account Store is available. A restart
recalculates eligible batches whose results never committed.

For unexpected non-temporary evaluation errors, the Engine logs the exception and stores its
type, message, and stack trace as JSON in Account Outbox `error`. The worker commits the error in
the Account claim transaction, leaves `processed = false`, and attempts another batch. Clearing
`error` to SQL `NULL` restores eligibility for the next startup, wake-up, or completion-triggered
scan. If the error write is interrupted, the worker keeps the unsaved error
through recovery and attempts to reclaim that same eligible batch if its transaction was lost.
It discards the unsaved error if it cannot reclaim the batch, or completes the Account Outbox
update if recommendations have already committed.

## 6. Recommendation vs transaction processing

The Pricing Engine persists transaction recommendations in PostgreSQL and sends an HTTP wake-up
to the Transaction Processor. The processor reads the committed recommendations from the store.

```mermaid
flowchart TD
    PricingEngine --> RecommendationStore[(Recommendation Store<br/>PostgreSQL)]
    PricingEngine ~~~ Spacer[" "]
    Spacer ~~~ TransactionProcessor
    RecommendationStore --> TransactionProcessor[Mock Transaction Processor<br/>Spring Boot]
    PricingEngine --> |Batch ready<br/>HTTP | TransactionProcessor[Mock Transaction Processor<br/>Spring Boot]

    classDef invisible fill:transparent,stroke:transparent,color:transparent
    class Spacer invisible
```

Reasons:

-   recommendations survive downstream outages;
-   calculation can be audited separately from posting;
-   posting failures do not require recalculating pricing;
-   failed batches can be inspected/retried;
-   pricing calculation and transaction posting remain separate
    responsibilities;
-   original calculated recommendations can be preserved.

A transaction recommendation is data, not a separate architectural
service.

## 7. Recommendation store: POSTGRESQL

The PostgreSQL Recommendation Store holds the Engine's append-only recommendation records.
The Engine commits each recommendation batch, its records, and its outbox row in one local
transaction. The Transaction Processor reads committed results through the Recommendation
Store's data contract.

## 8. Batch-ready notifications

Producers send an HTTP wake-up after persisting work in PostgreSQL. The Account Processor wakes
the Pricing Engine for account batches, and the Pricing Engine wakes the Transaction Processor
for recommendation batches. Wake-ups carry neither `batchId` nor batch records. Consumers query
the relevant store for pending batches on wake-up and at startup, so missed notifications leave
work discoverable. [ADR 0005](ADR/0005-Use-HTTP-for-batch-ready-notifications.md)

The Pricing Engine accepts `POST /api/v1/wake` on port 8082 by default and returns HTTP 202
with an empty body before processing finishes. Its contract is `pricing-engine/openapi.yaml`.

In AWS, Terraform builds each wake-up URL from the destination's private Cloud Map name, port,
and path. Spring reads the URLs at startup from ECS environment variables
`ENGINE_WAKE_UP_URL` (Account Processor) and `TRANSACTION_PROCESSOR_WAKE_UP_URL`
(Pricing Engine). The Dashboard resolves relative API paths against its HTTPS origin and gets
the secure WebSocket URL for Transaction Processor batches on the same hostname from its ECS task.

## 9. Transactional outbox

Persisted work-available notifications use an **outbox stored in the
producer-owned PostgreSQL database**.

The outbox is not an append-only event history. There is exactly **one outbox
row per batch**, and `batchId` is the primary key of that row.

See the [Account Store schema](DB%20Schemas/account-store-schema.md#batch_outbox) for the Batch Outbox
and [Mock Account Processor](simulator-architecture.md#mock-account-processor) for its delivery lifecycle.

The Recommendation Outbox follows the Account Store convention: one row per batch with
`batch_id` and `processed`, initially `false`. It stores no notification-delivery state.
Successful HTTP delivery leaves the row unchanged. The consumer marks processing completion.

The producer's durable business result and the corresponding outbox row are
written atomically in the same local PostgreSQL transaction.

For Pricing Engine output, the transaction contains:

-   the recommendation batch and its recommendation records; and
-   the recommendation outbox row keyed by the same `batchId`.

This atomic transaction is local to the Recommendation Store. The architecture
does **not** require the Account Store and Recommendation Store to remain in the
same physical database.

## 10. Outbox wake-up ownership and recovery

The same service that persists a batch/result owns the outbox row for that
batch and is responsible for sending its wake-up notification.

Normal operation:

-   the service stores its durable batch/result and the one outbox row for that
    `batchId` atomically;
-   after persistence commits, the service starts an asynchronous HTTP wake-up
    without waiting for source completion;
-   HTTP delivery retries in memory with configured attempt limits, delays, and timeouts;
-   acknowledgement or retry exhaustion leaves the durable output and outbox unchanged.

Account Processor wake-up retries and startup recovery are specified in the
[Simulator Architecture](simulator-architecture.md#mock-account-processor).

The Engine's [startup and worker scheduling](#startup-and-worker-scheduling) describes when it
sends recovery wake-ups for pending recommendations. A startup wake-up can repeat an earlier
notification for the same durable work. The receiving service queries PostgreSQL for pending batches.

## 11. Duplicate delivery / idempotency

The Engine uses `batchId` to recognize a committed result and prevent duplicate recommendations.
See [Result persistence and notification](#result-persistence-and-notification) for transaction
ordering and recovery after a lost commit acknowledgement.

The external Transaction Processor owns idempotency for financial postings.

## 12. Documentation

- Mock services, Simulator contracts, and result delivery are covered in [Simulator Architecture](simulator-architecture.md).
- Database constraints and table ownership are detailed in the [store schemas](DB%20Schemas/). Validation ownership and outcomes are in the [validation matrix](Validations.md).
- AWS traffic routing, HTTPS, and invitation setup are covered in [AWS HTTPS setup](aws-https-setup.md).
- The [architecture decision records](ADR/) explain the choices and trade-offs behind the system.

## 13. To Be Implemented

- Add custom service metrics.
- Add monitoring alerts for service health and failures.
