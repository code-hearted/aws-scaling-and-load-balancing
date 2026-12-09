variable "region" {
  type        = string
  description = "AWS commercial region with two available zones."
  default     = "eu-west-2"
  validation {
    condition     = can(regex("^[a-z]{2}-[a-z]+-[0-9]+$", var.region))
    error_message = "Use a commercial AWS region such as eu-west-2."
  }
}
variable "client_cidr" {
  type        = string
  description = "Public IPv4 address of the operator running curl and the load test, in /32 notation."
  validation {
    condition     = can(cidrnetmask(var.client_cidr)) && endswith(var.client_cidr, "/32")
    error_message = "Provide one public IPv4 address in /32 notation."
  }
}
variable "create_ami_build_instance" {
  type        = bool
  default     = true
  description = "Create the temporary EC2 instance that builds the AMI."
}
variable "web_ami_id" {
  type        = string
  default     = null
  description = "Private AMI created by scripts/create-ami.sh. Setting it enables the serving tier."
  validation {
    condition     = var.web_ami_id == null || can(regex("^ami-[0-9a-f]{17}$", var.web_ami_id))
    error_message = "Use an EC2 AMI ID."
  }
}
locals {
  deploy_web_tier = var.web_ami_id != null
}
variable "enable_ssm" {
  type        = bool
  default     = false
  description = "Attach an SSM instance profile to the AMI build instance and web instances, and create the SSM interface endpoints the private instances need. The endpoints are billed hourly."
}
