# Automate AWS and PostgreSQL initialization

## Status

Implemented. The revised AWS Start and Stop flow, including fresh AWS provisioning and GitHub
Actions dispatch, awaits user testing.

## Context

The deployment must reproduce the complete application from a fresh Windows computer and an empty
application stack. Prerequisites include the required tools, authorized AWS access, and the
registered domain and delegated hosted zone described in the [AWS HTTPS setup](../aws-https-setup.md).
The deployment provisions application resources, database structures, credentials, and privileges.

Preservation of existing database data and credentials was optional. The scope included provisioning
the Transaction Processor's database role. Delivery retries and processor implementation were
outside the scope of this decision.

## Options Considered

| Option | Implication |
|---|---|
| Keep the separate database-init ECS task and service-owned migrations | Keeps database bootstrap separate from application startup and requires coordinating the ECS task with Backend and Mock Server Flyway runs. |
| Initialize all three stores in the Pricing Engine | Puts database creation, migrations, and grants in one startup path shared by AWS and local containers. Other services start after Engine initialization succeeds. |

## Decision

Retain the Terraform backend bootstrap and use Terraform to provision AWS infrastructure and
credentials. RDS manages the `pricinguser` master credentials. Terraform provisions the other
PostgreSQL passwords as ephemeral values through write-only arguments, keeping the passwords out
of Terraform state.

The Pricing Engine initializes `pricingdb`, `accountdb`, and `recommendationdb` before becoming
ready on every startup. RDS or local PostgreSQL creates `pricingdb`. The Engine uses the Pricing
Store URL with the privileged `pricinguser` login to create the other two databases, ensure the
login roles exist, run all three stores' Flyway migrations, and apply grants. The Engine takes over
the Backend and Mock Server migrations and replaces the database-init ECS task. All services use
restricted accounts for normal operations. AWS starts the other application services after the
Engine becomes healthy.

## Rationale

The Engine already connects to all three stores, while the Backend connects only to the Pricing
Store. Engine-owned initialization uses the same path in AWS and local containers and gives AWS
Start one readiness signal before deploying the other services. Keeping schema ownership and
migration privileges with the initialization login limits the privileges of runtime accounts.

## Consequences

Engine readiness signals successful database initialization, independently of pending work and
downstream service availability. Startup is automated through Terraform and PowerShell.

### Runtime grants

| Runtime user | Database | Permissions |
|---|---|---|
| Backend restricted login | `pricingdb` | SELECT, INSERT, UPDATE, DELETE on pricing business tables. Required sequence access. SELECT, INSERT, and DELETE on `invitations` and UPDATE on `invitations.last_accessed_at`. |
| Mock Server restricted login | `accountdb` | INSERT and SELECT on Account Store tables; required sequence access |
| `pricingdb_mock_server` | `pricingdb` | SELECT on `invitations` only |
| `pricingdb_engine` | `pricingdb` | SELECT on the 15 business tables |
| `accountdb_engine` | `accountdb` | SELECT on `accounts`, `account_attributes`, `fee_requests`, `batch_outbox`; UPDATE on `batch_outbox` |
| `recommendationdb_engine` | `recommendationdb` | INSERT and SELECT on all Recommendation Store tables; required sequence access |
| `recommendationdb_txn_processor` | `recommendationdb` | SELECT on `recommendation_outbox`, `account_recommendations`, `fee_request_recommendations`, `recommendation_eligibility_reasons`; UPDATE on `recommendation_outbox` |

Flyway-managed triggers reject `UPDATE`, `DELETE`, and `TRUNCATE` on `accounts`,
`account_attributes`, `fee_requests`, `account_recommendations`, `fee_request_recommendations`,
and `recommendation_eligibility_reasons`. The triggers also reject `DELETE`, `TRUNCATE`, and changes
to `batch_id` on both outbox tables for all roles. The granted outbox `UPDATE` permissions apply
to current and future columns subject to those trigger rules.

### AWS Start and Stop

AWS Start leaves an already-running application unchanged. With the state bucket in place,
one Terraform apply provisions infrastructure and credentials, creates or resumes RDS, and
preserves each ECS service's desired count. PowerShell dispatches Engine CD and waits for the
resulting ECS deployment to become healthy before dispatching CD for the other three repositories.
Manual CD on `main` requests Start and selects the head commit when dispatched.
CD reuses the selected image from ECR or finds and publishes the matching CI artifact.
When Start needs a build, PowerShell dispatches CI and waits for the CD run it triggers.
CD treats a successful manual CI run on `main` as Start.
Explicit Start authorizes CD to raise a stopped service's desired count to one. A push to
`main` publishes the image and redeploys the service only when its desired count is positive.

If initialization fails, startup retains resources and previously running services. Start stops
an Engine it newly started when it can identify the failed deployment or its rollback. If the
deployment ID is unavailable, Start reports the failure before dispatching the other services.

AWS Stop uses one full Terraform apply to scale ECS services to zero, remove the ALB and DNS
alias, and stop RDS. ECS scale-down and RDS shutdown can run in parallel.

### Verification

The original initialization verification is recorded in the tickets. The verification plan covers fresh
deployment, startup with existing databases, the already-running no-op, initialization failure
and corrected rerun, runtime grants, and immutability rules in local containers and AWS.
