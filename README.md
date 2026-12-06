# Pricing App

## Table of contents

- [Overview](#overview)
- [Installation](#installation)
- [Configuring Fees](#configuring-fees)
- [Simulator](#simulator)
- [Architecture](#architecture)
- [AWS Infrastructure](#aws-infrastructure)

## Overview

To be filled out.

## Installation

Clone the main repo.
- https://github.com/DerekThree/pricing-app.git

Clone the three application repositories in the main repository folder
- https://github.com/DerekThree/pricing-dashboard.git
- https://github.com/DerekThree/pricing-backend.git
- https://github.com/DerekThree/pricing-mock-server.git

There are three ways to run the app
- [Local without Docker](#1-local-without-docker)
- [Local with Docker](#2-local-with-docker)
- [AWS](#3-aws)

### Local without Docker

Requires **Java 21**, **Node.js/npm**, and **PostgreSQL** on port 5432 with `pricingdb` created.
Start the Engine first to create `accountdb` and `recommendationdb` and initialize all three stores.
Initialization reuses the Pricing Store's `spring.datasource.url`.
`POSTGRES_USER` and `POSTGRES_PASSWORD` provide the privileged login for
database and login creation, Flyway migrations, and grants. Engine provisions the Mock Server
Account Store login using the same `ACCOUNT_DB_MOCK_USER` and `ACCOUNT_DB_MOCK_PASSWORD`
settings that Mock Server uses to connect.

**Terminal 1 — Dashboard**

```powershell
cd .\pricing-dashboard
npm ci
npm run dev
```

**Terminal 2 — Backend**

```powershell
cd .\pricing-backend
$env:PRICING_DB_URL = 'jdbc:postgresql://localhost:5432/pricingdb'
$env:PRICING_DB_BACKEND_USER = 'pricingdb_backend'
$env:PRICING_DB_BACKEND_PASSWORD = Read-Host 'Backend Pricing Store password'
.\mvnw.cmd -f invitation-auth/pom.xml clean install
.\mvnw.cmd spring-boot:run
```

**Terminal 3 — Mock Processor**

```powershell
cd .\pricing-mock-server
$env:ACCOUNT_DB_URL = 'jdbc:postgresql://localhost:5432/accountdb'
$env:ACCOUNT_DB_MOCK_USER = 'accountdb_mock_server'
$env:ACCOUNT_DB_MOCK_PASSWORD = Read-Host 'Account database password'
$env:PRICING_DB_MOCK_PASSWORD = Read-Host 'Mock Server invitation database password'
.\mvnw.cmd -f ../pricing-backend/invitation-auth/pom.xml clean install
.\mvnw.cmd spring-boot:run
```

Open **http://localhost:5173**.

### Local with Docker

Requires **Docker Desktop** running. One Compose file starts PostgreSQL, the Backend,
the Mock Processor, and the Dashboard.

#### Using PowerShell

From the main repository:

```powershell
.\deploy\setup.ps1
```

Choose **Start app in local Docker**. The script generates the database passwords and owner
API key in `deploy/local/.env`, builds the application images, and opens a Compose terminal.
Choose **7. Create invitation for local Docker**, enter a reference, and open the link printed
by the script. Select **Enter App** to open Welcome.
On the first run after conversion, it replaces the old separately managed application containers.
The shared Compose project uses a new PostgreSQL volume; the old volume is not reused.

#### Manually

Copy the example, then set separate passwords in the new file:

```powershell
Copy-Item .\deploy\local\.env.example .\deploy\local\.env
docker compose --env-file deploy/local/.env -f deploy/local/compose.yaml up --build
```

The Dashboard is at **http://localhost:5173**, Backend at **http://localhost:8080**, and
Mock Processor at **http://localhost:8081**. PostgreSQL exposes port **5432**.
The Dashboard uses browser-visible runtime `BACKEND_API_URL=http://localhost:8080` and
`ACCOUNT_PROCESSOR_API_URL=http://localhost:8081` settings.

PostgreSQL creates `pricingdb` and the privileged `pricinguser` login. On every startup,
the Engine reuses the Pricing Store URL with that login to create `accountdb` and
`recommendationdb`, run all three stores' Flyway migrations, and grant the separate runtime
logins their permissions. Backend and Mock Server production Flyway are disabled.
For manual Compose startup, set all eight passwords and a random `INVITATION_KEY` in `.env`.
Leave `INVITATION_KEY` unset in the shell so Compose uses the same file value as option 7.
The privileged initialization login uses `POSTGRES_PASSWORD`.
To discard local database data and initialize again:

```powershell
docker compose --env-file deploy/local/.env -f deploy/local/compose.yaml down --volumes
docker compose --env-file deploy/local/.env -f deploy/local/compose.yaml up --build
```

Backend and Mock Server expose `/actuator/health`, including database connectivity, without
internal details. Compose starts the Engine after PostgreSQL is healthy, then waits for its
`/openapi.yaml` readiness before starting the other application services. Initialization failure
leaves dependent services stopped and database changes in place for a corrected rerun. Pending
processing and downstream availability do not block Engine readiness. The Dashboard also waits
for Backend and Mock Server health checks.
Shell scripts use LF line endings through `.gitattributes`.

### AWS

Requires **AWS CLI**, **Terraform**, and an authenticated **GitHub CLI** with access to run
workflows in all four repositories. Use `gh auth login` to sign in.

```powershell
.\deploy\setup.ps1
```

Terraform configuration lives in `deploy/aws/`; S3 state configuration lives in
`deploy/aws/bootstrap/`. Start returns without changes when the application is already running.
With the state bucket in place, startup uses one Terraform apply.

1. Terraform prepares RDS, the ALB and its DNS alias, ECR, and AWS credentials. It preserves
   each ECS service's desired count.
2. PowerShell dispatches Engine CD, then waits for that deployment to pass Engine's
   `/openapi.yaml` health check. It then dispatches CD for the other three services in parallel.
3. Manual CD on `main` requests Start and selects the head commit when dispatched. It
   reuses that commit's ECR image or finds the matching CI artifact. If neither is available,
   PowerShell dispatches CI and waits for the CD run it triggers. CD treats a successful
   manual CI run on `main` as Start and raises a stopped service's desired count to one.

Engine, Backend, and Mock Server cannot run without the database.
When they are running and healthy at AWS startup, RDS is running.

A push to `main` publishes the image and redeploys a running service. A stopped service stays
at zero until explicit Start.

If Engine initialization fails, Start keeps resources and previously running services. It
scales a newly started Engine back to zero when it can identify the failed deployment or its
rollback. Correct the failure and run Start again. Engine logs use the `engine` stream prefix
in `/ecs/pricing-app`.

RDS manages the `pricinguser` master password in Secrets Manager. Terraform generates other
database passwords with ephemeral values and stores them through write-only secret arguments.
Later start/stop operations retain secret versions without resupplying or rotating passwords.
RDS creates `pricingdb`. Engine reuses the Pricing Store URL with one privileged
initialization login and receives separate restricted runtime passwords through ECS Secrets
Manager injection. It creates `accountdb`, `recommendationdb`, and login roles, runs all three
stores' Flyway migrations, and assigns grants before readiness. Pending processing and unavailable
downstream services do not block initialization readiness.

Open [https://www.flasearell.com](https://www.flasearell.com) when Start finishes. Stop uses one
Terraform apply to scale ECS to zero, remove the ALB and its DNS alias, and stop RDS. The ACM
certificate and its DNS validation record remain in place for the next Start. ECS scale-down and
RDS shutdown can run in parallel.
Destroy removes the managed application infrastructure and data. The state bucket is managed
separately.

## Configuring Fees

To be filled out.

## Simulator

To be filled out.

## Architecture

To be filled out.

## AWS Infrastructure

Terraform in `deploy/aws/` uses the existing VPC, public subnets for ALB/ECS, and private subnets
for one RDS PostgreSQL instance. Route 53 points the application hostname at the ALB, which
terminates TLS on port 443 with a DNS-validated ACM certificate. The ALB security group
allows HTTPS from any IPv4 address. See the [AWS HTTPS setup](docs/aws-https-setup.md) for
DNS prerequisites, certificate renewal, and verification.

### Routing and health

- Engine calls `POST /api/v1/txn/wake` through private Cloud Map DNS.
- The ALB sends `/api/v1/mock/*` traffic to `pricing-mock-server-tg` on port 8081 at
  priority 2, including the WebSocket upgrade for `/api/v1/mock/txn/batches`.
- The Dashboard ECS task publishes `TXN_PROCESSOR_WS_URL` in `/config.js` as
  `wss://www.flasearell.com/api/v1/mock/txn/batches`.
- The general `/api/*` rule sends Backend requests to `pricing-backend-tg` on port 8080
  with priority 3.
- Other requests go to `pricing-dashboard-tg` on port 5173.
- Backend and Mock Server use `/actuator/health`; Engine container readiness uses `/openapi.yaml`.
- Each application has its own security group. RDS permits PostgreSQL connections from
  the Backend, Mock Processor, and Engine security groups.

### Containers and database initialization

- ECR repositories: `pricing-backend`, `pricing-dashboard`, `pricing-mock-server`, and `pricing-engine`.
- ECS cluster: `pricing-app-cluster`, with a Fargate task definition and service for each application.
- RDS instance: `pricing-app-db`, hosting `pricingdb`, `accountdb`, and `recommendationdb`.
- RDS creates `pricingdb`; Engine owns creation of `accountdb`, `recommendationdb`, and login roles,
  all three stores' Flyway migrations, and grants. Backend and Mock Server production Flyway
  are disabled.
- CloudWatch log group: `/ecs/pricing-app`, with application stream prefixes including `engine`.

### Credentials and state

- RDS creates and manages its master secret. Terraform manages the Backend, Account and Recommendation
  passwords and the four Engine/transaction-processor role secrets in Secrets Manager.
- The ECS execution role reads these secrets and injects the required password into each container.
- Terraform 1.11+ and the AWS and Random providers support ephemeral password generation and
  write-only secret values; database passwords are excluded from new Terraform state.
- Secret versions remain stable on repeat applies. Increment `secret_string_wo_version` to
  write a new generated password; PostgreSQL role passwords must be updated with it.
- Legacy versions of the versioned S3 state may still contain passwords from before migration.
- The S3 state bucket is `pricing-app-tfstate`, with application state at `terraform.tfstate`
  and state-bucket configuration state at `bootstrap.tfstate`. Moving the local files does not
  change those keys. The bucket retains versioning, encryption, and its public-access block.

### Configuration checks

```powershell
docker compose --env-file deploy/local/.env.example -f deploy/local/compose.yaml config --quiet
terraform -chdir=deploy/aws validate
```

After local startup, check **http://localhost:8080/actuator/health** and
**http://localhost:8081/actuator/health**; both should return `{"status":"UP"}`.
