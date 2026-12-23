# Setup guide

Follow the steps in order. Replace `YOURDOMAIN` and `SERVER_IP` with your own values.

## 1. Create the AWS resources (on your Mac)

Create an SSH key just for this project. Press Enter at both passphrase prompts,
because GitHub Actions cannot type one in.

```bash
ssh-keygen -t ed25519 -f ~/.ssh/finpulze_deploy -C finpulze-deploy
```

```bash
cd infra
terraform init
terraform plan
terraform apply
```

`apply` prints `public_ip` and `backup_bucket`. Keep both. These resources can cost
money on your AWS account; see "Clean up" when you are finished.

Keep `infra/terraform.tfstate` safe. Terraform needs it to manage or delete what it
created, and it is not stored in Git.

## 2. Prepare the server

```bash
ssh -i ~/.ssh/finpulze_deploy ubuntu@SERVER_IP
```

On the server, wait for the first-boot install to finish. It should end with `status: done`.

```bash
cloud-init status --wait
docker --version && nginx -v && aws --version
```

Create the `.env` file by hand:

```bash
nano ~/finpulze/.env
```

Paste in the contents of `.env.example` and replace every `CHANGE_ME`. Run
`openssl rand -hex 24` once for the database password and again for the gateway secret.
The database password must be the same in `POSTGRES_PASSWORD` and `DATABASE_URL`.
Then restrict who can read the file:

```bash
chmod 600 ~/finpulze/.env
```

PostgreSQL only reads its password the first time it starts. Changing it in `.env`
later does not change it in the database.

## 3. Connect GitHub

In the GitHub repository: **Settings > Secrets and variables > Actions > New repository secret**.

| Secret | Value |
| --- | --- |
| `EC2_HOST` | The `public_ip` output |
| `EC2_SSH_KEY` | The full contents of `~/.ssh/finpulze_deploy` (the file without `.pub`) |

Merge to `main`. The **Actions** tab shows the scan, then the deploy. The first deploy
also creates the PostgreSQL container.

Check on the server:

```bash
docker ps
curl http://127.0.0.1:8000/health
```

## 4. Domain, Nginx and HTTPS

1. Sign in at <https://www.duckdns.org>, add a domain and set its IP to `SERVER_IP`.
2. On the server, install the Nginx site:

```bash
sudo cp ~/finpulze/nginx/finpulze.conf /etc/nginx/sites-available/finpulze
sudo sed -i 's/YOURDOMAIN/your-real-subdomain/' /etc/nginx/sites-available/finpulze
sudo ln -s /etc/nginx/sites-available/finpulze /etc/nginx/sites-enabled/finpulze
sudo rm /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
```

3. Check that `http://YOURDOMAIN.duckdns.org` loads, then turn on HTTPS:

```bash
sudo certbot --nginx --redirect -d YOURDOMAIN.duckdns.org
```

4. Certbot renews the certificate by itself. Confirm that renewal works:

```bash
sudo certbot renew --dry-run
```

## 5. Backups

On the server, run one backup by hand:

```bash
~/finpulze/scripts/backup.sh
```

Then schedule it with `crontab -e`, adding this line:

```cron
0 */12 * * * /home/ubuntu/finpulze/scripts/backup.sh >> /home/ubuntu/backup.log 2>&1
```

It runs at 00:00 and 12:00 UTC.

### Restore a backup

This overwrites the current database contents. Use the file name the backup printed:

```bash
aws s3 cp s3://BACKUP_BUCKET/backups/BACKUP_FILE.sql /tmp/restore.sql
docker exec -i finpulze-db sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < /tmp/restore.sql
```

## Evidence for each deliverable

| | What to capture |
| --- | --- |
| D1 | End of `terraform apply`, plus the EC2, S3 and IAM pages in the AWS Console |
| D2 | `ls -l ~/finpulze/.env` and `cut -d= -f1 ~/finpulze/.env` (names only, no values) |
| D3 | The browser padlock and dashboard at `https://YOURDOMAIN.duckdns.org` |
| D4 | `docker ps` showing `127.0.0.1:8000`, and `curl -m 5 http://SERVER_IP:8000` failing from your Mac |
| D5, D6 | A green Actions run showing the SCP and SSH steps |
| D7 | The `finpulze-cpu-above-80` alarm in the OK state (allow about 10 minutes) |
| D8 | The script's output and the file in the S3 bucket |
| D9 | `crontab -l` |
| D10 | The Trivy steps in the Actions run |

## Known limitations

- API requests are not authenticated: anyone who knows a user's email can read their
  wallet or move their balance. Use test data only.
- Tables are created automatically at startup. Changing an existing table later needs a
  manual SQL change or a migration tool.
- There is one server. Backups allow recovery, not high availability.
- Each deploy causes a few seconds of downtime while the container is replaced.
- Port 22 is open to the internet (key login only) because GitHub's runners have no fixed IP.

## Clean up

This permanently deletes the server and its database. Empty the S3 bucket first, or
Terraform will refuse to delete it.

```bash
cd infra
terraform destroy
```
