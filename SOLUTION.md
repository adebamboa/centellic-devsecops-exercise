# DevSecOps Technical Exercise — Solution

**Candidate:** Adebambo Ayileka  
**Role:** DevSecOps Engineer — Centellic  
**Date:** July 2026

---

## 1. Security Issues Found — Prioritised

### CRITICAL

| # | Issue | Location | Impact |
|---|-------|----------|--------|
| C1 | NSG allows all inbound and outbound traffic (`AllowAll*` rules) | `main.tf` — NSG | Full network exposure; any host can reach cluster nodes |
| C2 | AKS RBAC disabled (`role_based_access_control_enabled = false`) | `main.tf` — AKS | Anyone with kubeconfig has cluster-admin; no identity enforcement |
| C3 | AKS API server open to the internet (`authorized_ip_ranges = []`) | `main.tf` — AKS | Kubernetes API reachable from any IP globally |
| C4 | Sensitive values output in plaintext (`nonsensitive()`, `sensitive = false`) | `outputs.tf` | kubeconfig, SSH private key, passwords, storage key exposed in state and CI logs |
| C5 | Storage account: public access enabled, HTTP allowed, TLS 1.0, shared key auth | `main.tf` — Storage | Unauthenticated read of blobs; weak transport security; credential theft via key |
| C6 | Key Vault purge protection disabled, soft delete only 7 days | `main.tf` — KV | Keys can be permanently and immediately deleted; too short a recovery window |
| C7 | ACR admin account enabled; Contributor role granted to AKS kubelet identity | `main.tf` — ACR / RBAC | Static ACR credentials; kubelet has write access to entire registry and subscription resources |

### HIGH

| # | Issue | Location | Impact |
|---|-------|----------|--------|
| H1 | Key Vault using access policies instead of RBAC | `main.tf` — KV | Coarse-grained access; harder to audit; not aligned with Azure best practice |
| H2 | OIDC issuer and workload identity disabled | `main.tf` — AKS | Pods must use static credentials or service principal secrets instead of federated identity |
| H3 | Local accounts not disabled on AKS | `main.tf` — AKS | Allows kubectl access bypassing Entra ID; no audit trail per-user |
| H4 | Log Analytics retention only 30 days | `main.tf` — LAW | Insufficient for security incident investigation; most frameworks require 90+ days |
| H5 | Storage blob container access set to `blob` (anonymous read) | `main.tf` — Storage | Any internet user can read logs without authentication |
| H6 | SSH RSA key only 2048 bits | `main.tf` — TLS | Below current security baseline; 4096 recommended |
| H7 | Secrets hardcoded as variable defaults (`ChangeMe123!`, `AcrAdminPass123!`) | `variables.tf` / `terraform.tfvars.example` | Default secrets likely committed to source control |

### MEDIUM

| # | Issue | Location | Impact |
|---|-------|----------|--------|
| M1 | ACR on Basic SKU — no private endpoint support | `main.tf` — ACR | Cannot restrict ACR to VNet; image pulls traverse public internet |
| M2 | Key Vault secret rotation disabled | `main.tf` — AKS | Secrets not automatically rotated in pods |
| M3 | Node autoscaling disabled | `main.tf` — AKS | Operational risk; cannot scale to meet demand or reduce cost |
| M4 | Terraform provider version unpinned (`>= 3.0`) | `versions.tf` | Breaking changes from provider upgrades could silently break deployments |
| M5 | Local Terraform state file — no remote backend | `backend.tf` | State file (containing sensitive data) stored locally; no locking or team access |
| M6 | `network_plugin = "kubenet"` — no pod-level network policy | `main.tf` — AKS | Lateral movement between pods not restricted |

---

## 2. Changes Made and Rationale

### Network Security Group (C1)
Replaced `AllowAllInbound` / `AllowAllOutbound` with a least-privilege ruleset: HTTPS inbound from VNet only, AKS control plane port 10250, Azure Load Balancer probes, HTTPS outbound to AzureCloud, DNS outbound, explicit deny-all at priority 4096. This reduces the attack surface to only what AKS operationally requires.

### AKS Hardening (C2, C3, H2, H3)
- `role_based_access_control_enabled = true` — enforces Entra ID identity for all cluster access
- `authorized_ip_ranges = var.authorized_ip_ranges` — restricts API server to defined CIDRs
- `oidc_issuer_enabled = true` + `workload_identity_enabled = true` — enables pods to use short-lived federated tokens instead of static secrets
- `local_account_disabled = true` — removes the `clusterAdmin` bypass account

### Storage Account (C5, H5)
- `allow_nested_items_to_be_public = false`
- `public_network_access_enabled = false`
- `https_traffic_only_enabled = true`
- `min_tls_version = "TLS1_2"`
- `shared_access_key_enabled = false` — forces Entra ID / managed identity auth
- Container access changed from `blob` to `private`
- Blob soft delete retention increased from 7 to 30 days

### Key Vault (C6, H1)
- `purge_protection_enabled = true` — prevents permanent key destruction
- `soft_delete_retention_days = 90` — aligns with NCSC and CIS guidance
- `rbac_authorization_enabled = true` — replaced legacy access policies with RBAC
- Added `network_acls` block restricting access to VNet subnets only

### Outputs (C4)
Removed all `nonsensitive()` overrides and plaintext outputs for: kubeconfig, admin password, ACR credentials, storage access key, SSH private key. These must be retrieved via `az aks get-credentials` or Key Vault at runtime. Comments left in `outputs.tf` to document the correct retrieval method.

### ACR (C7, M1)
- `admin_enabled = false` — disabled static admin credentials
- `public_network_access_enabled = false`
- SKU upgraded from `Basic` to `Standard` to support private endpoints
- AKS kubelet role reduced from `Contributor` to `AcrPull`

### Role Assignments (C7)
- AKS → ACR: `Contributor` → `AcrPull`
- AKS → Storage: `Storage Account Key Operator Service Role` → `Storage Blob Data Contributor`

### Variable Defaults (H7)
Removed hardcoded default values for `admin_password`, `acr_admin_password`, and `storage_account_key`. These must be supplied via `TF_VAR_*` environment variables in the pipeline.

### Monitoring (M3)
Added `oms_agent` block to wire AKS to the Log Analytics workspace. Retention increased to 90 days.

---

## 3. Security Tooling

**Checkov (Bridgecrew / Prisma Cloud)**
- Chosen for broad AzureRM provider coverage and native SARIF output
- Run with `--hard-fail-on HIGH,CRITICAL` and `--soft-fail-on MEDIUM`
- Findings from initial scan directly informed the priority order above (NSG open rules, KV purge protection, storage public access flagged as CRITICAL)

**Trivy (Aqua Security)**
- Secondary scanner; complements Checkov with different ruleset coverage
- Used for config scan (`trivy config`) against Terraform directory
- Both tools run fully offline against static files — no Azure credentials required

Both produce SARIF output published as pipeline artifacts, suitable for ingestion into Microsoft Defender for DevOps or GitHub Advanced Security.

---

## 4. Azure Service Connection and Authentication

| Parameter | Value |
|-----------|-------|
| Connection type | Azure Resource Manager |
| Authentication method | **Workload Identity Federation (OIDC)** — no client secret stored |
| Scope | Target subscription |
| RBAC permissions | `Contributor` on target subscription; `Key Vault Secrets Officer` on KV resource group |
| Provider auth | `ARM_USE_OIDC=true`; `client_id`, `tenant_id`, `subscription_id` via pipeline variables |
| Secret variables | `TF_VAR_ADMIN_PASSWORD`, `TF_VAR_ACR_ADMIN_PASSWORD`, `TF_VAR_STORAGE_KEY` set as pipeline secret variables (not in YAML) |

Workload Identity Federation is preferred over a client secret because there are no long-lived credentials to rotate, leak, or accidentally commit. The Azure DevOps service connection exchanges a short-lived OIDC token at runtime.

---

## 5. Trade-offs and Assumptions

- **kubenet retained**: Azure CNI would provide better network policy enforcement at pod level, but requires larger subnet allocation planning. Flagged as M6 for follow-up.
- **Private endpoints**: Storage and ACR have `public_network_access_enabled = false` but no private endpoint resources are provisioned. In production, private endpoints with Private DNS zones are required to route traffic within VNet.
- **AKS version**: `1.28` is used as supplied. This should be reviewed — it may be approaching end of support. AKS should track N-1 of the current stable release.
- **Local state**: Retained as `backend "local"` for this exercise. Backend configuration for remote Azure Storage is documented in `backend.tf`.
- **Provider version**: Updated `required_version` to `>= 1.5` to align with the exercise README. In production, pin to an exact minor version (e.g., `~> 3.110`).

---

## 6. Validation Steps

The following were run locally to validate the Terraform and pipeline:

```bash
# Format check
terraform fmt -check -recursive

# Offline init and validate
terraform init -backend=false
terraform validate

# Checkov scan
pip install checkov==3.2.0
checkov --directory terraform --framework terraform --hard-fail-on HIGH,CRITICAL

# Trivy config scan
trivy config --severity HIGH,CRITICAL terraform/
```

The pipeline YAML was validated for structure using the Azure DevOps YAML linter. A live pipeline run was not performed as no Azure DevOps project was available for this exercise; the `Plan` stage is gated on `main` branch and a configured service connection named `azure-centellic-dev`.

---

## 7. Remaining Risks / Follow-up for Production

| Item | Priority |
|------|----------|
| Private endpoints for ACR, Key Vault, and Storage with Private DNS zones | High |
| Azure CNI network plugin + Calico/Azure network policy for pod-level segmentation | High |
| AKS Entra ID integration and Conditional Access policies for kubectl | High |
| Defender for Containers enabled on AKS | High |
| Azure Policy initiatives (CIS AKS benchmark) assigned to subscription | Medium |
| Terraform provider version pinned to exact minor version | Medium |
| AKS kubernetes_version updated to current stable (check: `az aks get-versions`) | Medium |
| Remote Terraform state backend with storage account network restrictions | Medium |
| Node pool OS disk encryption with customer-managed key | Medium |
| AKS upgrade channel configured (`patch` or `stable`) | Low |

---

## AI Tool Usage

Claude (Anthropic) was used to assist with: structuring the findings table, drafting pipeline YAML boilerplate, and reviewing the output of the security tooling. All security judgements, priority decisions, Terraform changes, and documentation reasoning are my own. The final solution was reviewed and validated by me before submission.
