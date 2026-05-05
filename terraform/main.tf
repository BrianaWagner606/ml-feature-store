locals {
  account_id = data.aws_caller_identity.current.account_id
  prefix     = "${var.project_name}-${var.environment}"
  azs        = slice(data.aws_availability_zones.available.names, 0, 2)
}

# ── VPC ──────────────────────────────────────────────────────────────────────

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags = { Name = "${local.prefix}-vpc" }
}
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${local.prefix}-igw" }
}
resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet("10.0.0.0/16", 8, count.index)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = true
  tags = { Name = "${local.prefix}-public-${count.index}" }
}
resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet("10.0.0.0/16", 8, count.index + 10)
  availability_zone = local.azs[count.index]
  tags = { Name = "${local.prefix}-private-${count.index}" }
}
resource "aws_eip" "nat" { domain = "vpc" }
resource "aws_nat_gateway" "ngw" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id
  tags          = { Name = "${local.prefix}-nat" }
  depends_on    = [aws_internet_gateway.igw]
}
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route { cidr_block = "0.0.0.0/0"; gateway_id = aws_internet_gateway.igw.id }
}
resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  route { cidr_block = "0.0.0.0/0"; nat_gateway_id = aws_nat_gateway.ngw.id }
}
resource "aws_route_table_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# ── S3 ───────────────────────────────────────────────────────────────────────

resource "aws_s3_bucket" "data" {
  bucket        = "${local.prefix}-data-${local.account_id}"
  force_destroy = true
  tags          = { Project = var.project_name; Environment = var.environment }
}
resource "aws_s3_bucket_versioning" "data" {
  bucket = aws_s3_bucket.data.id
  versioning_configuration { status = "Enabled" }
}
resource "aws_s3_bucket_public_access_block" "data" {
  bucket                  = aws_s3_bucket.data.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Glue scripts bucket
resource "aws_s3_bucket" "glue_scripts" {
  bucket        = "${local.prefix}-glue-${local.account_id}"
  force_destroy = true
}
resource "aws_s3_bucket_public_access_block" "glue_scripts" {
  bucket                  = aws_s3_bucket.glue_scripts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Upload Glue scripts to S3
resource "aws_s3_object" "profile_etl" {
  bucket = aws_s3_bucket.glue_scripts.id
  key    = "scripts/customer_profile_etl.py"
  source = "${path.root}/../glue/customer_profile_etl.py"
  etag   = filemd5("${path.root}/../glue/customer_profile_etl.py")
}
resource "aws_s3_object" "activity_etl" {
  bucket = aws_s3_bucket.glue_scripts.id
  key    = "scripts/customer_activity_etl.py"
  source = "${path.root}/../glue/customer_activity_etl.py"
  etag   = filemd5("${path.root}/../glue/customer_activity_etl.py")
}

# ── IAM — SageMaker / Glue execution role ────────────────────────────────────

resource "aws_iam_role" "execution" {
  name = "${local.prefix}-exec-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = ["sagemaker.amazonaws.com", "glue.amazonaws.com"] }
        Action    = "sts:AssumeRole"
      }
    ]
  })
}
resource "aws_iam_role_policy_attachment" "sm_full" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSageMakerFullAccess"
}
resource "aws_iam_role_policy_attachment" "glue_service" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole"
}
resource "aws_iam_role_policy" "s3_access" {
  name = "s3-data-access"
  role = aws_iam_role.execution.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:ListBucket"]
      Resource = [
        aws_s3_bucket.data.arn,
        "${aws_s3_bucket.data.arn}/*",
        aws_s3_bucket.glue_scripts.arn,
        "${aws_s3_bucket.glue_scripts.arn}/*",
      ]
    }]
  })
}

# ── IAM — ECS task role ───────────────────────────────────────────────────────

resource "aws_iam_role" "ecs_task" {
  name = "${local.prefix}-ecs-task-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}
resource "aws_iam_role_policy" "ecs_task_policy" {
  name = "feature-store-access"
  role = aws_iam_role.ecs_task.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["sagemaker:GetRecord","sagemaker:BatchGetRecord","sagemaker:PutRecord","sagemaker:ListFeatureGroups","sagemaker:DescribeFeatureGroup","sagemaker:IngestData"]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject","s3:PutObject","s3:ListBucket"]
        Resource = [aws_s3_bucket.data.arn, "${aws_s3_bucket.data.arn}/*"]
      }
    ]
  })
}
resource "aws_iam_role" "ecs_exec" {
  name = "${local.prefix}-ecs-exec-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}
resource "aws_iam_role_policy_attachment" "ecs_exec_policy" {
  role       = aws_iam_role.ecs_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# ── ECR ───────────────────────────────────────────────────────────────────────

resource "aws_ecr_repository" "app" {
  name                 = local.prefix
  image_tag_mutability = "MUTABLE"
  image_scanning_configuration { scan_on_push = true }
}

# ── Security Groups ───────────────────────────────────────────────────────────

resource "aws_security_group" "alb" {
  name   = "${local.prefix}-alb-sg"
  vpc_id = aws_vpc.main.id
  ingress { from_port = 80; to_port = 80; protocol = "tcp"; cidr_blocks = ["0.0.0.0/0"] }
  egress  { from_port = 0;  to_port = 0;  protocol = "-1"; cidr_blocks = ["0.0.0.0/0"] }
}
resource "aws_security_group" "ecs" {
  name   = "${local.prefix}-ecs-sg"
  vpc_id = aws_vpc.main.id
  ingress { from_port = 8080; to_port = 8080; protocol = "tcp"; security_groups = [aws_security_group.alb.id] }
  egress  { from_port = 0;    to_port = 0;    protocol = "-1"; cidr_blocks      = ["0.0.0.0/0"] }
}

# ── ALB ───────────────────────────────────────────────────────────────────────

resource "aws_lb" "main" {
  name               = "${local.prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id
}
resource "aws_lb_target_group" "app" {
  name        = "${local.prefix}-tg"
  port        = 8080
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "ip"
  health_check { path = "/health"; interval = 30; healthy_threshold = 2 }
}
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"
  default_action { type = "forward"; target_group_arn = aws_lb_target_group.app.arn }
}

# ── ECS ───────────────────────────────────────────────────────────────────────

resource "aws_ecs_cluster" "main" {
  name = local.prefix
  setting { name = "containerInsights"; value = "enabled" }
}
resource "aws_cloudwatch_log_group" "app" {
  name              = "/ecs/${local.prefix}"
  retention_in_days = 14
}
resource "aws_ecs_task_definition" "app" {
  family                   = local.prefix
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.ecs_exec.arn
  task_role_arn            = aws_iam_role.ecs_task.arn

  container_definitions = jsonencode([{
    name  = "feature-server"
    image = var.app_image != "" ? var.app_image : "${aws_ecr_repository.app.repository_url}:latest"
    portMappings = [{ containerPort = 8080 }]
    environment = [
      { name = "AWS_REGION";   value = var.aws_region },
      { name = "ENVIRONMENT";  value = var.environment },
      { name = "DATA_BUCKET";  value = aws_s3_bucket.data.id },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.app.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "ecs"
      }
    }
  }])
}
resource "aws_ecs_service" "app" {
  name            = local.prefix
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.app.arn
  desired_count   = 2
  launch_type     = "FARGATE"
  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.ecs.id]
    assign_public_ip = false
  }
  load_balancer {
    target_group_arn = aws_lb_target_group.app.arn
    container_name   = "feature-server"
    container_port   = 8080
  }
  depends_on = [aws_lb_listener.http]
}

# ── Glue ETL Jobs ─────────────────────────────────────────────────────────────

resource "aws_glue_job" "customer_profile" {
  name     = "${local.prefix}-customer-profile-etl"
  role_arn = aws_iam_role.execution.arn
  command {
    name            = "pythonshell"
    script_location = "s3://${aws_s3_bucket.glue_scripts.id}/scripts/customer_profile_etl.py"
    python_version  = "3.9"
  }
  default_arguments = {
    "--BUCKET"      = aws_s3_bucket.data.id
    "--ENVIRONMENT" = var.environment
    "--AWS_REGION"  = var.aws_region
    "--extra-py-files" = ""
    "--additional-python-modules" = "sagemaker,awswrangler"
  }
  max_capacity = 0.0625  # 1 DPU
  timeout      = 60
  depends_on   = [aws_s3_object.profile_etl]
}
resource "aws_glue_job" "customer_activity" {
  name     = "${local.prefix}-customer-activity-etl"
  role_arn = aws_iam_role.execution.arn
  command {
    name            = "pythonshell"
    script_location = "s3://${aws_s3_bucket.glue_scripts.id}/scripts/customer_activity_etl.py"
    python_version  = "3.9"
  }
  default_arguments = {
    "--BUCKET"      = aws_s3_bucket.data.id
    "--ENVIRONMENT" = var.environment
    "--AWS_REGION"  = var.aws_region
    "--additional-python-modules" = "sagemaker,awswrangler"
  }
  max_capacity = 0.0625
  timeout      = 60
  depends_on   = [aws_s3_object.activity_etl]
}

# ── Athena workgroup for offline store queries ────────────────────────────────

resource "aws_athena_workgroup" "feature_store" {
  name = "${local.prefix}-queries"
  configuration {
    result_configuration {
      output_location = "s3://${aws_s3_bucket.data.id}/athena-results/"
    }
  }
}
