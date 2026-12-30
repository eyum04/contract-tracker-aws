terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = "us-west-2"
}

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true

  tags = {
    Name    = "ct-tf-vpc"
    Project = "contract-tracker"
  }
}

resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "ct-tf-default-locked"
  }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "ct-tf-igw"
  }
}

locals {
  subnets = {
    "public-a" = { cidr = "10.0.1.0/24", az = "us-west-2a", tier = "public" }
    "public-b" = { cidr = "10.0.2.0/24", az = "us-west-2b", tier = "public" }
    "app-a"    = { cidr = "10.0.11.0/24", az = "us-west-2a", tier = "app" }
    "app-b"    = { cidr = "10.0.12.0/24", az = "us-west-2b", tier = "app" }
    "db-a"     = { cidr = "10.0.21.0/24", az = "us-west-2a", tier = "db" }
    "db-b"     = { cidr = "10.0.22.0/24", az = "us-west-2b", tier = "db" }
  }
}

resource "aws_subnet" "subnets" {
  for_each = local.subnets

  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  tags = {
    Name = "ct-tf-${each.key}"
  }
}

locals {
  tiers = ["public", "app", "db"]
}

resource "aws_route_table" "tiers" {
  for_each = toset(local.tiers)

  vpc_id = aws_vpc.main.id

  tags = {
    Name = "ct-tf-${each.key}-rt"
  }
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.tiers["public"].id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.igw.id
}
resource "aws_route_table_association" "subnets" {
  for_each = local.subnets

  subnet_id      = aws_subnet.subnets[each.key].id
  route_table_id = aws_route_table.tiers[each.value.tier].id
}

resource "aws_security_group" "alb" {
  name        = "ct-tf-alb-sg"
  description = "Load balancer: Http from the internet"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "ct-tf-alb-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  description       = "HTTP from the internet"
}
resource "aws_vpc_security_group_egress_rule" "alb_all_out" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Load balancer outbound, anywhere"
}

resource "aws_security_group" "app" {
  name        = "ct-tf-app-sg"
  description = "App servers: 8080 from the load balancer only"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "ct-tf-app-sg"
  }
}
resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.alb.id
  description                  = "8080 from the load balancer only"
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}
resource "aws_vpc_security_group_egress_rule" "app_all_out" {
  security_group_id = aws_security_group.app.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "App servers outbound, anywhere"
}

resource "aws_security_group" "db" {
  name        = "ct-tf-db-sg"
  description = "Database: 5432 from the app servers only"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "ct-tf-db-sg"
  }
}
resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = aws_security_group.app.id
  description                  = "5432 from the app servers only"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_s3_bucket" "contracts" {
  bucket = var.bucket_name

  tags = {
    Name = "ct-tf-contracts"
  }
}
resource "aws_s3_bucket_public_access_block" "contracts" {
  bucket = aws_s3_bucket.contracts.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_versioning" "contracts" {
  bucket = aws_s3_bucket.contracts.id

  versioning_configuration {
    status = "Enabled"
  }
}
resource "aws_s3_bucket_server_side_encryption_configuration" "contracts" {
  bucket = aws_s3_bucket.contracts.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "contracts" {
  bucket = aws_s3_bucket.contracts.id

  rule {
    id     = "clean-up-old-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 90
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.contracts]
}

resource "aws_s3_bucket_policy" "contracts" {
  bucket = aws_s3_bucket.contracts.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource = [
        aws_s3_bucket.contracts.arn,
        "${aws_s3_bucket.contracts.arn}/*"
      ]
      Condition = {
        Bool = { "aws:SecureTransport" = "false" }
      }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.contracts]
}

resource "aws_iam_role" "app" {
  name = "ct-tf-app-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "app_access" {
  name = "ct-tf-app-access"
  role = aws_iam_role.app.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Sid    = "ContractFiles"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:AbortMultipartUpload",
          "s3:ListMultipartUploadParts"
        ]
        Resource = "${aws_s3_bucket.contracts.arn}/contracts/*"
      }],
      var.stack_up ? [{
        Sid      = "ReadDatabaseSecret"
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = aws_db_instance.db[0].master_user_secret[0].secret_arn
      }] : []
    )
  })
}

resource "aws_iam_instance_profile" "app" {
  name = "ct-tf-app-profile"
  role = aws_iam_role.app.name
}

resource "aws_eip" "nat" {
  count  = var.stack_up ? 1 : 0
  domain = "vpc"

  tags = {
    Name = "ct-tf-nat-eip"
  }
}

resource "aws_nat_gateway" "a" {
  count         = var.stack_up ? 1 : 0
  allocation_id = aws_eip.nat[0].id
  subnet_id     = aws_subnet.subnets["public-a"].id

  tags = {
    Name = "ct-tf-nat-gateway"
  }

  depends_on = [aws_internet_gateway.igw]
}

resource "aws_route" "app_nat" {
  count                  = var.stack_up ? 1 : 0
  route_table_id         = aws_route_table.tiers["app"].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.a[0].id
}

resource "aws_lb_target_group" "app" {
  name                 = "ct-tf-tg"
  port                 = 8080
  protocol             = "HTTP"
  vpc_id               = aws_vpc.main.id
  deregistration_delay = 30


  health_check {
    path                = "/health"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
    matcher             = "200"
  }


  tags = {
    Name = "ct-tf-tg"
  }
}

resource "aws_lb" "app" {
  count              = var.stack_up ? 1 : 0
  name               = "ct-tf-alb"
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb.id]
  subnets = [
    aws_subnet.subnets["public-a"].id,
    aws_subnet.subnets["public-b"].id,
  ]

  tags = {
    Name = "ct-tf-alb"
  }
}

resource "aws_lb_listener" "http" {
  count             = var.stack_up ? 1 : 0
  load_balancer_arn = aws_lb.app[0].arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type             = "forward"
    target_group_arn = var.run_on == "ecs" ? aws_lb_target_group.ecs.arn : aws_lb_target_group.app.arn
  }
}

resource "aws_db_subnet_group" "db" {
  name = "ct-tf-db-subnet-group"
  subnet_ids = [
    aws_subnet.subnets["db-a"].id,
    aws_subnet.subnets["db-b"].id
  ]

  tags = {
    Name = "ct-tf-db-subnet-group"
  }
}

resource "aws_db_instance" "db" {
  count                       = var.stack_up ? 1 : 0
  identifier                  = "ct-tf-db"
  engine                      = "postgres"
  engine_version              = "16"
  instance_class              = "db.t4g.micro"
  allocated_storage           = "20"
  storage_type                = "gp3"
  storage_encrypted           = "true"
  db_name                     = "contracts"
  username                    = "postgres"
  copy_tags_to_snapshot       = true
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.db.name
  vpc_security_group_ids      = [aws_security_group.db.id]
  publicly_accessible         = false
  multi_az                    = false
  skip_final_snapshot         = true

  tags = {
    Name = "ct-tf-db"
  }
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_launch_template" "app" {
  count = var.stack_up ? 1 : 0

  name          = "ct-tf-app-lt"
  image_id      = data.aws_ssm_parameter.al2023.value
  instance_type = "t3.micro"

  vpc_security_group_ids = [aws_security_group.app.id]

  iam_instance_profile {
    name = aws_iam_instance_profile.app.name
  }

  user_data = base64encode(templatefile("${path.module}/user_data.sh.tpl", {
    bucket_name = aws_s3_bucket.contracts.bucket
    secret_arn  = aws_db_instance.db[0].master_user_secret[0].secret_arn
    db_endpoint = aws_db_instance.db[0].address
  }))

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }
}

resource "aws_autoscaling_group" "app" {
  count            = var.stack_up ? 1 : 0
  name             = "ct-tf-asg"
  min_size         = var.run_on == "ec2" ? 2 : 0
  max_size         = var.run_on == "ec2" ? 4 : 0
  desired_capacity = var.run_on == "ec2" ? 2 : 0
  vpc_zone_identifier = [
    aws_subnet.subnets["app-a"].id,
    aws_subnet.subnets["app-b"].id
  ]

  target_group_arns         = [aws_lb_target_group.app.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 300

  launch_template {
    id      = aws_launch_template.app[0].id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "ct-tf-asg"
    propagate_at_launch = true
  }

  depends_on = [aws_route.app_nat]
}

resource "aws_autoscaling_policy" "cpu" {
  count                  = var.stack_up ? 1 : 0
  name                   = "ct-tf-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.app[0].name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 50
  }
}

output "app_url" {
  description = "Address of the app, printed when the stack is up"
  value       = var.stack_up ? "http://${aws_lb.app[0].dns_name}" : "stack is off"
}


resource "aws_ecr_repository" "app" {
  name                 = "ct-tf-app"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true

  encryption_configuration {
    encryption_type = "KMS"
  }

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name = "ct-tf-app"
  }
}


resource "aws_iam_role" "ecs_task" {
  name = "ct-tf-ecs-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}


resource "aws_iam_role" "ecs_execution" {
  name = "ct-tf-ecs-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution" {
  role       = aws_iam_role.ecs_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "ecs_task_access" {
  name = "ct-tf-ecs-task-access"
  role = aws_iam_role.ecs_task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Sid    = "ContractFiles"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:AbortMultipartUpload",
          "s3:ListMultipartUploadParts"
        ]
        Resource = "${aws_s3_bucket.contracts.arn}/contracts/*"
      }],
      var.stack_up ? [{
        Sid      = "ReadDatabaseSecret"
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = aws_db_instance.db[0].master_user_secret[0].secret_arn
      }] : []
    )
  })
}

resource "aws_ecs_cluster" "app" {
  name = "ct-tf-cluster"
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/ecs/ct-tf-app"
  retention_in_days = 7
}

resource "aws_ecs_task_definition" "app" {
  count                    = var.stack_up ? 1 : 0
  family                   = "ct-tf-app"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "256"
  memory                   = "512"

  execution_role_arn = aws_iam_role.ecs_execution.arn
  task_role_arn      = aws_iam_role.ecs_task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name      = "app"
    image     = "${aws_ecr_repository.app.repository_url}:v1"
    essential = true
    portMappings = [{
      containerPort = 8080
      protocol      = "tcp"
    }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.app.name
        awslogs-region        = "us-west-2"
        awslogs-stream-prefix = "app"
      }
    }
    environment = [
      {
        name  = "BUCKET_NAME"
        value = aws_s3_bucket.contracts.bucket
      },
      {
        name  = "DB_SECRET_ID"
        value = aws_db_instance.db[0].master_user_secret[0].secret_arn
      },
      {
        name  = "DB_HOST"
        value = aws_db_instance.db[0].address
      }
    ]
  }])
}

resource "aws_lb_target_group" "ecs" {
  name                 = "ct-tf-ecs-tg"
  port                 = 8080
  protocol             = "HTTP"
  vpc_id               = aws_vpc.main.id
  target_type          = "ip"
  deregistration_delay = 30

  health_check {
    path                = "/health"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
    matcher             = "200"
  }
}


resource "aws_ecs_service" "app" {
  count = var.stack_up && var.run_on == "ecs" ? 1 : 0

  name            = "ct-tf-service"
  cluster         = aws_ecs_cluster.app.id
  task_definition = aws_ecs_task_definition.app[0].arn
  desired_count   = 2
  launch_type     = "FARGATE"

  health_check_grace_period_seconds = 60

  network_configuration {
    subnets          = [aws_subnet.subnets["app-a"].id, aws_subnet.subnets["app-b"].id]
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.ecs.arn
    container_name   = "app"
    container_port   = 8080
  }

  depends_on = [aws_lb_listener.http]
}