# Contabo deployment

This workflow deploys only the Docker image that passed the CI image smoke
check. Deployment is opt-in via repository Actions variable
`WORDSUP_DEPLOY_ENABLED=true`. Create a production environment with
`VPS_HOST`, `VPS_SSH_KEY`, and `VPS_KNOWN_HOSTS` secrets. Restrict its
deployment branches to master. Use a separate SSH key restricted to
`sudo -n /usr/local/sbin/deploy-wordsup` and a dedicated account
`wordsdeploy`, not root or a member of the Docker group.

On the VPS use the existing root-owned /opt/FlashCards2.0 project and
.env. Install deploy/compose-deploy.yaml as /etc/wordsup/compose-deploy.yaml
(root-owned, 0644), and scripts/deploy-vps.sh as
/usr/local/sbin/deploy-wordsup (root-owned, 0755).
The sudoers rule should grant only that absolute program with no arguments.
The key is still a sensitive production credential: a compromised key
could supply malicious application images and access application data.

The server-side script loads the tested image before taking the app briefly
offline, saves a PostgreSQL custom-format snapshot in /var/backups/wordsup,
updates only the Compose app service and checks its local public API.
It preserves the PostgreSQL container, volume, .env, domain and Cloudflare.
It attempts to restart the previous application image on failure; schema
changes are not automatically reversed. Do not automatically restore a dump
over a database that has accepted new writes. Retain backups securely and
monitor disk space; the script intentionally does not delete old backups.

Server Compose/configuration changes require a separate reviewed update.
Do not run the CI cleanup command (compose down -v) on the VPS.
The server must have Docker/Compose, curl, python3, flock and an existing
running app at 127.0.0.1:8080. The automatic health check does not replace
a manual login/save check through wordsup.eu.
