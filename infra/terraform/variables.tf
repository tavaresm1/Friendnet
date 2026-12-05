variable "aws_region" {
  description = "Region the hub lives in."
  type        = string
  default     = "us-east-1"
}

variable "instance_type" {
  description = <<-EOT
    Hub instance type. History: started as t4g.micro (1 GiB) and the Pangolin
    container was OOM-killed on 2026-12-04, taking the hub down for 17 hours.
    Do not go below t4g.small (2 GiB). If Postgres is ever colocated on the hub
    (see db_backend) move to t4g.medium (4 GiB).
  EOT
  type        = string
  default     = "t4g.small"
}

variable "ami_id" {
  description = <<-EOT
    Ubuntu 24.04 arm64. Pinned deliberately: changing this REPLACES the
    instance, and the hub holds the Pangolin SQLite DB and Let's Encrypt certs.
    Rebuild procedure is in ../../docs/RUNBOOK.md - restore state from the
    backup bucket afterwards.
  EOT
  type        = string
  default     = "ami-04766a25e3caffdc1"
}

variable "key_name" {
  description = "Existing EC2 key pair (ed25519). Private half lives on the Hermes VM at ~/.ssh/hermes_to_friendnet_hub."
  type        = string
  default     = "friendnet-hub"
}

variable "vpc_id" {
  description = "Default VPC in us-east-1."
  type        = string
  default     = "vpc-3a4f955f"
}

variable "subnet_id" {
  description = "Default public subnet, us-east-1a."
  type        = string
  default     = "subnet-01c33976"
}

variable "root_volume_size" {
  description = "Root EBS size in GiB."
  type        = number
  default     = 20
}

variable "hub_fqdn" {
  description = "Public hostname. DNS is hosted at IONOS and is NOT managed by Terraform - the A record must point at the EIP by hand."
  type        = string
  default     = "hub.tavaresm.com"
}

variable "backup_bucket_name" {
  description = "S3 bucket for age-encrypted Pangolin state backups. Account id suffix keeps it globally unique."
  type        = string
  default     = "friendnet-hub-backups-388285581905"
}

variable "backup_retention_days" {
  description = "Days to keep encrypted backups before expiry."
  type        = number
  default     = 90
}

variable "alert_topic_arn" {
  description = "Existing SNS topic (already subscribed to tavaresm1@gmail.com) reused from the mon-aws alarms."
  type        = string
  default     = "arn:aws:sns:us-east-1:388285581905:mon-node-AlertTopic-F6M9ZSoAcWWl"
}

variable "db_backend" {
  description = <<-EOT
    Which database Pangolin uses. "sqlite" is what is deployed today.
    Pangolin's own docs class SQLite as development/CI only, so "postgres" is
    the eventual target - see IDEAS.md 3.4. Consumed by the Ansible side via
    the generated inventory, not by Terraform itself.
  EOT
  type        = string
  default     = "sqlite"

  validation {
    condition     = contains(["sqlite", "postgres"], var.db_backend)
    error_message = "db_backend must be sqlite or postgres."
  }
}

variable "tags" {
  description = "Tags applied to taggable resources. Matches what is live so import is a no-op."
  type        = map(string)
  default = {
    Name    = "friendnet-hub"
    Project = "Friendnet"
  }
}
