variable "region" {
  description = "AWS region."
  type        = string
  default     = "eu-west-1"
}

variable "bucket_name" {
  description = "Globally unique name of the state bucket."
  type        = string
  default     = "example-tfstate-123456789012"
}

variable "offline" {
  description = "Plan without any AWS API call (local gates only). Never true for a real apply."
  type        = bool
  default     = false
}
