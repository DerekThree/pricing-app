# Pricing App

## Table of contents

- [1. Project purpose](#1-project-purpose) - Software for banking managers to set fee amounts and apply this pricing to consumer accounts
- [2. High-level system](#2-high-level-system) - UI, backend, rule engine, mock upstream and downstream systems, DBs, infra
- [3. Pricing configuration workflow](#3-pricing-configuration-workflow) - Setting the pricing plans
- [4. Simulated accounts processing workflow](#4-simulated-pricing-configuration-workflow) - Simulating the calculation of fees on consumer accounts
- [5. Infrastrucutre]() - AWS or local Docker
- [6. Installation]() - Cloning the repos and running the app as open source project

## 1. Project purpose

To be filled out: the purpose of the app. What it does.

## 2. High-level system

To be filled out: Graph and a list of servers and DBs. How it does it. List three workflows: pricing configuration, accounts processing, simulated accounts processing.

## 3. Pricing configuration workflow

A banking manager configures pricing of retail banking fees to be assessed on consumer accounts.
Put [section 3](docs/system-architecture.md#3-dashboard--pricing-data) here

## 4. Simulated accounts processing workflow

Engineer sends mock accounts and fees data to mock account processorand receives transaction recommendations from mock transaction processor for inspection.

Put [Simulator Architecture](simulator-architecture.md), [section 4](docs/system-architecture.md#4-pricing-engine), [section 5](docs/system-architecture.md#5-batch-handoff-and-recovery) here.

[section 5](docs/system-architecture.md#5-batch-handoff-and-recovery) should be converted to "failure recovery" and cover db connectivity failure and server failure. The regular handoff should be covered in the [section 4](docs/system-architecture.md#4-pricing-engine).
