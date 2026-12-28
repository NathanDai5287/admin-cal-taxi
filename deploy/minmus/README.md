# Hosting on minmus

`cal.taxi`, `www.cal.taxi`, `admin.cal.taxi`, and `reimbursements.cal.taxi` are one
Next.js server on minmus. A dedicated Cloudflare tunnel carries visitors to it, so
minmus has no open web ports. Everything runs as user services, not as root.

| Service | Job |
| --- | --- |
| `admin-cal-taxi-web` | The website, on `localhost:3010` |
| `admin-cal-taxi-cloudflared` | The tunnel from Cloudflare to the website |
| `admin-cal-taxi-deploy.timer` | Checks `main` and the settings file every minute |

Files live in `~/apps/admin-cal-taxi`: `repo` (used only to fetch commits), `releases`
(the live version and the one before it), `current` (a link to the live version), and
`shared/production.env` (settings and secrets; never commit it).

## First-time setup

This asks for the secrets, builds `main`, starts everything, creates the tunnel, and
switches DNS. It is safe to run again, for example to add a secret you skipped.

```sh
sudo bash ~/apps/admin-cal-taxi/repo/deploy/minmus/setup.sh
```

`sudo` is only used to keep the site running while nobody is logged in.

## Deploying

Push to `main`. Within about three minutes minmus builds the commit, checks it on port
3011, and switches to it. Visitors may see an error for a second or two during the
switch. If the build or the check fails, the current version stays up and that commit
is not tried again. Apply database migrations before pushing code that needs them.

```sh
readlink ~/apps/admin-cal-taxi/current                    # what is live
journalctl --user -u admin-cal-taxi-deploy -n 50          # what the last deploy did
journalctl --user -u admin-cal-taxi-web -f                # website logs
~/apps/admin-cal-taxi/current/deploy/minmus/deploy.sh main  # retry a failed deploy
```

## Changing settings

Edit `~/apps/admin-cal-taxi/shared/production.env`. The timer notices and rebuilds.
Put values that contain spaces, `<`, `$`, or `#` in single quotes. Keep
`SELF_HOSTED=true`: it turns on shared sign-in, the redirect to HTTPS, and visitor
addresses from Cloudflare. Keep `NEXT_SERVER_ACTIONS_ENCRYPTION_KEY` unchanged so that
open tabs keep working after a deploy.

## Going back to an earlier version

Stop the timer first, or it will put `main` back within a minute.

```sh
systemctl --user stop admin-cal-taxi-deploy.timer
~/apps/admin-cal-taxi/current/deploy/minmus/deploy.sh <commit>
```

Revert the bad commit on `main`, then run
`systemctl --user start admin-cal-taxi-deploy.timer`.

## Changing the services

Deploys do not update the service files. After changing one in `systemd/`:

```sh
cp ~/apps/admin-cal-taxi/current/deploy/minmus/systemd/* ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user restart admin-cal-taxi-web
```

## Limits

- The sites are down whenever minmus, its power, or its internet connection is down.
- Cloudflare gives up on a response that sends nothing for about two minutes. Work that
  runs longer keeps going on minmus, but the page shows an error.
- The Discord bot (`admin-cal-taxi-bot`) runs from its own checkout and is not
  updated by these deploys.
