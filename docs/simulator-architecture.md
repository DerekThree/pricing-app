# Simulator Architecture

The Batch Simulator submits accounts for evaluation by the standalone Pricing Engine and displays
recommendations delivered over WebSocket. A **Pricing Batch** is a caller-identified collection of
accounts submitted for evaluation.

## Architecture

See the [high-level system diagram](system-architecture.md#2-high-level-system) for the application and PostgreSQL store boundaries.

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

## Processing flow

1. The Dashboard loads Simulator options from the Pricing Backend.
2. It submits a Pricing Batch to the [Mock Account Processor](#mock-account-processor), which
   stores the batch and wakes the Pricing Engine.
3. The Pricing Engine loads pending batches and evaluates them using pricing data from PostgreSQL.
4. It commits the recommendations and outbox row together, then wakes the Mock Transaction Processor.
5. The Mock Transaction Processor queries the Recommendation Store for unprocessed recommendations
   and forwards the stored Transaction Batch to the Dashboard over WebSocket.
6. The Dashboard correlates results using `batchId`, `accountNumber`, and `feeRequestId`.

The HTTP notifications are **wake-up signals**, not the durable representation of work. PostgreSQL is
the durable source of pending work on both notification boundaries.

On startup or restart, a consuming service queries PostgreSQL for ready/unprocessed batches so that
work remains discoverable even when the service was unavailable when the original HTTP notification
was attempted.

## Mock Account Processor

The Mock Account Processor validates the invitation and batch, then commits the accounts,
attributes, Fee Requests, and Batch Outbox row in one Account Store transaction. It returns
`202 Accepted` after commit, independently of wake-up delivery. A duplicate `batchId` returns
`409 BATCH_ALREADY_ACCEPTED` and leaves the accepted batch and its outbox row intact.

After commit, the processor sends the Engine a bodyless HTTP wake-up asynchronously. It retries
delivery in memory up to the configured limit. On startup, it sends a wake-up when unprocessed
outbox rows exist. Successful delivery leaves the outbox unchanged.

See the [OpenAPI contract](../pricing-mock-server/openapi.yaml),
[Account Store schema](DB%20Schemas/account-store-schema.md), and
[wake-up settings](../pricing-mock-server/README.md#pricing-engine-wake-ups).

## Notification and recovery model

There are two work-available notification boundaries:

1. **Mock Account Processor -> Pricing Engine:** account work may be available.
2. **Pricing Engine -> Mock Transaction Processor:** recommendation work may be available.

Both boundaries use HTTP.

The producing service owns the outbox associated with the work it persists.

### One outbox row per batch

The outbox is **not an append-only event log**. There is exactly one outbox row for each batch.
`batchId` is the primary key of the outbox row.

The [Account Store schema](DB%20Schemas/account-store-schema.md#batch_outbox) defines the Batch Outbox.

The Recommendation Outbox row is inserted once with a boolean `processed` field, initially `false`.
The consumer sets it to `true` when processing completes. HTTP notification delivery does not change
the row, and no notification-delivery state is stored. A second outbox row for the same batch is
never created.

For the Recommendation Outbox, conceptually:

```text
batchId = B123 | processed = false
```

and after consumer processing completes:

```text
batchId = B123 | processed = true
```

If the Pricing Engine successfully sends the HTTP wake-up notification and restarts while
recommendations remain unprocessed, startup recovery may send another wake-up. That duplicate
wake-up is acceptable because the HTTP request contains no business work and the consumer simply
re-checks the database.

### Atomicity within the producer-owned database

The durable business result produced by a service and the outbox row for that batch are written
atomically in the same PostgreSQL transaction **within the database owned by that result**.

For Pricing Engine output, recommendation-batch persistence, recommendation records, and insertion of
the recommendation outbox row for the same `batchId` occur atomically in the Recommendation Store.

The Account Store and Recommendation Store are separate PostgreSQL databases. The Engine updates
the source Account Batch in its own local transaction after recommendations commit. Batch identity
provides idempotency across the two stores:

- the recommendation outbox has exactly one row for each Pricing Batch;
- `batchId` is the primary key of that outbox row;
- recommendation persistence and insertion of the outbox row occur in the same Recommendation Store
  transaction;
- if the Pricing Engine sees the source batch again after a crash or failed source-status update, the
  existing outbox row for that `batchId` proves that the recommendation result was already committed;
- a duplicate attempt cannot commit another recommendation result because it cannot insert another
  outbox row with the same primary key;
- the Pricing Engine can then repair/update the source batch status rather than generate a second
  committed set of recommendations.

This also protects against two Pricing Engine instances attempting to complete the same batch
concurrently: only one transaction can successfully insert the outbox row for that `batchId`; the
other transaction is rejected/rolled back.

Normal producer behavior:

- persist the producer-owned business result and the one outbox row for the batch atomically;
- after persistence succeeds, publish the HTTP wake-up notification;
- HTTP delivery success or retry exhaustion leaves the Recommendation Outbox unchanged.

Recommendation Outbox producer recovery behavior:

- on startup or restart, check for Recommendation Outbox rows with `processed=false`;
- send a generic wake-up when any exist.

Consumer recovery behavior:

- on startup or restart, query PostgreSQL for ready/unprocessed batches;
- process work that is still pending;
- use `batchId` to recognize a batch whose downstream result has already been persisted.

Continuous database polling solely for crash recovery is not part of the current design.

A separate CDC process, standalone outbox publisher, Kafka, DynamoDB Streams, or Lambda notification
path is not part of the current design.

## Duplicate delivery and idempotency

Duplicate HTTP wake-up notifications are possible. For example, a producer can successfully send a
wake-up notification and restart while the batch remains unprocessed. On restart, the producer sees
`processed=false` and sends another generic wake-up notification.

The duplicate notification itself is harmless because the consumer does not process business work
contained in the HTTP request. It simply queries PostgreSQL for work that is still unprocessed.

For Pricing Engine processing, `batchId` is the idempotency key across retries and both stores.
The Recommendation Outbox has one row per Pricing Batch keyed by `batchId`.

Recommendation persistence and insertion of that outbox row happen in the same Recommendation Store
transaction. If the same batch is processed again, the second transaction cannot insert another
outbox row with the same `batchId`; the conflict causes that duplicate recommendation transaction to
be rejected/rolled back. The existing outbox row therefore proves that the recommendation result for
that batch was already committed.

If the source Account Batch is encountered again because its status update failed after the
Recommendation Store transaction committed, the Pricing Engine must not create another committed set
of recommendations. It can instead repair the source-batch status.

The Transaction Processor is outside the pricing-system boundary. Preventing duplicate posting of
actual financial transactions is therefore not a responsibility of the pricing system. The simulator's
Mock Transaction Processor exists only to exercise the external boundary and display the resulting
recommendations.

## Recommendation Store

Transaction recommendations are stored in **PostgreSQL**.

The Pricing Engine writes append-only recommendation records and their outbox row atomically.
The Mock Transaction Processor reads the recommendations and updates the outbox's processing state
through its restricted database login. [Recommendation Store schema](DB%20Schemas/recommendation-store-schema.md)

## Contracts and generated clients

The Dashboard consumes three provider-owned contracts:

| Provider | Contract | Dashboard artifact |
| --- | --- | --- |
| Pricing Backend | [OpenAPI](../pricing-backend/openapi.yaml) | Orval-generated Backend HTTP client and models. |
| Mock Account Processor | [OpenAPI](../pricing-mock-server/openapi.yaml) | Separate Orval-generated Account Processor client and models. |
| Mock Transaction Processor | [AsyncAPI](../pricing-mock-server/asyncapi.yaml) and [versioned JSON Schema](../pricing-mock-server/schemas/transaction-batch-v1.json) | Generated TypeScript message models and runtime validation schema. |

The two Orval projects use separate output directories so their operations and model names cannot
collide. Dashboard code explicitly imports the client belonging to the server it calls.

The Dashboard loads pricing data, options, and the Application Date from the Backend. On Send,
it uses that date as each account's `pricingDate` and submits the batch to the Mock Account
Processor. Send locks the form while the response is pending. A `202 Accepted` displays the
batch ID and acceptance message, and a `409 BATCH_ALREADY_ACCEPTED` displays the error. Both
leave the form locked until Reset. Other submission failures allow editing and retry with the same
`batchId`. Reset clears the acknowledgement, results, and batch ID while retaining the drafts.

The browser WebSocket connection wrapper remains handwritten using the native `WebSocket` API. It
uses the generated message model, parses incoming data as unknown, and validates it against the
versioned schema before displaying it.

Local Docker configures `BACKEND_API_URL`, `ACCOUNT_PROCESSOR_API_URL`, and
`TXN_PROCESSOR_WS_URL` independently. In AWS, HTTP requests use the Dashboard's HTTPS origin
and `TXN_PROCESSOR_WS_URL` uses `wss://` on that same host. [AWS HTTPS setup](aws-https-setup.md)

The internal work-available endpoints between the Mock Account Processor, Pricing Engine, and Mock
Transaction Processor use separate provider-owned HTTP contracts. They carry only the wake-up signal,
not the persisted batch contents.

## Result delivery

The Mock Transaction Processor forwards one complete Transaction Batch per Pricing Batch to the
connected Dashboard over WebSocket. The handshake requires a valid invitation cookie. The
Dashboard accepts schema-valid messages for the active `batchId` and correlates accounts and
Fee Requests by their identifiers. A repeated result for that batch replaces the result view.

The processor reads and forwards one pending batch at a time. Each batch receives one delivery
attempt, or delivery is skipped if the Dashboard is disconnected. Afterward, the processor sets
the Recommendation Outbox's `processed` field to `true`, even if sending failed. A crash after
sending but before that update can cause the same `batchId` to be sent again after restart.

Database operations use bounded retries. After retries are exhausted, the processor retains the
pending operation in memory, checks database connectivity, and resumes that operation when the
store recovers. Once delivery has been attempted or skipped, recovery retries only the `processed`
update without sending again. The serial drain waits for that operation to complete before
starting another batch.

Delivery is live-only. Results missed while the Dashboard is disconnected are not replayed after
reconnection. The Dashboard automatically reconnects after losing its WebSocket connection to
receive future results.

## Decided boundaries and infrastructure

- The Pricing Engine runs separately from `pricing-backend`.
- Neither external-system mock belongs in `pricing-backend`.
- Both mocks share one separately deployable Mock Server application.
- The Pricing Engine does not run inside the Mock Processors application.
- The Account Processor and Transaction Processor remain external-system boundaries from the pricing
  system's perspective.
- Account batches are persisted in PostgreSQL before the Pricing Engine is notified.
- Transaction recommendations are persisted in PostgreSQL before the Transaction Processor is notified.
- Both work-available notification boundaries use HTTP.
- HTTP notifications are generic wake-up signals and do not contain `batchId`.
- PostgreSQL, not HTTP, is the durable source of pending work.
- Producers use a transactional outbox so their persisted result and the corresponding notification
  intent are committed atomically within the producer-owned database.
- The outbox contains exactly one row per batch and uses `batchId` as its primary key. The
  Recommendation Outbox stores a boolean `processed` field, not notification-delivery state.
- Pricing-batch idempotency is enforced by the one-row-per-batch outbox: `batchId` is its primary
  key, and recommendation persistence plus outbox insertion occur in one Recommendation Store transaction.
- The Account Store and Recommendation Store use separate local transactions.
- If the same Account Batch is encountered again after its recommendation result was already committed,
  the existing outbox row for `batchId` prevents a second recommendation transaction from committing
  and allows the source status to be repaired.
- The service that persists the work owns publishing and recovery of its corresponding outbox row.
- Consumers query PostgreSQL for unprocessed work on startup/restart.
- Duplicate wake-up delivery is allowed and must be harmless.
- Actual transaction-posting idempotency is outside the pricing-system boundary because the
  Transaction Processor is an external system represented only by a mock in the simulator.
- Each HTTP provider owns its OpenAPI contract and generated-client namespace.
- WebSocket messages have a separate asynchronous contract and versioned schema.
- Kafka, DynamoDB, CDC, Lambda, and a standalone outbox-publisher service are not part of the current
  design.
