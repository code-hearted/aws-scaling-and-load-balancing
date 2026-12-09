terraform {
  required_version = ">= 1.9.0, < 2.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}
provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "sc-lb", Environment = "demo", ManagedBy = "Terraform" }
  }
}
