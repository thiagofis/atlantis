variable "length" {
  description = "Length of the random string"
  type        = number
  default     = 16
}

variable "special" {
  description = "Whether to include special characters"
  type        = bool
  default     = false
}
