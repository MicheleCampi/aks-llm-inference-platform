variable "session" {
  description = "Cost session id (platform-notes BUDGET, Azure section), tagged on every resource. Z-000 is reserved for tests and pull requests and refused by apply.yml."
  type        = string

  validation {
    condition     = can(regex("^Z-[0-9]{3}$", var.session))
    error_message = "session must look like Z-001."
  }
}

variable "resource_group_name" {
  description = "The session resource group, created empty by bootstrap/. The CI identity is Contributor on this group only."
  type        = string
  default     = "rg-aks-llm-session"
}

variable "location" {
  description = "Region of the cluster, read at its creation only. Chosen at dispatch because AKS can refuse new clusters in a busy region (AKSCapacityHeavyUsage), non-enterprise subscriptions first. European regions only."
  type        = string
  default     = "spaincentral"

  validation {
    condition = contains([
      "francecentral", "germanywestcentral", "italynorth", "northeurope", "norwayeast",
      "polandcentral", "spaincentral", "swedencentral", "switzerlandnorth", "westeurope",
    ], var.location)
    error_message = "location is a European region of the list in variables.tf."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes minor version of the control plane and of both node pools. A minor alias: AKS picks its latest GA patch. Moved by a release tag, never by hand (v0.3.1 = 1.36, v0.4.1 = 1.37: that move is the in-place upgrade of the session)."
  type        = string
  default     = "1.36"

  validation {
    condition     = can(regex("^1\\.[0-9]{2}$", var.kubernetes_version))
    error_message = "kubernetes_version is a minor version such as 1.36."
  }
}

variable "models_storage_account_id" {
  description = "Resource id of the models storage account (bootstrap/ output models_storage_account_id), from a repository secret: it holds the subscription id."
  type        = string

  validation {
    condition     = can(regex("^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.Storage/storageAccounts/[a-z0-9]{3,24}$", var.models_storage_account_id))
    error_message = "models_storage_account_id must be a storage account resource id."
  }
}

variable "models_container" {
  description = "Blob container holding the weights (bootstrap/)."
  type        = string
  default     = "models"
}

variable "models_service_account" {
  description = "The model's Kubernetes ServiceAccount, namespace/name. Only this account can exchange its token for the model reader identity (federated credential subject)."
  type        = string
  default     = "inference-test/qwen-model-reader"

  validation {
    # The same refusal as eks modules/eks/models.tf: binding the reader to
    # "default" would give every pod in the namespace (the probe included)
    # the weights.
    condition     = can(regex("^[a-z0-9-]+/[a-z0-9-]+$", var.models_service_account)) && split("/", var.models_service_account)[1] != "default"
    error_message = "models_service_account is namespace/name and must not be the namespace's default account."
  }
}

variable "system_vm_size" {
  description = "Size of the one node, read at the cluster's creation only: 2 vCPU for a free trial's quota, 16 GB for two 6 Gi replicas (ADR 0004). Chosen at dispatch, like the region: a subscription is not offered every size everywhere. x86 only (the vLLM image)."
  type        = string
  default     = "Standard_E2s_v5"

  validation {
    condition     = can(regex("^Standard_E2(a|d)*s?_v[3-7]$", var.system_vm_size))
    error_message = "system_vm_size is an x86 E2 size (2 vCPU, 16 GB), e.g. Standard_E2s_v5 or Standard_E2as_v5."
  }
}

variable "system_zone" {
  description = "Availability zone of the node, read at the cluster's creation only. \"none\": Azure places it, for a region without zones or with some closed to the subscription."
  type        = string
  default     = "1"

  validation {
    condition     = contains(["1", "2", "3", "none"], var.system_zone)
    error_message = "system_zone is \"1\", \"2\", \"3\" or \"none\"."
  }
}

variable "model_vm_size" {
  description = "Model pool VM size, when there is a model pool. One vLLM CPU replica (1 CPU, 6 Gi, as on EKS m7i-flex.large) per node."
  type        = string
  default     = "Standard_D2s_v5"
}

variable "model_node_count" {
  description = "Model pool nodes. 0 (default): no model pool, one untainted node runs the platform and the model, peak 4 vCPU during the upgrade (ADR 0004). 2: the layout of the EKS test, one replica per zone, peak 8 vCPU (ADR 0001)."
  type        = number
  default     = 0

  validation {
    condition     = contains([0, 2], var.model_node_count)
    error_message = "model_node_count is 0 (one-node session) or 2 (one replica per zone)."
  }
}

variable "model_pool_max_surge" {
  description = "Extra nodes the model pool adds during its upgrade. \"1\" (default) needs 2 more vCPU of quota at the peak; with \"0\", set model_pool_max_unavailable to \"1\" (the pool upgrades one node in place, the replica on it waits)."
  type        = string
  default     = "1"
}

variable "model_pool_max_unavailable" {
  description = "Model pool nodes cordoned at once with no surge (AKS maxUnavailable). Only for a subscription without quota for a surge node; not allowed on a system pool."
  type        = string
  default     = "0"

  validation {
    condition     = contains(["0", "1"], var.model_pool_max_unavailable)
    error_message = "model_pool_max_unavailable is \"0\" or \"1\"."
  }
}

variable "zones" {
  description = "Availability zones of the model pool. Two replicas, one per zone, as on EKS (eu-west-1a/b)."
  type        = list(string)
  default     = ["1", "2"]
}
