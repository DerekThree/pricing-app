# AWS HTTPS setup

The AWS deployment serves Pricing App at [https://www.flasearell.com](https://www.flasearell.com).
This hostname gives the browser a trusted TLS endpoint for the Dashboard, API requests, and
secure WebSocket connections. It also provides the HTTPS origin for Magic Link invitations.

## Domain and DNS

1. Register `flasearell.com` and create a public Route 53 hosted zone for the domain. The
   project uses the existing hosted zone. Terraform looks it up by name.
2. Set the domain's nameservers at the registrar to the four nameservers listed in that
   hosted zone. Keep that delegation and the domain registration active. [Route 53 DNS delegation](https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/MigratingDNS.html)
3. Choose **Start app in AWS** in [`deploy/setup.ps1`](../deploy/setup.ps1) and approve the Terraform
   apply. [`deploy/aws/main.tf`](../deploy/aws/main.tf) requests a public ACM certificate for
   `www.flasearell.com` in `us-east-1`, creates the validation CNAME in Route 53, and waits for
   issuance before attaching the certificate to the HTTPS listener. Terraform also creates
   a Route 53 A alias for `www` that targets the ALB. [Route 53 aliases for load balancers](https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/routing-to-elb-load-balancer.html)

The certificate and application endpoint cover `www.flasearell.com`. Use the full HTTPS URL
printed by Start. The public ALB listens on port 443 only, with ingress limited by the Terraform
variable `allowed_http_cidr`.

## Traffic through the ALB

The ALB terminates TLS and forwards requests to the ECS targets over HTTP. It applies the
following HTTPS listener rules in priority order.

| Priority | Request path | Destination |
|---|---|---|
| 1 | `/api/v1/mock/txn/wake` | ALB returns `404` because wake-ups are internal |
| 2 | `/api/v1/mock/*` | Mock Server on port 8081, including the WebSocket upgrade |
| 3 | `/api/*` | Backend on port 8080 |
| Default | All other paths | Dashboard on port 5173 |

The Dashboard uses relative API paths and receives
`wss://www.flasearell.com/api/v1/mock/txn/batches` through `TXN_PROCESSOR_WS_URL` in
`/config.js`. Backend and Mock Server use `https://www.flasearell.com` as their configured
Dashboard origin. Server-to-server wake-ups use private Cloud Map DNS.

## Invitation configuration

- ECS injects `pricing-app/invitation-key` from Secrets Manager into Backend as
  `INVITATION_KEY`. The owner runs `deploy/setup.ps1` with AWS credentials that allow
  `secretsmanager:GetSecretValue` on that secret in `us-east-1`. Menu options 6, 8, and 10
  send the key as a bearer credential to the Backend's create, delete, and list endpoints
  at `https://www.flasearell.com`.
- Backend uses `SPRING_DATASOURCE_URL` for `pricingdb` with
  `PRICING_BACKEND_USERNAME=pricingdb_backend` and the ECS-injected
  `PRICING_BACKEND_PASSWORD`. The Engine creates the invitation table and grants Backend access.
- Mock Server uses `SPRING_DATASOURCE_URL` for `accountdb` and
  `RECOMMENDATION_STORE_URL` for `recommendationdb`. Its separate `INVITATION_STORE_URL`
  points to `pricingdb` on the same RDS instance. ECS sets
  `INVITE_MOCK_USERNAME=pricingdb_mock_server` and injects `INVITE_MOCK_PASSWORD`
  from Secrets Manager. The Engine grants that login read-only access to invitations.
- Both APIs set `DASHBOARD_ORIGIN=https://www.flasearell.com`. Leave the Dashboard's
  `BACKEND_API_URL` and `ACCOUNT_PROCESSOR_API_URL` unset in ECS so browser calls use
  relative paths.
- Start prints `Dashboard: https://www.flasearell.com`. **6. Create invitation for AWS**
  prints the full `https://www.flasearell.com/?invitation=…` link after prompting for a
  reference. Keep the link private.

## Stop, Start, and certificate renewal

**Stop** applies [`dormant.tfvars`](../deploy/aws/dormant.tfvars), removing the ALB, its HTTPS
listener and rules, and the `www` alias. The ACM certificate and validation CNAME stay in place.
**Start** recreates the ALB, attaches the existing certificate, and points the `www` alias to
the new ALB. Use the same application URL after each Start.

For the certificate in this setup, ACM managed renewal requires the validation CNAME to remain
in public DNS and the certificate to be in use by an AWS service. After an extended Stop,
check the certificate's status and expiration in ACM in `us-east-1` before relying on it.
[ACM DNS-validated certificate renewal](https://docs.aws.amazon.com/acm/latest/userguide/dns-renewal-validation.html)

## Verification

An AWS Start/Stop test of the HTTPS setup verified that the Dashboard loaded over HTTPS,
Backend and Mock API routes responded, the secure WebSocket connected, and the same hostname
resolved to a replacement ALB after restart.

### Invitation smoke test

1. From an allowed IP, create a test invitation. Open its link in a fresh browser session
   and confirm the browser trusts the certificate. Select **Enter App**. In the Network
   panel, verify that `POST /api/v1/invitations/enter` returns `204` with
   `Cache-Control: no-store` and a `Set-Cookie` header. The unsigned cookie value should
   match the query token and have `Secure`, `HttpOnly`, `SameSite=Lax`, and `Path=/api`,
   with no `Domain` attribute.
2. Check that the browser sends the cookie to both APIs on the Dashboard origin. Use
   `GET /api/v1/branches` and create, read, update, and delete a disposable branch.
   Open the Simulator and check `GET /api/v1/simulator/options` and the
   `101 Switching Protocols` handshake at `wss://www.flasearell.com/api/v1/mock/txn/batches`.
   Send an empty JSON object to `POST /api/v1/mock/acc/batch` with the valid browser cookie
   and expect a 400 JSON validation response. Check that the HTTP API responses have
   `Cache-Control: no-store` and return the API's status and content type.
3. Repeat the protected Backend and Mock requests with no cookie, a bogus cookie value,
   a cookie from a dedicated expired invitation, and a cookie from a dedicated test
   invitation removed with **8. Delete invitation for AWS**. Send the expired token explicitly
   in the `Cookie` header to exercise server-side expiry. Expect `401` JSON with
   `Cache-Control: no-store` for each and confirm that the Dashboard and its assets still load.
4. For the Stop/Start check, create a separate invitation and confirm it works before
   Stop. Record the current ALB, Route 53 alias target, ACM certificate ARN, and
   validation CNAME. Confirm Stop removes the ALB and alias while retaining the
   certificate and CNAME. After Start, compare the replacement ALB and restored alias,
   and verify the HTTPS listener uses the original certificate. Open the original link
   in a fresh session and make a request to each API. Record the results without including
   credentials.
