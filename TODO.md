# TODO – nächste Session

Stand: 13.12.2026 abends. Cluster lief, Dagster Revision 2 installiert.

---

## ✅ Was heute geklappt hat

- [x] AKS-Cluster mit `terraform apply` neu aufgebaut (neue Client ID `524606a5-…`)
- [x] `az aks get-credentials` → `kubectl get nodes` funktioniert
- [x] Dagster per `helm upgrade --install` installiert – alle 4 Pods `Running`
      (Webserver, Daemon, Code-Server, Postgres)
- [x] **Fehler 1 gefunden und behoben:** Code-Server `ImagePullBackOff`
      - Ursache: Tag `dev` gab es nicht in ghcr.io
      - Lösung: Image als `:dev` gebaut und gepusht
      - Gelernt: `kubectl describe pod` → Events; Image-Name enthält die Registry
- [x] Docker Desktop muss laufen (`open -a Docker`), sonst `docker.sock: no such file`
- [x] **Fehler 2 gefunden und behoben:** Run-Pod `Pending` – `Insufficient cpu`
      - Ursache: Node hat 1900m allokierbar, 1677m schon reserviert, Run wollte 250m
      - Lösung: `values.yaml` Zeile 68 `cpu: 250m` → `100m`
      - Gelernt: `kubectl describe node` (Allocatable / Allocated resources); Runs erben Resources vom Code-Server
- [x] Namespace komplett gelöscht und neu installiert (`kubectl delete namespace dagster`)
- [x] **Workload Identity funktioniert!** Run-Pod hat ohne Passwort in den Lake geschrieben:
      - `bronze__zones` – 265 Zeilen
      - `bronze__yellow_trips` – 2.964.624 Zeilen
- [x] Doku geschrieben:
      - `docs/federated-credential-explained.md` (Begriffe, FIC Feld für Feld, welcher Pod welchen ServiceAccount)
      - `docs/kubectl-access-and-debugging.md` (az login → kubeconfig → context, Befehle)

---

## 🔴 Offener Fehler: Run endet mit `Permission denied: '/opt/dagster'`

Bronze wurde geschrieben, aber der Run wird trotzdem als **fehlgeschlagen** markiert.

**Ursache:**
- Der Chart setzt `DAGSTER_HOME=/opt/dagster/dagster_home` im Run-Pod.
- Dagster will dort einen Ordner für Telemetrie anlegen.
- `/opt/dagster` existiert in **meinem** Image nicht, und der Container läuft als `dagster` (nicht root)
  → darf in `/opt` nichts anlegen.

**Fix – Schritt für Schritt:**

- [ ] **1. Dockerfile** – zwischen `chown -R dagster:dagster /app` und `USER dagster` einfügen:
  ```dockerfile
  # DAGSTER_HOME (set by the Helm chart) must exist and be writable for the non-root user
  RUN mkdir -p /opt/dagster/dagster_home && chown -R dagster:dagster /opt/dagster
  ```
  (Vor `USER`, weil nur root in `/opt` schreiben darf. Nach `uv sync`, damit der Cache bleibt.)

- [ ] **2. Bauen + pushen mit NEUEM Tag** (nicht `dev` – Node hat `dev` im Cache, `IfNotPresent` lädt nie neu!)
  ```bash
  cd ~/Documents/data-platform-lab
  open -a Docker                       # falls Docker Desktop nicht läuft
  docker build --platform linux/amd64 -t ghcr.io/klemens103/data-platform-lab:fix1 .
  docker push ghcr.io/klemens103/data-platform-lab:fix1
  ```

- [ ] **3. Ausrollen**
  ```bash
  helm upgrade dagster deploy/helm/data-platform-lab -n dagster --reuse-values \
    --set "dagster.dagster-user-deployments.deployments[0].image.tag=fix1"
  ```

- [ ] **4. Prüfen**
  ```bash
  kubectl exec -n dagster deploy/dagster-dagster-user-deployments-data-platform-lab -- ls -ld /opt/dagster/dagster_home
  # erwartet: drwxr-xr-x … dagster dagster …
  ```

- [ ] **5. Run neu starten** (UI → Materialize) und zusehen:
  ```bash
  kubectl get pods -n dagster -w
  kubectl logs -n dagster -f job/<dagster-run-…>
  ```
  Ziel: Run **grün**, bronze → silver → gold im Lake.

- [ ] **6. Im Lake nachsehen**
  ```bash
  az storage fs file list -f lakehouse --account-name stdplablake68qugw --auth-mode login \
    --query "[].{name:name, modified:lastModified}" -o table | tail -20
  ```

---

## 🔁 Falls der Cluster über Nacht gelöscht wurde (`terraform destroy`)

```bash
cd ~/Documents/data-platform-lab/infra/aks
terraform apply
$(terraform output -raw get_credentials) --overwrite-existing
kubectl get nodes
CLIENT_ID=$(terraform output -raw dagster_identity_client_id)     # ist dann NEU
cd ../..
helm upgrade --install dagster deploy/helm/data-platform-lab -n dagster --create-namespace \
  --set workloadIdentity.clientId=$CLIENT_ID \
  --set "dagster.dagster-user-deployments.deployments[0].image.tag=fix1"
kubectl get pods -n dagster -w
```
(Ausführlich: `docs/rebuild-from-zero.md`)

---

## 📚 Durcharbeiten und herumspielen (mehrere Stunden)

Nicht alles auf einmal – eins nach dem anderen, und vorher **raten**, was passieren wird.

- [ ] `docs/federated-credential-explained.md` in Ruhe lesen, Teil 1–3
- [ ] Token eines Pods selbst ansehen und `iss` / `sub` / `aud` mit der Federated Credential vergleichen
      (Befehl steht im Doku-Abschnitt „Selbst ansehen“)
- [ ] Vergleichen: Was steht in `values.yaml` – was steht im Cluster?
  - [ ] `kubectl get pods -n dagster -o custom-columns=POD:.metadata.name,SA:.spec.serviceAccountName`
        → wer hat `dagster`, wer `dagster-user`?
  - [ ] `kubectl get sa dagster-user -n dagster -o yaml` → Annotation mit Client ID
  - [ ] `kubectl get cm data-platform-lab-env -n dagster -o yaml` → `LAKE_STORAGE_ACCOUNT`
  - [ ] `kubectl exec … -- env | grep -E "AZURE|LAKE"` → kommt es im Container an?
  - [ ] `kubectl get deploy … -o jsonpath='{…resources}'` → `cpu: 100m`
  - [ ] `kubectl get pvc -n dagster` → Postgres-Disk 4Gi
- [ ] `kubectl describe node` lesen: Allocatable, Non-terminated Pods, Allocated resources
- [ ] `kubectl top pods -n dagster` während eines Runs – wie viel RAM braucht dbt wirklich?
- [ ] `helm history dagster -n dagster` und einmal `helm rollback` ausprobieren
- [ ] Workload-Identity-Experimente (Testpod mit Azure CLI) – siehe Lernpfad Schritt 3

---

## 🧹 Aufräumen / Git

Aktuell auf `main`, uncommittet:
- `M deploy/helm/data-platform-lab/values.yaml` (cpu 100m)
- `M deploy/helm/data-platform-lab/templates/serviceaccount.yaml` (nur fehlender Zeilenumbruch am Ende)
- `?? docs/federated-credential-explained.md`
- `?? docs/kubectl-access-and-debugging.md`
- `?? TODO.md`
- (bald) `Dockerfile` mit dem `/opt/dagster`-Fix

- [ ] Branch anlegen und alles committen:
  ```bash
  git switch -c fix/dagster-home
  git add Dockerfile deploy/ docs/ TODO.md
  git commit -m "Fix DAGSTER_HOME permissions, lower CPU request, add docs"
  git push -u origin fix/dagster-home
  ```
- [ ] PR erstellen und mergen
- [ ] Danach mit Git-SHA als Tag bauen statt `fix1` / `dev`

---

## 💰 Nicht vergessen

Cluster kostet ~0,10 $/h (~2,50 $/Tag). Wenn Schluss ist:
```bash
cd ~/Documents/data-platform-lab/infra/aks && terraform destroy
```
Lake und Image in ghcr.io bleiben erhalten.

---

## 🗺️ Danach: Lernpfad

1. Kubernetes ohne Helm – eigene YAMLs schreiben (`learn/k8s-raw/`)
2. Eigenes Mini-Helm-Chart daraus bauen
3. Workload-Identity-Lab (absichtlich kaputt machen)
4. Dagster-Chart lesen und mit dem eigenen vergleichen
5. Einem Run komplett folgen
6. Zwei Node-Pools (Run-Pods auf eigenem Node)
7. Betrieb: upgrade, rollback, debuggen
