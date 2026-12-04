---
aliases:
  - Domain Vocabulary
  - Ubiquitous Language
status: current
verified: 2026-08-29
tags:
  - domain
---

# Domain vocabulary

The canonical definitions live in the repository [CONTEXT.md](../../../../CONTEXT.md). This note keeps the same vocabulary close to the rest of the vault and emphasizes how the terms connect. If wording diverges, the repository `CONTEXT.md` wins.

## Pricing data

### Pricing Plan

Pricing data for one Product and one Region over an inclusive effective period is represented by a Pricing Plan. Its lifecycle is scheduled, active, or past relative to the application current date. A Pricing Plan may contain no Pricing Plan Fees.

Use **Pricing Plan**, not “plan record” or “pricing row.”

### Pricing Plan Fee

A reusable Fee attached to a Pricing Plan with a Fee Amount and zero or more Eligibility Reasons. The same Fee may be used by many Pricing Plans, but only once within one Pricing Plan.

Use **Pricing Plan Fee**, not “fee row” or “fee entry.”

### Fee Amount

The non-negative configured value of a Pricing Plan Fee. It is a USD amount for a flat Fee and a percentage rate for a percentage Fee.

Use **Fee Amount**, not “price” or “fee value.”

### Incomplete Pricing Plan Fee

A Pricing Plan Fee whose Fee or valid Fee Amount is missing. The dashboard requires it to be completed before another Pricing Plan Fee can be added.

Use **Incomplete Pricing Plan Fee**, not “new fee” or “partial fee.”

### Secondary Pricing Plan Options

Product-and-Region-specific form data loaded after both selections exist. It contains eligible Fees, Eligibility Reasons, unavailable active periods, and the selected Product and Region IDs.

Use **Secondary Pricing Plan Options**, not “contextual options.”

### Eligibility Reason

A set of Account Attribute conditions. Every condition in one Eligibility Reason must be satisfied. A Pricing Plan Fee is eligible for waiver when any attached Eligibility Reason is satisfied. A reason without conditions is unconditionally satisfied.

Use **Eligibility Reason**, not “waiver reason,” “fee exception,” or “reason row.”

### Account Attribute

A named, typed property of an account that applies to one or more Product Types and is evaluated by an Eligibility Reason condition.

Use **Account Attribute**, not “account field” or “eligibility input.”

### Product Applicability

The Product Types for which reusable pricing data can be used. Fees and Account Attributes store a non-empty list. An Eligibility Reason derives the intersection shared by its condition Account Attributes; a reason without conditions applies to all Product Types.

Use **Product Applicability**, not “product category” or “universal applicability.”

## Evaluation

### Pricing Batch

A batch is a group of records identified by `batchId`. An account batch contains account information supplied by the Mock Account Processor. Its recommendation batch contains transaction recommendation records produced by the Pricing Engine and retains the same identifier.

Use **Pricing Batch**, not “batch job” or “simulator run.”

### Pricing Store

The authoritative database for pricing data, including Products, Branches, Regions, Pricing Plans,
Pricing Plan Fees, Eligibility Reasons, and Account Attribute definitions. The pricing backend writes
this data; the Pricing Engine reads it.

### Invitation

A reusable link for one job application. Its Pricing Store record contains the reference,
token hash, UTC expiration time, and the latest access timestamp. A timestamp
indicates a visit through the invitation. A null timestamp means Never. Invitations expire 90
days after creation by default.
The Pricing Backend and Mock Server check the invitation cookie against the Pricing Store
on each protected request. A valid invitation grants access to shared pricing and simulator
workflows. Deleting an invitation removes its Pricing Store record and invalidates its link and
cookies. Other invitations remain valid until they expire or are deleted.

### Account Store

The upstream database holding account records supplied by the Mock Account Processor and their
Account Outbox processing state.
Account records cannot change or be removed after insertion. Outbox records remain present and
retain their batch identity while permitting processing-state changes.

### Recommendation Store

The downstream database holding transaction recommendation records produced by the Pricing Engine
and their Recommendation Outbox processing state.
Recommendation records cannot change or be removed after insertion. Outbox records remain present
and retain their batch identity while permitting processing-state changes.

### Pricing Engine

The evaluator that resolves each account's Region and Pricing Plan and produces a Pricing Decision for each Fee Request.

Use **Pricing Engine**, not “rule engine” or “fee calculator” in domain explanations. `RuleEngine` remains an implementation interface name.

### Mock Transaction Processor

The simulated processor responsible for delivering Pricing Engine results to the Dashboard.

### Pricing Date

The date belonging to an individual account that selects the applicable Pricing Plan. Accounts in the same batch may have different Pricing Dates.

The simulator normally supplies its Application Date as each account's pricingDate. Application Date also controls Pricing Plan lifecycle mutability.

### Fee Request

One independently identified request to evaluate a configured Fee for an account. Repeated requests for the same Fee code are allowed when their Fee Request IDs differ.

Use **Fee Request**, not “fee row” or “requested Fee.”

### Pricing Decision

The successful outcome of a Fee Request: either charged with a monetary amount or waived with every satisfied Eligibility Reason code.

Use **Pricing Decision**, not “fee result” or “eligibility result.” A Fee Request can instead have a failure status and no Pricing Decision.

## Simulation

### Mock Account Processor

The simulator's representation of the external Account Processor that supplies Pricing Batches
to the Pricing Engine.

## Supporting records

The code also uses these supporting concepts:

- A **Branch** has a code, name, state, and ZIP code.
- A **Region** owns selections of Branches, ZIP codes, and states used by Region resolution.
- A **Product** has a Product Type (`DEPOSIT`, `CD`, or `CREDIT`).
- A reusable **Fee** has a code, name, flat-or-percentage type, and Product Applicability. It has no amount until it becomes a Pricing Plan Fee.
- The **application current date** is the same Application Date used by Pricing Plan lifecycle rules and the simulator.

See [[01 Domain/Concept Relationships]] for the model as a graph.

