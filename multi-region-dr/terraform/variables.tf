variable "account_id" {
  description = "Account svp-stg (12 digits), set in the command from the terminal variable: TF_VAR_account_id=$SVP_AWS_STG_ACCOUNT_ID. Both providers refuse any other account."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be the 12 digits of an AWS account id."
  }
}

variable "password_version" {
  description = "Version of the database master password. Raising it writes a new random password into the primary instance and into the secret; a client that read the old one reads the secret again."
  type        = number
  default     = 1

  validation {
    condition     = var.password_version >= 1 && floor(var.password_version) == var.password_version
    error_message = "password_version must be a whole number of at least 1."
  }
}

variable "db_instance_class" {
  description = "Class of the primary and of its replica; the drill restores, and the failback builds, with the replica's class. Change it only when the API of a Region does not offer db.t4g.micro with the engine version (checked in the README before the session): db.t4g.small."
  type        = string
  default     = "db.t4g.micro"
}

variable "db_engine_major_version" {
  description = "Major version of PostgreSQL of the primary; the replica follows it. Change it only when the API of a Region does not offer 17 for the class (checked in the README before the session): 16."
  type        = string
  default     = "17"
}

variable "primary_bastion_zone" {
  description = "Availability zone of the bastion in ap-southeast-1, set only when the first zone by name does not offer t4g.micro (checked in the README before the session); null keeps that first zone."
  type        = string
  default     = null
}

variable "dr_bastion_zone" {
  description = "Availability zone of the bastion in us-east-1, set only when the first zone by name does not offer t4g.micro (checked in the README before the session); null keeps that first zone."
  type        = string
  default     = null
}
