terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.40"
    }
  }

  # Local state by default. See README.md for the S3 backend option once the
  # backup bucket exists and you want state shared between tav-control and the
  # Hermes VM.
}

provider "aws" {
  region = var.aws_region
}
