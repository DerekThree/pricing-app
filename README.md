# Pricing App

## Table of contents

- [1. Overview](#1-overview) - Project purpose and high-level system
- [2. Pricing configuration workflow](#2-pricing-configuration-workflow) - Setting the pricing plans
- [3. Simulated accounts processing workflow](#3-simulated-accounts-processing-workflow) - Simulating the calculation of fees on consumer accounts
- [4. Infrastructure](#4-infrastructure) - AWS or local Docker
- [5. Installation]() - Cloning the repos and running the app as open source project
- [6. Documentation](#6-documentation) - API contracts, database schemas, and architecture decisions

## 1. Overview

The program is meant for managers of a hypothetical bank to set fees for banking products and to price them based on account information, region, date, and pricing strategy. It consists of a dashboard to set pricing rules and a rule engine to apply them.

![High-level system](docs/high-level-system.svg)

| Application | Responsibility |
| --- | --- |
| Pricing Dashboard | Manages pricing data and provides the Batch Simulator. |
| Pricing Backend | Owns the real pricing data HTTP APIs. |
| Pricing Engine | Runs separately, processes persisted account batches, reads pricing data, and persists transaction recommendations. |
| Mock Account Processor | Simulates the external Account Processor, persists account batches, and notifies the Pricing Engine that work may be available. |
| Mock Transaction Processor | Simulates the external Transaction Processor by reading persisted recommendations and forwarding Transaction Batches to the Dashboard. |

The two mocks run as separate components in one Mock Server application. That
application remains separate from both `pricing-backend` and the Pricing Engine. All applications may
run on one development machine while remaining separate processes with separate network addresses.

The Mock Account Processor and Mock Transaction Processor represent external systems at the pricing
system boundaries.

## 2. Pricing configuration workflow

A banking manager configures pricing of retail banking fees to be assessed on consumer accounts.

The Dashboard uses a generated Backend HTTP client to manage the pricing definitions the Engine
uses to evaluate account batches.
[Backend HTTP contract](https://github.com/DerekThree/pricing-backend/blob/main/openapi.yaml) ·
[Pricing Store schema](docs/DB%20Schemas/pricing-store-schema.md)

The Backend checks relationships and lifecycle rules, and PostgreSQL enforces database constraints.

### Branch-to-Region resolution

A Region can include specific Branches, ZIP codes, and states. Each Branch, ZIP code, and state
can be assigned to at most one Region. The Engine checks the Branch's explicit Region assignment
first, then uses the Branch's ZIP code and state as fallbacks in that order.

### Product Type applicability

Each Product has one Product Type. The Dashboard filters a plan's Fees and Eligibility Reasons
using the selected Product's type. Fees and Account Attributes store their applicable Product Types.
An Eligibility Reason applies to the Product Types shared by all Account Attributes used in its
conditions. A reason with no conditions applies to every Product Type.
[ADR 0003](docs/ADR/0003-use-product-type-applicability-for-shared-pricing-data.md)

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
[Pricing Plan lifecycle ADR](docs/ADR/0001-use-a-date-based-pricing-plan-lifecycle.md) ·
[Shared pricing data ADR](docs/ADR/0002-restrict-updates-to-shared-pricing-data.md)

## 3. Simulated accounts processing workflow

### Simulator submission and results

The Simulator submits a Pricing Batch, a caller-identified collection of accounts for evaluation,
and displays the resulting recommendations. Both mock processors run in one Mock Server, deployed
separately from the Backend and Pricing Engine.

#### Batch submission

The Dashboard loads pricing data, Simulator options, and the Application Date from the Backend.
On **Send**, it uses that date as each account's `pricingDate` and submits the batch with its
Orval-generated Mock Account Processor client, which is separate from the Backend client.
[Mock Server HTTP contract](https://github.com/DerekThree/pricing-mock-server/blob/main/openapi.yaml)

The Mock Account Processor validates the invitation and batch. It commits accounts, attributes,
Fee Requests, and the Batch Outbox row in one Account Store transaction. After the commit, it
returns `202 Accepted` independently of wake-up delivery. A duplicate `batchId` returns
`409 BATCH_ALREADY_ACCEPTED` and leaves the previously accepted batch and outbox row intact.

The form stays locked while Send is pending. A `202` displays the batch ID and acknowledgement,
and a `409` displays the duplicate-batch error. Both keep the form locked until **Reset**. Other
failures allow editing and retrying with the same `batchId`. Reset clears the acknowledgement,
results, and batch ID while retaining the drafts.

#### Result delivery

The Mock Transaction Processor uses a restricted database login to read and forward one pending
Transaction Batch at a time to the connected Dashboard. The WebSocket handshake requires a valid
invitation cookie. The processor attempts delivery once per batch or skips the attempt when the
Dashboard is disconnected. It then marks the Recommendation Outbox row `processed = true`, even
if sending failed, before moving to the next batch.

The Dashboard uses the browser WebSocket API and generated message models. It validates each
message against the versioned schema, accepts results for the active `batchId`, and correlates
items by `accountNumber` and `feeRequestId`. A repeated result replaces the view for that batch.
Delivery is live only. The Dashboard reconnects automatically to receive future results.
[Mock Server WebSocket contract](https://github.com/DerekThree/pricing-mock-server/blob/main/asyncapi.yaml) ·
[WebSocket message schema](https://github.com/DerekThree/pricing-mock-server/blob/main/schemas/transaction-batch-v1.json)

### Pricing Engine

The Spring Boot Engine processes persisted account batches asynchronously. It reads
pricing definitions from the Pricing Store and batch input from the Account Store, then writes
transaction recommendations to the Recommendation Store. The Backend owns pricing data changes.

#### Startup and worker scheduling

In AWS, Terraform provisions infrastructure and runtime database secrets. RDS manages the master
password. On startup, the Engine initializes the three stores, creates PostgreSQL roles as needed,
runs Flyway migrations, and applies database grants.

AWS Start waits for the Engine to become healthy before deploying the other services. The
`/openapi.yaml` health check indicates successful database initialization. Pending batches and
downstream service availability are independent of readiness.
[ADR 0009](docs/ADR/0009-automate-aws-and-postgresql-initialization.md)

At startup, the Engine starts workers up to `ENGINE_MAX_WORKERS` (default `3` per instance).
A bodyless `POST /api/v1/wake` on port `8082` by default returns an empty HTTP `202` and starts
at most one worker when capacity is available.
Wake-ups at capacity are ignored. [Engine API contract](https://github.com/DerekThree/pricing-engine/blob/main/openapi.yaml)

Each worker claims one Account Outbox row with `processed = false AND error IS NULL` using
`FOR UPDATE SKIP LOCKED`. The worker holds the Account Store claim transaction while it remains
valid. Different workers and Engine instances can process separate batches concurrently, and
batches can finish out of order. A worker keeps its slot through evaluation and recovery, then
claims another batch. When no row can be claimed, it commits the empty claim and releases its
slot under the same lock used for admission. A healthy idle Engine waits for a wake-up.

#### Batch evaluation

The Engine loads accounts, attributes, and Fee Requests under the claim. Each account retains its
own Pricing Date. The Engine reads one immutable pricing data snapshot per evaluation using a
read-only `REPEATABLE_READ` transaction. PostgreSQL filters candidate Pricing Plans to those active
on at least one date in the batch. Java resolves the remaining rules against that snapshot.
[ADR 0004](docs/ADR/0004-choose-pricing-engine-evaluation-location.md)

For each account, the Engine matches the Branch code, resolves the Region by Branch membership,
then ZIP code, then state, and selects a Pricing Plan by Product, Region, and Pricing Date. It
validates the attributes required by the requested Fees. An Eligibility Reason is satisfied when
all its conditions match. Any satisfied reason waives the fee. Otherwise the Engine calculates the
flat or percentage charge and rounds to two decimal places using `HALF_UP`. Expected account and
Fee Request errors become outcome statuses. Account failures are isolated to their account, and
Fee Request failures to their request. [Validation matrix](docs/Validations.md#pricing-engine--recommendation-store)

#### Batch handoff

The Account Processor and Engine each commit their batch data and one outbox row keyed by
`batch_id` in a single PostgreSQL transaction in their respective stores. The outbox tracks
batch processing state. Each row starts with `processed = false`, and the consumer marks it
processed when it completes the batch.
[Account Store schema](docs/DB%20Schemas/account-store-schema.md#batch_outbox) ·
[Recommendation Store schema](docs/DB%20Schemas/recommendation-store-schema.md)

The Account Processor and Transaction Processor are external to the pricing system. The
Transaction Processor owns financial posting and its idempotency. Stored recommendations can
be audited independently and reused after a posting failure.

After commit, each producer sends an asynchronous, bodyless HTTP wake-up to its consumer. The
Account Processor wakes the Engine, and the Engine wakes the Transaction Processor independently
of Account Outbox completion. PostgreSQL is the durable source of pending work. A wake-up prompts
the consumer to query it for pending batches. HTTP delivery status is unrecorded. Acknowledgement
and retry exhaustion leave the outbox unchanged.
[ADR 0005](docs/ADR/0005-Use-HTTP-for-batch-ready-notifications.md) ·
[Mock Server wake-up settings](https://github.com/DerekThree/pricing-mock-server#pricing-engine-wake-ups)

#### Result persistence and notification

The Engine commits the append-only recommendation records and their outbox row in one
Recommendation Store transaction. It starts an asynchronous HTTP wake-up to the Transaction
Processor, then sets `processed = true` in the Account Outbox and commits the Account Store
transaction.

### Failure recovery

#### Unexpected evaluation errors

For unexpected non-temporary evaluation errors, the Engine logs the exception and stores its
type, message, and stack trace as JSON in Account Outbox `error`. The worker commits the error in
the Account claim transaction, leaves `processed = false`, and attempts another batch. Clearing
`error` to SQL `NULL` restores eligibility for the next startup, wake-up, or completion-triggered
scan. If the error write is interrupted, the worker keeps the unsaved error
through recovery and attempts to reclaim that same eligible batch if its transaction was lost.
It discards the unsaved error if it cannot reclaim the batch, or completes the Account Outbox
update if recommendations have already committed.

#### Database connectivity failure

After bounded retries for a temporary database failure, the affected Engine worker checks the
unavailable store's connectivity every five seconds by default, then resumes the pending
operation. While the recommendation commit is unconfirmed, it retains the calculated result and
holds the Account Store claim transaction while it remains usable. A conflict on the
Recommendation Outbox primary key during a storage retry confirms that the result already
committed, including when a commit acknowledgement was lost. The Engine then wakes the Transaction
Processor and proceeds to the Account Outbox update. If that update fails after the recommendations
have committed, the Engine retries only the update by `batchId`, using a new transaction if the
original claim was lost. Other workers can start and claim batches within the instance cap while
the Account Store is available.

The Mock Transaction Processor also uses bounded database retries. It retains the pending
operation in memory, checks connectivity, and resumes that operation when the database recovers.
If it already attempted or skipped delivery, it retries only the Recommendation Outbox update.

#### Server failure

Wake-ups use bounded in-memory retries with configured attempt limits, delays, and timeouts. If a
consumer is unavailable and retries run out, the pending work stays in PostgreSQL. Crash recovery
relies on startup scans and wake-ups. The Engine and Transaction Processor drain their input
outboxes on startup and on wake-up, then wait for the next wake-up when idle. The Account Processor
wakes the Engine on startup if Account Outbox work is pending. Before its initial Account Store
drain, the Engine checks for pending Recommendation Outbox rows and wakes the Transaction Processor
if any exist. These startup wake-ups can repeat a notification for the same batch.

The Engine recalculates eligible batches whose results never committed. Before loading a claimed
batch, it checks for the corresponding Recommendation Outbox row regardless of its `processed`
flag. If the row exists, the Engine completes only the Account Outbox update. The unique
Recommendation Outbox `batch_id` prevents a second result from committing even if another worker
claims the batch after the original claim is lost.

If the Transaction Processor stops after attempting delivery but before marking the outbox row
processed, it may send the same batch again after restart.

## 4. Infrastructure

### AWS deployment

The Pricing Store, Account Store, and Recommendation Store are separate PostgreSQL databases.
In AWS they run on one RDS instance. The deployment configures health checks and sends container
logs to CloudWatch.

### Browser access and routing

The Backend stores invitation token hashes. When a visitor enters through an invitation link,
the Backend sets an HttpOnly cookie and records the latest access time. The Backend and Mock Server
use the shared invitation library to validate the cookie against the Pricing Store. The Mock Server
uses a read-only invitation login for account submissions and the results WebSocket handshake.

Local Docker sets `BACKEND_API_URL`, `ACCOUNT_PROCESSOR_API_URL`, and `TXN_PROCESSOR_WS_URL`
independently. In AWS, browser API calls and WebSocket connections share the Dashboard's HTTPS
origin behind the public ALB. `TXN_PROCESSOR_WS_URL` uses `wss://` on that host.
[AWS HTTPS setup](docs/aws-https-setup.md)

Server-to-server wake-ups use private Cloud Map endpoints in AWS. Terraform builds each URL from
the destination's Cloud Map name, port, and path. ECS passes the URLs to the Account Processor as
`ENGINE_WAKE_UP_URL` and to the Engine as `TRANSACTION_PROCESSOR_WAKE_UP_URL`.

## 6. Documentation

### Source repositories

- [Dashboard](https://github.com/DerekThree/pricing-dashboard)
- [Backend](https://github.com/DerekThree/pricing-backend)
- [Pricing Engine](https://github.com/DerekThree/pricing-engine)
- [Mock Server](https://github.com/DerekThree/pricing-mock-server)

### Contracts and generated clients

| Provider | Contract | Dashboard artifact |
| --- | --- | --- |
| Pricing Backend | [OpenAPI](https://github.com/DerekThree/pricing-backend/blob/main/openapi.yaml) | Orval-generated Backend HTTP client and models. |
| Mock Account Processor | [OpenAPI](https://github.com/DerekThree/pricing-mock-server/blob/main/openapi.yaml) | Separate Orval-generated Account Processor client and models. |
| Mock Transaction Processor | [AsyncAPI](https://github.com/DerekThree/pricing-mock-server/blob/main/asyncapi.yaml) and [versioned JSON Schema](https://github.com/DerekThree/pricing-mock-server/blob/main/schemas/transaction-batch-v1.json) | Generated TypeScript message models and runtime validation schema. |

### Database schemas

- [Pricing Store](docs/DB%20Schemas/pricing-store-schema.md)
- [Account Store](docs/DB%20Schemas/account-store-schema.md)
- [Recommendation Store](docs/DB%20Schemas/recommendation-store-schema.md)

### Validation

[System-wide validation matrix](docs/Validations.md)

### Architecture decision records

- [ADR 0001 — Use a date-based Pricing Plan lifecycle](docs/ADR/0001-use-a-date-based-pricing-plan-lifecycle.md)
- [ADR 0002 — Restrict updates to shared pricing data used by Pricing Plans](docs/ADR/0002-restrict-updates-to-shared-pricing-data.md)
- [ADR 0003 — Use Product Type applicability for shared pricing data](docs/ADR/0003-use-product-type-applicability-for-shared-pricing-data.md)
- [ADR 0004 — Choose where Pricing Engine evaluation executes](docs/ADR/0004-choose-pricing-engine-evaluation-location.md)
- [ADR 0005 — Use HTTP batch-ready notifications](docs/ADR/0005-Use-HTTP-for-batch-ready-notifications.md)
- [ADR 0006 — Host Dashboard on S3 and CloudFront](docs/ADR/0006-host-dashboard-on-s3-and-cloudfront.md)
- [ADR 0007 — Choose how to expose the ECS backend](docs/ADR/0007-choose-backend-exposure-architecture.md)
- [ADR 0009 — Automate AWS and PostgreSQL initialization](docs/ADR/0009-automate-aws-and-postgresql-initialization.md)

## 7. To Be Implemented

- Add custom service metrics.
- Add monitoring alerts for service health and failures.
- UI styling
- Allowed updates to records