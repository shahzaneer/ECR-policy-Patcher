variable "function_name" {
  description = "Name of the Lambda function"
  type        = string
  default     = "ecr-lifecycle-policy-applier"
}

variable "schedule_expression" {
  description = "EventBridge cron expression for the daily trigger"
  type        = string
  default     = "cron(0 0 * * ? *)"
}

variable "lambda_timeout" {
  description = "Lambda timeout in seconds"
  type        = number
  default     = 30
}

variable "lambda_memory" {
  description = "Lambda memory in MB"
  type        = number
  default     = 128
}

variable "tags" {
  description = "Tags applied to all resources"
  type        = map(string)
  default     = {}
}
