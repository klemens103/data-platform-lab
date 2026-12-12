# Helm erklärt – vom Chart zu den Kubernetes-Objekten

Was Helm in diesem Projekt tut, welche Datei wofür da ist, woher die Namen in `values.yaml` kommen
und welche Kubernetes-Objekte am Ende entstehen.

Chart: [`deploy/helm/data-platform-lab/`](../deploy/helm/data-platform-lab/) ·
Installation: [`deploy/README.md`](../deploy/README.md)

---

## 1. Was Helm ist

Helm ist ein **Vorlagen-Ausfüller mit Abschickknopf und Gedächtnis** – wie ein Serienbrief:

```
Vorlage:   templates/*.yaml        "replicas: {{ .Values.dagsterWebserver.replicaCount }}"
Daten:     values.yaml + --set     dagsterWebserver.replicaCount = 1
Ergebnis:  Kubernetes-YAML         "replicas: 1"
```

| Befehl | Ausfüllen | An den Cluster schicken | Als Release merken |
|---|---|---|---|
| `helm template` | ✅ | ❌ | ❌ |
| `helm install` / `helm upgrade --install` | ✅ | ✅ | ✅ |

Helm **startet nichts** und **baut keine Images**. Es erzeugt nur Beschreibungen (YAML). Was daraus
wird – Pods starten, Images ziehen – macht Kubernetes. Ohne Helm müsste man dieselben ~24 YAMLs von Hand
schreiben und mit `kubectl apply -f` schicken.

---

## 2. Die Dateien

### Im Repo (8 Dateien)

```
deploy/helm/data-platform-lab/
├── Chart.yaml
├── Chart.lock
├── values.yaml
├── .helmignore
└── templates/
    ├── _helpers.tpl
    ├── serviceaccount.yaml
    ├── configmap-env.yaml
    └── NOTES.txt
```

| Datei | Wozu |
|---|---|
| `Chart.yaml` | Name, Version (`version` = dieser Chart, `appVersion` = Dagster) und **`dependencies`**: „ich brauche den offiziellen Chart `dagster` 1.13.32“ |
| `Chart.lock` | exakt aufgelöste Abhängigkeit mit Prüfsumme (wie `uv.lock`) |
| `values.yaml` | alle Einstellungen – für unsere Vorlagen **und** (unter `dagster:`) für den Dagster-Chart |
| `.helmignore` | Dateimuster, die Helm ignoriert (wie `.dockerignore`) |
| `templates/serviceaccount.yaml` | **unsere** Vorlage → ServiceAccount `dagster-user` mit Azure-Annotation. Bricht mit `fail` ab, wenn die Client-ID fehlt |
| `templates/configmap-env.yaml` | **unsere** Vorlage → ConfigMap `data-platform-lab-env` (`AZURE_CREDENTIAL_CHAIN=workload_identity`, `LAKE_STORAGE_ACCOUNT`) – die Env-Variablen, die `lake.py` und `profiles.yml` lesen |
| `templates/_helpers.tpl` | Textbausteine (Labels). `_` am Anfang = erzeugt selbst kein Objekt |
| `templates/NOTES.txt` | Text, der nach `helm install` angezeigt wird. Kein Kubernetes-Objekt |

Unser eigener Chart erzeugt also nur **2 Objekte**. Der Rest kommt aus der Abhängigkeit.

### Nur lokal: die Abhängigkeit

```
deploy/helm/data-platform-lab/charts/dagster-1.13.32.tgz
```

- wird von `helm dependency build` heruntergeladen (laut `Chart.lock`)
- ist **gitignored** – nicht im Repo, jederzeit reproduzierbar
- enthält den kompletten offiziellen Dagster-Chart mit **dessen** Vorlagen und Standardwerten

Hineinsehen:

```bash
tar tzf deploy/helm/data-platform-lab/charts/dagster-1.13.32.tgz | grep -E "values.yaml|deployment|statefulset"
```

```
dagster/values.yaml                                                   ← Standardwerte = Schnittstelle
dagster/templates/deployment-webserver.yaml                           → Webserver
dagster/templates/deployment-daemon.yaml                              → Daemon
dagster/charts/dagster-user-deployments/templates/deployment-user.yaml → Code-Server (dein Image)
dagster/charts/postgresql/templates/statefulset.yaml                  → Postgres
(+ celery / flower / rabbitmq – per Werte abgeschaltet)
```

**Die 4 Dagster-Pods sind nirgends in unserem Repo definiert.** Ihre Vorlagen haben die Dagster-Entwickler
geschrieben. Wir liefern nur Werte dafür.

---

## 3. Woher die Namen in `values.yaml` kommen

### Die Verbindung steckt im Inhalt der Vorlage, nicht im Dateinamen

Helm rendert **jede** Datei in `templates/`, egal wie sie heißt. Welche Werte sie nutzt, steht in ihr selbst.
Aus dem Dagster-Chart (`templates/helpers/_deployment-webserver.tpl`):

```yaml
replicas: {{ $_.Values.dagsterWebserver.replicaCount }}
```

`dagsterWebserver` ist ein Name, den sich **die Autoren des Dagster-Charts** ausgedacht haben – ihre Schnittstelle.
Hätten sie `.Values.ui.replicaCount` geschrieben, hieße der Schlüssel `ui:`. Ein Schlüssel kann von vielen
Vorlagen gelesen werden (`dagsterWebserver` von 11: Deployment, Service, ConfigMap, Ingress, …).

### So arbeitet man mit einem fremden Chart

1. **Standardwerte ansehen** – die `values.yaml` des fremden Charts ist die dokumentierte Schnittstelle:
   ```bash
   helm show values dagster/dagster --version 1.13.32 > ~/dagster-defaults.yaml
   grep -n -A12 "^dagsterWebserver:" ~/dagster-defaults.yaml
   ```
2. **Nur die Schlüssel, die du ändern willst**, in die eigene `values.yaml` übernehmen.
3. Alles andere bleibt auf dem Standardwert.
4. **Vorlagen** nur lesen, wenn unklar ist, was ein Wert bewirkt: `grep -rn "Values.<schlüssel>"`.

### Welche Namen müssen zu etwas passen

**a) Helm-Struktur** – Werte für einen Unter-Chart stehen unter dessen Namen:

| Schlüssel in `values.yaml` | muss passen zu |
|---|---|
| `dagster:` | `name: dagster` unter `dependencies` in `Chart.yaml` |
| `dagster.dagster-user-deployments:` | Unter-Chart-Name im Dagster-Chart |
| `dagster.postgresql:` | Unter-Chart-Name im Dagster-Chart |

**b) Von Vorlagen gelesen** – vom Chart-Autor festgelegt:

| Schlüssel | gelesen von |
|---|---|
| `dagster.dagsterWebserver.*`, `dagsterDaemon.*`, `runLauncher.*`, `postgresql.*` | Vorlagen im Dagster-Chart |
| `dagster.dagster-user-deployments.deployments[]` (`image`, `port`, `dagsterApiGrpcArgs`, `labels`, `envConfigMaps`, …) | `deployment-user.yaml` im Dagster-Chart |
| `workloadIdentity.clientId`, `serviceAccount.name` | **unsere** `serviceaccount.yaml` |
| `lake.storageAccount` | **unsere** `configmap-env.yaml` |

**c) Außerhalb von Helm** – hier meldet Helm **nie** einen Fehler; man merkt es erst im Cluster:

| Wert | muss identisch sein mit | Fehler sonst |
|---|---|---|
| `serviceAccount.name: dagster-user` | `dagster-user-deployments.serviceAccount.name` **und** `subject` in `infra/aks/main.tf` | `AADSTS70021` |
| Namespace `dagster` (`helm install -n`) | `subject` in `infra/aks/main.tf` | `AADSTS70021` |
| `envConfigMaps[].name: data-platform-lab-env` | `metadata.name` in `templates/configmap-env.yaml` | Pod startet nicht |
| `labels: azure.workload.identity/use: "true"` | exakt dieser Text (Azure-Webhook) | keine `AZURE_*`-Variablen |
| `image.repository` + Tag | Name aus `docker build -t` / `docker push` | `ImagePullBackOff` |
| `dagsterApiGrpcArgs: ["-m", "orchestration.definitions"]` | `dagster/orchestration/definitions.py` | Code-Server crasht |
| `lake.storageAccount` | Storage Account aus `infra/foundation` | `403` / nicht gefunden |

**Tippfehler:** Ohne Prüfschema wird ein unbekannter Schlüssel stillschweigend ignoriert. Der Dagster-Chart hat
eine `values.schema.json`, die viele Fehler abfängt.

---

## 4. Der Ablauf in Helm, Schritt für Schritt

### Schritt 1 – Chart laden
`Chart.yaml` lesen, `charts/*.tgz` entpacken (im Speicher). Es entsteht ein Baum:

```
data-platform-lab           unsere templates/ + values.yaml
└── dagster                 dessen templates/ + values.yaml (Standardwerte)
    ├── dagster-user-deployments
    └── postgresql
```

### Schritt 2 – Werte zusammenführen
Pro Chart, später gewinnt:

```
① Standardwerte des Charts selbst        (dagster/values.yaml im .tgz)
② was der Eltern-Chart dafür angibt        (unsere values.yaml unter "dagster:")
③ -f <datei>
④ --set …                                 (gewinnt immer)
```

- **Maps** werden Schlüssel für Schlüssel gemischt: Wer nur `dagsterWebserver.resources` angibt, behält alle anderen Standardwerte.
- **Listen** werden **komplett ersetzt**. Darum braucht `--set …deployments[0].image.tag=…` zusätzlich `-f values.yaml` – sonst bestünde der Listeneintrag nur noch aus `image.tag`.
- Jeder Unter-Chart sieht nur **seinen** Teil, ohne Präfix: Der Dagster-Chart liest `.Values.dagsterWebserver`, nicht `.Values.dagster.dagsterWebserver`.

### Schritt 3 – Werte prüfen
Gegen `values.schema.json`, falls vorhanden. Fehler → Abbruch.

### Schritt 4 – Vorlagen rendern
Jede Datei in jedem `templates/` im Baum (Go-Templates):

| Konstrukt | Wirkung | Beispiel hier |
|---|---|---|
| `{{ .Values.x }}` | Wert einsetzen | Image-Name, Client-ID |
| `{{ if … }}` | Objekt nur unter Bedingung | Celery/RabbitMQ fallen weg |
| `{{ range … }}` | ein Objekt pro Listeneintrag | ein Code-Server-Deployment pro `deployments[]` |
| `{{ include "…" }}` | Baustein aus `_*.tpl` einfügen | Labels |
| `{{ fail "…" }}` | Abbruch mit Meldung | fehlende Client-ID |
| `.Release.Name`, `.Release.Namespace` | eingebaute Variablen | `dagster` → `dagster-dagster-webserver` |

`_*.tpl` erzeugt keine Ausgabe, `NOTES.txt` wird nur angezeigt.

### Schritt 5 – Ausgeben
- **`helm template`**: alle YAMLs, getrennt durch `---`, mit `# Source: <vorlage>` davor. **Ende.**
- **`helm install`** macht weiter:
  6. Objekte sortieren (ServiceAccount, Secret, ConfigMap, Role, RoleBinding, Service vor Deployment/StatefulSet)
  7. an den API-Server schicken
  8. Release speichern: Secret `sh.helm.release.v1.dagster.v<revision>` (Werte + gerendertes Ergebnis) → Basis für `helm upgrade`, `helm history`, `helm rollback`
  9. `NOTES.txt` anzeigen

---

## 5. Das Ergebnis – 24 Objekte und warum Kubernetes sie braucht

```bash
helm template dagster deploy/helm/data-platform-lab -f deploy/helm/data-platform-lab/values.yaml \
  --set workloadIdentity.clientId=x | grep "^kind:" | sort | uniq -c
```

| Objekt | Anz. | Wozu in Kubernetes | Hier |
|---|---|---|---|
| **Deployment** | 3 | „halte N Pods dieser Art am Leben“, ersetzt abgestürzte, macht Rolling Updates | Webserver, Daemon, Code-Server |
| **StatefulSet** | 1 | wie Deployment, aber fester Name (`…-0`) und **eigene Disk**, die Neustarts überlebt | Postgres (Run-Historie) |
| **Service** | 4 | feste Adresse + DNS-Name vor Pods, deren IPs wechseln | `dagster-dagster-webserver:80`, `data-platform-lab:3030` (Code-Server), Postgres ×2 |
| **ConfigMap** | 8 | Konfiguration außerhalb des Images, als Env-Variablen oder Dateien im Pod | `dagster.yaml`, `workspace.yaml`, Env-Variablen, **unsere** `data-platform-lab-env` |
| **Secret** | 2 | wie ConfigMap, für Vertrauliches | Postgres-Passwort |
| **ServiceAccount** | 2 | Identität eines Pods gegenüber der Kubernetes-API | `dagster` (Webserver, Daemon), **unser** `dagster-user` (Code-Server, Run-Pods) |
| **Role** | 2 | Kubernetes-Rechte im Namespace („darf Jobs/Pods anlegen“) | Run-Pods starten und überwachen |
| **RoleBinding** | 2 | „dieser ServiceAccount bekommt diese Role“ | verbindet Role ↔ ServiceAccounts |

**Keine Pods.** Helm erzeugt nur die Objekte *darüber*. Pods macht Kubernetes aus Deployments/StatefulSet.
Run-Pods legt später der Daemon zur Laufzeit an (Job über die Kubernetes-API) – sie stehen nicht im Chart.

### Images in den Objekten

```
docker.io/dagster/dagster-celery-k8s:1.13.32   Webserver, Daemon   (fertig von Dagster)
docker.io/library/postgres:14.25               Postgres
docker.io/busybox:1.37.0                       Init-Container ("warte auf Postgres / Code-Server")
ghcr.io/klemens103/data-platform-lab:<tag>     Code-Server         (DEIN Image – nur hier)
```

Dagster ist zweigeteilt: **das System** (Webserver, Daemon, Postgres – bei allen gleich, fertige Images) und
**dein Code** (dein Image). Webserver und Daemon fragen den Code-Server über das Netzwerk, welche Assets es gibt.

### Wo das `CMD` aus dem Dockerfile überschrieben wird

| Dockerfile | Kubernetes-Container |
|---|---|
| `ENTRYPOINT` | `command:` ersetzt es |
| `CMD` | `args:` ersetzt es |

Im gerenderten Code-Server-Deployment:

```yaml
image: "ghcr.io/klemens103/data-platform-lab:6c05db0"
args: ["dagster", "api", "grpc", "-h", "0.0.0.0", "-p", "3030",
       "--fixed-server-id", "55b6d4…", "-m", "orchestration.definitions"]
```

`args:` ersetzt das `CMD` komplett. `--fixed-server-id` ist eine Prüfsumme, an der der Webserver erkennt, dass
sich der Code geändert hat. Das `CMD` im Dockerfile gilt nur für `docker run` lokal.

---

## 6. ServiceAccount – nur in Kubernetes relevant?

**Ja, in erster Linie.** Azure und Entra ID kennen ihn nicht. Er hat zwei Aufgaben:

**1. In Kubernetes (immer):** Rechte gegenüber der Kubernetes-API, über Role + RoleBinding.

```
Daemon (ServiceAccount dagster) → API-Server: "lege Job dagster-run-… an"
API-Server: RoleBinding 'dagster' → Role erlaubt Jobs anlegen? → ok
```

Kubernetes-RBAC ist gebaut wie Azure-RBAC: **wer** (ServiceAccount) + **was** (Role) + **wo** (Namespace).

**2. Als Brücke nach Azure (nur mit Workload Identity):** Allein kann `dagster-user` in Azure nichts. Erst
- das **Federated Credential** (Terraform: „vertraue `system:serviceaccount:dagster:dagster-user` aus diesem Cluster“) und
- die **Annotation** `azure.workload.identity/client-id` (Helm)

machen ihn zu `id-dplab-dagster` mit Zugriff auf den Lake.

```
        nur Kubernetes                 │            Brücke             │         nur Azure
dagster-user ──RoleBinding──▶ Rechte   │  Federated Credential + Annot. │ id-dplab-dagster ──Rolle──▶ Lake
```

Deshalb legt **unser** Chart den ServiceAccount an (`serviceAccount.create: false` beim Dagster-Chart):
Der Dagster-Chart kann die Azure-Annotation nicht setzen. Details: [workload-identity.md](workload-identity.md).

---

## 7. Zum Ausprobieren (ohne Cluster)

```bash
cd ~/Documents/data-platform-lab
CHART=deploy/helm/data-platform-lab

# Abhängigkeit holen
helm repo add dagster https://dagster-io.github.io/helm
helm dependency build $CHART

# Chart prüfen – einmal ohne Client-ID (fail greift), einmal mit
helm lint $CHART
helm lint $CHART --set workloadIdentity.clientId=x

# Schnittstelle des Dagster-Charts
helm show values dagster/dagster --version 1.13.32 > ~/dagster-defaults.yaml
grep -n -A12 "^dagsterWebserver:" ~/dagster-defaults.yaml

# Wo liest die Vorlage den Wert?
tar xzf $CHART/charts/dagster-1.13.32.tgz -C /tmp
grep -rn "Values.dagsterWebserver.replicaCount" /tmp/dagster/templates

# Rendern und ansehen
helm template dagster $CHART -n dagster -f $CHART/values.yaml \
  --set workloadIdentity.clientId=x \
  --set "dagster.dagster-user-deployments.deployments[0].image.tag=6c05db0" > ~/rendered.yaml
grep "^kind:" ~/rendered.yaml | sort | uniq -c        # welche Objekte
grep -E "^# Source:|^kind:" ~/rendered.yaml | paste - - # welche Vorlage → welches Objekt
grep "image:" ~/rendered.yaml | sort -u               # welche Images
grep '"api", "grpc"' ~/rendered.yaml                  # CMD-Override

# Einen Wert ändern und den Effekt sehen
helm template dagster $CHART -f $CHART/values.yaml --set workloadIdentity.clientId=x \
  --set dagster.dagsterWebserver.replicaCount=3 | grep -A20 "name: dagster-dagster-webserver$" | grep replicas
```

Mit Cluster (nach `helm install`):

```bash
helm list -n dagster                         # Releases
helm get values dagster -n dagster           # welche Werte DU gesetzt hast
helm get manifest dagster -n dagster         # was tatsächlich geschickt wurde
helm history dagster -n dagster              # Revisionen
kubectl get secrets -n dagster | grep helm   # Helms Gedächtnis
```

---

## 8. Kurzfassung

- **Helm = Vorlagen + Werte → Kubernetes-YAML**, optional abschicken und als Release merken.
- Unser Chart ist ein **Umbrella**: er bindet den offiziellen Dagster-Chart ein, liefert Werte dafür
  (`dagster:` in `values.yaml`) und legt zwei eigene Objekte dazu (ServiceAccount, ConfigMap).
- Die **Namen in `values.yaml`** sind die Schnittstelle des jeweiligen Charts – nachschlagen in dessen
  `values.yaml` (`helm show values`), nur überschreiben, was man ändern will.
- Ergebnis: 24 Objekte (Deployments, StatefulSet, Services, ConfigMaps, Secrets, ServiceAccounts, Roles,
  RoleBindings) – **keine Pods**; die macht Kubernetes daraus.
