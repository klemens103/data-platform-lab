# Abreißen und neu aufbauen – jeder Befehl erklärt

Kompletter Zyklus: AKS-Stack löschen (`terraform destroy`) und Dagster danach wieder lauffähig machen.
Alle Befehle vom Repo-Root aus (`~/Documents/data-platform-lab`), außer wo `cd` steht.

```
infra/foundation   Lake, deine Rolle, Budget        → bleibt IMMER stehen
infra/aks          Cluster + Identity für Dagster   → wird abgerissen und neu gebaut
ghcr.io            Docker-Image                     → bleibt liegen, muss nicht neu gebaut werden
```

---

## Teil A – Abreißen

### A1. `terraform destroy`

```bash
cd infra/aks
terraform destroy
```

**Was passiert:**
1. Terraform liest seinen State (`terraform.tfstate`): Welche Ressourcen gehören zu diesem Ordner?
2. Es zeigt einen Plan mit `-` (zu löschen): **5 to destroy**.
3. Nach `yes` löscht es in umgekehrter Abhängigkeitsreihenfolge:

| Ressource | Was damit verschwindet |
|---|---|
| `azurerm_federated_identity_credential.dagster` | die Vertrauensregel „Pods mit `dagster/dagster-user` aus diesem Cluster dürfen `id-dplab-dagster` sein“ |
| `azurerm_role_assignment.dagster_lake` | das Recht von `id-dplab-dagster`, im Lake zu lesen/schreiben |
| `azurerm_user_assigned_identity.dagster` | die Managed Identity selbst (ihre Client-ID ist danach für immer weg) |
| `azurerm_kubernetes_cluster.aks` | der Cluster: Control Plane **und** automatisch die Gruppe `MC_rg-dplab-aks_…` mit VM, Disks (auch die Postgres-Disk von Dagster), Load Balancer, IP |
| `azurerm_resource_group.aks` | die leere Resource Group `rg-dplab-aks` |

4. Der State ist danach leer. Der `data`-Block (`azurerm_storage_account.lake`) wird nur gelesen, nie gelöscht.

**Was alles im Cluster war, ist mit weg:** Namespace `dagster`, Helm-Release, Postgres mit der Run-Historie.
Die **Daten im Lake bleiben** – die liegen in `infra/foundation`.

Dauer: ca. 5–10 Minuten. Danach kostet der AKS-Teil **0 €**.

### A2. (optional) Alten kubectl-Kontext entfernen

```bash
kubectl config delete-context aks-dplab
kubectl config delete-cluster aks-dplab
kubectl config unset users.clusterUser_rg-dplab-aks_aks-dplab
```

`~/.kube/config` zeigt sonst noch auf den gelöschten API-Server. Nicht nötig, wenn du gleich neu aufbaust – A wird in B2 überschrieben.

---

## Teil B – Neu aufbauen

### B1. Cluster und Identity anlegen

```bash
cd infra/aks
terraform plan
terraform apply
```

**`terraform plan`** – fragt Azure, was existiert, vergleicht mit dem Code, zeigt **5 to add**. Ändert nichts.

**`terraform apply`** – zeigt denselben Plan, nach `yes` legt es an (Reihenfolge ergibt sich aus Abhängigkeiten):

1. `rg-dplab-aks` – der Ordner in Azure.
2. Parallel:
   - **`id-dplab-dagster`** (Managed Identity) – bekommt eine **neue Client-ID** und **neue Principal-ID**.
   - **AKS-Cluster** (die langsame Ressource, ~5–8 Min.): Azure startet die Control Plane, legt `MC_…` an, bootet die Node-VM (`Standard_D2as_v4`), startet die System-Pods (DNS, Netzwerk, Workload-Identity-Webhook), veröffentlicht den **OIDC-Issuer** (neue URL).
3. Sobald die Identity da ist: **Rollenzuweisung** *Storage Blob Data Contributor* auf `stdplablake68qugw`.
4. Sobald der Cluster da ist: **Federated Credential** mit der **neuen** OIDC-URL als `issuer` und `system:serviceaccount:dagster:dagster-user` als `subject`.

Ergebnis: `Apply complete! Resources: 5 added` + Outputs (`dagster_identity_client_id`, `get_credentials`, …).

> Rollenzuweisungen brauchen in Azure bis zu ein paar Minuten, bis sie überall wirken. Ein Run direkt nach
> dem Apply kann deshalb einmal mit `403` scheitern – einfach nochmal starten.

### B2. kubectl mit dem neuen Cluster verbinden

```bash
$(terraform output -raw get_credentials) --overwrite-existing
cd ../..
```

`terraform output -raw get_credentials` gibt den Text `az aks get-credentials -g rg-dplab-aks -n aks-dplab` aus;
`$( … )` führt ihn als Befehl aus.

**Was `az aks get-credentials` tut:**
1. Fragt Azure (Control Plane, mit deinem `az login`) nach den Zugangsdaten des Clusters.
2. Bekommt: Adresse des API-Servers, dessen CA-Zertifikat, ein Client-Zertifikat für dich.
3. Schreibt das in `~/.kube/config` und setzt den Kontext `aks-dplab` aktiv.

`--overwrite-existing`: Der alte Eintrag gleichen Namens (vom gelöschten Cluster) wird ersetzt statt abgelehnt.

### B3. Cluster prüfen

```bash
kubectl get nodes -o wide
kubectl get pods -A
```

**`get nodes`** – Anfrage an den API-Server: alle Node-Objekte. Erwartet: 1 Node, `Ready` (= kubelet meldet sich).

**`get pods -A`** – alle Pods in allen Namespaces. Erwartet: nur System-Pods in `kube-system`, darunter
`azure-wi-webhook-controller-manager` (der Workload-Identity-Webhook). `dagster` gibt es noch nicht.

### B4. Image – nichts zu tun (meistens)

Das Image `ghcr.io/klemens103/data-platform-lab:<tag>` liegt in der GitHub Container Registry, **nicht** im
Cluster. `terraform destroy` hat es nicht angefasst. Welche Tags existieren:

```bash
gh api /users/klemens103/packages/container/data-platform-lab/versions --jq '.[].metadata.container.tags[]'
```

Nur wenn sich Code oder dbt-Modelle geändert haben, neu bauen:

```bash
TAG=$(git rev-parse --short HEAD)
docker build --platform linux/amd64 -t ghcr.io/klemens103/data-platform-lab:$TAG .
docker push ghcr.io/klemens103/data-platform-lab:$TAG
```

| Befehl | Was er tut |
|---|---|
| `git rev-parse --short HEAD` | gibt den kurzen Hash des aktuellen Commits aus → Tag = genau dieser Code-Stand |
| `docker build --platform linux/amd64 -t …:$TAG .` | führt das `Dockerfile` aus, Schicht für Schicht (unveränderte aus dem Cache); `linux/amd64`, weil der Node x86 ist, dein Mac ARM |
| `docker push …:$TAG` | lädt die fehlenden Schichten + das Manifest nach ghcr.io |

Bei `denied` beim Push: `gh auth token | docker login ghcr.io -u klemens103 --password-stdin` (Docker hat
ein altes Token gespeichert) und nochmal pushen.

### B5. Variablen setzen

```bash
TAG=6c05db0      # oder $(git rev-parse --short HEAD), wenn du in B4 neu gebaut hast
CHART=deploy/helm/data-platform-lab
CLIENT_ID=$(terraform -chdir=infra/aks output -raw dagster_identity_client_id)
echo $TAG $CLIENT_ID
```

Nur Shell-Variablen, damit die nächsten Befehle kurz bleiben.
**`CLIENT_ID` ist neu** – die alte Identity wurde gelöscht. Deshalb wird sie immer frisch aus Terraform gelesen,
nie fest eingetragen. Das ist die Brücke Terraform → Helm.

### B6. Helm vorbereiten

```bash
helm repo add dagster https://dagster-io.github.io/helm
helm dependency build $CHART
```

**`helm repo add`** – merkt sich lokal die Adresse des offiziellen Dagster-Chart-Katalogs (einmalig; danach „already exists“).

**`helm dependency build`** – liest `Chart.yaml` + `Chart.lock` („brauche `dagster` 1.13.32“) und lädt diesen
Chart nach `$CHART/charts/dagster-1.13.32.tgz`. Ist er schon da, passiert nichts Neues. Alles nur lokal.

### B7. (optional) Ansehen, was Helm schicken wird

```bash
helm template dagster $CHART -n dagster -f $CHART/values.yaml \
  --set workloadIdentity.clientId=$CLIENT_ID \
  --set "dagster.dagster-user-deployments.deployments[0].image.tag=$TAG" > /tmp/dagster-rendered.yaml
grep "^kind:" /tmp/dagster-rendered.yaml | sort | uniq -c
```

**`helm template`** – nur **rendern**: Vorlagen (`templates/` + Dagster-Chart) mit Werten füllen, fertige
Kubernetes-YAMLs als Text ausgeben. Berührt den Cluster **nicht**.

### B8. Dagster installieren

```bash
helm upgrade --install dagster $CHART \
  --namespace dagster --create-namespace \
  -f $CHART/values.yaml \
  --set workloadIdentity.clientId=$CLIENT_ID \
  --set "dagster.dagster-user-deployments.deployments[0].image.tag=$TAG"
```

| Teil | Bedeutung |
|---|---|
| `upgrade --install` | Release `dagster` aktualisieren – oder anlegen, falls es ihn nicht gibt. Derselbe Befehl für Erst-Install und jedes Update |
| `dagster` | Name des Release (→ Objektnamen wie `dagster-dagster-webserver`) |
| `$CHART` | unser Umbrella-Chart (eigene `templates/` + Dagster-Chart als Abhängigkeit) |
| `--namespace dagster --create-namespace` | alles in den Namespace `dagster`, der vorher angelegt wird |
| `-f $CHART/values.yaml` | unsere Einstellungen. Explizit nötig, damit das folgende `--set …[0]` in den Listeneintrag **gemischt** statt ihn **ersetzt** |
| `--set workloadIdentity.clientId=…` | → Annotation `azure.workload.identity/client-id` am ServiceAccount `dagster-user` |
| `--set …image.tag=$TAG` | → welches Image der Code-Server und die Run-Pods nutzen |

**Was passiert:**
1. **Rendern** (lokal, wie B7).
2. **Abschicken** aller YAMLs an den API-Server (Namespace, ServiceAccounts, ConfigMaps, Rollen, Services,
   Deployments für Webserver/Daemon/Code-Server, StatefulSet für Postgres, …).
3. **Merken:** Helm speichert das Release als Secret `sh.helm.release.v1.dagster.v1` im Namespace.
4. `STATUS: deployed` = der Cluster hat die Wünsche **angenommen**. Ob die Pods laufen, sieht man erst in B9.

**Was danach Kubernetes macht (ohne Helm):** pro Deployment → ReplicaSet → Pod; Scheduler wählt den Node;
der Webhook injiziert bei Pods mit Label `azure.workload.identity/use: "true"` die `AZURE_*`-Variablen;
kubelet zieht die Images (deins von ghcr.io, 757 MB) und startet die Container.

### B9. Warten, bis alles läuft

```bash
kubectl get pods -n dagster -w
```

`-w` (watch) aktualisiert live; Strg+C beendet. Erwartet nach 2–4 Minuten:

| Pod | Was |
|---|---|
| `dagster-postgresql-0` | Dagsters Datenbank (Runs, Events, Asset-Historie) – neu und leer |
| `dagster-dagster-webserver-…` | die UI |
| `dagster-daemon-…` | Schedules, Sensoren, Run-Queue |
| `dagster-dagster-user-deployments-data-platform-lab-…` | Code-Server aus deinem Image |

Zwischenzustände: `Init:0/2` (Init-Container warten auf Postgres) → `ContainerCreating` (Image wird gezogen) → `Running`.

Workload Identity prüfen:

```bash
kubectl get pod -n dagster -l azure.workload.identity/use=true \
  -o jsonpath='{.items[0].spec.containers[0].env[*].name}'
```

Erwartet: `AZURE_CLIENT_ID AZURE_TENANT_ID AZURE_FEDERATED_TOKEN_FILE AZURE_AUTHORITY_HOST` unter den Namen.

### B10. UI öffnen

```bash
kubectl port-forward -n dagster svc/dagster-dagster-webserver 3000:80
```

Baut einen Tunnel: `localhost:3000` auf deinem Mac → API-Server → Service `dagster-dagster-webserver` Port 80 →
Webserver-Pod. Terminal offen lassen. → http://localhost:3000

### B11. Pipeline laufen lassen und prüfen

In der UI: **Lineage** → **Materialize all**. Im zweiten Terminal:

```bash
kubectl get pods -n dagster -w
kubectl logs -n dagster -l dagster/run-id -f
```

Der K8sRunLauncher startet pro Run einen Pod `dagster-run-…` aus deinem Image, als ServiceAccount
`dagster-user`. Darin holt DuckDB per Workload Identity ein Azure-Token und liest/schreibt den Lake.

```bash
az storage fs file list --account-name stdplablake68qugw -f lakehouse --path gold --auth-mode login -o table
```

Frischer Zeitstempel = die ganze Kette funktioniert.

### B12. Session beenden

```bash
az aks stop -g rg-dplab-aks -n aks-dplab        # Pause, alles bleibt erhalten
# oder
cd infra/aks && terraform destroy               # komplett weg (zurück zu Teil A)
```

---

## Kurzfassung

```bash
# abreißen
cd infra/aks && terraform destroy && cd ../..

# aufbauen
cd infra/aks && terraform apply && $(terraform output -raw get_credentials) --overwrite-existing && cd ../..
kubectl get nodes

TAG=6c05db0
CHART=deploy/helm/data-platform-lab
CLIENT_ID=$(terraform -chdir=infra/aks output -raw dagster_identity_client_id)
helm dependency build $CHART
helm upgrade --install dagster $CHART -n dagster --create-namespace -f $CHART/values.yaml \
  --set workloadIdentity.clientId=$CLIENT_ID \
  --set "dagster.dagster-user-deployments.deployments[0].image.tag=$TAG"
kubectl get pods -n dagster -w
kubectl port-forward -n dagster svc/dagster-dagster-webserver 3000:80
```

## Was ist nach dem Neuaufbau anders?

| | Neu? | Folge |
|---|---|---|
| Client-ID der Identity | ✅ neu | muss per `terraform output` frisch in Helm – passiert in B5 automatisch |
| OIDC-Issuer-URL | ✅ neu | Terraform trägt sie selbst ins Federated Credential ein |
| kubeconfig | ✅ neu | `get-credentials --overwrite-existing` |
| Run-Historie in der UI | ✅ leer | Postgres-Disk wurde mit dem Cluster gelöscht |
| Daten im Lake | ❌ unverändert | `infra/foundation` |
| Image in ghcr.io | ❌ unverändert | kein neuer Build nötig |
