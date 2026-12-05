output "instance_id" {
  description = "Hub EC2 instance id."
  value       = aws_instance.hub.id
}

output "public_ip" {
  description = "Elastic IP. The IONOS A record for hub.tavaresm.com must match this."
  value       = aws_eip.hub.public_ip
}

output "hub_fqdn" {
  value = var.hub_fqdn
}

output "backup_bucket" {
  description = "Where age-encrypted Pangolin state lands nightly."
  value       = aws_s3_bucket.backups.id
}

output "iam_role_name" {
  value = aws_iam_role.hub.name
}

output "dns_reminder" {
  description = "Terraform does not manage DNS - IONOS is outside AWS."
  value       = "Verify ${var.hub_fqdn} A -> ${aws_eip.hub.public_ip} at IONOS after any EIP change."
}
