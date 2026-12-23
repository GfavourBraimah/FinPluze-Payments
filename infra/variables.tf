variable "region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "eu-west-1"
}

variable "instance_type" {
  description = "EC2 instance type (must be x86_64)"
  type        = string
  default     = "t3.micro"
}

variable "public_key_path" {
  description = "Public half of the SSH key used to reach the server"
  type        = string
  default     = "~/.ssh/finpulze_deploy.pub"
}

variable "ssh_allowed_cidr" {
  description = "Who may reach port 22. Open by default because GitHub's runners have no fixed IP; login is by key only."
  type        = string
  default     = "0.0.0.0/0"
}

variable "backup_retention_days" {
  description = "Days to keep database backups in S3"
  type        = number
  default     = 30
}
