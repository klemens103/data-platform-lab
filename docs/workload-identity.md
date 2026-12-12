# Identitäten & Workload Identity

Wie Dagster-Pods in AKS **ohne Passwort oder Key** auf den Lake (`stdplablake68qugw`) zugreifen – und welche Identitäten es im Projekt gibt.

Code: [`infra/aks/main.tf`](../infra/aks/main.tf) · [`deploy/helm/data-platform-lab/`](../deploy/helm/data-platform-lab/)

---

## 1. Begriffe

| Begriff | Welt | Was |
|---|---|---|
| **User Account** | Azure (Entra ID) | ein **Mensch** – du |
| **Service Principal** | Azure (Entra ID) | eine **nicht-menschliche** Identität (Programm, Pipeline, Cluster) |
| **Managed Identity** | Azure (Entra ID) | ein Service Principal, **dessen Anmeldedaten Azure verwaltet** – es gibt kein Passwort. *System-assigned*: gehört zu einer Ressource, stirbt mit ihr. *User-assigned*: eigene Ressource |
| **Kubernetes ServiceAccount** | Kubernetes | Identität eines **Pods im Cluster**. Azure kennt sie nicht – außer über ein Federated Credential |

Jede Managed Identity *ist* ein Service Principal. Einen klassischen Service Principal mit Secret legen wir nie an.

---

## 2. Alle Identitäten im Projekt – und wer sie anlegt

### Azure (Entra ID)

| Identität | Art | Angelegt von | Zweck | Rolle |
|---|---|---|---|---|
| **du** (`klemens…#EXT#…`) | User | existiert | Terraform, `az`, DuckDB auf dem Mac | *Storage Blob Data Contributor* auf dem Lake – Terraform `infra/foundation` |
| **`id-dplab-dagster`** | Managed Identity (user-assigned) | **du**, Terraform `infra/aks` | Dagster-Pods → Lake | *Storage Blob Data Contributor* auf dem Lake – Terraform `infra/aks` |
| Cluster-Identität `aks-dplab` | Managed Identity (system-assigned) | **Azure**, weil `identity { type = "SystemAssigned" }` | AKS verwaltet VM, Disks, Load Balancer in `MC_…` | **Azure automatisch** |
| Kubelet-Identität `aks-dplab-agentpool` | Managed Identity | **Azure automatisch** | Node, z. B. Images aus ACR ziehen | keine nötig (wir nutzen ghcr.io) |

### Kubernetes

| ServiceAccount | Angelegt von | Genutzt von | Azure-Zugriff |
|---|---|---|---|
| **`dagster/dagster-user`** | **du**, Helm `templates/serviceaccount.yaml` | Code-Server + Run-Pods | ✅ über Federated Credential → `id-dplab-dagster` |
| `dagster/dagster` | Dagster-Chart automatisch | Webserver, Daemon | ❌ nicht nötig |
| `default`, `kube-system/*` | Kubernetes/AKS automatisch | System | ❌ |

Dein `kubectl`-Zugang: Zertifikat in `~/.kube/config`, automatisch erzeugt von `az aks get-credentials`.

### Was du selbst definierst

```
✍ du (Terraform/Helm)                    ⚙ Azure / Kubernetes automatisch
──────────────────────────────           ─────────────────────────────────────
id-dplab-dagster                          dessen Service Principal in Entra ID
Rolle von id-dplab-dagster auf dem Lake   Cluster-Identität + ihre Rechte auf MC_…
Federated Credential                      Kubelet-Identität
Rolle deines Users auf dem Lake           ServiceAccount dagster, default, kube-system/*
ServiceAccount dagster-user + Annotation  dein kubectl-Zertifikat
```

Die einzige Kette, um die du dich kümmern musst:

```
ServiceAccount dagster/dagster-user ──Federated Credential──▶ id-dplab-dagster ──Rolle──▶ Lake
            (Helm)                          (Terraform)            (Terraform)    (Terraform)
```

---

## 3. Die drei Bausteine der Kette

**Managed Identity `id-dplab-dagster`** – *wer* ist der Pod für Azure? Zwei IDs:
- **Client-ID** → Annotation am ServiceAccount (Helm)
- **Principal-ID** → Rollenzuweisung (Terraform)

**Rollenzuweisung (RBAC)** – *was* darf sie? Immer drei Teile:
`Wer` (id-dplab-dagster) + `Was` (Storage Blob Data Contributor) + `Wo` (nur dieser Storage Account).
Owner (Control Plane) gibt keinen Datenzugriff (Data Plane) – deshalb diese Data-Rolle.

**Federated Credential** – *wie* beweist der Pod, dass er sie sein darf? Statt eines Passworts: „Ich vertraue Tokens dieses Clusters, wenn sie **exakt** passen“:

| Feld | Wert |
|---|---|
| `issuer` | OIDC-URL von `aks-dplab` (Token muss von diesem Cluster kommen) |
| `subject` | `system:serviceaccount:dagster:dagster-user` (für genau diesen ServiceAccount) |
| `audience` | `api://AzureADTokenExchange` (für den Tausch bei Entra ID) |

Voraussetzung am Cluster: `oidc_issuer_enabled = true` (Cluster veröffentlicht seine öffentlichen Schlüssel) und `workload_identity_enabled = true` (installiert den Webhook).

---

## 4. Der Ablauf

1. **Pod startet** mit `serviceAccountName: dagster-user` und Label `azure.workload.identity/use: "true"`.
2. **Webhook** sieht das Label, liest die Annotation und injiziert `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE` + ein Token-Volume.
3. **kubelet** schreibt ein vom Cluster signiertes JWT in die Datei: `iss=<Cluster>`, `sub=system:serviceaccount:dagster:dagster-user`, `aud=api://AzureADTokenExchange`. Allein gibt es keinen Azure-Zugriff.
4. **DuckDB** (`CHAIN 'workload_identity'`) schickt `client_id` + dieses JWT an Entra ID: „tausche gegen ein Token für Azure Storage“.
5. **Entra ID** holt die öffentlichen Schlüssel des Clusters, prüft die Signatur, vergleicht `iss/sub/aud` mit dem Federated Credential → stellt ein **Azure-Token für `id-dplab-dagster`** aus (~1 h).
6. **DuckDB** ruft `…dfs.core.windows.net/lakehouse/…` mit `Authorization: Bearer <Azure-Token>` auf.
7. **Storage Account** prüft RBAC: Hat `id-dplab-dagster` hier eine Data-Rolle? → ✅ Daten.

```
Pod (dagster-user) ──K8s-JWT──▶ Entra ID ──prüft Federated Credential──▶ Azure-Token (id-dplab-dagster)
Pod ──Bearer Azure-Token──▶ Storage Account ──prüft Rollenzuweisung──▶ ✅
```

---

## 5. Was übereinstimmen muss

| Wert | Terraform `infra/aks` | Helm `values.yaml` |
|---|---|---|
| Namespace + ServiceAccount | `subject = system:serviceaccount:dagster:dagster-user` | Namespace `dagster`, `serviceAccount.name: dagster-user` |
| Client-ID | `terraform output dagster_identity_client_id` | `--set workloadIdentity.clientId=…` |
| Storage Account | Rolle auf `stdplablake68qugw` | `lake.storageAccount` |

## 6. Fehlerbilder

| Ursache | Symptom |
|---|---|
| Label oder ServiceAccount fehlt | keine `AZURE_*`-Variablen im Pod |
| `subject` passt nicht | `AADSTS70021: No matching federated identity record found` |
| Rolle fehlt / noch nicht verteilt (Minuten) | `403 AuthorizationPermissionMismatch` |

```bash
kubectl -n dagster get sa dagster-user -o yaml                                   # Annotation da?
kubectl -n dagster get pod <pod> -o jsonpath='{.spec.containers[0].env[*].name}' # AZURE_* da?
```

## 7. Mac vs. Pod

| | Mac | Pod in AKS |
|---|---|---|
| Identität | dein User | `id-dplab-dagster` |
| Beweis | `az login` | Kubernetes-Token + Federated Credential |
| Rolle | Storage Blob Data Contributor | Storage Blob Data Contributor |
| DuckDB | `CHAIN 'cli'` | `CHAIN 'workload_identity'` |
