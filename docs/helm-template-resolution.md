# How `helm template` resolves a chart, step by step

This document follows one command through the `hello` chart:

```bash
helm template my-release . -s templates/deployment.yaml
```

## Overview

```
PHASE 1  Collect data          .Release (CLI) + .Chart (Chart.yaml) + .Values (values.yaml < -f < --set)
            ↓                   result: one read-only object "."
PHASE 2  Load templates        define blocks in _helpers.tpl are saved as named functions (not run)
            ↓
PHASE 3  Render each file      top to bottom; each {{ }} is replaced by its result
            │                   include → jump into the helper → it may include more helpers → text returned
            │                   within {{ }}: (parentheses) first, then pipes left to right
            ↓
PHASE 4  Clean up & print      drop empty files, check YAML, sort by kind, print
```

**How to read the templates:** a helper is a function, `include` calls it, and `.` is the
input data passed to every call. Templates only ever *read* values. They never change them.

---

## Phase 1: Build the data, before any template runs

Helm first collects everything templates are allowed to read into one object called **`.`**
(the "dot", or root context). No `{{ }}` code has run yet.

```
.
├── .Release    ← from the command line
│     .Name      = "my-release"     (first argument)
│     .Namespace = "default"        (from -n, or default)
│     .Service   = "Helm"
├── .Chart      ← from Chart.yaml
│     .Name       = "hello"
│     .Version    = "0.1.0"
│     .AppVersion = "1.16.0"
└── .Values     ← merged from several sources (see below)
      .nameOverride = ""
      .fullnameOverride = ""
      .serviceAccount.create = true
      .serviceAccount.name = ""
      .replicaCount = 1
      ...
```

### How `.Values` is merged (later sources win)

```
1. hello/values.yaml          (chart defaults)
2. -f file1.yaml              (each -f in the order given)
3. -f file2.yaml
4. --set a=b                  (each --set in the order given)
```

For example, with `-f dev.yaml --set replicaCount=5`, replicaCount is 5 even if `dev.yaml` sets it to 3.

**After this phase, `.` is fixed.** Templates can read it but cannot change it.

---

## Phase 2: Load all templates and register the helpers

Helm reads **every** file in `templates/`, even when you use `-s`, because any file may call
helpers defined in another file.

- When it reads `_helpers.tpl`, each `{{ define "hello.fullname" }} ... {{ end }}` block is
  **saved under that name**, like a function definition. **Nothing is run yet.**
- Files that start with `_` are only used for these definitions. They never produce output.

After this phase Helm holds a list of named functions:

```
"hello.name"               "hello.fullname"         "hello.chart"
"hello.labels"             "hello.selectorLabels"   "hello.serviceAccountName"
```

---

## Phase 3: Render each file from top to bottom

Helm now processes `deployment.yaml` **line by line**. Plain text is copied to the output
unchanged. Each `{{ ... }}` is evaluated and replaced by its result.

When it reaches an `include`, it **jumps into that helper**, runs it, and puts the returned
text in place of the call. A helper can call other helpers, so the calls nest.

### Inside a single `{{ }}`: what runs first

1. **Arguments run before the function that receives them.** In
   `default (include "hello.fullname" .) .Values.serviceAccount.name`, the `include` in
   parentheses runs first.
2. **A pipe `|` sends the result on the left in as the *last* argument of the function on the
   right.** So `X | trunc 63 | trimSuffix "-"` is the same as `trimSuffix "-" (trunc 63 X)`.
   Read it left to right: take X, cut it to 63 characters, then remove a trailing dash.
3. **`default FALLBACK VALUE`** means "use VALUE, unless VALUE is empty, in which case use FALLBACK".

### Trace 1: `metadata.name`

Template line:

```yaml
  name: {{ include "hello.fullname" . }}
```

```
include "hello.fullname" .              ← jump into _helpers.tpl, passing the whole dot
│
├─ if .Values.fullnameOverride          → ""  → empty, so false → skip to else
│
├─ $name := default .Chart.Name .Values.nameOverride
│     ├─ .Chart.Name          = "hello"
│     ├─ .Values.nameOverride = ""
│     └─ default "hello" "" → "" is empty, use the fallback → $name = "hello"
│
├─ if contains $name .Release.Name
│     └─ contains "hello" "my-release" → does "my-release" contain "hello"? → false → else
│
└─ printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-"
      ├─ printf          → "my-release-hello"
      ├─ trunc 63        → "my-release-hello"   (only 16 chars, unchanged)
      └─ trimSuffix "-"  → "my-release-hello"   (no trailing dash)

RETURNS "my-release-hello"
```

Output: `name: my-release-hello`

### Trace 2: `serviceAccountName` (helpers nested two levels deep)

Template line:

```yaml
      serviceAccountName: {{ include "hello.serviceAccountName" . }}
```

```
include "hello.serviceAccountName" .
│
├─ if .Values.serviceAccount.create      → true → take the first branch
│
└─ default (include "hello.fullname" .) .Values.serviceAccount.name
      │
      ├─ ① evaluate the arguments first:
      │     ├─ (include "hello.fullname" .)   ← jump into the second helper
      │     │      └─ … exactly Trace 1 … → "my-release-hello"
      │     └─ .Values.serviceAccount.name     → ""
      │
      └─ ② default "my-release-hello" ""
            → "" is empty, so use the fallback → "my-release-hello"

RETURNS "my-release-hello"
```

Output: `serviceAccountName: my-release-hello`

In words: *"Am I creating a ServiceAccount? Yes. Did the user give it a name? No. Then use the
chart's full name."* `templates/serviceaccount.yaml` calls the same helper for its own
`metadata.name`, which is why the ServiceAccount's name and the Deployment's reference to it
always match.

### Trace 3: the labels block (nesting plus indentation)

```yaml
  labels:
    {{- include "hello.labels" . | nindent 4 }}
```

```
include "hello.labels" .
├─ "helm.sh/chart: " + include "hello.chart" .         → "hello-0.1.0"
├─ include "hello.selectorLabels" .
│     ├─ "app.kubernetes.io/name: " + include "hello.name" .   → "hello"
│     └─ "app.kubernetes.io/instance: " + .Release.Name        → "my-release"
├─ if .Chart.AppVersion → "1.16.0" → "app.kubernetes.io/version: \"1.16.0\""
└─ "app.kubernetes.io/managed-by: " + .Release.Service  → "Helm"

RETURNS 5 lines of text
   │
   └─ | nindent 4   → add a newline, then indent each line by 4 spaces
```

The `{{-` with a dash **removes whitespace before the tag**, including the newline after
`labels:`. `nindent 4` adds back one newline plus the right indentation. Without this pair,
the YAML would be indented wrong.

---

## Phase 4: Clean up and print

1. Templates that rendered to nothing are dropped. That's why `ingress.yaml` doesn't appear:
   its whole body is inside `{{ if .Values.ingress.enabled }}`.
2. Each result is checked to be valid YAML.
3. The output is **sorted by kind in install order**, not alphabetically. Helm puts
   ServiceAccount before Service before Deployment, so dependencies exist first. Test hooks
   come last.
4. With `-s`, only the chosen file is printed. With `helm install`, the same YAML would be
   sent to the cluster instead.

---

## Values that change the names

Each row was rendered and checked with `helm template ... -s templates/deployment.yaml`:

| Command | Deployment name | serviceAccountName |
|---|---|---|
| `helm template my-release .` | `my-release-hello` | `my-release-hello` |
| `helm template hello-prod .` | `hello-prod` (already contains "hello") | `hello-prod` |
| `... --set nameOverride=web` | `my-release-web` | `my-release-web` |
| `... --set fullnameOverride=frontend` | `frontend` | `frontend` |
| `... --set serviceAccount.name=app-sa` | `my-release-hello` | `app-sa` |
| `... --set serviceAccount.create=false` | `my-release-hello` | `default` (no ServiceAccount is created) |

---

## Tip: see what a helper returns

To see the result of a single helper while learning, temporarily add a line like this to any template:

```yaml
# DEBUG fullname={{ include "hello.fullname" . }} sa={{ include "hello.serviceAccountName" . }}
```

Then run `helm template my-release . -s templates/<that-file>`.
