variable "bucket_name" {
  description = "Globally unique name for the contracts bucket"
  type        = string
  default     = "ct-tf-contracts-eyoel-1234"
}

variable "stack_up" {
  description = "Turn on the parts that cost money per hour (NAT, Load Balancer, servers, database)"
  type        = bool
  default     = false
}

variable "run_on" {
  description = "Where the app runs: ec2 (Auto Scaling servers) or ecs (Fargate containers)"
  type        = string
  default     = "ec2"

  validation {
    condition     = contains(["ec2", "ecs"], var.run_on)
    error_message = "run_on must be either 'ec2' or 'ecs'"
  }
}