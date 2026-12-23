variable "suffix" {
  description = "8 hex characters that make the storage account names globally unique: scripts/bootstrap.sh takes them from a hash of the subscription id, so the names are the same on every run and reveal nothing."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{8}$", var.suffix))
    error_message = "suffix is 8 lower-case hex characters."
  }
}

variable "location" {
  description = "Azure region of everything. Sweden Central: Italy North, the first choice, does not offer the v5 sizes to this subscription (preflight of 2026-12-23)."
  type        = string
  default     = "swedencentral"
}

variable "github_repository" {
  # Repositories created after 2026-07-15 carry the owner's and the
  # repository's numeric ids in the sub claim, so that a deleted and re-created
  # name is not trusted. Both ids are public (gh api repos/OWNER/NAME).
  description = "owner@owner_id/name@repository_id, exactly as GitHub writes it in the OIDC token's sub claim (Entra compares it case-sensitively)."
  type        = string
  default     = "MicheleCampi@215741962/aks-llm-inference-platform@1508710204"

  validation {
    condition     = can(regex("^[^/@]+@[0-9]+/[^/@]+@[0-9]+$", var.github_repository))
    error_message = "Use owner@owner_id/name@repository_id."
  }
}

variable "budget_amount" {
  description = "Monthly budget of the session resource group, in the billing currency of the account. An alert, not a stop: the stop is the free account's spending limit, and the session's own rules."
  type        = number
  default     = 5
}

variable "budget_start" {
  description = "First day of the budget, the first of the current month in UTC (scripts/bootstrap.sh sets it; Azure refuses a budget starting in a past month)."
  type        = string

  validation {
    condition     = can(regex("^20[0-9]{2}-[01][0-9]-01T00:00:00Z$", var.budget_start))
    error_message = "budget_start is the first of a month, e.g. 2026-12-01T00:00:00Z."
  }
}

variable "enable_budget" {
  description = "false only if the subscription's offer refuses Cost Management budgets."
  type        = bool
  default     = true
}
