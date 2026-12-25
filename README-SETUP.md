# ATM11 Oracle retry — GitHub Actions setup

Runs the capacity hunt every 15 minutes from GitHub's cloud so your
PC can be off. The code in this repo contains **no secrets** — every
credential lives in GitHub Actions secrets, which only this repo's
workflows can read. That is why the repo can be **public** (public
repos get unlimited free Actions minutes; a private repo would burn
its free minutes in about a day at this schedule).

## 1. Create the repo and add these files

1. GitHub → **New repository** → name `atm11-oracle-retry` →
   **Public** → Create (no README/gitignore needed).
2. **Add file → Upload files** → drag in everything from this folder:
   `retry.sh`, `README-SETUP.md`, and the `.github` folder.
   Commit.
   - If the `.github` folder won't drag, use **Add file → Create new
     file**, name it exactly `.github/workflows/oracle-retry.yml`,
     and paste that file's contents in. Commit.

## 2. Create an Oracle API key (one time)

1. Oracle console → profile icon (top right) → **My profile** →
   **API keys** → **Add API key**.
2. Choose **Generate API key pair** → **Download private key**
   (keep the file; you will paste its contents into GitHub, never
   into chat) → **Add**.
3. Oracle shows a **Configuration file preview**. It contains the
   `user=`, `fingerprint=`, `tenancy=`, and `region=` values you
   need for the secrets below. Copy them from there.

## 3. Get your SSH public key

In Oracle Cloud Shell (the loop can keep running for this):

```
cat ~/atm11_key.pub
```

Copy that whole one line. It is the **public** key — safe to paste
into GitHub. The private `~/atm11_key` never leaves Cloud Shell.

## 4. Add the GitHub secrets

Repo → **Settings → Secrets and variables → Actions → New repository
secret**, five times:

| Secret name | Value |
|---|---|
| `OCI_USER_OCID` | `user=` value from the config preview |
| `OCI_TENANCY_OCID` | `tenancy=` value |
| `OCI_FINGERPRINT` | `fingerprint=` value |
| `OCI_PRIVATE_KEY` | full contents of the downloaded private key file, including the BEGIN/END lines |
| `SSH_PUBLIC_KEY` | the one line from `cat ~/atm11_key.pub` |

## 5. Hand over from Cloud Shell (important)

Two hunters at once could both grab capacity in the same moment and
create **two** instances — the second one would not be free. So:

1. In Cloud Shell, press **Ctrl+C** to stop the loop.
2. GitHub repo → **Actions** tab → **Oracle capacity retry** →
   **Run workflow** (manual first run).
3. Watch the log: it should list the ADs, the Ubuntu image, then
   attempts. "Out of capacity" + green check = working perfectly.
   Red X = screenshot the log error for Sly, and restart the Cloud
   Shell loop (`~/atm11-oracle-retry.sh`) so the hunt continues
   while we fix it.

After that, it runs itself every 15 minutes. Your PC can be off.

## 6. When it succeeds

GitHub opens an issue titled **"atm11-server is up: <IP>"** and
emails you. Then:

1. Actions tab → Oracle capacity retry → **Disable workflow**.
2. Optionally delete the API key in Oracle (My profile → API keys)
   and the repo secrets — the hunt is over.
3. Tell Sly the IP. Next steps: verify port 25565, install Java 25
   + ATM11 ServerFiles, whitelist, backups, test-join.

## Notes

- Scheduled runs can start a few minutes late; that is normal
  GitHub behavior, not a failure.
- GitHub pauses schedules in public repos after 60 days with no
  repo activity. If we are still hunting then, one click re-enables.
- To stop the hunt anytime: Actions → Oracle capacity retry →
  Disable workflow. Nothing is created by disabling.
