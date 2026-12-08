# FriendNet hub - AWS infrastructure
#
# IMPORTANT: every resource in this file except the S3 bucket, its settings, the
# inline backup policy and the CloudWatch alarms ALREADY EXISTS and is serving
# live traffic. Run ./import.sh once to adopt them, then confirm
# `terraform plan` reports no changes before you ever apply.

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------
# Networking / access  (EXISTING - imported)
# ---------------------------------------------------------------------------

resource "aws_security_group" "hub" {
  name        = "friendnet-hub-sg"
  description = "Friendnet hub - locked down, Tailscale only"
  vpc_id      = var.vpc_id

  # NOTE: there is deliberately NO inbound SSH rule. Administrative access is
  # over Tailscale only. If Tailscale on the box dies, the instance is
  # unreachable - that is the accepted tradeoff, with SSM as the fallback.

  ingress {
    description = "Pangolin HTTP / ACME challenge"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Pangolin dashboard/proxy"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Gerbil WireGuard"
    from_port   = 51820
    to_port     = 51820
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Gerbil WireGuard clients"
    from_port   = 21820
    to_port     = 21820
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "friendnet-hub-sg", Project = "Friendnet" }
}

# ---------------------------------------------------------------------------
# IAM  (role/profile/attachment EXISTING - imported; backup policy is NEW)
# ---------------------------------------------------------------------------

resource "aws_iam_role" "hub" {
  name = "EC2-SSM-FriendnetHub"
  path = "/"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.hub.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "hub" {
  name = "EC2-SSM-FriendnetHub-Profile"
  role = aws_iam_role.hub.name
}

# NEW: least-privilege write access for the nightly backup.
# Write and list only - deliberately no s3:GetObject and no s3:DeleteObject, so
# a compromised hub can neither read back nor destroy earlier backups.
resource "aws_iam_role_policy" "backup_write" {
  name = "friendnet-hub-backup-write"
  role = aws_iam_role.hub.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "PutBackupObjects"
        Effect   = "Allow"
        Action   = ["s3:PutObject"]
        Resource = "${aws_s3_bucket.backups.arn}/*"
      },
      {
        Sid      = "ListOwnBucket"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.backups.arn
      }
    ]
  })
}

# ---------------------------------------------------------------------------
# Compute  (EXISTING - imported)
# ---------------------------------------------------------------------------

resource "aws_instance" "hub" {
  ami                    = var.ami_id
  instance_type          = var.instance_type
  key_name               = var.key_name
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.hub.id]
  iam_instance_profile   = aws_iam_instance_profile.hub.name
  ebs_optimized          = false
  monitoring             = false

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required" # IMDSv2 only
  }

  root_block_device {
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    iops                  = 3000
    throughput            = 125
    encrypted             = false
    delete_on_termination = true
  }

  # Minimal bootstrap only. Everything else is Ansible's job (infra/ansible).
  # Applies to NEW instances; ignored for the imported one, see lifecycle.
  user_data = <<-EOT
    #!/usr/bin/env bash
    set -Eeuo pipefail
    apt-get update -y
    apt-get install -y ca-certificates curl gnupg
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    echo "deb [arch=arm64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
      > /etc/apt/sources.list.d/docker.list
    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
    curl -fsSL https://tailscale.com/install.sh | sh
    # Tailscale still needs `tailscale up` with an auth key - done by hand or by
    # Ansible, never baked into user_data.
  EOT

  tags = var.tags

  lifecycle {
    # The hub holds the Pangolin SQLite DB, the Gerbil WireGuard key and the
    # Let's Encrypt certs. Losing it to an accidental replace is expensive, so
    # destruction is blocked and the attributes that would force a replace are
    # ignored. To rebuild intentionally: comment out this block, confirm you
    # have a restorable backup in the bucket, then apply.
    prevent_destroy = true
    ignore_changes  = [ami, user_data, user_data_base64]
  }
}

resource "aws_eip" "hub" {
  domain   = "vpc"
  instance = aws_instance.hub.id

  # Name matches what is already live so import is not a rename.
  tags = { Name = "friendnet-hub", Project = "Friendnet" }

  lifecycle {
    # Releasing this EIP would change the public IP and break the IONOS A
    # record for hub.tavaresm.com, plus every friend's Newt endpoint.
    prevent_destroy = true
  }
}

# ---------------------------------------------------------------------------
# Backups  (NEW)
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "backups" {
  bucket = var.backup_bucket_name
  tags   = { Name = var.backup_bucket_name, Project = "Friendnet" }
}

resource "aws_s3_bucket_public_access_block" "backups" {
  bucket                  = aws_s3_bucket.backups.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "backups" {
  bucket = aws_s3_bucket.backups.id
  versioning_configuration {
    # Versioning means a buggy or malicious overwrite cannot silently replace a
    # good backup with a bad one.
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
  # Belt and braces only. The real protection is that objects are already
  # age-encrypted on the hub before upload, and the hub does not hold the
  # private key, so AWS never sees plaintext either.
}

resource "aws_s3_bucket_lifecycle_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id

  rule {
    id     = "expire-old-backups"
    status = "Enabled"
    filter {}

    expiration {
      days = var.backup_retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# ---------------------------------------------------------------------------
# Alarms  (NEW)
# ---------------------------------------------------------------------------
# These exist because on 2026-12-04 the hub was dead for 17 hours and nothing
# said so. Mirrors the mon-aws alarm settings, same SNS topic, same email.

resource "aws_cloudwatch_metric_alarm" "instance_status" {
  alarm_name          = "friendnet-hub-instance-status-failed"
  alarm_description   = "friendnet-hub EC2 instance status check failing (OS level). This is what fired silently during the 2026-12-04 OOM outage."
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_Instance"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  dimensions          = { InstanceId = aws_instance.hub.id }
  alarm_actions       = [var.alert_topic_arn]
  ok_actions          = [var.alert_topic_arn]
  tags                = { Project = "Friendnet" }
}

resource "aws_cloudwatch_metric_alarm" "system_status" {
  alarm_name          = "friendnet-hub-system-status-failed"
  alarm_description   = "friendnet-hub EC2 system status check failing (AWS host level)."
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_System"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  dimensions          = { InstanceId = aws_instance.hub.id }
  alarm_actions       = [var.alert_topic_arn]
  ok_actions          = [var.alert_topic_arn]
  tags                = { Project = "Friendnet" }
}

# Catches "instance is up but the stack stopped serving" - the case the status
# checks miss entirely. NetworkOut went to exactly 0 for 16 hours on 2026-12-04.
resource "aws_cloudwatch_metric_alarm" "network_silent" {
  alarm_name          = "friendnet-hub-network-silent"
  alarm_description   = "friendnet-hub sent almost no network traffic for 15 minutes - the stack is probably not serving even if the instance looks healthy."
  namespace           = "AWS/EC2"
  metric_name         = "NetworkOut"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 3
  threshold           = 10000
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  dimensions          = { InstanceId = aws_instance.hub.id }
  alarm_actions       = [var.alert_topic_arn]
  ok_actions          = [var.alert_topic_arn]
  tags                = { Project = "Friendnet" }
}

# ---------------------------------------------------------------------------
# Traffic visibility (NEW, 2026-12-08)
# ---------------------------------------------------------------------------
# The hub's EIP is internet-facing (80/443 open to 0.0.0.0/0) and until now
# nothing recorded what hit it. Two layers: network-level (Flow Logs, who/
# what port/accept-reject, no payload) and account-level threat detection
# (GuardDuty). App-level (Traefik access log) and active IPS (CrowdSec) are
# handled by Ansible, not Terraform - see infra/ansible/roles/pangolin and
# roles/crowdsec.

resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/friendnet/vpc-flow-logs"
  retention_in_days = 30
  tags              = { Project = "Friendnet" }
}

resource "aws_iam_role" "flow_logs" {
  name = "friendnet-hub-flow-logs"
  path = "/"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "flow_logs" {
  name = "friendnet-hub-flow-logs-delivery"
  role = aws_iam_role.flow_logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "DeliverFlowLogs"
      Effect = "Allow"
      Action = [
        "logs:CreateLogGroup",
        "logs:CreateLogStream",
        "logs:PutLogEvents",
        "logs:DescribeLogGroups",
        "logs:DescribeLogStreams"
      ]
      Resource = "${aws_cloudwatch_log_group.flow_logs.arn}:*"
    }]
  })
}

# Scoped to the hub's own ENI, not the whole VPC/subnet - this is a
# single-purpose hub, not shared infra.
resource "aws_flow_log" "hub" {
  eni_id                   = aws_instance.hub.primary_network_interface_id
  traffic_type             = "ALL"
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.flow_logs.arn
  iam_role_arn             = aws_iam_role.flow_logs.arn
  max_aggregation_interval = 60

  tags = { Name = "friendnet-hub-flow-log", Project = "Friendnet" }
}

# ---------------------------------------------------------------------------
# GuardDuty (NEW, 2026-12-08)
# ---------------------------------------------------------------------------
# Account/region-level threat detection. There was no detector at all before
# this - analyzes VPC Flow Logs + DNS query logs for the account, so it covers
# the hub automatically once the detector exists, no per-resource wiring.

resource "aws_guardduty_detector" "main" {
  enable                       = true
  finding_publishing_frequency = "FIFTEEN_MINUTES"

  tags = { Project = "Friendnet" }
}

