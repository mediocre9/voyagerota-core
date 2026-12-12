# Automatic deploys

`main` is production. A push to `main` in either repo deploys both to the droplet once its CI is green.

```
push to core main ─ CI (typecheck, smoke test, audit) ─ green ─┐
                                                               ├─ ssh deployer@droplet ─ deploy.sh ─ check the sites
push to web main  ─ CI (typecheck, build the sites)   ─ green ─┘
```

- Core deploys the commit that passed CI, with the latest web `main`.
- Web deploys the commit that passed CI, with the latest core `main`.
- `deploy.sh` still does the real work: build, restart, health check, and it rolls back by itself if the api doesn't come up.
- Only one deploy runs at a time. A second one waits on the server.

## One time setup

1. Deploy once by hand so the server has the new scripts:

```bash
sudo bash /opt/voyagerota/core/deploy/deploy.sh
```

2. Create the CI access on the droplet. Use the address GitHub should connect to, the droplet IP is simplest:

```bash
sudo bash /opt/voyagerota/core/deploy/ci-access.sh YOUR_DROPLET_IP
```

It prints three values. The private key is not kept on the server.

3. In **both** repos (core and web): Settings, Environments, New environment, name it `production`. Add the three values as environment secrets:

| Secret | Value |
|---|---|
| `DEPLOY_HOST` | the droplet IP |
| `DEPLOY_KNOWN_HOSTS` | the host key line |
| `DEPLOY_SSH_KEY` | the private key, including the BEGIN and END lines |

4. Optional, on the `production` environment in both repos:
   - **Required reviewers**, add yourself: every deploy waits for one click.
   - **Deployment branches**, Selected branches, `main`.

## What the CI key can do

The `deployer` user can't open a shell. Its key can only start `/usr/local/bin/voyager-deploy`, which accepts three requests and refuses anything else:

| Request | Does |
|---|---|
| `deploy <core> <web>` | deploys a full commit (or `main`) of each repo |
| `rollback` | `deploy.sh --rollback` |
| `status` | the last five deploys |

## Day to day

| What | How |
|---|---|
| Deploy | merge into `main` |
| Deploy a specific commit | Actions, Deploy, Run workflow, fill in the full commits |
| Roll back | Actions, Deploy, Run workflow, action `rollback` |
| Deploy by hand | `sudo bash /opt/voyagerota/core/deploy/deploy.sh` still works |
| Cut off the CI key | `sudo rm /home/deployer/.ssh/authorized_keys`, or run `ci-access.sh` again for a new key |
