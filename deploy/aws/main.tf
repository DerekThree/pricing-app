# Pricing App: reconciled with read-only AWS inventory, 2026-09-29.
# Use deploy/setup.ps1 for ordered lifecycle operations.
terraform {
  required_version = ">= 1.11.0"

  backend "s3" {
    bucket       = "pricing-app-tfstate"
    key          = "terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 6.0" }
    random = { source = "hashicorp/random", version = "~> 3.7" }
  }
}
provider "aws" { region = var.aws_region }

variable "aws_region" {
  type    = string
  default = "us-east-1"
}
variable "allowed_http_cidr" {
  description = "ALB HTTPS allowlist; do not widen without explicit authorization."
  type        = string
  default     = "111.68.48.172/32"
}
variable "mock_server_desired_count" {
  type    = number
  default = 0
  validation {
    condition = (
      var.mock_server_desired_count >= 0 &&
      floor(var.mock_server_desired_count) == var.mock_server_desired_count
    )
    error_message = "mock_server_desired_count must be a nonnegative integer."
  }
}
variable "engine_desired_count" {
  type    = number
  default = 0
  validation {
    condition = (
      var.engine_desired_count >= 0 &&
      floor(var.engine_desired_count) == var.engine_desired_count
    )
    error_message = "engine_desired_count must be a nonnegative integer."
  }
}
variable "backend_desired_count" {
  type    = number
  default = 0
  validation {
    condition     = var.backend_desired_count >= 0 && floor(var.backend_desired_count) == var.backend_desired_count
    error_message = "backend_desired_count must be a nonnegative integer."
  }
}
variable "dashboard_desired_count" {
  type    = number
  default = 0
  validation {
    condition     = var.dashboard_desired_count >= 0 && floor(var.dashboard_desired_count) == var.dashboard_desired_count
    error_message = "dashboard_desired_count must be a nonnegative integer."
  }
}
variable "alb_enabled" {
  description = "Create ALB, listener and rule during start; destroy them during stop. Target groups persist."
  type        = bool
  default     = true
}
variable "rds_state" {
  description = "Desired RDS instance state: available or stopped."
  type        = string
  default     = "available"
  validation {
    condition     = contains(["available", "stopped"], var.rds_state)
    error_message = "rds_state must be available or stopped."
  }
}
variable "rds_already_stopped" {
  description = "Skip the Stop action when the database is already stopped."
  type        = bool
  default     = false
}
locals {
  database_identifier = "pricing-app-db"
  public_domain       = "flasearell.com"
  dashboard_hostname  = "www.${local.public_domain}"
  public_subnets = {
    a = { cidr = "10.0.3.0/24", az = "us-east-1a" }
    b = { cidr = "10.0.4.0/24", az = "us-east-1b" }
  }
  private_subnets = {
    a = { cidr = "10.0.1.0/24", az = "us-east-1a" }
    b = { cidr = "10.0.2.0/24", az = "us-east-1b" }
  }
}

resource "aws_vpc" "pricing" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  instance_tenancy     = "default"
  tags                 = { Name = "pricing-app-vpc" }
}
resource "aws_internet_gateway" "pricing" {
  vpc_id = aws_vpc.pricing.id
  tags   = { Name = "pricing-app-igw" }
}
resource "aws_subnet" "public" {
  for_each                = local.public_subnets
  vpc_id                  = aws_vpc.pricing.id
  cidr_block              = each.value.cidr
  availability_zone       = each.value.az
  map_public_ip_on_launch = false
  tags                    = { Name = format("pricing-app-public-%s", each.key) }
}
resource "aws_subnet" "private" {
  for_each                = local.private_subnets
  vpc_id                  = aws_vpc.pricing.id
  cidr_block              = each.value.cidr
  availability_zone       = each.value.az
  map_public_ip_on_launch = false
  tags                    = { Name = format("pricing-app-private-%s", each.key) }
}
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.pricing.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.pricing.id
  }
  tags = { Name = "pricing-app-public-rt" }
}
resource "aws_route_table_association" "public" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}
# Private subnets inherit the VPC main route table (local route only). No NAT.

resource "aws_security_group" "alb" {
  name        = "pricing-app-alb-sg"
  description = "Pricing App load balancer security group"
  vpc_id      = aws_vpc.pricing.id
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.allowed_http_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "backend" {
  name        = "pricing-app-backend-sg"
  description = "Security group for Pricing App backend ECS tasks"
  vpc_id      = aws_vpc.pricing.id
  ingress {
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "dashboard" {
  name        = "pricing-app-dashboard-sg"
  description = "Pricing App dashboard security group"
  vpc_id      = aws_vpc.pricing.id
  ingress {
    from_port       = 5173
    to_port         = 5173
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "database" {
  name        = "pricing-app-rds-sg"
  description = "Security group for Pricing App PostgreSQL RDS"
  vpc_id      = aws_vpc.pricing.id
  ingress {
    description = "Allow PostgreSQL from Pricing App services"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    security_groups = [
      aws_security_group.backend.id,
      aws_security_group.account_processor.id,
      aws_security_group.engine.id
    ]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_db_subnet_group" "pricing" {
  name        = "pricing-app-db-subnet-group"
  description = "Pricing App RDS subnet group"
  subnet_ids  = [aws_subnet.private["a"].id, aws_subnet.private["b"].id]
}
ephemeral "random_password" "database" {
  for_each = toset([
    "backend", "account", "recommendation", "pricingdb_engine", "accountdb_engine",
    "recommendationdb_engine", "recommendationdb_txn_processor", "pricingdb_mock_server"
  ])
  length  = 32
  special = false
}
resource "aws_secretsmanager_secret" "backend_password" {
  name                    = "pricing-app/backend-password"
  recovery_window_in_days = 0
}
resource "aws_secretsmanager_secret_version" "backend_password" {
  secret_id = aws_secretsmanager_secret.backend_password.id
  secret_string_wo = jsonencode({
    password = ephemeral.random_password.database["backend"].result
  })
  secret_string_wo_version = 1
}
ephemeral "random_password" "invitation_key" {
  length  = 43
  special = false
}
resource "aws_secretsmanager_secret" "invitation_key" {
  name = "pricing-app/invitation-key"
}
resource "aws_secretsmanager_secret_version" "invitation_key" {
  secret_id                = aws_secretsmanager_secret.invitation_key.id
  secret_string_wo         = ephemeral.random_password.invitation_key.result
  secret_string_wo_version = 1
}
resource "aws_secretsmanager_secret" "pricingdb_engine_password" {
  name                    = "pricing-app/pricingdb-engine-password"
  recovery_window_in_days = 0
}
resource "aws_secretsmanager_secret_version" "pricingdb_engine_password" {
  secret_id = aws_secretsmanager_secret.pricingdb_engine_password.id
  secret_string_wo = jsonencode({
    password = ephemeral.random_password.database["pricingdb_engine"].result
  })
  secret_string_wo_version = 1
}
resource "aws_secretsmanager_secret" "pricingdb_mock_server_password" {
  name                    = "pricing-app/pricingdb-mock-server-password"
  recovery_window_in_days = 0
}
resource "aws_secretsmanager_secret_version" "pricingdb_mock_server_password" {
  secret_id = aws_secretsmanager_secret.pricingdb_mock_server_password.id
  secret_string_wo = jsonencode({
    password = ephemeral.random_password.database["pricingdb_mock_server"].result
  })
  secret_string_wo_version = 1
}
resource "aws_secretsmanager_secret" "accountdb_engine_password" {
  name                    = "pricing-app/accountdb-engine-password"
  recovery_window_in_days = 0
}
resource "aws_secretsmanager_secret_version" "accountdb_engine_password" {
  secret_id = aws_secretsmanager_secret.accountdb_engine_password.id
  secret_string_wo = jsonencode({
    password = ephemeral.random_password.database["accountdb_engine"].result
  })
  secret_string_wo_version = 1
}
resource "aws_secretsmanager_secret" "recommendationdb_engine_password" {
  name                    = "pricing-app/recommendationdb-engine-password"
  recovery_window_in_days = 0
}
resource "aws_secretsmanager_secret_version" "recommendationdb_engine_password" {
  secret_id = aws_secretsmanager_secret.recommendationdb_engine_password.id
  secret_string_wo = jsonencode({
    password = ephemeral.random_password.database["recommendationdb_engine"].result
  })
  secret_string_wo_version = 1
}
resource "aws_secretsmanager_secret" "recommendationdb_txn_processor_password" {
  name                    = "pricing-app/recommendationdb-txn-processor-password"
  recovery_window_in_days = 0
}
resource "aws_secretsmanager_secret_version" "recommendationdb_txn_processor_password" {
  secret_id = aws_secretsmanager_secret.recommendationdb_txn_processor_password.id
  secret_string_wo = jsonencode({
    password = ephemeral.random_password.database["recommendationdb_txn_processor"].result
  })
  secret_string_wo_version = 1
}
resource "aws_db_instance" "pricing" {
  identifier                   = local.database_identifier
  db_name                      = "pricingdb"
  username                     = "pricinguser"
  manage_master_user_password  = true
  engine                       = "postgres"
  engine_version               = "18.3"
  instance_class               = "db.t4g.micro"
  allocated_storage            = 20
  max_allocated_storage        = 1000
  storage_type                 = "gp3"
  storage_encrypted            = true
  port                         = 5432
  multi_az                     = false
  publicly_accessible          = false
  db_subnet_group_name         = aws_db_subnet_group.pricing.name
  vpc_security_group_ids       = [aws_security_group.database.id]
  parameter_group_name         = "default.postgres18"
  option_group_name            = "default:postgres-18"
  backup_retention_period      = 0
  backup_window                = "10:10-10:40"
  maintenance_window           = "tue:07:25-tue:07:55"
  auto_minor_version_upgrade   = true
  performance_insights_enabled = true
  monitoring_interval          = 0
  copy_tags_to_snapshot        = true
  deletion_protection          = false
  skip_final_snapshot          = true
}
moved {
  from = aws_rds_instance_state.pricing
  to   = aws_rds_instance_state.pricing[0]
}

resource "aws_rds_instance_state" "pricing" {
  count      = var.rds_state == "stopped" && !var.rds_already_stopped ? 1 : 0
  identifier = aws_db_instance.pricing.identifier
  state      = "stopped"
}

resource "terraform_data" "resume_rds" {
  count            = var.rds_state == "available" ? 1 : 0
  triggers_replace = aws_db_instance.pricing.resource_id
  input = {
    db_instance_identifier = aws_db_instance.pricing.identifier
    desired_state          = var.rds_state
  }

  provisioner "local-exec" {
    interpreter = ["powershell", "-NoProfile", "-NonInteractive", "-Command"]
    environment = {
      PRICING_RDS_INSTANCE_ID = self.input.db_instance_identifier
      PRICING_RDS_REGION      = var.aws_region
    }
    command = <<-POWERSHELL
      $ErrorActionPreference = 'Stop'
      $instance = @('--db-instance-identifier', $env:PRICING_RDS_INSTANCE_ID,
                    '--region', $env:PRICING_RDS_REGION, '--no-cli-pager')
      $status = aws rds describe-db-instances @instance --query 'DBInstances[0].DBInstanceStatus' --output text
      if ($LASTEXITCODE) { exit $LASTEXITCODE }
      if ($status -eq 'available') { exit 0 }

      if ($status -eq 'stopping') {
          aws rds wait db-instance-stopped @instance
          if ($LASTEXITCODE) { exit $LASTEXITCODE }
          $status = 'stopped'
      }
      if ($status -eq 'stopped') {
          aws rds start-db-instance @instance --query 'DBInstance.DBInstanceStatus' --output text
          if ($LASTEXITCODE) { exit $LASTEXITCODE }
      }
      aws rds wait db-instance-available @instance
      exit $LASTEXITCODE
    POWERSHELL
  }
}
resource "aws_ecr_repository" "backend" {
  name                 = "pricing-backend"
  image_tag_mutability = "MUTABLE"
  force_delete         = true
  image_scanning_configuration { scan_on_push = false }
  encryption_configuration { encryption_type = "AES256" }
}
resource "aws_ecr_repository" "dashboard" {
  name                 = "pricing-dashboard"
  image_tag_mutability = "MUTABLE"
  force_delete         = true
  image_scanning_configuration { scan_on_push = false }
  encryption_configuration { encryption_type = "AES256" }
}
resource "aws_cloudwatch_log_group" "pricing" {
  name              = "/ecs/pricing-app"
  retention_in_days = 3
}
resource "aws_iam_role" "execution" {
  name = "ecsTaskExecutionRole"
  assume_role_policy = jsonencode({
    Version = "2008-10-17"
    Statement = [{
      Sid       = ""
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}
resource "aws_iam_role_policy_attachment" "execution_base" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}
resource "aws_iam_role_policy" "execution_secret" {
  name = "PricingAppReadRdsPassword"
  role = aws_iam_role.execution.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "secretsmanager:GetSecretValue"
      Resource = [
        aws_db_instance.pricing.master_user_secret[0].secret_arn,
        aws_secretsmanager_secret.backend_password.arn,
        aws_secretsmanager_secret.invitation_key.arn,
        aws_secretsmanager_secret.account_password.arn,
        aws_secretsmanager_secret.recommendation_password.arn,
        aws_secretsmanager_secret.pricingdb_engine_password.arn,
        aws_secretsmanager_secret.pricingdb_mock_server_password.arn,
        aws_secretsmanager_secret.accountdb_engine_password.arn,
        aws_secretsmanager_secret.recommendationdb_engine_password.arn,
        aws_secretsmanager_secret.recommendationdb_txn_processor_password.arn
      ]
    }]
  })
}
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

resource "aws_iam_role" "github_deploy" {
  name = "pricing-backend-github-deploy"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = data.aws_iam_openid_connect_provider.github.arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        }
        StringLike = {
          "token.actions.githubusercontent.com:sub" = [
            "repo:DerekThree/pricing-backend:ref:refs/heads/main",
            "repo:DerekThree/pricing-dashboard:ref:refs/heads/main",
            "repo:DerekThree@101598035/pricing-engine@1447313065:ref:refs/heads/main",
            "repo:DerekThree@101598035/pricing-mock-server@1428222315:ref:refs/heads/main",
          ]
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "github_deploy_ecr" {
  name = "PricingBackendECRPublish"
  role = aws_iam_role.github_deploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ECRLogin"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Sid    = "PublishBackendImage"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:PutImage",
          "ecr:BatchGetImage",
        ]
        Resource = [
          aws_ecr_repository.backend.arn,
          aws_ecr_repository.dashboard.arn,
          aws_ecr_repository.engine.arn,
          aws_ecr_repository.mock_server.arn,
        ]
      },
    ]
  })
}

resource "aws_iam_role_policy" "github_deploy_ecs" {
  name = "PricingBackendECSDeploy"
  role = aws_iam_role.github_deploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "DeployAndMonitorBackend"
        Effect = "Allow"
        Action = [
          "ecs:UpdateService",
          "ecs:DescribeServices",
        ]
        Resource = [
          aws_ecs_service.backend.arn,
          aws_ecs_service.dashboard.arn,
          aws_ecs_service.engine.arn,
          aws_ecs_service.mock_server.arn,
        ]
      },
      {
        Effect   = "Allow"
        Action   = "ecs:ListTasks"
        Resource = "*"
        Condition = {
          ArnEquals = {
            "ecs:cluster" = aws_ecs_cluster.pricing.arn
          }
        }
      },
      {
        Effect   = "Allow"
        Action   = "ecs:DescribeTasks"
        Resource = "${replace(aws_ecs_cluster.pricing.arn, ":cluster/", ":task/")}/*"
      },
      {
        Effect   = "Allow"
        Action   = "ecs:DescribeTaskDefinition"
        Resource = "*"
      },
    ]
  })
}

resource "aws_ecs_cluster" "pricing" {
  name = "pricing-app-cluster"
  configuration {
    execute_command_configuration { logging = "DEFAULT" }
  }
  setting {
    name  = "containerInsights"
    value = "disabled"
  }
}
resource "aws_lb" "pricing" {
  count              = var.alb_enabled ? 1 : 0
  name               = "pricing-app-alb"
  internal           = false
  load_balancer_type = "application"
  ip_address_type    = "ipv4"
  security_groups    = [aws_security_group.alb.id]
  subnets            = [aws_subnet.public["a"].id, aws_subnet.public["b"].id]
}
data "aws_route53_zone" "demo" {
  name         = local.public_domain
  private_zone = false
}
resource "aws_acm_certificate" "dashboard" {
  domain_name       = local.dashboard_hostname
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}
locals {
  dashboard_validation = one(aws_acm_certificate.dashboard.domain_validation_options)
}
resource "aws_route53_record" "dashboard_validation" {
  zone_id = data.aws_route53_zone.demo.zone_id
  name    = local.dashboard_validation.resource_record_name
  type    = local.dashboard_validation.resource_record_type
  records = [local.dashboard_validation.resource_record_value]
  ttl     = 300
}
resource "aws_acm_certificate_validation" "dashboard" {
  certificate_arn         = aws_acm_certificate.dashboard.arn
  validation_record_fqdns = [aws_route53_record.dashboard_validation.fqdn]
}
resource "aws_route53_record" "www" {
  count   = var.alb_enabled ? 1 : 0
  zone_id = data.aws_route53_zone.demo.zone_id
  name    = local.dashboard_hostname
  type    = "A"

  alias {
    name                   = aws_lb.pricing[0].dns_name
    zone_id                = aws_lb.pricing[0].zone_id
    evaluate_target_health = false
  }
}
resource "aws_lb_target_group" "backend" {
  name        = "pricing-backend-tg"
  port        = 8080
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.pricing.id
  health_check {
    enabled             = true
    path                = "/actuator/health"
    protocol            = "HTTP"
    port                = "traffic-port"
    matcher             = "200"
    healthy_threshold   = 5
    unhealthy_threshold = 2
    interval            = 30
    timeout             = 5
  }
}
resource "aws_lb_target_group" "dashboard" {
  name        = "pricing-dashboard-tg"
  port        = 5173
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.pricing.id
  health_check {
    enabled             = true
    path                = "/"
    protocol            = "HTTP"
    port                = "traffic-port"
    matcher             = "200"
    healthy_threshold   = 5
    unhealthy_threshold = 2
    interval            = 30
    timeout             = 5
  }
}
moved {
  from = aws_lb_listener.http
  to   = aws_lb_listener.https
}
resource "aws_lb_listener" "https" {
  count             = var.alb_enabled ? 1 : 0
  load_balancer_arn = aws_lb.pricing[0].arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.dashboard.certificate_arn
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.dashboard.arn
  }
}
resource "aws_lb_listener_rule" "api" {
  count        = var.alb_enabled ? 1 : 0
  listener_arn = aws_lb_listener.https[0].arn
  priority     = 3
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.backend.arn
  }
  condition {
    path_pattern { values = ["/api/*"] }
  }
}
resource "aws_ecs_task_definition" "backend" {
  family                   = "pricing-backend"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.execution.arn
  container_definitions = jsonencode([{
    name           = "Main"
    image          = format("%s:latest", aws_ecr_repository.backend.repository_url)
    cpu            = 0
    essential      = true
    mountPoints    = []
    volumesFrom    = []
    systemControls = []
    portMappings = [{
      containerPort = 8080
      hostPort      = 8080
      protocol      = "tcp"
      name          = "main-8080-tcp"
    }]
    environment = [
      { name = "PRICING_BACKEND_USERNAME", value = "pricingdb_backend" },
      { name = "SPRING_DATASOURCE_URL", value = format("jdbc:postgresql://%s:%s/%s", aws_db_instance.pricing.address, aws_db_instance.pricing.port, aws_db_instance.pricing.db_name) },
      { name = "DASHBOARD_ORIGIN", value = "https://${local.dashboard_hostname}" }
    ]
    secrets = [
      {
        name      = "PRICING_BACKEND_PASSWORD"
        valueFrom = format("%s:password::", aws_secretsmanager_secret.backend_password.arn)
      },
      {
        name      = "INVITATION_KEY"
        valueFrom = aws_secretsmanager_secret.invitation_key.arn
      }
    ]
    healthCheck = {
      command     = ["CMD", "curl", "--fail", "--silent", "http://localhost:8080/actuator/health"]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 60
    }
    logConfiguration = {
      logDriver     = "awslogs"
      secretOptions = []
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.pricing.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "backend"
        "awslogs-create-group"  = "true"
      }
    }
  }])
}
resource "aws_ecs_task_definition" "dashboard" {
  family                   = "pricing-dashboard"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.execution.arn
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }
  container_definitions = jsonencode([{
    name           = "Main"
    image          = format("%s:latest", aws_ecr_repository.dashboard.repository_url)
    cpu            = 0
    essential      = true
    mountPoints    = []
    volumesFrom    = []
    systemControls = []
    environment = [{
      name  = "TRANSACTION_PROCESSOR_WS_URL"
      value = "wss://${local.dashboard_hostname}/api/v1/mock/txn/batches"
    }]
    portMappings = [{
      containerPort = 5173
      hostPort      = 5173
      protocol      = "tcp"
      name          = "main-5173-tcp"
      appProtocol   = "http"
    }]
    logConfiguration = {
      logDriver     = "awslogs"
      secretOptions = []
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.pricing.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "dashboard"
        "awslogs-create-group"  = "true"
      }
    }
  }])
}
resource "aws_ecs_service" "backend" {
  force_new_deployment               = true
  wait_for_steady_state              = true
  name                               = "pricing-backend-service"
  cluster                            = aws_ecs_cluster.pricing.id
  task_definition                    = aws_ecs_task_definition.backend.arn
  desired_count                      = var.backend_desired_count
  platform_version                   = "1.4.0"
  health_check_grace_period_seconds  = 300
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  enable_ecs_managed_tags            = true
  enable_execute_command             = false
  propagate_tags                     = "NONE"
  capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
    base              = 0
  }
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }
  network_configuration {
    subnets          = [aws_subnet.public["a"].id]
    security_groups  = [aws_security_group.backend.id]
    assign_public_ip = true
  }
  dynamic "load_balancer" {
    for_each = var.alb_enabled ? [1] : []
    content {
      target_group_arn = aws_lb_target_group.backend.arn
      container_name   = "Main"
      container_port   = 8080
    }
  }
  depends_on = [
    aws_lb_listener_rule.api,
    aws_iam_role_policy.execution_secret,
    aws_secretsmanager_secret_version.backend_password,
    aws_secretsmanager_secret_version.invitation_key
  ]
}
resource "aws_ecs_service" "dashboard" {
  force_new_deployment               = true
  name                               = "pricing-dashboard-service"
  cluster                            = aws_ecs_cluster.pricing.id
  task_definition                    = aws_ecs_task_definition.dashboard.arn
  desired_count                      = var.dashboard_desired_count
  launch_type                        = "FARGATE"
  platform_version                   = "1.4.0"
  health_check_grace_period_seconds  = 0
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  enable_ecs_managed_tags            = true
  enable_execute_command             = false
  propagate_tags                     = "NONE"
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }
  network_configuration {
    subnets          = [aws_subnet.public["a"].id]
    security_groups  = [aws_security_group.dashboard.id]
    assign_public_ip = true
  }
  dynamic "load_balancer" {
    for_each = var.alb_enabled ? [1] : []
    content {
      target_group_arn = aws_lb_target_group.dashboard.arn
      container_name   = "Main"
      container_port   = 5173
    }
  }
  depends_on = [
    aws_lb_listener.https,
    aws_iam_role_policy_attachment.execution_base
  ]
}
output "alb_dns_name" {
  value = var.alb_enabled ? aws_lb.pricing[0].dns_name : null
}

resource "aws_secretsmanager_secret" "account_password" {
  name                    = "pricing-app/account-password"
  recovery_window_in_days = 0
}
resource "aws_secretsmanager_secret_version" "account_password" {
  count     = 1
  secret_id = aws_secretsmanager_secret.account_password.id
  secret_string_wo = jsonencode({
    password = ephemeral.random_password.database["account"].result
  })
  secret_string_wo_version = 1
}
resource "aws_secretsmanager_secret" "recommendation_password" {
  name                    = "pricing-app/recommendation-password"
  recovery_window_in_days = 0
}
resource "aws_secretsmanager_secret_version" "recommendation_password" {
  count     = 1
  secret_id = aws_secretsmanager_secret.recommendation_password.id
  secret_string_wo = jsonencode({
    password = ephemeral.random_password.database["recommendation"].result
  })
  secret_string_wo_version = 1
}
resource "aws_ecr_repository" "mock_server" {
  name                 = "pricing-mock-server"
  image_tag_mutability = "MUTABLE"
  force_delete         = true
  image_scanning_configuration { scan_on_push = false }
  encryption_configuration { encryption_type = "AES256" }
}
resource "aws_lb_target_group" "mock_server" {
  name        = "pricing-mock-server-tg"
  port        = 8081
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.pricing.id
  health_check {
    enabled             = true
    path                = "/actuator/health"
    protocol            = "HTTP"
    port                = "traffic-port"
    matcher             = "200"
    healthy_threshold   = 5
    unhealthy_threshold = 2
    interval            = 30
    timeout             = 5
  }
}
resource "aws_lb_listener_rule" "mock_server" {
  count        = var.alb_enabled ? 1 : 0
  listener_arn = aws_lb_listener.https[0].arn
  priority     = 2
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.mock_server.arn
  }
  condition {
    path_pattern { values = ["/api/v1/mock/*"] }
  }
  depends_on = [aws_lb_listener_rule.api]
}
resource "aws_lb_listener_rule" "private_mock_wake_up" {
  count        = var.alb_enabled ? 1 : 0
  listener_arn = aws_lb_listener.https[0].arn
  priority     = 1
  action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      status_code  = "404"
    }
  }
  condition {
    path_pattern { values = ["/api/v1/mock/txn/wake"] }
  }
  depends_on = [aws_lb_listener_rule.mock_server]
}
resource "aws_ecs_task_definition" "mock_server" {
  family                   = "pricing-mock-server"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.execution.arn
  container_definitions = jsonencode([{
    name      = "Main"
    image     = format("%s:latest", aws_ecr_repository.mock_server.repository_url)
    essential = true
    portMappings = [{
      containerPort = 8081
      hostPort      = 8081
      protocol      = "tcp"
      name          = "main-8081-tcp"
    }]
    environment = [
      { name = "ACCOUNT_MOCK_USERNAME", value = "accountdb_mock_server" },
      { name = "RECOMMEND_MOCK_USERNAME", value = "recommendationdb_txn_processor" },
      { name = "INVITE_MOCK_USERNAME", value = "pricingdb_mock_server" },
      { name = "DASHBOARD_ORIGIN", value = "https://${local.dashboard_hostname}" },
      { name = "SERVER_FORWARD_HEADERS_STRATEGY", value = "native" },
      {
        name = "ENGINE_WAKE_UP_URL"
        value = format(
          "http://engine.%s:8082/api/v1/work-available",
          aws_service_discovery_private_dns_namespace.processing.name
        )
      },
      {
        name = "SPRING_DATASOURCE_URL"
        value = format(
          "jdbc:postgresql://%s:%s/accountdb",
          aws_db_instance.pricing.address, aws_db_instance.pricing.port
        )
      },
      {
        name = "RECOMMENDATION_STORE_URL"
        value = format(
          "jdbc:postgresql://%s:%s/recommendationdb",
          aws_db_instance.pricing.address, aws_db_instance.pricing.port
        )
      },
      {
        name = "INVITATION_STORE_URL"
        value = format(
          "jdbc:postgresql://%s:%s/pricingdb",
          aws_db_instance.pricing.address, aws_db_instance.pricing.port
        )
      }
    ]
    secrets = [
      {
        name      = "ACCOUNT_MOCK_PASSWORD"
        valueFrom = format("%s:password::", aws_secretsmanager_secret.account_password.arn)
      },
      {
        name = "INVITE_MOCK_PASSWORD"
        valueFrom = format(
          "%s:password::", aws_secretsmanager_secret.pricingdb_mock_server_password.arn
        )
      },
      {
        name = "RECOMMEND_MOCK_PASSWORD"
        valueFrom = format(
          "%s:password::", aws_secretsmanager_secret.recommendationdb_txn_processor_password.arn
        )
      }
    ]
    healthCheck = {
      command     = ["CMD", "curl", "--fail", "--silent", "http://localhost:8081/actuator/health"]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 60
    }
    logConfiguration = {
      logDriver     = "awslogs"
      secretOptions = []
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.pricing.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "mock-server"
        "awslogs-create-group"  = "true"
      }
    }
  }])
}
resource "aws_ecs_service" "mock_server" {
  force_new_deployment               = true
  wait_for_steady_state              = true
  name                               = "pricing-mock-server-service"
  cluster                            = aws_ecs_cluster.pricing.id
  task_definition                    = aws_ecs_task_definition.mock_server.arn
  desired_count                      = var.mock_server_desired_count
  launch_type                        = "FARGATE"
  platform_version                   = "1.4.0"
  health_check_grace_period_seconds  = 300
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  enable_ecs_managed_tags            = true
  enable_execute_command             = false
  propagate_tags                     = "NONE"
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }
  network_configuration {
    subnets = [aws_subnet.public["a"].id]
    security_groups = [
      aws_security_group.account_processor.id,
      aws_security_group.transaction_processor.id
    ]
    assign_public_ip = true
  }
  service_registries {
    registry_arn = aws_service_discovery_service.processing["mock-server"].arn
  }
  dynamic "load_balancer" {
    for_each = var.alb_enabled ? [1] : []
    content {
      target_group_arn = aws_lb_target_group.mock_server.arn
      container_name   = "Main"
      container_port   = 8081
    }
  }
  depends_on = [
    aws_lb_listener_rule.private_mock_wake_up,
    aws_secretsmanager_secret_version.pricingdb_mock_server_password,
    aws_secretsmanager_secret_version.recommendationdb_txn_processor_password,
    aws_iam_role_policy.execution_secret,
    aws_iam_role_policy_attachment.execution_base
  ]
}
# Engine and mock processor wake-ups use private task addresses.
resource "aws_security_group" "account_processor" {
  name        = "Account Processor"
  description = "Security group for account processor ECS tasks"
  vpc_id      = aws_vpc.pricing.id
  ingress {
    from_port       = 8081
    to_port         = 8081
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "engine" {
  name        = "Engine"
  description = "Security group for engine ECS tasks"
  vpc_id      = aws_vpc.pricing.id
  ingress {
    from_port       = 8082
    to_port         = 8082
    protocol        = "tcp"
    security_groups = [aws_security_group.account_processor.id]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "transaction_processor" {
  name        = "Transaction Processor"
  description = "Security group for transaction processor ECS tasks"
  vpc_id      = aws_vpc.pricing.id
  ingress {
    from_port       = 8081
    to_port         = 8081
    protocol        = "tcp"
    security_groups = [aws_security_group.engine.id]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_service_discovery_private_dns_namespace" "processing" {
  name = "pricing.internal"
  vpc  = aws_vpc.pricing.id
}
resource "aws_service_discovery_service" "processing" {
  for_each = toset(["engine", "mock-server"])
  name     = each.key
  dns_config {
    namespace_id   = aws_service_discovery_private_dns_namespace.processing.id
    routing_policy = "MULTIVALUE"
    dns_records {
      ttl  = 10
      type = "A"
    }
  }
}
resource "aws_ecr_repository" "engine" {
  name                 = "pricing-engine"
  image_tag_mutability = "MUTABLE"
  force_delete         = true
  image_scanning_configuration { scan_on_push = false }
  encryption_configuration { encryption_type = "AES256" }
}
resource "aws_ecs_task_definition" "engine" {
  family                   = "pricing-engine"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.execution.arn
  container_definitions = jsonencode([{
    name      = "Main"
    image     = format("%s:latest", aws_ecr_repository.engine.repository_url)
    essential = true
    portMappings = [{
      containerPort = 8082
      hostPort      = 8082
      protocol      = "tcp"
      name          = "main-8082-tcp"
    }]
    environment = [
      { name = "POSTGRES_INIT_USERNAME", value = aws_db_instance.pricing.username },
      { name = "SPRING_DATASOURCE_USERNAME", value = "pricingdb_engine" },
      {
        name = "SPRING_DATASOURCE_URL"
        value = format(
          "jdbc:postgresql://%s:%s/pricingdb",
          aws_db_instance.pricing.address, aws_db_instance.pricing.port
        )
      },
      { name = "PRICING_BACKEND_USERNAME", value = "pricingdb_backend" },
      { name = "INVITE_MOCK_USERNAME", value = "pricingdb_mock_server" },
      { name = "ACCOUNT_MOCK_USERNAME", value = "accountdb_mock_server" },
      { name = "ACCOUNT_STORE_USERNAME", value = "accountdb_engine" },
      {
        name = "ACCOUNT_STORE_URL"
        value = format(
          "jdbc:postgresql://%s:%s/accountdb",
          aws_db_instance.pricing.address, aws_db_instance.pricing.port
        )
      },
      { name = "RECOMMENDATION_STORE_USERNAME", value = "recommendationdb_engine" },
      { name = "RECOMMEND_MOCK_USERNAME", value = "recommendationdb_txn_processor" },
      {
        name = "RECOMMENDATION_STORE_URL"
        value = format(
          "jdbc:postgresql://%s:%s/recommendationdb",
          aws_db_instance.pricing.address, aws_db_instance.pricing.port
        )
      },
      {
        name = "TRANSACTION_PROCESSOR_WAKE_UP_URL"
        value = format(
          "http://mock-server.%s:8081/api/v1/mock/txn/wake",
          aws_service_discovery_private_dns_namespace.processing.name
        )
      }
    ]
    secrets = [
      {
        name      = "POSTGRES_INIT_PASSWORD"
        valueFrom = format("%s:password::", aws_db_instance.pricing.master_user_secret[0].secret_arn)
      },
      {
        name      = "ACCOUNT_MOCK_PASSWORD"
        valueFrom = format("%s:password::", aws_secretsmanager_secret.account_password.arn)
      },
      {
        name      = "PRICING_BACKEND_PASSWORD"
        valueFrom = format("%s:password::", aws_secretsmanager_secret.backend_password.arn)
      },
      {
        name = "INVITE_MOCK_PASSWORD"
        valueFrom = format(
          "%s:password::", aws_secretsmanager_secret.pricingdb_mock_server_password.arn
        )
      },
      {
        name      = "SPRING_DATASOURCE_PASSWORD"
        valueFrom = format("%s:password::", aws_secretsmanager_secret.pricingdb_engine_password.arn)
      },
      {
        name      = "ACCOUNT_STORE_PASSWORD"
        valueFrom = format("%s:password::", aws_secretsmanager_secret.accountdb_engine_password.arn)
      },
      {
        name = "RECOMMENDATION_STORE_PASSWORD"
        valueFrom = format(
          "%s:password::", aws_secretsmanager_secret.recommendationdb_engine_password.arn
        )
      },
      {
        name = "RECOMMEND_MOCK_PASSWORD"
        valueFrom = format(
          "%s:password::", aws_secretsmanager_secret.recommendationdb_txn_processor_password.arn
        )
      }
    ]
    # The packaged contract is served after Spring finishes initializing.
    healthCheck = {
      command     = ["CMD", "curl", "--fail", "--silent", "http://localhost:8082/openapi.yaml"]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 60
    }
    logConfiguration = {
      logDriver     = "awslogs"
      secretOptions = []
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.pricing.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "engine"
        "awslogs-create-group"  = "true"
      }
    }
  }])
}
resource "aws_ecs_service" "engine" {
  force_new_deployment               = true
  wait_for_steady_state              = true
  name                               = "pricing-engine-service"
  cluster                            = aws_ecs_cluster.pricing.id
  task_definition                    = aws_ecs_task_definition.engine.arn
  desired_count                      = var.engine_desired_count
  launch_type                        = "FARGATE"
  platform_version                   = "1.4.0"
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  enable_ecs_managed_tags            = true
  enable_execute_command             = false
  propagate_tags                     = "NONE"
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }
  network_configuration {
    subnets          = [aws_subnet.public["a"].id]
    security_groups  = [aws_security_group.engine.id]
    assign_public_ip = true
  }
  service_registries {
    registry_arn = aws_service_discovery_service.processing["engine"].arn
  }
  depends_on = [
    aws_secretsmanager_secret_version.backend_password,
    aws_secretsmanager_secret_version.account_password,
    aws_secretsmanager_secret_version.recommendation_password,
    aws_secretsmanager_secret_version.pricingdb_engine_password,
    aws_secretsmanager_secret_version.pricingdb_mock_server_password,
    aws_secretsmanager_secret_version.accountdb_engine_password,
    aws_secretsmanager_secret_version.recommendationdb_engine_password,
    aws_secretsmanager_secret_version.recommendationdb_txn_processor_password,
    aws_iam_role_policy.execution_secret,
    aws_iam_role_policy_attachment.execution_base,
    aws_route_table_association.public
  ]
}
