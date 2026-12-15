# Identitäten & Federated Credential – im Detail

Zwei Teile: erst alle Begriffe sauber getrennt, dann die Federated Credential Feld für Feld.
Kubernetes-Objekte und Helm kommen hier bewusst noch **nicht** vor.

---

# Teil 1: Die Begriffe

Es gibt **zwei getrennte Welten**, jede mit eigenen Identitäten:

```
┌─────────── Azure / Entra ID ───────────┐      ┌──────── Kubernetes (dein Cluster) ────────┐
│ User Account       (du, Mensch)        │      │ ServiceAccount  (Identität eines Pods)    │
│ Service Principal  (ein Programm)      │      │ Token (JWT)     (Ausweis des Pods)        │
│ Managed Identity   (Programm, ohne PW) │      │ OIDC Issuer     (stellt die Ausweise aus) │
│ Role Assignment    (Rechte)            │      │                                           │
└────────────────────────────────────────┘      └───────────────────────────────────────────┘
                  ▲                                                │
                  └────────── Federated Credential ────────────────┘
                     (Brücke: „Azure vertraut Ausweisen aus dem Cluster“)
```

## Azure-Seite

| Begriff | Was es ist | In diesem Projekt |
|---|---|---|
| **Entra ID / Tenant** | Das **Verzeichnis** aller Identitäten deiner Organisation. Jeder Tenant hat eine Tenant-ID. | Dein Tenant |
| **User Account** | Ein **Mensch** mit Passwort und MFA | Du, bei `az login` |
| **Service Principal** | Eine Identität für ein **Programm**. Klassisch meldet es sich mit einem Secret (Passwort) oder einem Zertifikat an. | Nicht direkt genutzt |
| **Managed Identity** | Ein **Service Principal, den Azure verwaltet**: Es gibt kein Secret, das du speichern oder rotieren musst. | Zwei Stück (siehe unten) |
| ↳ *System-assigned* | Fest **an eine Ressource gebunden**. Sie entsteht und stirbt mit ihr. | Die Identität des **AKS-Clusters selbst** (`identity { type = "SystemAssigned" }`) |
| ↳ *User-assigned* | Eine **eigenständige Ressource**, die du anlegst und an Dinge vergibst | `id-dplab-dagster` |
| **Role Definition** | Ein Paket von Rechten | `Storage Blob Data Contributor` |
| **Role Assignment** | **Wer** + **welche Rolle** + **wo** | `id-dplab-dagster` + Contributor + Lake |

**Merke:** Eine Managed Identity *ist* intern ein Service Principal. Du findest sie im Portal unter
*Entra ID → Enterprise Applications* (Filter „Managed Identities“). Der Unterschied liegt nur darin,
wer die Anmeldedaten verwaltet.

### Die drei IDs einer Managed Identity

Das sorgt am häufigsten für Verwirrung, weil `id-dplab-dagster` **drei verschiedene IDs** hat:

| ID | Wozu | Wo du sie verwendest |
|---|---|---|
| **Resource ID** (`.id`) | Die **Adresse als Azure-Ressource**, z. B. `/subscriptions/…/resourceGroups/rg-dplab-aks/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-dplab-dagster` | In Terraform, um Dinge **an** die Identität zu hängen (die Federated Credential) |
| **Client ID** (`.client_id`) | Der **Login-Name**: „Ich möchte mich als diese Identität anmelden“ | Im Pod als `AZURE_CLIENT_ID`, kommt über die Helm-Values |
| **Principal ID** (`.principal_id`) = Object ID | Der **Eintrag in Entra ID**, an dem Rechte hängen | In der Role Assignment |

## Kubernetes-Seite

| Begriff | Was es ist | In diesem Projekt |
|---|---|---|
| **Namespace** | Ein Ordner im Cluster. Namen sind nur innerhalb eines Namespace eindeutig. | `dagster` |
| **ServiceAccount** | Die **Identität eines Pods innerhalb von Kubernetes**. Jeder Pod läuft unter genau einem; ohne Angabe ist das `default`. **Azure kennt ServiceAccounts nicht.** | `dagster-user` |
| **Token (JWT)** | Ein **signiertes JSON**: „Ich bestätige, dass dieser Pod ServiceAccount X ist.“ Kubernetes stellt es aus. | Wird in den Pod gemountet |
| **OIDC Issuer** | Eine **öffentliche URL**, unter der der Cluster seine **öffentlichen Schlüssel** zeigt. Damit kann jeder (also auch Azure) prüfen, ob ein Token echt ist. | `https://germanywestcentral.oic.prod-aks.azure.com/…/` |

Der Gesamtmechanismus aus allen Teilen heißt **Workload Identity**.

---

# Teil 2: Die Federated Credential, Feld für Feld

Aus `infra/aks/main.tf`:

```hcl
resource "azurerm_federated_identity_credential" "dagster" {
  name                      = "fic-dagster-user"
  user_assigned_identity_id = azurerm_user_assigned_identity.dagster.id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = azurerm_kubernetes_cluster.aks.oidc_issuer_url
  subject                   = "system:serviceaccount:${var.k8s_namespace}:${var.k8s_service_account}"
}
```

Diese Ressource versteht man am besten, wenn man **das Token daneben legt**, das der Pod später
vorzeigt. Ein Kubernetes-Token sieht entschlüsselt so aus (Beispiel):

```json
{
  "iss": "https://germanywestcentral.oic.prod-aks.azure.com/<tenant-id>/<cluster-guid>/",
  "sub": "system:serviceaccount:dagster:dagster-user",
  "aud": ["api://AzureADTokenExchange"],
  "exp": 1765540800,
  "kubernetes.io": {
    "namespace": "dagster",
    "serviceaccount": { "name": "dagster-user" },
    "pod": { "name": "dagster-run-abc123" }
  }
}
```

Drei der Felder in der Federated Credential sind **genau die Felder dieses Tokens**:

```
Federated Credential        Token-Feld (Claim)
────────────────────        ──────────────────
issuer        ═════════════  iss
subject       ═════════════  sub
audience      ═════════════  aud
```

Azure vergleicht diese drei **Zeichen für Zeichen**. Nur wenn alle drei passen, tauscht Azure das Token um.

---

### Feld 1: `name = "fic-dagster-user"`

- **Was:** ein frei wählbares Etikett.
- **Woher:** von dir ausgedacht.
- **Muss passen zu:** nichts. Es muss nur pro Identität eindeutig sein; eine Identität kann bis zu
  20 Federated Credentials haben, z. B. eine pro Cluster oder pro ServiceAccount.

### Feld 2: `user_assigned_identity_id = azurerm_user_assigned_identity.dagster.id`

- **Was:** **An welche Identität** diese Vertrauensregel gehängt wird, also welche Identität man mit
  dem Token „werden“ darf.
- **Woher:** Das ist ein **Verweis auf die Identity-Ressource**. Azure erzeugt die Resource ID beim
  Anlegen der Identität, und Terraform setzt sie hier ein. Deshalb legt Terraform die Identität
  automatisch zuerst an.
- **Welche der drei IDs:** die **Resource ID**, denn hier geht es darum, „wo in Azure das hingehört“.
- **Muss passen zu:** Die **Client ID derselben Identität** muss später im Pod stehen
  (`AZURE_CLIENT_ID`). Der Pod sagt beim Tausch: „Ich möchte Client-ID `b69b…` werden.“ Azure schaut
  dann nach, **welche Federated Credentials an dieser Identität hängen**, und prüft das Token gegen sie.

### Feld 3: `audience = ["api://AzureADTokenExchange"]`

- **Was:** **Für wen das Token bestimmt ist.** Das schützt vor Missbrauch: Ein Token, das ein Pod etwa
  für den Kubernetes-API-Server bekommen hat (andere Audience), kann nicht bei Azure eingetauscht werden.
- **Woher:** eine **feste Konstante von Microsoft**. Du denkst sie dir nicht aus; sie ist für alle
  Azure-Federated-Credentials gleich.
- **Gegenstück:** Der Workload-Identity-Webhook im Cluster lässt sich von Kubernetes ein Token
  **mit genau dieser Audience** ausstellen und legt es als Datei in den Pod
  (`AZURE_FEDERATED_TOKEN_FILE`). Darum musst du dich nicht kümmern.

### Feld 4: `issuer = azurerm_kubernetes_cluster.aks.oidc_issuer_url`

- **Was:** **Wer die Tokens ausstellt**, also welchem Cluster Azure vertraut.
- **Woher:** Das ist ein **Verweis auf den Cluster**. Azure erzeugt die URL beim Erstellen des
  Clusters, weil `oidc_issuer_enabled = true` gesetzt ist. Sie enthält deine Tenant-ID und eine
  **zufällige Cluster-GUID**:
  `https://germanywestcentral.oic.prod-aks.azure.com/<tenant-id>/<cluster-guid>/`
- **Wozu Azure die URL braucht:**
  1. Azure liest aus dem Token `iss` und vergleicht es mit diesem Feld.
  2. Azure ruft `<issuer>/.well-known/openid-configuration` auf und findet dort den Link zu den
     **öffentlichen Schlüsseln** des Clusters.
  3. Mit diesen Schlüsseln prüft Azure die **Signatur** des Tokens. Den privaten Schlüssel hat nur
     dein Cluster; deshalb kann niemand sonst ein gültiges Token mit diesem `iss` fälschen.
- **Folge:** **Jeder neue Cluster hat eine neue URL.** Nach `destroy` und `apply` ist die alte
  Federated Credential wertlos. Deshalb liegt sie im **selben Stack** wie der Cluster, und Terraform
  legt sie bei jedem Neuaufbau mit der neuen URL neu an.

### Feld 5: `subject = "system:serviceaccount:${var.k8s_namespace}:${var.k8s_service_account}"`

- **Was:** **Welcher ServiceAccount** in diesem Cluster sich als die Identität ausgeben darf. Das ist
  die engste Einschränkung: Nicht jeder Pod im Cluster, sondern nur Pods mit genau diesem ServiceAccount.
- **Woher kommt das Format?** `system:serviceaccount:<namespace>:<name>` ist von **Kubernetes
  festgelegt**. So schreibt Kubernetes das `sub` in jedes ServiceAccount-Token; ausgedacht hast du es nicht.
- **Woher kommen die Werte?** Aus `infra/aks/variables.tf`:
  ```hcl
  variable "k8s_namespace"       { default = "dagster" }       → ${var.k8s_namespace}
  variable "k8s_service_account" { default = "dagster-user" }  → ${var.k8s_service_account}
  ```
  `${…}` ist Terraforms Platzhalter in Strings. Ergebnis: `system:serviceaccount:dagster:dagster-user`.
- **Muss passen zu:** Das ist **das einzige Feld, dessen Wert du selbst wählst und das auf der
  Kubernetes-Seite exakt so wieder auftauchen muss**:
  - Der Pod muss im Namespace `dagster` laufen.
  - Der Pod muss den ServiceAccount `dagster-user` verwenden.

---

## Übersicht: Woher kommt jeder Wert?

| Feld | Wert | Herkunft | Du wählst? | Muss passen zu |
|---|---|---|---|---|
| `name` | `fic-dagster-user` | ausgedacht | ja | nichts |
| `user_assigned_identity_id` | `/subscriptions/…/id-dplab-dagster` | Azure beim Anlegen der Identität | nein | Client ID derselben Identität im Pod |
| `audience` | `api://AzureADTokenExchange` | Microsoft-Konstante | nein | `aud` im Token (setzt der Webhook) |
| `issuer` | `https://…oic.prod-aks…/<guid>/` | Azure beim Anlegen des Clusters | nein | `iss` im Token (setzt der Cluster) |
| `subject` | `system:serviceaccount:dagster:dagster-user` | Format: Kubernetes. Werte: `variables.tf` | **ja** | `sub` im Token: Namespace + ServiceAccount des Pods |

**Fazit:** Von fünf Feldern sind drei automatisch oder fest. Selbst entscheidest du nur über den
Namen (egal) und über **Namespace + ServiceAccount im `subject`**. Diese zwei Namen sind die Brücke
zu Kubernetes und Helm.

---

## Selbst ansehen, wenn der Cluster läuft

```bash
# Was Terraform angelegt hat, mit allen echten Werten (in infra/aks)
terraform state show azurerm_federated_identity_credential.dagster

# Dasselbe aus Azure-Sicht
az identity federated-credential list -g rg-dplab-aks --identity-name id-dplab-dagster -o yaml

# Die öffentliche Seite des Ausstellers (die ruft Azure auf)
curl -s "$(az aks show -g rg-dplab-aks -n aks-dplab --query oidcIssuerProfile.issuerUrl -o tsv).well-known/openid-configuration"

# Ein echtes Token ausstellen lassen und entschlüsseln (iss/sub/aud vergleichen!)
kubectl create token dagster-user -n dagster --audience api://AzureADTokenExchange \
 | python3 -c "import sys,base64,json; p=sys.stdin.read().split('.')[1]; print(json.dumps(json.loads(base64.urlsafe_b64decode(p+'==')),indent=2))"
```

Das letzte Kommando ist das lehrreichste: Du siehst schwarz auf weiß, dass `iss`, `sub` und `aud`
im Token genau den drei Feldern der Federated Credential entsprechen.

---

# Teil 3: Welcher Pod bekommt welchen ServiceAccount – und wo wird das festgelegt?

## Die Frage

> aber genau das ist doch die zentrale stelle für das verständnis. gib mir eine exakte zusammenfassung von dem gerade eben. an welchen stellen werden welche pods wie definiert in helm und wie legen wir die namen ihrer serviceaccounts fest? in terraform sagen wir azure ja nur: wenn ein solcher servcieaccount von dieser ressource kommt, dann gib ihm diese identität mit dieser rolle. in helm müssen wir das ja dann auch noch genauso konfigurieren, dass wirklich die korrekten servcieaccount ankommen. fasse meinen prompt, den ic hier schrieben 1:1 im markdown file fest und dann gehen detailliert auf diese problematik ein so wie du es mir eben erklärt hast. ergänz das im markdown fiel

## Die Kernaussage

**Ja, genau so ist es.** Terraform sagt Azure nur:

> „Wenn ein Token von **diesem Cluster** kommt und auf **`system:serviceaccount:dagster:dagster-user`**
> lautet, dann ist das `id-dplab-dagster`, und die darf den Lake lesen und schreiben.“

Terraform weist **keinem Pod** etwas zu und berührt Kubernetes in diesem Projekt überhaupt nicht.
`k8s_service_account` in `variables.tf` landet **nur** im `subject`-String. Ob es je einen Pod mit
diesem ServiceAccount gibt, weiß Terraform nicht.

Dass die **richtigen Pods** mit dem **richtigen ServiceAccount** im **richtigen Namespace** ankommen,
muss **Helm** sicherstellen. Den Namen schreibst du deshalb **an mehreren Stellen**, und diese Stellen
müssen **von Hand** übereinstimmen. Kein Werkzeug prüft das für dich. Ein Tippfehler fällt erst zur
Laufzeit auf, wenn Azure den Token-Tausch ablehnt.

## Nicht jeder Pod bekommt `dagster-user`

Es gibt **zwei** ServiceAccounts mit völlig unterschiedlichen Aufgaben (geprüft mit `helm template`):

| Pod | ServiceAccount | Azure-Zugriff? | Warum |
|---|---|---|---|
| Webserver | `dagster` | nein | spricht nur mit Postgres und dem Code-Server |
| Daemon | `dagster` | nein | spricht mit Postgres und dem **Kubernetes-API**, um Run-Jobs anzulegen |
| Code-Server (user-deployments) | **`dagster-user`** | ja | lädt die Definitionen; hat die Identität, auch wenn er selbst kaum schreibt |
| **Run-Pods** | **`dagster-user`** | **ja** | **hier laufen dbt und DuckDB und schreiben in den Lake** |
| Postgres | `default` | nein | Kubernetes-Standard, wenn nichts angegeben ist |

Nur die Pods, die wirklich auf den Lake zugreifen, bekommen die Azure-Identität. Das ist das Prinzip
„so wenig Rechte wie möglich“ (*least privilege*).

`dagster` (Webserver/Daemon) hat **auch** Rechte, aber **Kubernetes-Rechte** über eine Role und ein
RoleBinding: Der Daemon darf damit Jobs und Pods anlegen. Das ist **Kubernetes-RBAC** und hat mit
Azure nichts zu tun.

## Das eine Feld, auf das es ankommt: `serviceAccountName`

Ein Pod bekommt seinen ServiceAccount über **genau ein Feld** in der Pod-Vorlage seines Deployments:

```yaml
kind: Deployment
metadata:
  name: dagster-dagster-user-deployments-data-platform-lab
spec:
  template:                              # ← Vorlage für die Pods
    spec:
      serviceAccountName: dagster-user   # ← HIER wird der ServiceAccount zugewiesen
```

- Das Feld **verweist nur per Name** auf ein ServiceAccount-Objekt.
- Dieses Objekt muss **im selben Namespace existieren**, sonst wird der Pod nicht angelegt.
- Zwei Dinge gehören also immer zusammen: **das ServiceAccount-Objekt anlegen** und
  **im Pod darauf verweisen**.

## Wo jeder Pod in Helm definiert wird

Die Vorlagen liegen fast alle **im Dagster-Chart** (`charts/dagster-1.13.32.tgz`), nicht in deinem Repo.
Du steuerst sie nur über `values.yaml`.

| Pod | Vorlage (im `.tgz`) | Zeile mit `serviceAccountName` | Name kommt aus Helper | Ergebnis |
|---|---|---|---|---|
| Webserver | `dagster/templates/deployment-webserver.yaml` → `helpers/_deployment-webserver.tpl` | `serviceAccountName: {{ include "dagster.serviceAccountName" . }}` | `dagster.serviceAccountName` | `dagster` |
| Daemon | `dagster/templates/deployment-daemon.yaml` | `serviceAccountName: {{ include "dagster.serviceAccountName" $ }}` | `dagster.serviceAccountName` | `dagster` |
| Code-Server | `dagster/charts/dagster-user-deployments/templates/deployment-user.yaml` | `serviceAccountName: {{ include "dagsterUserDeployments.serviceAccountName" $ }}` | `dagsterUserDeployments.serviceAccountName` | `dagster-user` |
| Postgres | `dagster/charts/postgresql/templates/statefulset.yaml` | – (nicht gesetzt) | – | `default` |
| **Run-Pods** | **keine Vorlage**: Der Daemon legt sie zur Laufzeit als Kubernetes-Job an | – | siehe Schritt ③ | `dagster-user` |

Die Helper (`include "…"`) sind kleine Funktionen in `_helpers.tpl`. Sie entscheiden, **welcher Name**
herauskommt:

```
# dagster/templates/helpers/_helpers.tpl   (Webserver + Daemon)
dagster.serviceAccountName =
    .Values.global.serviceAccountName        ← falls gesetzt
  | default .Values.serviceAccount.name      ← sonst das
  | default (dagster.fullname)               ← sonst "dagster"   ← das greift bei dir

# dagster/charts/dagster-user-deployments/templates/helpers/_helpers.tpl   (Code-Server)
dagsterUserDeployments.serviceAccountName =
    global.serviceAccountName                ← falls gesetzt
  | default .Values.serviceAccount.name      ← "dagster-user"    ← das greift bei dir
  | default "<fullname>-user-deployments"
```

Achtung: `global.serviceAccountName` würde **allen** Dagster-Pods denselben ServiceAccount geben, also
auch Webserver und Daemon. Deshalb setzen wir es bewusst **nicht**.

## Die vier Schritte im Detail

### ① Das ServiceAccount-Objekt `dagster-user` anlegen – deine eigene Vorlage

`deploy/helm/data-platform-lab/templates/serviceaccount.yaml`:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .Values.serviceAccount.name }}                                   # → dagster-user
  annotations:
    azure.workload.identity/client-id: {{ .Values.workloadIdentity.clientId | quote }}  # → Client ID
```

Die Werte kommen aus `values.yaml`:

```yaml
workloadIdentity:
  clientId: ""            # wird per --set aus `terraform output` gesetzt
serviceAccount:
  name: dagster-user      # ← Name Nr. 1
```

Warum eine **eigene** Vorlage? Möglich wäre es auch über den Dagster-Chart
(`dagster-user-deployments.serviceAccount.annotations`). Wir haben uns für eine eigene Vorlage
entschieden, weil
- sie mit `fail` **abbricht, wenn die Client ID fehlt** (sonst liefe alles scheinbar, nur ohne Azure-Zugriff),
- und die Workload-Identity-Verbindung so **sichtbar in unserem Repo** steht statt versteckt in einem Subchart.

Deshalb sagen wir dem Dagster-Chart, er soll **keinen eigenen** ServiceAccount anlegen (siehe ②).

### ② Den Code-Server-Pod darauf verweisen lassen – Dagster-Chart, gesteuert über Values

```yaml
dagster:                          # ← alles unter "dagster:" geht an den Subchart
  dagster-user-deployments:       # ← und davon an dessen Subchart
    serviceAccount:
      create: false               # Dagster-Chart soll KEINEN eigenen anlegen (macht ja ①)
      name: dagster-user          # ← Name Nr. 2 → serviceAccountName: dagster-user im Deployment
```

- `create: false` → `dagster-user-deployments/templates/serviceaccount.yaml` erzeugt nichts.
  Sonst gäbe es zwei Objekte mit demselben Namen, und Helm würde abbrechen.
- `name: dagster-user` → der Helper liefert `dagster-user` → `serviceAccountName: dagster-user`.
- Die Role und das RoleBinding des Subcharts werden trotzdem angelegt und an `dagster-user` gebunden.

### ③ Die Run-Pods – ohne Vorlage, zur Laufzeit

Für Run-Pods gibt es **kein Deployment und keine Helm-Vorlage**. Der Daemon legt bei jedem Run einen
Kubernetes-Job an. Woher kennt er den ServiceAccount?

1. **Default aus der Instanz-Konfiguration.** Der Dagster-Chart schreibt in die ConfigMap
   `dagster-instance` (`dagster.yaml`), Abschnitt `run_launcher`:
   ```yaml
   run_launcher:
     class: K8sRunLauncher
     config:
       job_namespace: dagster
       service_account_name: dagster      # ← Default: wäre der falsche!
   ```
   (Vorlage: `dagster/templates/helpers/instance/_run-launcher.tpl`, Helper `dagster.serviceAccountName`.)

2. **Überschreiben durch den Code-Server.** Wegen `includeConfigInLaunchedRuns.enabled: true` gibt der
   Dagster-Chart dem Code-Server-Pod die Umgebungsvariable `DAGSTER_CLI_API_GRPC_CONTAINER_CONTEXT`:
   ```json
   {"k8s": {"service_account_name": "dagster-user",
            "labels": {"azure.workload.identity/use": "true"},
            "namespace": "dagster", ...}}
   ```
   Der Wert `dagster-user` kommt wieder aus Name Nr. 2 (Helper
   `dagsterUserDeployments.serviceAccountName`, `deployment-user`-Helper).

3. **Zusammenführen.** Startet ein Run, fragt der Daemon den Code-Server nach diesem Container-Kontext
   und führt beide zusammen. Reihenfolge (aus dem Code von `dagster_k8s/container_context.py`):
   ```
   zuerst:  run_launcher-Konfiguration   service_account_name: dagster
   danach:  Code-Location-Kontext        service_account_name: dagster-user   ← gewinnt
   ```

4. **Ergebnis:** Der Job wird mit `serviceAccountName: dagster-user` und dem Label
   `azure.workload.identity/use: "true"` angelegt.

**Folge:** Würdest du `includeConfigInLaunchedRuns` abschalten, liefen die Run-Pods als `dagster`. Sie
bekämen kein Azure-Token, und dbt würde beim Schreiben in den Lake mit einem Auth-Fehler abbrechen.

### ④ Webserver und Daemon – nichts eingestellt, Chart-Default

Hier hast du in `values.yaml` keinen ServiceAccount angegeben. Der Helper `dagster.serviceAccountName`
fällt auf `dagster.fullname` = **`dagster`** zurück. Der Chart legt dieses Objekt selbst an
(`dagster/templates/serviceaccount.yaml`), dazu Role und RoleBinding (Kubernetes-RBAC, damit der Daemon
Jobs anlegen darf). Mit Azure hat dieser ServiceAccount nichts zu tun.

## Und der Namespace?

`k8s_namespace = "dagster"` aus `variables.tf` steht in **keiner** Helm-Datei. Er kommt aus deinem
Kommando:

```bash
helm upgrade --install dagster deploy/helm/data-platform-lab -n dagster --create-namespace …
```

Helm setzt `.Release.Namespace = dagster`. Alle Objekte landen dort, und der Dagster-Chart schreibt ihn
auch in die Run-Konfiguration (`job_namespace: dagster`). Würdest du mit `-n data` installieren, lautete
das `sub` im Token `system:serviceaccount:data:dagster-user`, und Azure würde den Tausch ablehnen.

## Alle Stellen, die übereinstimmen müssen

```
infra/aks/variables.tf     k8s_namespace       = "dagster"       ─┐
                           k8s_service_account = "dagster-user"  ─┤→ subject der Federated Credential
                                                                  │  system:serviceaccount:dagster:dagster-user
                                                                  │
helm … -n dagster                                   ←── Namespace muss gleich sein
values.yaml   serviceAccount.name: dagster-user     ←── Name Nr. 1: legt das SA-Objekt an        (①)
values.yaml   dagster.dagster-user-deployments.
                serviceAccount.name: dagster-user   ←── Name Nr. 2: weist es Code-Server zu (②)
                                                         und über den Container-Kontext den Runs (③)
```

Plus, aus der Gegenrichtung (Azure → Kubernetes):

```
terraform output dagster_identity_client_id  →  --set workloadIdentity.clientId=…
                                              →  Annotation am ServiceAccount (①)
```

## Was passiert, wenn etwas nicht passt?

| Fehler | Symptom |
|---|---|
| Name Nr. 1 ≠ Name Nr. 2 | Code-Server-Pod startet nicht (`serviceaccount "…" not found`) |
| Name Nr. 1 = Nr. 2, aber ≠ Terraform | Pods laufen, aber Azure lehnt den Token-Tausch ab (`AADSTS70021: No matching federated identity record found`) |
| Falscher Namespace bei `helm -n` | wie oben: `sub` passt nicht, `AADSTS70021` |
| `includeConfigInLaunchedRuns` aus | Code-Server ok, **Run-Pods** laufen als `dagster` → kein Token → Auth-Fehler beim Schreiben |
| Falsche/alte Client ID (z. B. nach Neuaufbau) | Azure findet die Identität nicht oder keine passende Federated Credential |

## Selbst prüfen – ohne Cluster

```bash
cd deploy/helm/data-platform-lab
helm template dagster . -n dagster --set workloadIdentity.clientId=x \
  | grep -n "kind: ServiceAccount\|serviceAccountName\|service_account_name"
```

Erwartet:
- zwei `kind: ServiceAccount` (`dagster` und `dagster-user`)
- `serviceAccountName: dagster-user` beim Code-Server
- `serviceAccountName: dagster` bei Webserver und Daemon
- `service_account_name: dagster` (run_launcher-Default) **und** `service_account_name: dagster-user`
  (Container-Kontext, gewinnt)

## Mit Cluster

```bash
kubectl get pods -n dagster -o custom-columns=POD:.metadata.name,SA:.spec.serviceAccountName
kubectl get sa dagster-user -n dagster -o yaml   # Annotation azure.workload.identity/client-id prüfen
```

---

**Noch offen (Ebene 2, Rest):** Das **Label** `azure.workload.identity/use: "true"` am Pod und die
**Annotation** mit der Client ID am ServiceAccount. Die beiden sorgen dafür, dass der Webhook das Token
und die `AZURE_*`-Variablen wirklich in den Pod legt.
