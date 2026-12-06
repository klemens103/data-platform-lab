# CLI Cheat Sheet – data-platform-lab

The commands used so far in this project (from shell history), grouped by tool, with the arguments that matter and the mistakes that came up along the way.

Placeholders used below:

| Placeholder | Value in this project |
|---|---|
| `<account>` | `stdplablake68qugw` (storage account) |
| `<container>` | `lakehouse` |
| `<rg>` | `rg-dplab-lakehouse` (resource group) |

---

## Shell / navigation (zsh)

| Command | What it does |
|---|---|
| `pwd` | Print the current directory – check this before running Terraform |
| `ls -la` | List all files incl. hidden ones (`.terraform`, `.gitignore`), with details |
| `ll` | Shortcut for `ls -l` (if aliased in your shell) |
| `cd infra/foundation` | Go into a folder (relative to where you are) |
| `cd ..` | One folder up |
| `cd ../..` | Two folders up |
| `cd ~/Documents/data-platform-lab` | Absolute path – works from anywhere |
| `cd -` | Back to the previous folder |
| `source .venv/bin/activate` | Activate the Python environment (dbt, duckdb, dagster). Prompt shows `(data-platform-lab)` |
| `history -100` | Last 100 commands |
| `history 1 \| grep " az "` | All `az` commands ever typed |
| `Ctrl+R` | Search history interactively |
| `man <cmd>` / `<cmd> --help` | Help for a command |

**Mistakes seen:**
- `cd ,,` → typo, it's `cd ..` (two dots).
- `cd..` → needs a space: `cd ..`.
- `cd data-platform-lab/+` → stray `+`.

---

## git

| Command | What it does |
|---|---|
| `git init` | Turn the current folder into a git repository (once) |
| `git status` | What changed, what's staged, what's untracked – run it before every commit |
| `git add .` | Stage **all** changes in the current folder and below (respects `.gitignore`) |
| `git add <path>` | Stage only specific files/folders, e.g. `git add infra/foundation` |
| `git commit -m "message"` | Save staged changes as a commit |
| `git log` | Commit history (`q` to quit) |
| `git log --oneline` | Compact history, one line per commit |
| `git diff` | Show unstaged changes line by line |
| `git push` | Upload commits to the remote (needs a remote first, see below) |

Typical flow:

```bash
git status
git add .
git status                 # check: no tfstate / tfvars / .terraform in the list!
git commit -m "Describe what changed"
```

**Mistakes seen:**
- `git commit` **before** `git add` → nothing to commit. Order is always: `add`, then `commit`.
- `git add .+` → stray `+`.
- `git push` with no remote configured → fails. Set one up first:
  ```bash
  git remote add origin git@github.com:<user>/data-platform-lab.git
  git push -u origin main      # -u: remember the remote, afterwards just `git push`
  ```

---

## Terraform

Run **in the folder that contains the `.tf` files** (`infra/foundation`). Elsewhere, `validate` misleadingly says "Success" (empty config), while `plan`/`apply` fail with "No configuration files".

| Command | What it does |
|---|---|
| `terraform init` | Download providers, set up backend. Again after adding a provider |
| `terraform validate` | Syntax/reference check, no Azure calls |
| `terraform fmt` | Auto-format `.tf` files |
| `terraform plan` | Show what would change – **changes nothing** |
| `terraform apply` | Plan + confirm with `yes` + execute |
| `terraform destroy` | Delete everything this folder manages |
| `terraform state list` | Which resources Terraform manages |
| `terraform state show <addr>` | All attributes of one resource, e.g. `azurerm_storage_account.lake` |
| `terraform output` | Show outputs (`lake_url`, `storage_account_name`, …) |
| `terraform output -raw <name>` | One output without quotes – for scripts |

Typical flow:

```bash
cd ~/Documents/data-platform-lab/infra/foundation
terraform fmt
terraform validate
terraform plan          # read the + / ~ / -/+ / - carefully
terraform apply         # type yes
terraform state list
```

Useful flags:

```bash
terraform plan -out=tfplan && terraform apply tfplan   # apply exactly what you reviewed
terraform -chdir=infra/foundation plan                     # run from another folder
terraform plan -destroy                               # preview a destroy
```

**Note:** `terraform state` alone only prints help – it needs a subcommand (`list`, `show`, `mv`, `rm`).

---

## Azure CLI (`az`)

General pattern: `az <group> <subgroup> <action> --arguments`. Add `--help` at any level to see what's available (`az storage --help`, `az storage fs file list --help`).

Output formats: `-o table` (readable), `-o json` (default, full), `-o tsv` (for scripts). Filter with `--query` (JMESPath).

### Account / login

| Command | What it does |
|---|---|
| `az login` | Log in (browser). Terraform and DuckDB reuse this login |
| `az account show -o table` | Which subscription/user is active |
| `az account list -o table` | All subscriptions you can access |
| `az account set --subscription <id>` | Switch subscription |
| `az ad signed-in-user show` | Your user (object ID, UPN) |

### Resources (control plane)

| Command | What it does |
|---|---|
| `az group list -o table` | All resource groups |
| `az group show -n <rg> -o table` | One resource group |
| `az resource list -o table` | **All** resources in the subscription |
| `az resource list -g <rg> -o table` | Resources in one resource group |
| `az storage account list -o table` | All storage accounts |
| `az storage account show -n <account> -g <rg>` | One storage account's settings |
| `az role assignment list --assignee <object-id> --all -o table` | Which roles a user/identity has |

### Storage: containers (data plane)

Always give the **storage account** (`--account-name`) – a container name is only unique within one account. Add `--auth-mode login` to use your Azure AD login (needs the *Storage Blob Data Contributor* role) instead of the account key.

```bash
# list containers in an account
az storage container list --account-name <account> --auth-mode login -o table
az storage fs list        --account-name <account> --auth-mode login -o table   # ADLS Gen2 naming

# show one container
az storage container show --account-name <account> --name <container> --auth-mode login
```

### Storage: files in a container

```bash
# everything, recursive (ADLS Gen2)
az storage fs file list --account-name <account> --file-system <container> --auth-mode login -o table

# one folder only
az storage fs file list --account-name <account> -f <container> --path bronze/nyc_taxi --auth-mode login -o table

# top level only
az storage fs file list --account-name <account> -f <container> --recursive false --auth-mode login -o table

# files only, with size
az storage fs file list --account-name <account> -f <container> --auth-mode login \
  --query "[?!isDirectory].{name:name, bytes:contentLength}" -o table

# blob API alternative (works for any container)
az storage blob list --account-name <account> --container-name <container> --prefix bronze/ --auth-mode login -o table
```

| Command group | Container flag | Use for |
|---|---|---|
| `az storage fs …` | `--file-system` / `-f` | ADLS Gen2 (real folders) – our lake |
| `az storage blob …` / `az storage container …` | `--container-name` / `-c` / `--name` | any blob container |

Other file operations:

```bash
az storage fs file upload   --account-name <account> -f <container> --path bronze/x.csv --source ./x.csv --auth-mode login
az storage fs file download --account-name <account> -f <container> --path bronze/x.csv --destination ./x.csv --auth-mode login
az storage fs file delete   --account-name <account> -f <container> --path bronze/x.csv --auth-mode login --yes
az storage fs directory delete --account-name <account> -f <container> --name bronze/_test --auth-mode login --yes
```

Avoid retyping the account:

```bash
export AZURE_STORAGE_ACCOUNT=stdplablake68qugw
export AZURE_STORAGE_AUTH_MODE=login
az storage fs file list -f lakehouse -o table

# or take it from Terraform
export AZURE_STORAGE_ACCOUNT=$(terraform -chdir=infra/foundation output -raw storage_account_name)
```

**Mistakes seen:**
- `az storage container list` without `--account-name` → error, the CLI doesn't know which account.
- `--account-name rg-dplab-lakehouse` → that's the **resource group**, not the storage account. Use `stdplablake68qugw` (`az storage account list -o table` shows it).
- `az storage container show --name lakehouse` without `--account-name` → same problem.
- `--name lakehosue` → typo; container names must match exactly.
- Without `--auth-mode login` → the CLI falls back to fetching the account key and prints a warning. Works (you're Owner) but bypasses the role-based access we set up.

---

## dbt

Needs the virtual environment active (`source .venv/bin/activate`) or prefix with `uv run`.

| Command | What it does |
|---|---|
| `dbt --version` | Installed dbt-core and adapter versions |
| `dbt debug` | Check project + `profiles.yml` + connection. Run **inside** the dbt project folder (`lakehouse/`) |
| `dbt run` | Build all models |
| `dbt run --select <model>` | Build one model (`+model` = with upstream, `model+` = with downstream) |
| `dbt test` | Run data tests |
| `dbt build` | `run` + `test` (+ seeds, snapshots) in DAG order |
| `dbt compile` | Render Jinja → SQL into `target/compiled/` without running |
| `dbt docs generate && dbt docs serve` | Lineage/documentation website |

**Note:** `dbt debug` outside a dbt project (or before one exists) fails with "Could not find profile/project" – expected until `lakehouse/` has a `dbt_project.yml`.

---

## Python / project scripts

```bash
uv run python scripts/test_duckdb_adls.py        # DuckDB ↔ ADLS connection test
uv run python scripts/ingest_bronze.py           # NYC taxi 2024-01 → bronze/
uv run python scripts/ingest_bronze.py 2024-02   # another month
```

`uv run` uses the project's `.venv` automatically – no `source … activate` needed.
