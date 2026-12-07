# Infrastructure (Terraform)

Split into **stacks by lifecycle**. Each folder is its own Terraform project with its
own state, so `terraform destroy` only ever affects the folder you run it in.

| Stack | Contents | Lifecycle | `terraform destroy` |
|---|---|---|---|
| [`foundation/`](foundation/) | resource group, ADLS Gen2 lake (storage account + container), data-plane role for your user, monthly budget with alerts | permanent | effectively never – the lake is protected with `prevent_destroy` |
| [`aks/`](aks/) | AKS cluster (Free tier, 1× D2as_v4), Workload Identity for Dagster pods + its role on the lake | up and down as needed | any time – lake and budget stay |

Rules:
- Run Terraform **inside** the stack folder (`cd infra/foundation`).
- A stack that needs something from another one reads it with a `data` block
  (e.g. `data "azurerm_storage_account" "lake"`), not from the other state.
- State (`*.tfstate`) and `terraform.tfvars` stay local and are gitignored.

Saving money with AKS: `az aks stop` for short breaks, `terraform destroy` in `aks/`
for longer ones. The budget in `foundation/` warns by e-mail at 50/80/100 % and when
the month is forecast to exceed it – it never stops anything.

Deploying Dagster onto the cluster: see [`deploy/README.md`](../deploy/README.md).
