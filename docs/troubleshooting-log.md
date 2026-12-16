# Fehlerbilder & Gelerntes – Dagster auf AKS zum Laufen bringen

Stand 15.12.2026: **Erster grüner Run in AKS** – bronze → dbt (silver/gold) → Lake, per Workload Identity.

---

## Fehlerbilder

| # | Symptom | Ursache | Lösung | Gefunden mit |
|---|---|---|---|---|
| 1 | Code-Server `ImagePullBackOff` | Tag `dev` existierte nicht in ghcr.io | Image mit dem Tag bauen + pushen | `kubectl describe pod` → Events |
| 2 | `docker.sock: no such file or directory` | Docker Desktop lief nicht (CLI = nur Client, Daemon fehlt) | `open -a Docker` | Fehlermeldung |
| 3 | Run-Pod `Pending`, NODE `<none>`, `Insufficient cpu` | Node: 1900m allokierbar, 1677m reserviert, Run wollte 250m | CPU-Request in `values.yaml` 250m → 100m | `describe pod`, `describe node` |
| 4 | Run schreibt in den Lake, endet aber mit `Permission denied: '/opt/dagster'` | Chart setzt `DAGSTER_HOME=/opt/dagster/dagster_home`; Ordner fehlte im Image, Container läuft als non-root | Dockerfile: `mkdir` + `chown` **vor** `USER dagster` | `kubectl logs job/…`, Pod-Spec |
| 5 | Änderung „gemacht“, aber im Cluster alter Wert | `values.yaml` nicht gespeichert bzw. uncommittet verloren | Speichern, **sofort committen** | `kubectl get deploy … -o jsonpath` |
| 6 | NOTES zeigen falschen Tag `:dev` | Tippfehler `--set dasgter.…` → unbekannter Key wird **still ignoriert** | Richtigen Key verwenden | NOTES-Ausgabe, `helm get values` |
| 7 | `UPGRADE FAILED: … missing properties 'name', 'port'` | `--set …deployments[0].image.tag` **ersetzt die ganze Liste** → Schema-Fehler | Tag direkt in `values.yaml` eintragen | Fehlermeldung (Schema) |
| 8 | Neuer Pod `Pending`, alter läuft weiter | **Rolling-Update-Deadlock:** neuer Pod passt nicht, alter wird erst nach dem neuen beendet | CPU-Request senken → neuer passt | `describe pod` → Events |
| 9 | `ErrImagePull`: `no match for platform in manifest` | Image ohne `--platform` gebaut → nur `linux/arm64`, Node ist amd64 | Neu bauen mit `--platform linux/amd64`, neuer Tag | `get events`, `imagetools inspect` |
| 10 | `zsh: no matches found: …[0]…` | zsh deutet `[0]` als Dateimuster | `--set "…"` in Anführungszeichen | Fehlermeldung |

---

## Gelernt

**Debuggen**
- Erster Befehl bei jedem Pod-Problem: `kubectl describe pod` → **Events** ganz unten.
- Fehlermeldungen **bis zum Ende** lesen – der Grund steht oft hinten (`no match for platform`).
- Passt eine Meldung nicht zu den Fakten („NotFound“, obwohl der Tag existiert) → eine Ebene tiefer schauen.
- Pod `Completed` ≠ Run erfolgreich. Entscheidend: `RUN_SUCCESS` im Log bzw. grüner Haken in der UI.
- Nach jedem `helm upgrade`: NOTES lesen (zeigen das tatsächliche Image).

**Docker**
- Der **Name ist das Ziel**: `ghcr.io/klemens103/data-platform-lab:<tag>` – `docker push` hat kein separates Ziel.
- `docker tag` kopiert nichts, hängt nur ein Etikett an. Ein Tag zeigt auf genau ein Image; ein Image kann viele Tags haben.
- **Immer `--platform linux/amd64`** (Mac = ARM, AKS = amd64). Vor dem Push prüfen.
- Ein Tag zeigt auf einen **Index** (Liste von Varianten pro Plattform); der Node sucht seine Plattform darin.
- **Nie denselben Tag überschreiben** (`IfNotPresent` → Node lädt nie neu). Pro Build ein neuer Tag.
- Komplett gecachter Build = **dasselbe Image** (gleiche ID, alte CREATED-Zeit).
- `RUN` läuft beim Bauen, `CMD` beim Starten. `docker run <img> <befehl>` ersetzt `CMD` – genau wie `args` im Pod.
- Im Dockerfile: alles, was root braucht, **vor** `USER`; neue Zeilen möglichst **spät**, damit der Cache bleibt.

**Helm**
- Unbekannte Keys werden **still ignoriert** (Tippfehler fallen nicht auf).
- **Listen werden ersetzt, nicht gemerged** – auch per `--set list[0].feld`.
- `values.schema.json` im Chart fängt kaputte Werte ab, bevor etwas im Cluster landet.
- `NOTES.txt` ist eine Vorlage, die nur **ausgegeben**, nicht an den Cluster geschickt wird.
- `--reuse-values` übernimmt alte `--set`-Werte – auch kaputte. Ohne: frisch aus `values.yaml`.
- Image-Tag gehört in `values.yaml` (versioniert) – wie der Image-Tag im Claim in der Firma.

**Kubernetes**
- **Rolling Update:** neuer Pod zuerst, alter erst danach weg → keine Ausfallzeit. Bei 1 Replikat und knappen
  Ressourcen kann das hängen (Deadlock).
- **Requests** = Reservierung für den Scheduler; **Limits** = Obergrenze (RAM überschritten → OOMKilled).
- `Allocatable` (1900m bei 2 vCPU) minus Summe der Requests = was neue Pods noch bekommen.
- Runs erben die Resources des Code-Servers (`includeConfigInLaunchedRuns`).
- Init-Container laufen vor dem Hauptcontainer (`Init:0/2`); Logs mit `-c <name>`.
- Events sind kurzlebig (~1 h) und kommen von Scheduler, Kubelet und Controllern.
- Ein Node-Pool (`system`), eine VM: Run-Pods laufen isoliert, aber auf **derselben VM** wie alles andere.

**Git / Shell**
- `git switch` (Branch) und `git restore` (Datei) statt des mehrdeutigen `git checkout`.
- Uncommittete Änderungen wandern bei `git switch -c` mit – und gehen leicht verloren.
- zsh: `"…"` schützt Sonderzeichen, Variablen werden trotzdem ersetzt; `'…'` ersetzt nichts.

---

## Befehle, die heute geholfen haben

```bash
# Zustand
kubectl get pods -n dagster -w
kubectl get pods -n dagster -o wide
kubectl get events -n dagster --sort-by=.lastTimestamp | grep -iE "fail|pull" | tail -4

# Warum hängt / scheitert ein Pod?
kubectl describe pod -n dagster <pod> | sed -n '/Events:/,$p'
kubectl describe node | sed -n '/Allocated resources:/,/memory/p'

# Was steht WIRKLICH im Cluster?
kubectl get deploy -n dagster dagster-dagster-user-deployments-data-platform-lab \
  -o jsonpath='{.spec.template.spec.containers[0].image} {.spec.template.spec.containers[0].resources}{"\n"}'
helm get values dagster -n dagster
helm list -n dagster

# Run-Logs und Ergebnis
kubectl logs -n dagster job/<dagster-run-…> | grep -E "RUN_SUCCESS|RUN_FAILURE"

# Image: bauen, prüfen, pushen
TAG=dev-$(date +%Y%m%d-%H%M%S)
docker build --platform linux/amd64 -t ghcr.io/klemens103/data-platform-lab:$TAG .
docker image inspect ghcr.io/klemens103/data-platform-lab:$TAG --format '{{.Os}}/{{.Architecture}}'
docker run --rm --platform linux/amd64 ghcr.io/klemens103/data-platform-lab:$TAG ls -ld /opt/dagster/dagster_home
docker push ghcr.io/klemens103/data-platform-lab:$TAG
docker buildx imagetools inspect ghcr.io/klemens103/data-platform-lab:$TAG | grep Platform
docker images --format "table {{.Repository}}:{{.Tag}}\t{{.ID}}\t{{.CreatedAt}}\t{{.Size}}"

# Ausrollen (Tag steht in values.yaml)
helm upgrade dagster deploy/helm/data-platform-lab -n dagster --set "workloadIdentity.clientId=$CLIENT_ID"

# UI
kubectl port-forward -n dagster svc/dagster-dagster-webserver 3000:80
```

---

## Offen

- [ ] `values.yaml` (cpu 100m + Tag) committen und mergen
- [ ] Falsche `--set …deployments[0].image.tag`-Anleitungen in der Doku korrigieren
      (`rebuild-from-zero.md`, `deploy/README.md`, `TODO.md`, `docker-images-and-dagster-processes.md`,
      Kommentar in `values.yaml`)
- [ ] GitHub Actions: Image automatisch für amd64 mit Git-SHA bauen + pushen
- [ ] Zweiter Node-Pool für Run-Pods
