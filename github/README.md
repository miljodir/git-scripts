Scripts in this folder are used for various purposes. Most relate to automatically sending emails.
The emails use Send-Mailmessage over port 25, and should not be run outside Equinor's intranet. Most ISP's will block port 25 anyways.

Most of the scripts require an admin level PAT token in order to function. The admin token should be removed once the script is used, or stored in a safe place, as it has a lot of power.

Most of the scripts are semi-automatic. The semi-automatic scripts typically have an excel sheet as input. This can be improved if you so like, but in our case the scripts with only semi-automation were one-off things (e.g. find all users not authenticated to the Github org with SSO and send notifiying emails to them)

Routinely scripts, e.g. finding outside collaborators and their access to repos are somewhat more automated.

### Update-CodeScanAlert.ps1

After rolling out `scan-infra`, rerun scans first so GitHub can resolve findings no longer reported. Query one repository for a faster preview; without `-Repository`, the script fetches all open alerts for the selected tool across the organization:

```powershell
.\Update-CodeScanAlert.ps1 -Tool Checkov -Repository wl-sandbox
.\Update-CodeScanAlert.ps1 -Tool Trivy -Repository wl-sandbox
```

Only `miljodir/wl-*` is eligible. The script matches only low-risk centralized logging/replication overrides under `platform/dev/` and `platform/test/`, plus ephemeral secret-expiration/key-rotation noise under `platform/dev/`. All `platform/test/` and `platform/production/` environments enforce Key Vault purge protection, disabled public network access with private endpoints, and Entra ID-only storage authentication (shared-key access disabled) via Azure Policy, so those findings are never dismissed. `cp-*` repositories do not receive non-production exceptions.

`-Apply -Confirm` prompts for each matching alert. `-Apply` alone re-queries and dismisses all current matches as `won't fix`, not just a previous preview. The retired Terrascan bulk cleanup is no longer supported.