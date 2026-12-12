# Deploy Dagster to AKS

Everything runs from the repo root unless noted. Order matters: cluster → image → Helm.

```
infra/foundation   lake, role, budget (already applied, stays forever)
infra/aks          AKS cluster + Azure identity for Dagster pods (this guide)
Dockerfile         image for user code + run pods
deploy/helm/data-platform-lab/   our Helm chart (umbrella around the official Dagster chart)
```

## The Helm chart

```
deploy/helm/data-platform-lab/
├── Chart.yaml              name, version, dependency: dagster 1.13.32 (official chart)
├── Chart.lock              exact dependency version (committed)
├── values.yaml             our settings + everything under `dagster:` for the Dagster chart
├── charts/                 downloaded dependency (helm dependency update, gitignored)
└── templates/
    ├── serviceaccount.yaml dagster-user + Workload Identity annotation (client ID)
    ├── configmap-env.yaml  AZURE_CREDENTIAL_CHAIN=workload_identity, LAKE_STORAGE_ACCOUNT
    ├── _helpers.tpl        common labels
    └── NOTES.txt           printed after install (port-forward command)
```

Webserver, daemon, Postgres, user code deployment and run launcher come from the **dependency**
(`charts/dagster-*.tgz`). Our `templates/` only add what is specific to this project.

## What runs where

| Pod | Image | Started by |
|---|---|---|
| webserver, daemon | official `dagster/dagster-celery-k8s:1.13.32` | Helm chart |
| postgresql | official `postgres` | Helm chart |
| user code (code location server) | `ghcr.io/klemens103/data-platform-lab:<tag>` | Helm chart (`dagster api grpc -m orchestration.definitions`) |
| run pod, one per run | same image | K8sRunLauncher (`dagster api execute_run …`) |

Azure access of user code + run pods: **Workload Identity**. ServiceAccount `dagster/dagster-user`
(annotated with the client ID of `id-dplab-dagster`) + pod label `azure.workload.identity/use: "true"`
→ the AKS webhook injects a token file → DuckDB `CHAIN 'workload_identity'` → role *Storage Blob Data
Contributor* on the lake. No secrets, no keys.

---

## 1. Cluster (Terraform)

```bash
cd infra/aks
terraform plan           # 5 to add: RG, AKS, identity, federated credential, role on lake
terraform apply          # ~5-10 min
$(terraform output -raw get_credentials)      # = az aks get-credentials -g rg-dplab-aks -n aks-dplab
kubectl get nodes        # 1 node, Ready
cd ../..
```

## 2. Image → GitHub Container Registry

```bash
TAG=$(git rev-parse --short HEAD)

# one-time: allow gh to push packages, then log docker in to ghcr.io
gh auth refresh -h github.com -s write:packages
gh auth token | docker login ghcr.io -u klemens103 --password-stdin

docker build --platform linux/amd64 -t ghcr.io/klemens103/data-platform-lab:$TAG .
docker push ghcr.io/klemens103/data-platform-lab:$TAG
```

**After the first push:** the package is private by default, AKS can't pull it.
GitHub → your profile → *Packages* → `data-platform-lab` → *Package settings* → *Change visibility* → **Public**.
(The repo is public anyway; the image contains no secrets.)

`--platform linux/amd64`: AKS nodes are x86, your Mac is ARM.

## 3. Dagster (Helm)

```bash
CHART=deploy/helm/data-platform-lab
helm repo add dagster https://dagster-io.github.io/helm
helm dependency build $CHART            # downloads the Dagster chart into $CHART/charts/ (from Chart.lock)

CLIENT_ID=$(terraform -chdir=infra/aks output -raw dagster_identity_client_id)

helm upgrade --install dagster $CHART \
  --namespace dagster --create-namespace \
  -f $CHART/values.yaml \
  --set workloadIdentity.clientId=$CLIENT_ID \
  --set "dagster.dagster-user-deployments.deployments[0].image.tag=$TAG"

kubectl get pods -n dagster -w     # wait until webserver, daemon, postgresql, user-deployments are Running
```

Why `-f $CHART/values.yaml` although Helm reads it anyway: `--set …deployments[0].image.tag` only
*merges* into a list entry that came from a `-f` file. Without it Helm replaces the whole list entry with
just `{image: {tag}}` and the Dagster chart's schema check fails.

The release name `dagster` keeps the service names short (`dagster-dagster-webserver`).
Dagster chart version (Chart.yaml dependency) = Dagster version in `uv.lock` (1.13.32) – keep in sync.

## 4. Open the UI

```bash
kubectl port-forward -n dagster svc/dagster-dagster-webserver 3000:80
```

→ http://localhost:3000 → **Lineage** → *Materialize all*.
No public LoadBalancer/IP: the UI is only reachable through your kubectl tunnel.

## 5. Check that it really works

```bash
kubectl get pods -n dagster                         # a dagster-run-… pod appears per run
kubectl logs -n dagster -l dagster/run-id --tail 50 # logs of the run pod
az storage fs file list --account-name stdplablake68qugw -f lakehouse --path gold \
  --auth-mode login -o table                        # fresh timestamp on gold/*.parquet
```

Troubleshooting Workload Identity (403 / no token):

```bash
kubectl get sa dagster-user -n dagster -o yaml      # annotation azure.workload.identity/client-id present?
kubectl get pod -n dagster -l azure.workload.identity/use=true \
  -o jsonpath='{.items[0].spec.containers[0].env[*].name}'   # AZURE_CLIENT_ID, AZURE_FEDERATED_TOKEN_FILE?
```

Role assignments can take a few minutes to become effective after `terraform apply`.

## New code / dbt models

```bash
TAG=$(git rev-parse --short HEAD)
docker build --platform linux/amd64 -t ghcr.io/klemens103/data-platform-lab:$TAG . && docker push ghcr.io/klemens103/data-platform-lab:$TAG
helm upgrade dagster deploy/helm/data-platform-lab -n dagster \
  -f deploy/helm/data-platform-lab/values.yaml \
  --set workloadIdentity.clientId=$(terraform -chdir=infra/aks output -raw dagster_identity_client_id) \
  --set "dagster.dagster-user-deployments.deployments[0].image.tag=$TAG"
```

Only the user code pod restarts; webserver, daemon and Postgres keep running. New assets appear in the UI.

## Costs

| | |
|---|---|
| Short break | `az aks stop -g rg-dplab-aks -n aks-dplab` (node VM costs stop) / `az aks start …` |
| Longer break | `cd infra/aks && terraform destroy` – lake and budget in `foundation` are untouched |
| Running 24/7 | ≈ 100 USD/month (D2as_v4 node, OS disk, load balancer, IP, Postgres disk) |

Budget alerts (30 €/month) come from `infra/foundation/budget.tf`.
