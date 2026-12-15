# kubectl: Zugriff, Beobachten, Debuggen

Teil 1 erklärt, **wie du überhaupt an den Cluster kommst** und warum jeder Schritt nötig ist.
Teil 2 ist die Befehlssammlung für den Alltag.

---

# Teil 1: Authentifizierung – vom `az login` bis zum `kubectl get pods`

## Die Kette auf einen Blick

```
 ① az login                        ② az aks get-credentials            ③ kubectl / helm
 ────────────                      ─────────────────────────           ────────────────
 Du  ──► Entra ID                  az ──► Azure (ARM-API)              kubectl ──► API-Server des Clusters
         „Ich bin <dein User>“            „Gib mir die Zugangs-              mit den Zugangsdaten
                                           daten für aks-dplab“             aus ~/.kube/config
 Ergebnis: Azure-Token             Ergebnis: Eintrag in
 in ~/.azure/                      ~/.kube/config
```

Es gibt **zwei verschiedene Türen**:

| Tür | Wer kontrolliert sie | Womit kommst du durch |
|---|---|---|
| **Azure** (Ressourcen anlegen, Cluster-Zugangsdaten holen, Lake lesen) | Entra ID + Azure RBAC | `az login` |
| **Kubernetes** (Pods ansehen, Helm installieren, Logs lesen) | API-Server des Clusters | Zugangsdaten in `~/.kube/config` |

`az login` öffnet nur die **erste** Tür. Durch die zweite kommst du mit Zugangsdaten, die du dir
**durch die erste Tür abholst** (Schritt ②).

---

## ① `az login` – bei Azure anmelden

```bash
az login
az account show -o table      # Wer bin ich, welche Subscription ist aktiv?
```

**Was passiert:** Der Browser öffnet sich, du meldest dich mit deinem Microsoft-Konto (inkl. MFA) an.
Entra ID stellt ein **Token** aus. Die Azure CLI speichert es in `~/.azure/` und erneuert es selbst.

**Warum:** Alles, was mit **Azure** spricht, braucht diesen Nachweis:
- `az …`-Befehle
- **Terraform** – der `azurerm`-Provider benutzt einfach dein `az login`
- dbt/DuckDB auf dem Mac (Lake lesen/schreiben, `AZURE_CREDENTIAL_CHAIN=cli`)
- und Schritt ②

**Gültigkeit:** Tage bis Wochen. Wenn `az` „please run az login“ meldet, einfach wiederholen.

---

## ② `az aks get-credentials` – Zugangsdaten für den Cluster abholen

```bash
az aks get-credentials -g rg-dplab-aks -n aks-dplab --overwrite-existing
# oder aus infra/aks:  $(terraform output -raw get_credentials) --overwrite-existing
```

**Was passiert:**
1. `az` fragt die **Azure-API** (mit deinem Token aus ①): „Gib mir die Zugangsdaten für `aks-dplab`.“
2. Azure prüft per **Azure RBAC**, ob du das darfst – als Owner der Subscription: ja.
3. Azure liefert **Server-Adresse, CA-Zertifikat und Benutzer-Zugangsdaten** des Clusters.
4. `az` schreibt sie in **`~/.kube/config`** (die *kubeconfig*).

**Warum:** `kubectl` und `helm` kennen Azure nicht. Sie lesen **nur** die kubeconfig. Dieser Schritt
ist die Übergabe von der Azure-Welt in die Kubernetes-Welt.

**`--overwrite-existing`:** Nach `terraform destroy` + `apply` hat der Cluster eine neue Adresse und
neue Zertifikate. Ohne die Option bleibt der alte, ungültige Eintrag stehen.

**Wann wiederholen:** Nach jedem Neuaufbau des Clusters. Sonst nie.

---

## ③ Die kubeconfig – was drin steht

```bash
kubectl config view          # Inhalt anzeigen (Geheimnisse werden ausgeblendet)
```

Sie hat drei Listen und einen Zeiger:

```yaml
clusters:                          # WOHIN?
- name: aks-dplab
  cluster:
    server: https://dplab-….hcp.germanywestcentral.azmk8s.io:443   # Adresse des API-Servers
    certificate-authority-data: …  # damit kubectl prüfen kann, dass es wirklich DEIN Cluster ist

users:                             # ALS WER?
- name: clusterUser_rg-dplab-aks_aks-dplab
  user:
    client-certificate-data: …     # dein Ausweis gegenüber dem Cluster
    client-key-data: …
    token: …

contexts:                          # KOMBINATION: welcher Cluster + welcher User (+ Namespace)
- name: aks-dplab
  context:
    cluster: aks-dplab
    user: clusterUser_rg-dplab-aks_aks-dplab
    namespace: dagster             # optional, siehe ④

current-context: aks-dplab         # ZEIGER: welcher Context gerade gilt
```

| Teil | Frage, die er beantwortet |
|---|---|
| `clusters` | Wohin schicke ich die Anfrage, und wie erkenne ich den echten Server? |
| `users` | Mit welchem Ausweis melde ich mich beim Cluster an? |
| `contexts` | Welche Kombination aus Cluster + User (+ Namespace) gehört zusammen? |
| `current-context` | Welche Kombination benutze ich **jetzt**? |

### Wichtig: Dein Lab-Cluster nutzt ein Zertifikat, nicht dein `az login`

Dein Cluster ist **ohne Entra-ID-Integration** gebaut (kein entsprechender Block in `infra/aks/main.tf`).
Deshalb enthält die kubeconfig ein **Client-Zertifikat** – und `kubectl` braucht danach **kein
`az login` mehr**. Folgen:

- Wer die Datei `~/.kube/config` hat, ist **Admin des Clusters**. Niemals committen oder teilen.
- Nach `terraform destroy` ist das Zertifikat wertlos.

**In Firmen ist das meist anders:** Dort ist der Cluster mit Entra ID verbunden. Die kubeconfig enthält
dann statt eines Zertifikats einen Aufruf von **`kubelogin`**, der bei **jedem** `kubectl`-Befehl ein
Entra-Token holt. Vorteil: Rechte hängen an der Person, Entzug wirkt sofort, MFA greift.

| | Dein Lab | Typisch in Firmen |
|---|---|---|
| kubeconfig enthält | Client-Zertifikat | `exec: kubelogin …` |
| `kubectl` braucht `az login` | nein (nur einmal für ②) | ja, bei jedem Aufruf |
| Rechte im Cluster | Admin | per Kubernetes-RBAC oder Azure RBAC pro Person/Gruppe |

---

## ④ Context und Namespace – warum

```bash
kubectl config get-contexts                  # alle Contexts, * = aktiv
kubectl config current-context               # welcher gilt jetzt?
kubectl config use-context aks-dplab         # umschalten
kubectl config set-context --current --namespace=dagster   # Standard-Namespace setzen
```

**Warum Contexts:** Sobald du mehr als einen Cluster hast – z. B. dein Lab **und** einen Cluster in der
Firma – liegen alle in derselben kubeconfig. Der Context entscheidet, **welchen du gerade bedienst**.
Klassischer Fehler: `kubectl delete …` im falschen Context. Deshalb vor riskanten Befehlen immer
`kubectl config current-context`.

**Warum der Namespace im Context:** Ohne ihn gilt `default`, und `kubectl get pods` zeigt
„No resources found in default namespace“ – obwohl alles läuft (nur eben in `dagster`).
Entweder bei jedem Befehl `-n dagster` anhängen oder einmal als Standard setzen.

**`helm` benutzt dieselbe kubeconfig und denselben Context.** Ein `helm upgrade` landet also immer in
dem Cluster, auf den `current-context` zeigt.

---

## Drei Anmeldungen im Projekt – nicht verwechseln

| Wer | bei wem | womit | Doku |
|---|---|---|---|
| **Du** | Azure | `az login` (Entra-Token in `~/.azure/`) | dieses Dokument, ① |
| **Du** | Kubernetes | Zertifikat in `~/.kube/config` | dieses Dokument, ②–④ |
| **Pod** (Code-Server, Runs) | Azure | Workload Identity: ServiceAccount-Token → Federated Credential → Azure-Token | `federated-credential-explained.md` |

---

## Zusammengefasst: Der Ablauf bei jeder Session

```bash
az login                                                       # nur falls abgelaufen
az aks get-credentials -g rg-dplab-aks -n aks-dplab --overwrite-existing   # nur nach Neuaufbau
kubectl config current-context                                 # richtiger Cluster?
kubectl config set-context --current --namespace=dagster       # optional
kubectl get nodes                                              # Verbindung ok?
```

---

# Teil 2: Befehle für den Alltag

Alle Befehle setzen voraus, dass der Standard-Namespace `dagster` gesetzt ist. Sonst `-n dagster`
anhängen.

## Begriffe: Deployment, Pod, Container

```
Deployment  dagster-daemon                         ← Bauplan + Aufpasser: „Es soll 1 Pod davon laufen“
  └── ReplicaSet  dagster-daemon-5dd4d65684        ← eine Version des Bauplans
        └── Pod  dagster-daemon-5dd4d65684-vllt8   ← das laufende Ding, auf einem Node
              ├── Init-Container  check-db-ready                          (läuft zuerst, endet)
              ├── Init-Container  init-user-deployment-data-platform-lab  (läuft danach, endet)
              └── Container       dagster                                 (läuft dauerhaft)
```

- **Ein Deployment ist kein Pod**, sondern die Beschreibung. Löschst du den Pod, legt das Deployment
  einen neuen an.
- **Pod-Name** = Deployment + ReplicaSet-Hash + Zufall.
- **Pod** = kleinste Einheit auf einem Node, eigene IP, kann mehrere Container enthalten.
- **Container** = ein laufendes Image, wie bei Docker.
- **Postgres** ist ein **StatefulSet**: fester Name (`-0`) und eigene Disk.
- **Run-Pods** gehören zu einem **Job**, den der Daemon pro Run anlegt.

## Überblick: Was läuft?

| Befehl | Zeigt |
|---|---|
| `kubectl get pods` | Pods und Status |
| `kubectl get pods -o wide` | zusätzlich IP und Node |
| `kubectl get pods -w` | live (Ctrl+C beendet) |
| `kubectl get all` | Deployments, ReplicaSets, Pods, Services, Jobs |
| `kubectl get pods -A` | alle Namespaces, auch `kube-system` |
| `kubectl top pods` / `kubectl top nodes` | echter CPU-/RAM-Verbrauch (nicht Requests) |
| `helm list` | installierte Releases und Revision |

## Debuggen: Warum läuft etwas nicht?

| Befehl | Wann |
|---|---|
| `kubectl describe pod <pod>` | **Immer zuerst.** Ganz unten bei **Events** steht der Grund. |
| `kubectl get events --sort-by=.lastTimestamp` | alle Ereignisse im Namespace, neueste unten |
| `kubectl describe node` | Pod bleibt `Pending`: `Allocatable` und `Allocated resources` |
| `kubectl get pod <pod> -o yaml` | das komplette Objekt, wie es im Cluster steht |

| Status | Bedeutung | Nächster Befehl |
|---|---|---|
| `Pending` | kein Node passt | `describe pod` → Events, dann `describe node` |
| `ImagePullBackOff` | Image nicht gefunden / kein Zugriff | `describe pod` → Events (Tag prüfen) |
| `Init:0/2` | Init-Container laufen bzw. warten | `logs <pod> -c <init-name>` |
| `CrashLoopBackOff` | Programm stürzt immer wieder ab | `logs <pod> --previous` |
| `Running`, aber `0/1` | läuft, Readiness-Probe noch nicht ok | `describe pod` → Events |

### Erlebte Beispiele

| Symptom | Ursache | Gefunden mit |
|---|---|---|
| Code-Server `ImagePullBackOff` | Tag `dev` existierte nicht in ghcr.io | `describe pod` → Events |
| Run-Pod `Pending`, NODE `<none>` | `Insufficient cpu`: Run wollte 250m, frei waren ~223m | `describe pod` → Events, `describe node` |
| Daemon/Webserver `Init:0/2` | warten auf Postgres (`check-db-ready`) | `logs <pod> -c check-db-ready` |

## Logs

```bash
kubectl logs deploy/dagster-daemon             # Hauptcontainer eines Deployments
kubectl logs deploy/dagster-daemon -f          # live
kubectl logs deploy/dagster-daemon --tail=50   # nur die letzten 50 Zeilen
kubectl logs <pod> -c check-db-ready           # bestimmter (Init-)Container
kubectl logs <pod> --previous                  # vom abgestürzten Vorgänger
kubectl logs job/<job-name> -f                 # Run-Pod eines Dagster-Runs
```

Welche Container hat ein Pod?

```bash
kubectl get pod <pod> -o jsonpath='{.spec.initContainers[*].name}{" | "}{.spec.containers[*].name}{"\n"}'
```

## In den Pod hineinschauen

```bash
kubectl exec deploy/dagster-daemon -- env                    # Umgebungsvariablen
kubectl exec -it deploy/dagster-dagster-user-deployments-data-platform-lab -- bash   # Shell (exit zum Verlassen)
```

## UI erreichen

```bash
kubectl port-forward svc/dagster-dagster-webserver 3000:80   # → http://localhost:3000
```

Tunnel: Mac `localhost:3000` → API-Server → Node → Webserver-Pod Port 80. Läuft bis Ctrl+C.

## Eingreifen

```bash
kubectl delete pod <pod>                           # Pod neu starten (Deployment legt neuen an)
kubectl rollout restart deploy/dagster-daemon      # alle Pods eines Deployments neu starten
helm upgrade dagster deploy/helm/data-platform-lab --reuse-values --set …   # Konfiguration ändern
helm history dagster                               # Revisionen
helm rollback dagster 1                            # zurück zu Revision 1
kubectl delete namespace dagster                   # ALLES weg, inkl. Run-Jobs und Postgres-Disk
```

`helm uninstall` löscht nur, was Helm angelegt hat. Run-Jobs (vom Daemon) und die Postgres-Disk
(PVC vom StatefulSet) bleiben liegen – `kubectl delete namespace` nimmt alles mit.

---

## Für den Alltag reichen fünf

```bash
kubectl get pods -w
kubectl describe pod <pod>
kubectl logs -f <pod>
kubectl top pods
kubectl port-forward svc/dagster-dagster-webserver 3000:80
```

Und ein Satz: **Wenn ein Pod nicht startet – `kubectl describe pod`, ganz unten bei Events lesen.**
