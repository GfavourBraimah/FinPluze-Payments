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
  region = var.region

  default_tags {
    tags = {
      Project   = "finpulze-payments"
      ManagedBy = "Terraform"
    }
  }
}

# --- Network ---

resource "aws_vpc" "main_network" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "dev-environment"
  }
}

# Only pick a zone that offers the chosen instance type
data "aws_ec2_instance_type_offerings" "available" {
  location_type = "availability-zone"

  filter {
    name   = "instance-type"
    values = [var.instance_type]
  }
}

resource "aws_subnet" "public" {
  vpc_id            = aws_vpc.main_network.id
  cidr_block        = "10.0.1.0/24"
  availability_zone = sort(data.aws_ec2_instance_type_offerings.available.locations)[0]

  tags = {
    Name = "finpulze-public"
  }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main_network.id

  tags = {
    Name = "finpulze-igw"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main_network.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "finpulze-public"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# --- Firewall: only 22, 80 and 443. Ports 8000 and 5432 stay closed. ---

resource "aws_security_group" "web" {
  name        = "finpulze-web"
  description = "SSH, HTTP and HTTPS only"
  vpc_id      = aws_vpc.main_network.id
}

resource "aws_vpc_security_group_ingress_rule" "web" {
  for_each = {
    ssh   = { port = 22, cidr = var.ssh_allowed_cidr }
    http  = { port = 80, cidr = "0.0.0.0/0" }
    https = { port = 443, cidr = "0.0.0.0/0" }
  }

  security_group_id = aws_security_group.web.id
  description       = each.key
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.web.id
  description       = "Outbound for updates, image pulls, Certbot and S3"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# --- Backups bucket ---

resource "aws_s3_bucket" "backups" {
  bucket_prefix = "finpulze-backups-"
}

resource "aws_s3_bucket_public_access_block" "backups" {
  bucket                  = aws_s3_bucket.backups.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id

  rule {
    id     = "expire-old-backups"
    status = "Enabled"

    filter {
      prefix = "backups/"
    }

    expiration {
      days = var.backup_retention_days
    }
  }
}

# --- IAM: the server can upload and read backups, but not delete them ---

data "aws_iam_policy_document" "assume_ec2" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "backups" {
  statement {
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${aws_s3_bucket.backups.arn}/backups/*"]
  }
}

resource "aws_iam_role" "server" {
  name               = "finpulze-server"
  assume_role_policy = data.aws_iam_policy_document.assume_ec2.json
}

resource "aws_iam_role_policy" "backups" {
  name   = "finpulze-backups"
  role   = aws_iam_role.server.id
  policy = data.aws_iam_policy_document.backups.json
}

resource "aws_iam_instance_profile" "server" {
  name = "finpulze-server"
  role = aws_iam_role.server.name
}

# --- Server ---

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_key_pair" "deploy" {
  key_name   = "finpulze-deploy"
  public_key = file(pathexpand(var.public_key_path))
}

resource "aws_instance" "server" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.web.id]
  key_name               = aws_key_pair.deploy.key_name
  iam_instance_profile   = aws_iam_instance_profile.server.name
  user_data              = file("${path.module}/user_data.sh")

  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
  }

  # IMDSv2 only; a hop limit of 1 keeps containers from using the server's AWS role
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  # The database lives on this server: never replace it just because
  # a newer Ubuntu image came out or the first-boot script was edited.
  lifecycle {
    ignore_changes = [ami, user_data]
  }

  tags = {
    Name = "finpulze-server"
  }

  depends_on = [aws_route_table_association.public]
}

# A fixed address, so the DuckDNS record survives server restarts
resource "aws_eip" "server" {
  domain   = "vpc"
  instance = aws_instance.server.id

  tags = {
    Name = "finpulze-server"
  }

  depends_on = [aws_internet_gateway.main]
}

# --- Monitoring ---

resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "finpulze-cpu-above-80"
  alarm_description   = "Average EC2 CPU above 80% for 10 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  comparison_operator = "GreaterThanThreshold"
  threshold           = 80
  period              = 300
  evaluation_periods  = 2

  dimensions = {
    InstanceId = aws_instance.server.id
  }
}

# --- Outputs ---

output "public_ip" {
  description = "Use for DuckDNS and the EC2_HOST GitHub secret"
  value       = aws_eip.server.public_ip
}

output "backup_bucket" {
  description = "Use for BACKUP_BUCKET in the server's .env"
  value       = aws_s3_bucket.backups.bucket
}
