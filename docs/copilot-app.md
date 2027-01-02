# Copilot through a GitHub App

Use this when your org does not allow personal access tokens. A GitHub App with no permissions gives
Copilot a token (`ghu_...`) that can use Copilot and nothing else: it cannot read private code, push or
create anything. It is not a personal access token, and Copilot still signs in normally, so your org's
Copilot policies apply. Takes about five minutes, once per Mac.

**1. Register the app** (do not install it anywhere afterwards). The runner refuses a token from an app installed on any account or organization, and any Copilot token GitHub lets read your SSH keys: either could act on your repos from the box.

| Whose app | Open | Who can |
|---|---|---|
| Your org's (recommended for work) | `https://github.com/organizations/<org>/settings/apps/new` | an org owner, or an App manager they name |
| Your own | <https://github.com/settings/apps/new> | you |

Fill in only these; leave everything else as it is:

| Field | Value |
|---|---|
| GitHub App name | anything unique, e.g. `<org>-ticket-to-pr-copilot` |
| Homepage URL | `https://github.com` |
| Callback URL | empty |
| Expire user authorization tokens | on (the default) |
| Enable Device Flow | **on** |
| Webhook → Active | **off** |
| Repository, Organization and Account permissions | all **No access** (the default) |
| Where can this GitHub App be installed? | Only on this account |

Click **Create GitHub App**. On the page that opens, copy the **Client ID** (it starts with `Iv`). The
Client ID is not a secret; you need no client secret and no private key.

**2. Sign in**, in your own terminal (never from an agent):

```bash
ticket-to-pr login --agent copilot <client id>
```

It prints a code: open <https://github.com/login/device>, enter it and approve. It ends with
`signed in`. The client id, an 8-hour token and a refresh token go into the keychain (service
`ticket-to-pr`).

**3. Check it**, from a repo with the kit:

```bash
ticket-to-pr doctor --agent copilot   # ✅ agent copilot is signed in
ticket-to-pr --agent copilot T-001
```

A stored fine-grained token (`COPILOT_GITHUB_TOKEN` in the keychain) wins over the app. To use the app,
remove it: `security delete-generic-password -s ticket-to-pr -a COPILOT_GITHUB_TOKEN`.

**After that**

- Nothing to renew: each ticket renews the token from the refresh token when needed. Sign in again
  only after 6 months unused, or when a run says `ticket-to-pr login --agent copilot ...`.
- Run one batch at a time: a renewal retires the old token, so a second batch running in parallel can
  cut off the first one's ticket.
- To revoke: delete the app (its settings → Advanced → Delete GitHub App), which ends every token it
  issued, or remove your authorization at <https://github.com/settings/apps/authorizations>.
- For your security team: a GitHub App user token from an app with no permissions, no installation
  and an 8-hour expiry; the runner refuses it if it can see any private repo.
- Local runner only. On Actions use a fine-grained token ([secrets](github-actions.md#secrets)).
- What enters the box: only the 8-hour token. The refresh token and client id stay in the keychain, and of GitHub
  the box reaches only Copilot's hosts and `api.github.com`, not `github.com`. Package registries and the hosts you allow are open
  too: [the network lock](safety.md#the-network-lock).
- macOS only: the tokens live in the keychain. On Linux use a fine-grained token (steps: top of `local/agents/copilot.sh`).

| You see | Do |
|---|---|
| `GitHub refused client id ... (device_flow_disabled)` | Turn on **Enable Device Flow** in the app's settings |
| `GitHub sent no refresh token` | Turn on **Expire user authorization tokens**, then sign in again |
| `can see private repos` | The app has permissions or an installation: set all permissions to No access and uninstall it |
| `GitHub did not refresh the Copilot sign-in (bad_refresh_token)` | Sign in again (step 2) |
