# Docker-Images, Tags, `docker run` – und welche Dagster-Prozesse daraus laufen

Drei Teile:
1. **Images und Tags** – bauen, etikettieren, pushen
2. **`docker run` und `CMD`** – was beim Starten eines Containers passiert
3. **Die Dagster-Prozesse** – Webserver, Daemon, Code-Server, Run: wer startet wie, wer lädt welchen Code

---

# Teil 1: Images und Tags

## Image, Digest, Tag

- Ein **Image** = Dateischichten (Layers) + Konfiguration (z. B. `CMD`, `ENV`, `USER`).
- Eindeutig erkennbar am **Digest** (`sha256:01c1f3…`) – ein Fingerabdruck des Inhalts.
- Ein **Tag** ist nur ein **Etikett**, das auf einen Digest zeigt.

```
ghcr.io/klemens103/data-platform-lab:6c05db0  ──┐
                                                ├──►  Image sha256:52663a…
ghcr.io/klemens103/data-platform-lab:latest ────┘

ghcr.io/klemens103/data-platform-lab:fix1  ────────►  Image sha256:3f2a…
```

| Regel | Folge |
|---|---|
| Ein Image kann **viele Tags** haben | mehrere Etiketten, gleicher Inhalt |
| Ein Tag zeigt auf **genau ein** Image | pusht man denselben Tag mit neuem Inhalt, **wandert das Etikett** – das alte Image ist unter diesem Namen weg |
| `docker tag` **kopiert nichts** | hängt nur ein weiteres Etikett an |

## Der Name enthält das Ziel

```
ghcr.io / klemens103 / data-platform-lab : fix1
└──┬──┘   └───┬───┘    └──────┬───────┘   └┬─┘
Registry   Besitzer     Repository        Tag
```

- `docker push` hat **kein separates Ziel-Argument** – **der Name ist das Ziel**.
- Ohne Registry im Namen ergänzt Docker `docker.io/library/…` (Docker Hub).
- Dasselbe im Pod: `image: ghcr.io/…:fix1` sagt dem Node, **von welchem Server** er lädt.

## Bauen → Etikett → Pushen

Alles aus dem Repo-Root (dort liegt das `Dockerfile`).

**Variante A – Etikett gleich beim Bauen:**
```bash
cd ~/Documents/data-platform-lab
TAG=$(date +%Y%m%d%H%M%S)                                   # z. B. 20261215094112
docker build --platform linux/amd64 -t ghcr.io/klemens103/data-platform-lab:$TAG .
docker push ghcr.io/klemens103/data-platform-lab:$TAG
echo $TAG                                                    # für helm --set …image.tag=$TAG
```

**Variante B – erst lokal bauen, dann etikettieren, dann pushen:**
```bash
docker build --platform linux/amd64 -t data-platform-lab:$TAG .                         # lokaler Name
docker tag data-platform-lab:$TAG ghcr.io/klemens103/data-platform-lab:$TAG              # Etikett mit Registry
docker push ghcr.io/klemens103/data-platform-lab:$TAG
```

Beide ergeben **dasselbe Image** (gleiche ID). B ist praktisch, wenn man erst lokal testen will.

| Teil | Bedeutung |
|---|---|
| `--platform linux/amd64` | Mac = ARM, AKS-Node = x86. Ohne: `exec format error` auf dem Node |
| `-t …` | Etikett (mehrfach möglich: `-t a -t b`) |
| `.` | Build-Kontext: dieser Ordner; was ausgeschlossen wird, regelt `.dockerignore` |

**Voraussetzungen:**
```bash
open -a Docker                       # Docker Desktop muss laufen (sonst: docker.sock: no such file)
gh auth refresh -s write:packages    # einmalig: Recht, Images zu pushen
gh auth token | docker login ghcr.io -u klemens103 --password-stdin   # bei "denied" wiederholen
```

**Prüfen:**
```bash
docker images ghcr.io/klemens103/data-platform-lab \
  --format "table {{.Tag}}\t{{.ID}}\t{{.CreatedAt}}\t{{.Size}}"          # lokal, mit genauer Zeit
docker buildx imagetools inspect ghcr.io/klemens103/data-platform-lab:$TAG  # in der Registry
docker image inspect ghcr.io/klemens103/data-platform-lab:$TAG --format '{{json .Config.Cmd}}'  # CMD im Image
```

**Nur umetikettieren, direkt in der Registry** (kein Build, kein Download):
```bash
docker buildx imagetools create -t ghcr.io/klemens103/data-platform-lab:dev \
  ghcr.io/klemens103/data-platform-lab:6c05db0
```

## Cache, CREATED und Größe

- **Cache:** Gleicher Befehl + gleiche Eingabedateien = gleiche Schicht (`CACHED`). Ist alles gecacht,
  entsteht **kein neues Image** – gleiche ID, gleiche CREATED-Zeit wie beim ersten Build.
- **CREATED** = wann dieser **Inhalt** zuerst gebaut wurde, nicht wann zuletzt `docker build` lief.
- **Neue ID** nur, wenn sich eine Dockerfile-Zeile, eine per `COPY` kopierte Datei oder das Basisimage ändert.
- **Reihenfolge im Dockerfile zählt:** Ab der ersten geänderten Zeile wird alles danach neu gebaut.
  Deshalb stehen seltene Änderungen (Dependencies) oben, häufige (Code) unten.
- **`docker build .` ohne `-t`** erzeugt ein Image ohne Namen (`<none>`). Es erscheint nicht, wenn man
  nach Namen filtert: `docker images --filter dangling=true`. ID direkt ausgeben: `docker build -q .`
- **Größe:** Images teilen sich Schichten. `docker images` zählt geteilte Schichten bei jedem Image mit;
  Docker Desktop zeigt zudem komprimiert + entpackt. Echter Verbrauch: `docker system df`.
  Über das Netz (Node-Pull) gehen nur die komprimierten Schichten (bei uns ~757 MB).

```bash
docker system df            # echter Platzverbrauch
docker image prune          # namenlose Images löschen
docker image rm <id>        # bestimmtes Image löschen
```

## Warum nie denselben Tag (`dev`) überschreiben

| Problem | Folge |
|---|---|
| **Node-Cache** | Bei `imagePullPolicy: IfNotPresent` lädt ein Node, der `dev` schon hat, **nie** neu → alter Code läuft weiter |
| **Kein Rollout** | Tag in den Values unverändert → Helm sieht keinen Unterschied → kein neuer Pod |
| **Keine Nachvollziehbarkeit** | „Welcher Code läuft?“ – `dev`. Rollback auf „altes dev“ unmöglich |

## Tags im Enterprise-Umfeld

Jeder Build bekommt einen **eindeutigen, unveränderlichen** Tag. Typisch:

| Muster | Beispiel | Wofür |
|---|---|---|
| **Git-SHA** | `a1b2c3d` | Standard – sofort sichtbar, welcher Commit |
| Branch + SHA | `develop-a1b2c3d` | zusätzlich: woher der Build kommt |
| Branch + Build-Nr. | `develop-1287` | fortlaufend, sortierbar |
| Datum + SHA | `20261215-094112-a1b2c3d` | sortierbar und nachvollziehbar |
| SemVer | `1.4.2` | Releases (aus Git-Tag `v1.4.2`) |
| PR-Nummer | `pr-123` | Testumgebung pro Pull Request |
| `dev`, `latest`, `main` | – | **nur zusätzlich**, nie zum Deployen |

Ablauf: Push/Merge → **CI** baut + pusht mit eindeutigem Tag → Tag wird ins **Deployment-Repo**
geschrieben (Helm-Values / Claim) → **GitOps-Tool** (Flux, Argo CD, Fleetcommander) rollt aus.

**Promotion:** Nicht neu bauen, sondern **dasselbe Image** (gleicher Digest) von dev → staging → prod
weiterreichen, ggf. mit zusätzlichem Etikett (`1.4.2`). Strenge Teams deployen per Digest
(`image: …@sha256:…`). Registries wie ACR/ECR können Tags **unveränderlich** machen.

```bash
TAG=$(git rev-parse --short HEAD)                        # nur sauber, wenn nichts uncommittet ist
TAG=$(date +%Y%m%d-%H%M%S)-$(git rev-parse --short HEAD) # Datum + SHA
```
Erlaubt in Tags: Buchstaben, Ziffern, `.`, `_`, `-` – keine Leerzeichen, kein `:`.

---

# Teil 2: `docker run` und `CMD`

## `RUN` vs. `CMD` im Dockerfile

| | `RUN` | `CMD` |
|---|---|---|
| **Wann** | beim **Bauen** | beim **Starten** eines Containers |
| **Ergebnis** | neue **Schicht** im Image | nur ein **Eintrag in der Konfiguration** |
| **Ausgeführt** | einmal, während `docker build` | bei jedem Start – **falls nicht überschrieben** |

Beim Build wird `CMD` **nicht** ausgeführt. Docker merkt sich nur den Standardbefehl.

## Was bei `docker run` passiert

```
docker run [Optionen] <image> [Befehl]
```

1. **Container anlegen:** Image-Schichten (nur lesbar) + dünne beschreibbare Schicht obendrauf.
2. **Isolieren:** eigenes Dateisystem, eigene Prozesse, eigenes Netz (in der Linux-VM von Docker Desktop).
3. **Genau einen Prozess starten:** den **angegebenen Befehl** – oder, wenn keiner da ist, das **`CMD`**.
4. **Container lebt so lange wie dieser Prozess.** Prozess endet → Container gestoppt.
5. **`--rm`:** gestoppten Container danach löschen.

| Befehl | Was läuft | Dauer |
|---|---|---|
| `docker run --rm <img> ls -ld /opt/dagster/dagster_home` | nur `ls` (überschreibt `CMD`) | ~1 s, kein Dagster |
| `docker run --rm <img> sh -c 'whoami && … && echo OK'` | kleine Shell mit 3 Befehlen | ~1 s, kein Dagster |
| `docker run --rm -p 3030:3030 <img>` | **`CMD`** → Code-Server | bis Ctrl+C |

`-p 3030:3030` macht den Port des Containers auf dem Mac erreichbar.
Wegen `--platform linux/amd64` läuft auf dem ARM-Mac alles **emuliert** (langsamer).

## Unser `CMD`

```dockerfile
CMD ["dagster", "api", "grpc", "-m", "orchestration.definitions", "-h", "0.0.0.0", "-p", "3030"]
```

| Teil | Bedeutung |
|---|---|
| `dagster api grpc` | einen **Code-Server** starten |
| `-m orchestration.definitions` | dieses Modul laden (`dagster/orchestration/definitions.py`) |
| `-h 0.0.0.0` | auf allen Schnittstellen lauschen (mit `127.0.0.1` nur im eigenen Container erreichbar) |
| `-p 3030` | Port |

Beim Start:
1. Python importiert `orchestration.definitions`.
2. Das `Definitions`-Objekt entsteht: Bronze-Assets, dbt-Assets (aus `lakehouse/target/manifest.json`,
   beim Build durch `dbt parse` erzeugt), Jobs, Schedules.
3. gRPC-Server öffnet Port 3030 und **wartet**.
4. Beantwortet nur **Fragen** (Webserver: „Welche Assets?“, Daemon: „Welche Schedules? Welches Image?“).
   **Führt selbst keine Assets aus.**

**In Kubernetes wird das `CMD` nie benutzt:** Der Dagster-Chart setzt `args` im Deployment
(`dagster api grpc -h 0.0.0.0 -p 3030 --fixed-server-id … -m orchestration.definitions`). Da das
Dockerfile kein `ENTRYPOINT` hat, ersetzt `args` das `CMD` komplett. Das `CMD` bleibt als Default für
`docker run` und als Doku.

| Lokal | Im Cluster |
|---|---|
| `docker run <img> <befehl>` überschreibt `CMD` | `args:` im Pod-YAML überschreibt `CMD` |
| Prozess endet → Container stoppt | Deployment: Kubernetes startet neu · Job (Run): Pod wird `Completed` |

## Lokal testen, bevor man pusht

```bash
# Ordner da und dem User dagster?
docker run --rm --platform linux/amd64 ghcr.io/klemens103/data-platform-lab:$TAG \
  ls -ld /opt/dagster/dagster_home

# Genau das, woran der Run scheiterte – als dagster dort schreiben
docker run --rm --platform linux/amd64 ghcr.io/klemens103/data-platform-lab:$TAG \
  sh -c 'whoami && mkdir -p /opt/dagster/dagster_home/logs && echo OK'

# Code-Server lokal starten (Terminal 1) und anfragen (Terminal 2)
docker run --rm --platform linux/amd64 -p 3030:3030 ghcr.io/klemens103/data-platform-lab:$TAG
dagster api grpc-health-check -p 3030
```

## Beispiel aus der Praxis: `Permission denied: '/opt/dagster'`

- Der Chart setzt `DAGSTER_HOME=/opt/dagster/dagster_home` im Run-Pod.
- Dagster legt dort einen Telemetrie-Ordner an.
- Unser Image läuft als `dagster` (nicht root, `USER dagster`) – und `/opt/dagster` fehlte.
- **Fix** im Dockerfile, **vor** `USER dagster` (nur root darf in `/opt`) und **nach** `uv sync`
  (Cache bleibt):
  ```dockerfile
  # DAGSTER_HOME (set by the Helm chart) must exist and be writable for the non-root user
  RUN mkdir -p /opt/dagster/dagster_home && chown -R dagster:dagster /opt/dagster

  USER dagster
  ```
- Neuen Tag bauen + pushen, dann
  `helm upgrade … --reuse-values --set "dagster.dagster-user-deployments.deployments[0].image.tag=$TAG"`.

---

# Teil 3: Die Dagster-Prozesse

## Vier Prozesse, vier Befehle

Webserver und Daemon starten **nicht** mit `dagster api grpc` – sie sind **eigene Programme**.

| Prozess | Befehl (so startet ihn der Helm-Chart) | Image |
|---|---|---|
| **Webserver** | `dagster-webserver -h 0.0.0.0 -p 80 -w /dagster-workspace/workspace.yaml` | offizielles `dagster/dagster-celery-k8s` |
| **Daemon** | `dagster-daemon run -w /dagster-workspace/workspace.yaml` | offizielles `dagster/dagster-celery-k8s` |
| **Code-Server** | `dagster api grpc -h 0.0.0.0 -p 3030 -m orchestration.definitions` | **unser** Image |
| **Run** | `dagster api execute_run '{…}'` | **unser** Image |

`dagster api --help`:
```
grpc               Code-Server starten
grpc-health-check  prüfen, ob ein Code-Server antwortet
execute_run        [INTERNAL] einen Run ausführen        ← läuft im Run-Pod
execute_step       [INTERNAL] einen einzelnen Schritt ausführen
resume_run         [INTERNAL] einen unterbrochenen Run fortsetzen
```
„INTERNAL“ = tippt man nie selbst; der Daemon schreibt es in den Run-Pod.

`dagster-daemon --help`: `run` (Daemon starten), `liveness-check`, `debug`, `wipe`.

## Wer lädt deinen Code?

```
                  ┌──────────────────────────────┐
                  │ Postgres (Instance-Speicher) │  Runs, Events, Schedules
                  └──────────────────────────────┘
                     ▲            ▲            ▲
                     │            │            │
  ┌──────────────┐  ┌┴──────────┐ ┌┴─────────────────────┐
  │  Webserver   │  │  Daemon   │ │ Run-Pod              │
  │ UI, GraphQL  │  │ Schedules │ │ execute_run:         │
  │              │  │ Sensoren  │ │ LÄDT DEINEN CODE     │
  │ kennt deinen │  │ Run-Queue │ │ und FÜHRT ihn AUS    │
  │ Code NICHT   │  │ → legt    │ │ (dbt, DuckDB → Lake) │
  └──────┬───────┘  │ Jobs an   │ └──────────────────────┘
         │ gRPC     └────┬──────┘
         │ :3030         │ gRPC :3030
         ▼               ▼
  ┌────────────────────────────────┐
  │ Code-Server  (dagster api grpc)│  LÄDT DEINEN CODE,
  │ beantwortet nur Fragen         │  führt ihn aber NICHT aus
  └────────────────────────────────┘
```

| | Webserver | Daemon | Code-Server | Run |
|---|---|---|---|---|
| Importiert **unseren** Python-Code | ❌ | ❌ | ✅ | ✅ |
| Führt Assets **aus** | ❌ | ❌ | ❌ | ✅ |
| Braucht **Postgres** (`dagster.yaml`) | ✅ | ✅ | kaum | ✅ (schreibt Events) |
| Braucht **`workspace.yaml`** | ✅ | ✅ | ❌ | ❌ |
| Läuft | dauerhaft | dauerhaft | dauerhaft | einmal pro Run |

**Deshalb** können Webserver und Daemon das offizielle Image nutzen: Sie importieren unseren Code nie,
sondern fragen den Code-Server per gRPC. Unser Image (dbt, DuckDB, Assets) brauchen nur Code-Server
und Runs. Vorteil: Ein Fehler in unserem Code bringt die UI nicht zum Absturz – die Code-Location wird
nur rot markiert.

## `workspace.yaml` – wo ist der Code-Server?

Vom Dagster-Chart als ConfigMap erzeugt und bei Webserver und Daemon als Datei eingehängt:
```yaml
load_from:
  - grpc_server:
      host: data-platform-lab      # Service-Name des Code-Servers (Kubernetes-DNS)
      port: 3030
      location_name: data-platform-lab
```
Denselben Namen prüft der Init-Container `init-user-deployment-…` mit `nslookup data-platform-lab`.

## `dagster dev` – alles in einem (lokal)

```
dagster dev
 ├── dagster-webserver        (Subprozess)
 ├── dagster-daemon run       (Subprozess)
 ├── dagster api grpc …       (Subprozess, unser Code)
 └── Runs als Subprozesse; Speicher: SQLite statt Postgres
```
Der Helm-Chart nimmt genau diese Teile **auseinander** – eigene Pods, Postgres als gemeinsamer Speicher.
Funktional dasselbe, nur verteilt.
