# System Architecture

**Table of contents**

- [1. Project purpose](#1-project-purpose)
- [2. High-level system](#2-high-level-system)
- [3. Dashboard / pricing data](#3-dashboard--pricing-data)
- [4. Pricing Engine](#4-pricing-engine)
- [5. Batch handoff and recovery](#5-batch-handoff-and-recovery)
- [6. Documentation](#6-documentation)
- [7. To Be Implemented](#7-to-be-implemented)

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

The Account Processor and Transaction Processor are external to the pricing system. The Engine
persists recommendations for the Transaction Processor to read. The Transaction Processor owns
financial posting and its idempotency. Stored recommendations can be audited independently and
reused after a posting failure.

The Simulator submits batches through the Mock Server's Account Processor and receives the
recommendations over WebSocket from its Transaction Processor. [Simulator Architecture](simulator-architecture.md)

The Pricing Store, Account Store, and Recommendation Store are separate PostgreSQL databases.
In AWS they run on one RDS instance. The deployment configures health checks and sends container
logs to CloudWatch.

### Browser access and API contracts

The Backend stores invitation token hashes. When a visitor enters through an invitation link,
the Backend sets an HttpOnly cookie and records the latest access time. The Backend and Mock Server
use the shared invitation library to validate the cookie against the Pricing Store. The Mock Server
uses a read-only invitation login for account submissions and the results WebSocket handshake.
In AWS, browser API calls and WebSocket connections share the Dashboard's HTTPS origin behind the
public ALB. Server-to-server wake-ups use private Cloud Map endpoints. [AWS HTTPS setup](aws-https-setup.md)

The Backend and Mock Server own their HTTP contracts. The Dashboard uses separate generated clients
for pricing data and account submission. The Mock Server also owns the versioned WebSocket message
schema. [Simulator contracts](simulator-architecture.md#contracts-and-generated-clients)

## 3. Dashboard / pricing data

The Dashboard manages the pricing definitions the Engine uses to evaluate account batches.
[Pricing Store schema](DB%20Schemas/pricing-store-schema.md)

The Backend checks relationships and lifecycle rules, and PostgreSQL enforces database constraints.
[Validation matrix](Validations.md)

### Branch-to-Region resolution

A Region can include specific Branches, ZIP codes, and states. Each Branch, ZIP code, and state
can be assigned to at most one Region. The Engine checks the Branch's explicit Region assignment
first, then uses the Branch's ZIP code and state as fallbacks in that order.

### Product Type applicability

Each Product has one Product Type. The Dashboard filters a plan's Fees and Eligibility Reasons
using the selected Product's type. Fees and Account Attributes store their applicable Product Types.
An Eligibility Reason applies to the Product Types shared by all Account Attributes used in its
conditions. A reason with no conditions applies to every Product Type.
[ADR 0003](ADR/0003-use-product-type-applicability-for-shared-pricing-data.md)

### Pricing Plans

A Pricing Plan applies to one Product in one Region over an inclusive date range. Plans for the
same Product and Region cannot overlap.

A Pricing Plan Fee links a reusable Fee to a plan and sets its flat amount or percentage rate.
It can attach Eligibility Reasons that use Account Attribute conditions to determine whether the
fee is waived. A reason with no conditions is automatically satisfied.

#### Pricing Plan lifecycle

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

The Backend locks Fee and Eligibility Reason definitions while any Pricing Plan references them,
including scheduled plans. It locks Account Attribute definitions while any Eligibility Reason
uses them. Names remain editable.
[Pricing Plan lifecycle ADR](ADR/0001-use-a-date-based-pricing-plan-lifecycle.md) ·
[Shared pricing data ADR](ADR/0002-restrict-updates-to-shared-pricing-data.md)

## 4. Pricing Engine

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
to `ENGINE_MAX_WORKERS` (default `3` per instance). A bodyless `POST /api/v1/wake` on port `8082`
by default returns an empty HTTP `202` and starts at most one worker when capacity is available.
Wake-ups at capacity are ignored. [Engine API contract](../pricing-engine/openapi.yaml)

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
only the Account Outbox update. Otherwise it evaluates the batch and commits the append-only
recommendation records and their outbox row in one Recommendation Store transaction. The outbox's
unique `batchId` prevents a second result from committing, even if the original Account Store claim
is lost and another worker claims the same batch. A conflict on the Recommendation Outbox primary
key during a storage retry identifies output already committed, including when a commit
acknowledgement was lost.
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

## 5. Batch handoff and recovery

The Account Processor and Engine each commit their batch data and one outbox row keyed by
`batch_id` in a single PostgreSQL transaction in their respective stores. Each row starts with
`processed = false`. The consumer marks the row processed when it completes the batch.
[Account Store schema](DB%20Schemas/account-store-schema.md#batch_outbox) ·
[Recommendation Store schema](DB%20Schemas/recommendation-store-schema.md)

After commit, each producer sends an asynchronous, bodyless HTTP wake-up to its consumer. The
Account Processor wakes the Engine, and the Engine wakes the Transaction Processor independently
of Account Outbox completion. Delivery retries in memory with configured attempt limits, delays,
and timeouts. HTTP acknowledgement and retry exhaustion leave the outbox unchanged.
[ADR 0005](ADR/0005-Use-HTTP-for-batch-ready-notifications.md)

Consumers query PostgreSQL for pending batches on wake-up and at startup. Committed work remains
discoverable if a wake-up is missed. On restart, a producer may resend a wake-up for pending work.
[Mock Account Processor recovery](simulator-architecture.md#mock-account-processor) ·
[Engine startup and worker scheduling](#startup-and-worker-scheduling)

In AWS, Terraform builds each wake-up URL from the destination's private Cloud Map name, port,
and path. ECS passes the URLs to the Account Processor as `ENGINE_WAKE_UP_URL` and to the Engine
as `TRANSACTION_PROCESSOR_WAKE_UP_URL`.

## 6. Documentation

- Mock services, Simulator contracts, and result delivery are covered in [Simulator Architecture](simulator-architecture.md).
- Database constraints and table ownership are detailed in the [store schemas](DB%20Schemas/). Validation ownership and outcomes are in the [validation matrix](Validations.md).
- AWS traffic routing, HTTPS, and invitation setup are covered in [AWS HTTPS setup](aws-https-setup.md).
- The [architecture decision records](ADR/) explain the choices and trade-offs behind the system.

## 7. To Be Implemented

- Add custom service metrics.
- Add monitoring alerts for service health and failures.
- UI styling
- Allowed updates to records
