# Choose where Pricing Engine evaluation executes

## Status

Implemented

## Context

A logical Pricing Batch may contain about 100,000 accounts, so this decision considers performance and consistency per bounded chunk. Pricing data is smaller than account data, and the Backend is its only writer. All options use the same pricing rules, including per-account Pricing Dates, typed eligibility conditions, and isolated account and Fee outcomes.

## Options Considered

| Option | Benefits | Costs |
|---|---|---|
| Evaluate all pricing behavior in Java | Keeps pricing rules and typed monetary calculations in one module that can be tested with an in-memory repository. | Transfers each account chunk and its pricing data to Java. The application does the evaluation and needs mapping and bulk reads. |
| Filter candidate Pricing Plans in SQL and evaluate in Java | Reduces transfer and Java heap use for the pricing data expected to have the most records. Keeps exact Plan selection and rule evaluation in Java. | Adds an adapter query and PostgreSQL integration tests. SQL filtering must stay aligned with Java Plan selection. |
| Evaluate all pricing behavior in SQL | Uses set-based processing near the stored accounts and returns final decisions in one statement. | Moves compute load to PostgreSQL, couples pricing rules to the database schema, and requires PostgreSQL for behavioral tests. Typed validation and isolated failures make the SQL more complex. |

With full SQL and one database, local joins can use a single snapshot, and evaluation shares capacity and availability with storage. With separate stores, the worker can transfer the smaller pricing snapshot to the account database. That adds a transfer format, staging, and retry handling. Reusing a staged snapshot requires a lifecycle and invalidation policy, and an atomic snapshot across stores requires a separate protocol.

## Decision

The PostgreSQL adapter selects candidate Pricing Plans active on at least one of the distinct Pricing Dates in the input. Java resolves Regions, selects the exact Plan for each account, validates inputs, evaluates eligibility, calculates Fees, and derives statuses.

Each invocation loads one immutable pricing data snapshot through phased bulk reads in a read-only `REPEATABLE_READ` transaction. Java evaluation begins after the transaction closes. The evaluator, its models, and its read adapter live in the standalone `pricing-engine/` Spring Boot server, which uses local JPA read mappings and runs independently of the Backend executable.

## Rationale

Filtering Plans in PostgreSQL cuts transfer where it is expected to matter most. Java keeps typed validation, eligibility, monetary calculation, and failure isolation together in a transport-independent evaluator that can be tested against a deterministic in-memory repository. Representative measurements could justify revisiting the boundary.

## Consequences

- The SQL active-period filter and Java's exact Pricing Plan selection must remain aligned.
- Java pricing-rule tests use an in-memory repository. SQL filtering, mapping, bulk loading, and snapshot consistency need PostgreSQL integration tests.
- Snapshot consistency applies within one invocation. Consistency across chunks and the placement of persisted batches and decisions are outside this ADR.
- Later ADRs cover [HTTP wake-ups](0005-Use-HTTP-for-batch-ready-notifications.md) and [database initialization and migrations](0009-automate-aws-and-postgresql-initialization.md). System Architecture describes [parallel processing and recovery](../system-architecture.md#4-pricing-engine).
